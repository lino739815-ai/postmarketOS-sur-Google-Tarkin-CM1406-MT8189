# Phase 24 — Wi-Fi and Bluetooth for the CM1406

Baseline `158445c` (phase 23). Branch
`arena/928e7073-postmarketos-sur-Google-Tarkin`.

> **Historical document.** This records what was built, read and checked during
> phase 24, against baseline `158445c`. No CM1406 was available: **no scan was
> run, no network was joined, no device was paired**, and no kernel was compiled
> here — this environment has neither a kernel source tree, an aarch64 toolchain,
> nor `dtc`. Every statement is about code, about upstream sources read at a
> named file, and about checks that run without silicon. It is kept for the
> audit; the current state is `docs/WIRELESS.md`.

> **What "done" means in this phase.** Not "Wi-Fi works". The phase exists
> because this class of hardware fails *silently*: a `wlan0` appears and carries
> no frames, an `hci0` appears and cannot scan. The criterion was that every
> layer is either **present and traceable to a driver, a binding or a package**,
> or **named as missing** — and that the diagnostics never confuse "a device node
> exists" with "it works".

## 1. The finding that reorganised the phase

**The chipset was an assumption, and one recorded hardware claim was wrong.**

The phase was briefed with `notes/tarkin-findings.md` as its evidence, which
described the Wi-Fi as an MT7925 *behind a `14c3:8189` bridge*. Checking that
against upstream driver source produced three facts:

| Check | Result |
|---|---|
| `mt7925/pci.c` device table | claims **`14c3:7925`** (plus `0x0717`), on a direct slot |
| is `14c3:8189` a MediaTek Wi-Fi ID? | **no** — it appears in no current mt76 driver |
| Bluetooth device table | `btusb_main.c` lists **`13d3:3602`** under *Additional MediaTek MT7925 Bluetooth devices* |

So the part is the same MT7925, but the bus description was wrong, and a bridge
would have been a plausible reason for the PCIe node to be misplaced. The claim
is **withdrawn** in `docs/NETWORK.md` and in `docs/WIRELESS.md` §1, rather than
quietly deleted — a future reader who finds the old value needs to know it was
considered and refuted.

The second finding is why the tests are shaped the way they are: the MT7925's
Bluetooth half needs `CONFIG_BT_HCIBTUSB_MTK`, which upstream sets to
**`default n`**. Without it the controller enumerates, gets a MAC, and never
loads firmware. That is a device that looks *more* present than a broken one.

## 2. Hardware identification (deliverable 1)

Full evidence in `docs/WIRELESS.md` §1–2. Summary:

| Question | Answer |
|---|---|
| Wi-Fi chip / bus / ID | MT7925, PCIe, **`14c3:7925`**, bus0/dev0/fn0 |
| Bluetooth chip / bus / ID | the same MT7925, USB, **`13d3:3602`** |
| Combo module? | **yes** — one part, two transports, two kill lines |
| Wi-Fi firmware | `mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin`, `…/WIFI_RAM_CODE_MT7925_1_1.bin` |
| Bluetooth firmware | `mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin` |
| Firmware package | `linux-firmware-mediatek` |
| Calibration / NVRAM | internal EFUSE/OTP; no external calibration file |
| Kill / enable lines | `WIFI_KILL_1V8_L`=146, `BT_KILL_1V8_L`=145, `PCIE_WLAN_PMU_EN_L`=1 |
| PCIe function pins | WAKE=48, PERST#=49, CLKREQ#=50 (muxed to hardware functions, not GPIOs) |

The GPIO numbers are the board's own `gpio_map` from the verbatim ChromeOS
reference DTS in `kernel/mainline/dts/reference/chromeos-6.6/`, not a model
name.

## 3. Device tree changes (deliverable 2)

`kernel/mainline/dts/mt8189-tarkin.dts`:

| Change | Why |
|---|---|
| `wifi_pins` (GPIO146 `output-high`) | releases the Wi-Fi kill line |
| `bt_pins` (GPIO145 `output-high`) | releases the Bluetooth kill line |
| `wifi_pmu_pins` (GPIO1 `output-low`) | enables the module's own PMU rail |
| `&pcie`: `pinctrl-0 = <&pcie_pins>, <&wifi_pins>, <&wifi_pmu_pins>` | applied when the controller probes |
| `&pcie` child `wifi@0,0` | `compatible = "mediatek,mt76"`, `reg = <0 0 0 0 0>` |
| `xhci0`: `pinctrl-0 = <&bt_pins>` | **the BT half is soldered to xHCI**, so that is the node that must claim the pin |

The last row is the one that is easy to miss and impossible to see at runtime:
`bt_pins` was written and then **never referenced**, which means the compiler
accepts it, the pin is never muxed, and the module stays in reset with no
message anywhere. `tests/test-phase24.sh` now fails if any of the three pin
groups is unreferenced in a `pinctrl-0`.

