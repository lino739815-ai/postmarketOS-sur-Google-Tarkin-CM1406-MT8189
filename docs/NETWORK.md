# Wi-Fi, Bluetooth and the network stack

Everything below is derived from the machine's own device tree and from the
ChromeOS kernel configuration, not from a model name.

## 1. The hardware, as the DT describes it

| Element | Fact | Where |
|---|---|---|
| Wi-Fi | MediaTek **MT7925**, PCIe `14c3:7925`, direct slot (bus0/dev0/fn0) | upstream `mt7925/pci.c`; see `docs/WIRELESS.md` §1 |
| Wi-Fi driver | `mt7925e` (`CONFIG_MT7925E=m` in the ChromeOS config) | `chromiumos-mediatek.flavour.config` |
| Bluetooth | MT7925 combo, USB `13d3:3602`, killed by `BT_KILL_1V8_L` on GPIO 145 | `btusb_main.c`; `mt8189-skywalker-tarkin.dts` |
| BT driver | `btusb` + `CONFIG_BT_HCIBTUSB_MTK=y` | same config file |
| Firmware | `mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin`, `WIFI_RAM_CODE_MT7925_1_1.bin`, `BT_RAM_CODE_MT7925_1_1_hdr.bin` | copied by the installer |
| Antenna kill switches | `WIFI_KILL_1V8_L` (GPIO 146), `BT_KILL_1V8_L` (GPIO 145) | Tarkin DTS |

> **Correction (phase 24).** Earlier revisions of this table recorded the Wi-Fi
> as sitting *behind a `14c3:8189` bridge*, quoting `notes/tarkin-findings.md`.
> That record was wrong and the claim is **withdrawn**: `14c3:8189` appears in no
> current MediaTek Wi-Fi driver, upstream `mt7925/pci.c` claims `14c3:7925` on a
> direct slot, and the board has one PCIe consumer. The superseding evidence is
> in `docs/WIRELESS.md`.

The installer copies `/lib/firmware` from the running ChromeOS into
`/lib/firmware/updates/` (the search path that takes precedence over the
distribution's firmware), so the blobs always match the kernel in use. Any
missing `mt7925` blob is then fetched from `linux-firmware` on kernel.org; a
failure there is reported and does not abort the install.

## 2. The stack: same as the reference project

| Layer | Reference (Arch) | Here (postmarketOS/Alpine) |
|---|---|---|
| association | `wpa_supplicant@wlan0.service` | `wpa_supplicant` OpenRC service |
| address | `systemd-networkd` / `dhcpcd` | `dhcpcd` OpenRC service |
| config | `/etc/wpa_supplicant/wpa_supplicant-wlan0.conf`, mode 600, hashed PSK | identical path, identical permissions |
| desktop integration | none (terminal) | none by default; NetworkManager is opt-in |

The interface name is forced to `wlan0` by the kernel command line
(`net.ifnames=0`), so the same file name works in both projects. This matters:
the reference project hardcodes `wpa_supplicant-wlan0.conf`, and a predictable
name is what makes the service file correct.

### NetworkManager (opt-in)

```sh
sudo bash install.sh --network nm      # at install time
```

`--network nm` installs `networkmanager`, `networkmanager-wifi`,
`networkmanager-cli` and `networkmanager-openrc`, enables the service and
**removes** `wpa_supplicant` and `dhcpcd` from the runlevels: two DHCP clients on
one interface is the classic cause of "connected but no address". The default
(`--network wpa`) does the opposite and removes NetworkManager from the
runlevels. This is the only supported way to switch: `scripts/install-session.sh`
never touches the network stack.

NetworkManager is *not* the default because nothing in the reference project uses
it on this board, and because it pulls in a DBus session, polkit and a policy
that no one has verified here. It is offered, not promised.

## 3. Wi-Fi diagnostics

```sh
sudo tarkin-wifi --status     # interface, driver, rfkill, firmware, modules, address, wpa state
sudo tarkin-wifi --list       # scan
sudo tarkin-wifi "SSID"       # connect (passphrase read from the terminal, stored hashed)
sudo tarkin-wifi --forget     # remove the saved network
```

`--status` is the one screen to paste in a report. It answers, in order:

1. is there an interface (`/sys/class/net/wlan0`)?
2. which driver is bound (`mt7925e` expected)?
3. is the radio blocked (`rfkill list wifi`)?
4. are the three firmware files present?
5. are the modules loaded?
6. did `wpa_supplicant` associate (`wpa_cli status` → `wpa_state=COMPLETED`)?
7. is there an address?

Common outcomes:

| Symptom | Meaning | Fix |
|---|---|---|
| no interface | `mt7925e` not loaded or PCIe device missing | `lsmod`, `lspci -nnk`, `sudo tarkin-bootcheck` |
| interface, `rfkill` blocked | the GPIO kill switch is asserted | `sudo rfkill unblock wifi`; if it comes back, the EC firmware killed the radio |
| interface, no firmware in dmesg | the blob is missing | `sudo tarkin-wifi --status` shows it; re-run `repair.sh` from ChromeOS |
| `wpa_state=SCANNING` forever | passphrase or band problem | `wpa_cli -i wlan0 reconfigure`, check `country=` |

## 4. Bluetooth

Bluetooth here is **implemented but unverified**: the firmware and the bluez
package are installed, the service is enabled, and the DT shows the USB endpoint
and the kill switch. What has *not* happened is a successful pairing on this
board by this project; the reference project reports third-party success with a
speaker.

```sh
rfkill list bluetooth          # is it blocked?
lsusb | grep -i 13d3           # 13d3:3602 expected
sudo rc-service bluetooth status
bluetoothctl show              # adapter present, powered?
bluetoothctl power on
bluetoothctl scan on           # then: pair <MAC>, connect <MAC>
```

If `bluetoothctl show` prints no controller, the usual causes are, in order: the
`BT_KILL_1V8_L` GPIO still asserted by the EC, `BT_RAM_CODE_MT7925_1_1_hdr.bin`
missing from `/lib/firmware/updates/mediatek/mt7925/`, or `btusb` not loaded.
All three are visible in `sudo tarkin-diag`.

## 5. What this project does not do

- It does not configure a captive portal or WPA-Enterprise: `wpa_supplicant` can,
  by editing the config, but no command is shipped for it.
- It does not touch ChromeOS's saved network: the installer *reads*
  `/var/cache/shill/default.profile` to reuse the SSID, and writes only to the
  stick.
- It does not claim Bluetooth audio: that needs PipeWire plus a working HCI
  link, and the link is the part that is unverified.
