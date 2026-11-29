# device/firmware

Firmware is **copied from ChromeOS at install time**, not stored here:
`/lib/firmware` of the running ChromeOS is copied to
`/usr/lib/firmware/updates/` on the stick (see `install/install-usb.sh`).

That is the only copy guaranteed to match the kernel in use, and it keeps this
repository free of binary blobs with unclear redistribution terms.

Expected files for this board (documented, not shipped):

| Path | Purpose | Source |
|---|---|---|
| `mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin` | Wi-Fi MCU patch | ChromeOS / linux-firmware |
| `mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin` | Wi-Fi RAM code | ChromeOS / linux-firmware |
| `mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin` | Bluetooth | ChromeOS / linux-firmware |

If a file is missing from ChromeOS, the installer tries to fetch it from
`linux-firmware` on kernel.org and warns when that fails (Wi-Fi then does not
come up; `sudo tarkin-bootcheck` reports it).