The `wifi@0,0` node is not strictly required — `mt7925e` binds by PCI ID — but
it is what makes the pin states apply to the child device and what lets the
module be *described* rather than merely enumerated. `reg = <0 0 0 0 0>` is the
five-cell PCI form from `mediatek,mt76.yaml`: bus 0, device 0, function 0, i.e.
no bridge. That is the same fact that refuted the old claim.

## 4. Kernel configuration (deliverable 2)

`kernel/mainline/config/tarkin-mainline.fragment`, replacing the old network
block:

| Symbol | Value | Why |
|---|---|---|
| `MT76_CORE`, `MT7925_COMMON`, `MT7925E` | `=m` | the driver; `MT7925_COMMON` selects `MT792x_LIB` |
| `MT76_USB`, `MT76_SDIO` | `=m` | the shared transports the core references |
| `CFG80211`, `MAC80211` | `=m` | parents; a missing one drops the driver silently |
| `CFG80211_CRDA_SUPPORT` | `=y` | the regulatory database decides which channels exist |
| `BT`, `BT_HCIBTUSB` | `=m` | the Bluetooth HCI transport |
| **`BT_HCIBTUSB_MTK`** | **`=y`** | **upstream default is n; without it `hci0` exists and cannot scan** |
| `BT_HCIBTUSB_AUTOSUSPEND` | **off** | explicitly `is not set`: known cause of a controller that vanishes after idle |
| `BT_BREDR` | `=y` | gates `BT_RFCOMM` and `BT_BNEP`; flips on `EXPERT` |
| `BT_RFCOMM`, `BT_RFCOMM_TTY`, `BT_BNEP` | `=m`/`=y` | serial and PAN profiles |
| `HID` | `=y` | `BT_HIDP` depends on it |
| `BT_HIDP`, `BT_HCIVHCI`, `BT_LE` | `=m`/`=y` | input devices, virtual HCI, LE |
| `RFKILL`, `INPUT`, `RFKILL_INPUT` | `=y` | what the EC's kill lines are surfaced through |

The old `CONFIG_MT7921E=m` line was dropped: it is a different part, and no
MT7921 is on this board.

## 5. Firmware integration (deliverable 2)

| Where | Change |
|---|---|
| `kernel/mainline/scripts/mainline-firmware.sh` | three `FW_ENTRIES` for `mediatek/mt7925/*`, package `linux-firmware-mediatek`, licence `linux-firmware-mediatek` |
| `rootfs/usr/local/bin/tarkin-firmware` | a `wireless` block in `--json` (`wifi_patch`, `wifi_ram`, `bt_ram`) and a human section |

The firmware is deliberately **not** a userspace package in the manifest: the
kernel requests it, so there is one owner. `tarkin-firmware` reports each blob
individually, so "no Wi-Fi" is never a single opaque failure.

No blob was copied into this repository and no filename was invented: all three
strings come from `mt792x.h` and `btmtk.h`.

## 6. Userspace integration (deliverable 2, 3)

`packages/manifest.sh`, `TARKIN_PKGS_NETWORK`:

| Change | Why |
|---|---|
| **+ `bluez-openrc`** | `bluez` ships **no** `/etc/init.d/bluetooth`; the initd is in this subpackage. The installer has always run `rc-update add bluetooth default`, which silently did nothing |
| + `bluez-deprecated` listed as a subpackage of `main/bluez` | it was installed but never declared, so `tests/check-packages.sh` could not verify it |
| `pciutils`, `usbutils` | already in `TARKIN_PKGS_TOOLS`; the doctors need them to name the part, which is why the duplicate was *not* added to the network set |

The installer's Bluetooth handling (`install/install-usb.sh`) already enabled the
service and already said in a comment that whether the firmware loads is *only
knowable on the board*. It is kept honest: it enables the service and claims
nothing.

## 7. The two diagnostic tools (deliverable 4)

| Tool | Levels | Exit 0 when |
|---|---|---|
| `tarkin-wifi-doctor` | chipset, driver, firmware, firmware-loaded, interface, network-manager, connection, validated | chipset + driver + bound + interface are all `ok` |
| `tarkin-bluetooth-doctor` | controller, driver, firmware, hci, service, powered, validated | (see below) |

Both: `--json`, `--validate`, exit **3** when not on the CM1406, and a fixed
state vocabulary (`ok`, `available`, `missing`, `unknown`, `n/a`,
`not performed`, `incomplete`, `validated`). `unknown` means *could not look*
(no `lspci`), which is not the same as `missing` — collapsing them is how a
diagnostic tells a user to install something already installed.

The two rules that shape the output as much as the logic:

