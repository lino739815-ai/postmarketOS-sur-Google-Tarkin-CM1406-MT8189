# Wi-Fi and Bluetooth: the MT7925 combo module

This document is the reference the two diagnostic tools point at
(`tarkin-wifi-doctor`, `tarkin-bluetooth-doctor`). Everything in it was checked
against driver source, the board's device tree or the Alpine package tree; the
places where that was not possible are marked **unverified** and are not
presented as facts.

`docs/NETWORK.md` covers the *user-facing* side — how to join a network, which
package owns DHCP, how the NetworkManager opt-in works. This file covers the
*hardware* side: which chip, on which bus, with which firmware, powered by which
pin.

## 1. The part

| Question | Answer | Evidence |
|---|---|---|
| Wi-Fi chipset | MediaTek **MT7925** (Wi-Fi 6E, 2×2) | `mt7925/pci.c` claims `14c3:7925` |
| Bluetooth chipset | the **same** MT7925 | `btusb_main.c` lists `13d3:3602` under *Additional MediaTek MT7925 Bluetooth devices* |
| One part or two? | **One combo part, two hosts** | one MT7925 die, PCIe for Wi-Fi and USB for Bluetooth, with two independent kill lines on the board |
| Wi-Fi bus | **PCIe**, bus 0 / device 0 / function 0 | a direct slot, not behind a bridge |
| Bluetooth bus | **USB**, soldered to the SoC's xHCI controller — no hub, no external port | board `gpio_map` names `BT_KILL_1V8_L` next to `WIFI_KILL_1V8_L` |
| Wi-Fi revision | 7925 (no sub-variant string; the driver matches the PCI ID alone) | `mt7925/pci.c` |
| Calibration / NVRAM | **internal EFUSE/OTP**; no external calibration file | the driver loads only the three blobs in §3 |

### Not the `14c3:8189` "bridge"

An older notes file (`notes/tarkin-findings.md`) recorded the Wi-Fi as sitting
*behind a `14c3:8189` bridge*. That claim is **withdrawn**: upstream
`mt7925/pci.c` claims `14c3:7925` on a direct slot, `14c3:8189` is not a device
ID in any current MediaTek Wi-Fi driver, and the board has exactly one PCIe
consumer. The old value is mentioned here only so that anyone who read it knows
it was wrong. `docs/NETWORK.md` carries the correction too.

## 2. Buses, clocks, resets, GPIOs

| Signal | GPIO | Direction in this port | Why |
|---|---|---|---|
| `WIFI_KILL_1V8_L` | **146** | `output-high` | active-low kill: high = *enabled* |
| `BT_KILL_1V8_L` | **145** | `output-high` | active-low kill: high = *enabled* |
| `PCIE_WLAN_PMU_EN_L` | **1** | `output-low` | active-low enable: low = *enabled* |
| `PCIE_WLAN_WAKE_OBFF_1V8_ODL` | 48 | PCIe controller function | `PINMUX_GPIO48__FUNC_WAKEN` |
| `PCIE_WLAN_RST_1V8_L` | 49 | PCIe controller function | `PINMUX_GPIO49__FUNC_PERSTN` |
| `PCIE_WLAN_CLKREQ_1V8_ODL` | 50 | PCIe controller function | `PINMUX_GPIO50__FUNC_CLKREQN` |

GPIO 48/49/50 are not GPIOs in use: they are the PCIe controller's own WAKE,
PERST# and CLKREQ# pads, muxed to their hardware functions. Only 146, 145 and 1
are driven as plain GPIO outputs.

The numbers come from the board's own `gpio_map` in
`kernel/mainline/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts`
(`"BT_KILL_1V8_L"` and `"WIFI_KILL_1V8_L"` are the 146th and 147th entries).

### Why they are in three pin groups and two nodes

In `kernel/mainline/dts/mt8189-tarkin.dts`:

