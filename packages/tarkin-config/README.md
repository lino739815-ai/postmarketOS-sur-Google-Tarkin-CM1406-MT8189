# tarkin-config (not an apk package yet)

Everything this "package" would install already lives in `rootfs/` and is copied
onto the stick by `install/install-usb.sh`:

| Path | Content |
|---|---|
| `rootfs/usr/share/alsa/ucm2/mt8189_rt5650/` | UCM profile of the RT5650 codec (from ChromeOS) |
| `rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/` | the same profile as a `conf.d` link file for `alsaucm` |
| `rootfs/etc/libinput/local-overrides.quirks` | `AttrPressureRange` for the Elan touchpad `04F3:31C6` |
| `rootfs/etc/modules-load.d/tarkin-input.conf` | `i2c-hid`, `hid-multitouch` |
| `rootfs/etc/modprobe.d/tarkin-blacklist.conf` | `panfrost` blacklisted (vendor driver owns the GPU) |
| `rootfs/etc/xdg/foot/foot.ini` | terminal font/size for the 1920x1200 panel |
| `rootfs/etc/elogind/logind.conf.d/` | lid/idle suspend disabled (suspend unverified) |
| `rootfs/etc/sysctl.d/90-tarkin-panic.conf` | no reboot on oops, small writeback cache |
| `rootfs/etc/tarkin/*` | board defaults (audio, keyboard layout, kernel release) |

## Why not as an apk package

An `apk` package would be cleaner for distribution, but the payload must land on a
stick built *from ChromeOS*, where `abuild` and a signing key are not available,
and the installer already copies the tree. Turning this into an APKBUILD would
require a package repository (or building on the stick before first boot), which
would make the install slower and more fragile for no gain at this stage.

The directory exists so the split is explicit: **config** here, **rootfs
payload** in `rootfs/`, **tools** in `packages/tarkin-tools/`.