- **`wlan0` is not a connection.** The Wi-Fi doctor's own summary says so, and
  level 8 stays `not performed` until `--validate`, which pings the *gateway*
  only — a link, not the internet.
- **`hci0` is not a loaded firmware.** The Bluetooth doctor detects the missing
  `BT_HCIBTUSB_MTK` protocol through the `btmtk` module, falling back to
  `btmtk_usb_setup` in `kallsyms` when the module is built in.

Neither tool writes anything: no `rc-service`, no `rfkill unblock`, no
`modprobe`, no `apk add`, no redirect into `/etc` or `/var`. Verified by
`tests/test-phase24.sh`, which matches those verbs in command position so the
printed remedies are not mistaken for actions.

**Not measured anywhere:** a successful association, a completed scan, a
pairing. Those need the board.

## 8. Tests (deliverable 5)

`tests/test-phase24.sh`, 25 tests, wired into `tests/run-all.sh` as
`phase24:test-phase24.sh`. Four groups:

1. **identity** — the chipset is named once and agrees with upstream; the three
   firmware names appear in the doc, the fetch script and the tools; the
   combo-module question is answered;
2. **device tree** — every pin group is referenced (the silent-failure
   regression); the GPIO numbers are 146/145/1 and exist in the pinfunc header;
   the `mt76` node is bus0/dev0/fn0; `xhci0` claims `bt_pins`;
3. **config / firmware / packages** — `MT7925E`, `MT7925_COMMON`, `MT76_CORE`
   set; `BT_HCIBTUSB_MTK` set *by name*; the silent dependency parents
   (`BT_BREDR`, `HID`, `RFKILL`, `INPUT`) stated; `bluez-openrc` installed and
   declared as a subpackage; all three blobs fetched;
4. **the doctors** — valid JSON from both; every required level present;
   only the agreed states used; no connectivity claimed without `--validate`;
   no configuration written; exit 3 off-board; and the earlier phases
   (`test-phase23.sh`, `test-network.sh`, `test-packages.sh`) still pass.

## 9. Remaining blockers

**Nothing in this phase is blocked, but nothing about the radio is verified
either.** The list below is what a person with the machine should run.

| # | Item | How to close it |
|---|---|---|
| 1 | `14c3:7925` actually enumerates | `lspci -nn \| grep 14c3` and `tarkin-wifi-doctor --json` |
| 2 | the three blobs are the ones the shipped firmware wants | `dmesg \| grep -i mt7925` after boot; upstream names are what the driver asks for by name, which is not the same statement |
| 3 | the BT kill line is released by `xhci0` alone | `tarkin-bluetooth-doctor --json`; if `controller` is `missing` while USB works, the EC also gates it and that path is not modelled here |
| 4 | a scan completes | `tarkin-bluetooth-doctor --validate` |
| 5 | 5 GHz / 6 GHz channels are usable | regulatory domain; `iw reg get` after `wireless-regdb` is installed |
| 6 | `dtbs_check` / a kernel build | this environment has no `dtc` and no aarch64 toolchain; the DTS was checked structurally, not compiled |

### Carried forward from phase 22 — still open, deliberately not marked resolved

| # | Item | State |
|---|---|---|
| P22-1 | `video_decoder@16000000` node absent (`smi_larb4`, `series/70-smi`) | **open** |
| P22-2 | `mediatek/mt8189/scp.img` presence unconfirmed | **open** |
| P22-3 | `libva-v4l2_request` MM21 patch not built | **open** |

Phase 24 touched neither the video path nor the SCP firmware; item P22-2 is
*related* to this phase only in that both need `linux-firmware-mediatek`, and
`tarkin-firmware` now reports both.

## 10. Files

| File | Change |
|---|---|
| `kernel/mainline/dts/mt8189-tarkin.dts` | 3 pin groups, `&pcie` pinctrl + `wifi@0,0`, `xhci0` claims `bt_pins` |
| `kernel/mainline/config/tarkin-mainline.fragment` | wireless block replacing the old network block |
| `kernel/mainline/scripts/mainline-firmware.sh` | 3 MT7925 firmware entries |
| `packages/manifest.sh` | `bluez-openrc` added, subpackage declared, comments |
| `rootfs/usr/local/bin/tarkin-wifi-doctor` | new |
| `rootfs/usr/local/bin/tarkin-bluetooth-doctor` | new |
| `rootfs/usr/local/bin/tarkin-firmware` | `wireless` JSON block + human section |
| `tests/test-phase24.sh` | new, 25 tests |
| `tests/run-all.sh` | `phase24:` entry |
| `docs/WIRELESS.md` | new — the hardware reference both tools point at |
| `docs/NETWORK.md` | bridge claim withdrawn; table corrected |
| `docs/PHASE24-REPORT.md` | this file |