- `wifi_pins` and `wifi_pmu_pins` are claimed by `&pcie` **and** by the child
  `wifi@0,0` node, so they are applied when the PCIe controller probes.
- `bt_pins` is claimed by `xhci0`, because that is the controller the Bluetooth
  half of the module is soldered to.

A pin group that is *defined* and never referenced in a `pinctrl-0` is applied by
nothing. The module then stays in reset and the only symptom is a device that
never appears — no error, no message. `tests/test-phase24.sh` fails the build if
any of the three groups is unreferenced.

Power sequencing, as the kernel sees it: `&pcie` (regulators `pp3300_wifi` and
the module's own PMU enable) → PERST# released → module answers ConfigSpace.

## 3. Firmware

All three blobs come from `linux-firmware`, package **`linux-firmware-mediatek`**
on Alpine (verified: Alpine's `main/linux-firmware` APKBUILD lists `mediatek`
in its `_folders`, which is what produces that subpackage).

| File | Loaded by | Purpose |
|---|---|---|
| `mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin` | `mt7925e` | ROM patch (MCU) |
| `mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin` | `mt7925e` | Wi-Fi firmware RAM code |
| `mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin` | `btusb` + `btmtk` | Bluetooth firmware |

The names are not invented: the first two are `MT7925_ROM_PATCH` and
`MT7925_FIRMWARE_WM` in `mt76/mt792x.h`, the third is `FIRMWARE_MT7925` in
`drivers/bluetooth/btmtk.h`.

They are installed through the **firmware channel**, not as a userspace
dependency:

- `kernel/mainline/scripts/mainline-firmware.sh` fetches them when a kernel tree
  is built, and
- `tarkin-firmware` reports, per file, whether it is present, and names the
  package that provides it.

Nothing in this project copies blobs off a running ChromeOS into the repository.
`install/install-usb.sh` copies `/lib/firmware` *from the machine it runs on*
into `/lib/firmware/updates/` on the stick, which is a runtime action on the
user's own hardware and is documented in `docs/NETWORK.md`.

Check it with:

```sh
tarkin-firmware --json | python3 -m json.tool
```

## 4. Kernel configuration

`kernel/mainline/config/tarkin-mainline.fragment` carries:

```
CONFIG_MT76_CORE=m
CONFIG_MT7925_COMMON=m
CONFIG_MT7925E=m
CONFIG_CFG80211=m
CONFIG_MAC80211=m
CONFIG_BT=m
CONFIG_BT_HCIBTUSB=m
CONFIG_BT_HCIBTUSB_MTK=y      # the trap: upstream default is n
```

Three symbols deserve a sentence each, because getting them wrong fails
*silently*:

- **`CONFIG_BT_HCIBTUSB_MTK`** upstream `default n`. Without it `btusb` still
  binds `13d3:3602`, still creates `hci0`, and still reports a MAC address — and
  never downloads the Bluetooth firmware. The controller cannot scan. This is
  the false positive the whole phase is built around: **`hci0` is not
  evidence**. `tarkin-bluetooth-doctor` detects the missing protocol by looking
  for the `btmtk` module and, when that is unavailable, for `btmtk_usb_setup` in
  `kallsyms`.
- **`CONFIG_MT7925E`** lives in `mt76/mt7925/Kconfig`, not in `mt76/Kconfig`, and
  selects `MT7925_COMMON`, which selects `MT792x_LIB`. A missing parent
  (`MAC80211`) removes the driver from the build with no warning.
- **`CONFIG_BT_BREDR`** is `default y` and gates `BT_RFCOMM` and `BT_BNEP`
  (`depends on BT_BREDR`). On an `EXPERT` build the default flips and the two
  children are dropped while their `CONFIG_` lines stay in the file. Same for
  `CONFIG_HID`, without which `BT_HIDP` is dropped.

`CONFIG_BT_HCIBTUSB_AUTOSUSPEND` is set *off* on purpose: on a MediaTek combo
part it is a known source of "the controller is gone after idle".

## 5. Userspace

| Layer | Package | Notes |
|---|---|---|
| association | `wpa_supplicant` | default stack; see `docs/NETWORK.md` |
| address | `dhcpcd` | default; NetworkManager is opt-in |
| scanning | `iw` | also what the doctor reads |
| regulatory | `wireless-regdb` | without it the world domain is used and 5 GHz is mostly closed |
| Bluetooth daemon | `bluez` | `bluetoothd` |
| Bluetooth service | **`bluez-openrc`** | `bluez` ships **no** `/etc/init.d/bluetooth`; the initd is in this subpackage (Alpine `main/bluez` APKBUILD) |
| naming the part | `pciutils`, `usbutils` | `lspci -nn`, `lsusb`; both doctors say "unknown" without them |

That `bluez-openrc` row is a real hole that was closed in this phase: the
installer has always run `rc-update add bluetooth default`, and with only
`bluez` installed there is no service to add, so the command "succeeds" by doing
nothing.

## 6. The two doctors

```sh
tarkin-wifi-doctor            # the eight levels, human table
tarkin-wifi-doctor --json     # same, machine-readable
tarkin-wifi-doctor --validate # adds one real ICMP request to the *gateway*

tarkin-bluetooth-doctor
tarkin-bluetooth-doctor --json
tarkin-bluetooth-doctor --validate   # asks the controller for a scan
```

Exit codes, both tools: **0** = every level that can be checked is ok, **1** =
something failed, **3** = this is not the CM1406 (no board match), so nothing
was measured.

The state vocabulary is fixed and the tools use it strictly:

| State | Means |
|---|---|
| `ok` | measured and working |
| `available` | present but not (yet) working — e.g. an interface with `operstate=down` |
| `missing` | looked, and it is not there |
| `unknown` | **could not look** (no `lspci`, no sysfs). Not the same as `missing` |
| `n/a` | the question does not apply to this layout (NetworkManager on a wpa_supplicant system) |
| `not performed` | the level exists but was not run (`--validate` not given) |
| `incomplete` | run, but a precondition was absent |
| `validated` | a real request or scan came back |

Two rules the tools enforce, in their own output as well as their logic:

1. **An interface is not a connection.** `wlan0` existing proves the driver bound.
   It does not prove association, an address, a route or reachability.
2. **An `hci` device is not a loaded firmware.** See `CONFIG_BT_HCIBTUSB_MTK`
   above.

Neither tool writes anything: no `rc-service`, no `rfkill unblock`, no
`modprobe`, no `apk add`, no redirect into `/etc` or `/var`. The remedies are
printed *as text* for the operator to run. `tests/test-phase24.sh` checks for
those verbs in command position.

## 7. What is proven and what is not

**Proven** (checked in this repository or against upstream source, offline):
the chip identities and the three firmware names; the Kconfig symbols and their
dependencies; the GPIO numbers and their polarities; that every pin group is
referenced by a node; that the package set contains a service for `bluetooth`;
that both tools produce valid JSON and do not overclaim.

**Not proven** — needs the board, and nothing here may claim otherwise:

- that `14c3:7925` actually enumerates on this unit (no `lspci` output has been
  captured from a CM1406);
- that the three blobs are the ones the *shipping* firmware wants — they are the
  ones the upstream driver asks for by name, which is a different statement;
- that a scan completes, and much less that a device pairs;
- that 5 GHz / 6 GHz channels are usable in any particular regulatory domain;
- that `xhci0`'s `pinctrl-0 = <&bt_pins>` is the only place the kill line needs
  releasing. It is the right owner by construction, but a board that also gates
  it through the EC would need the EC path, and that is not modelled here.

Run `tarkin-wifi-doctor` and `tarkin-bluetooth-doctor` on the machine and paste
the JSON into a report. That is the only way any of the above becomes a fact.
