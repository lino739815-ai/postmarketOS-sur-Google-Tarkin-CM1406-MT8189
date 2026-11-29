# tarkin-tools (not an apk package yet)

The board-specific tools, shipped in `rootfs/usr/local/bin/` and made executable
by the installer:

| Tool | Purpose | Status |
|---|---|---|
| `tarkin-console` | choose the DRM node, run `cage` + `foot` on the panel | implemented, follows the verified Arch console path |
| `tarkin-wifi` | WPA2 connect / `--list` / `--forget`, hashed PSK | implemented |
| `tarkin-audio` | UCM profile, `--test`, speaker/headphone routing, mic test | implemented, untested on hardware |
| `tarkin-touchpad` | rebind the Elan touchpad to `hid-multitouch`, `--status` | implemented, untested on hardware |
| `tarkin-kbd-backlight` | toggle the EC keyboard backlight | implemented (report from testers on Arch) |
| `tarkin-bootcheck` | modules, firmware, DRM, screen origin | implemented |
| `tarkin-firstboot` | grow the rootfs, re-enable services, write a note | implemented |
| `tarkin-gpu-check` | report DRM nodes, render node, EGL, vendor blob | implemented |
| `tarkin-diag` | one-page hardware report | implemented, read-only |
| `tarkin-update` | `apk upgrade` that refuses to touch the kernel | implemented |

## Packaging note

An APKBUILD here would have to install files that **tarkin-console** needs at
boot time, before any repository is reachable. Since the installer copies
`rootfs/` anyway, the tools are shipped as plain files with a fixed ownership and
mode (`install/install-usb.sh` sets `root:root 0755`).

To turn this into a real package later: `abuild` with
`source="rootfs-usr-local-bin-*"`, `arch=noarch`, `depends="bash busybox"`, and a
`$pkgname-openrc` subpackage carrying `rootfs/etc/init.d/tarkin-*`. The layout
already matches that split.
