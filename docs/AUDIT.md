# Audit: reference project (Arch) vs this project (postmarketOS)

Both trees were read file by file, not summarised from their READMEs.

- Reference: `codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh`
  (v1.60), 100+ files, Arch Linux ARM.
- This project: same boot chain, Alpine/postmarketOS userspace, OpenRC.

## Evidence levels

| Code | Meaning |
|---|---|
| **REAL** | verified on a physical CM1406 (by the reference author) |
| **CODE** | implemented, and the reference project claims it works |
| **IMPL** | implemented here, never run on the hardware |
| **TESTERS** | reported by third parties, not reproduced |
| **NO** | not implemented |
| **?** | unknown / not established |

## Feature matrix

| Feature | Reference (Arch) | This project (postmarketOS) | Action taken |
|---|---|---|---|
| Depthcharge boot, USB | **REAL** (2026-11-10) | **CODE**: same GPT layout, same `--flags 0` re-sign, same cmdline; unpadded | none needed, covered by `tests/test-boot.sh` |
| Kernel MT8189 | **REAL**: stock ChromeOS 6.6.147 re-signed, never rebuilt | **CODE**: identical approach, re-signed from p1/p4 of the running slot | documented in `docs/BOOT.md`; `repair.sh` re-signs after a ChromeOS update |
| DTB Tarkin | **REAL**: comes inside the stock FIT (`mt8189-skywalker-tarkin.dtb`) + DTBOs for keyboard/backlight/touchscreen | **CODE**: untouched, same FIT | `device/deviceinfo` documents that no DTB is shipped (it would be ignored) |
| eDP panel | **REAL**: 1920x1200 via mediatek-drm | **CODE**: `cage` on plain KMS | `tarkin-console` waits for `/dev/dri/card*`, prefers the mediatek node |
| Keyboard | **REAL**: `cros-ec-keyb` + DT overlay | **CODE**: same | layout handling fixed: installer writes `XKB_DEFAULT_LAYOUT`, console reads it |
| Touchpad | **REAL**: Elan 04F3:31C6 detected; needs a rebind to `hid-multitouch` | **IMPL**: rebind script + libinput quirk shipped (both were missing before this audit) | added `tarkin-touchpad` (bind + `--status`), `local-overrides.quirks`, modules-load |
| Wi-Fi | **REAL**: MT7925, WPA2, `wpa_supplicant` | **CODE**: same driver/firmware, OpenRC service instead of systemd | fixed interface name, PSK hashing, `wlan0` everywhere |
| Bluetooth | **TESTERS**: audio to a JBL speaker, hand-configured | **IMPL**: `bluez` installed, no service configuration, no test | documented as untested; `tarkin-diag` reports the USB device |
| Audio | **CODE**: UCM profile copied from ChromeOS, jack routing | **IMPL**: same UCM shipped, loaded by `tarkin-audio` service; PipeWire not installed by default | added `tarkin-audio` (status, `--test`, routes) + service |
| GPU Mali-G57 | **CODE**: the ChromeOS 6.6 kernel has `CONFIG_MALI=y` (`kbase`, `mediatek` platform) and **no** `CONFIG_DRM_PANFROST` → `/dev/mali0`, no `/dev/dri/renderD128` | **NO**, and the reason is the kernel, not libc: Mesa `panfrost`/`panvk` only speak the DRM ioctl ABI | `docs/GRAPHICS.md` (kernel evidence, mainline route), `tarkin-gpu-check --json` reports kbase vs render node |
| Acceleration | **?**: never verified live, even on Arch | **NO**, and stated as such; requires a mainline MT8189 kernel + depthcharge FIT signing, neither done | no desktop is presented as accelerated; `tests/test-gpu.sh` fails the build if one is |
| Battery | **REAL**: `sbs-10-000f` present in the DT | **IMPL**: no tool reads it | `tarkin-diag` prints the power supplies |
| Thermal | **?**: nothing verified | **IMPL**: `tarkin-diag` prints thermal zones if the kernel exposes them | no governor is changed (would be guessing) |
| USB | **REAL**: boot from USB | **CODE** | guards against the internal disk in every script |
| eMMC | **REAL**: read-only usage; never written | **CODE**: every script refuses it | `tests/test-scripts.sh` asserts no `dd`/`mkfs` targets `mmcblk` |
| Graphical env | Hyprland on GPU, XFCE/SDDM experimental | console (+ optional sway, + experimental XFCE) | separate step, `scripts/install-session.sh` |
| Suspend / lid | **?**: never verified; the reference keeps the machine awake | **NO**: suspend, lid and idle are disabled | `elogind` config; claiming suspend without testing it would be a lie |

## Bugs found in this project and fixed

| # | Problem | File | Fix | Validation |
|---|---|---|---|---|
| 1 | Package names invented (`cage`, `foot`, `seatd` are in **community**, and several names did not exist at all: `mesa-dri-gallium`, `foot-terminfo`, `e2fsprogs-extra`, `mesa-utils`) | `install/install-usb.sh` | package lists moved to `packages/manifest.sh`, every name checked against the aports tree | `tests/check-packages.sh` (all resolve) + `tests/test-packages.sh` |
| 2 | `community` repository was never guaranteed to be present while most packages live there | `install/install-usb.sh` | `main` **and** `community` written to `/etc/apk/repositories`, asserted by a test | `tests/test-packages.sh` |
| 3 | The kernel could be replaced by an `apk` upgrade → modules no longer match the signed kernel → no Wi-Fi, no sound | `install/install-usb.sh`, new `tarkin-update` | kernel packages refused, `/etc/tarkin/kernel-release` recorded, `tarkin-update` re-checks `/lib/modules` after upgrading | `tests/test-boot.sh`, `tests/test-rootfs.sh` |
| 4 | No touchpad rebind and no libinput quirk → pointer jumps, no drag | `rootfs/` | `tarkin-touchpad` (rebind + `--status`), `/etc/libinput/local-overrides.quirks`, modules-load | `tests/test-rootfs.sh` |
| 5 | Audio UCM profile absent → mixer has no usable route | `rootfs/usr/share/alsa/ucm2/` | UCM copied from the reference (taken from ChromeOS), `tarkin-audio` service + tool | `tests/test-structure.sh` (UCM syntax), `tests/test-rootfs.sh` |
| 6 | A failed package install killed the whole install (`set -e`) instead of degrading | `install/install-usb.sh` | mandatory / optional / pmOS layers separated, each failure reported | `tests/test-packages.sh` |
| 7 | No `update`, `verify`, `diagnose`, `build` entry points, no tests | repo root | `build.sh`, `verify.sh`, `diagnose.sh`, `repair.sh`, `update.sh`, `tests/*` | `tests/run-all.sh` |
| 8 | Documentation claimed things nobody verified | `README.md`, `docs/*` | evidence levels everywhere, `docs/AUDIT.md` (this file) | reviewed by reading |
| 9 | Suspended-on-lid would need a resume nobody tested | `rootfs/etc/elogind` | lid/idle suspend disabled, as the reference does | `tests/test-rootfs.sh` |
| 10 | `WLR_RENDERER=pixman` was set but never explained; a GPU claim could slip in | `docs/GRAPHICS.md`, `tarkin-gpu-check` | explicit "software rendering only", tool reports render nodes | `tests/test-rootfs.sh` asserts pixman is used |

## What is deliberately *not* copied from the reference

| Reference feature | Why not brought over as is |
|---|---|
| Arch Linux ARM rootfs, `pacman`, `pacman.d/hooks` masking | this is a postmarketOS/Alpine project: `apk`, OpenRC |
| systemd units (`tarkin-console.service`, …) | rewritten as OpenRC services; a systemd unit would be dead weight |
| Hyprland + `hyprland.lua` config, niri, Vitrum Plus | need a working DRM/EGL stack; not available (see above) |
| `libmali` patching with LIEF, glibc `DT_RELR` fix, EGL shim | Needs the KBase ABI (`/dev/mali0`), which only the ChromeOS kernel exposes; the glibc/musl difference is *not* the blocker (see `docs/GRAPHICS.md`) |
| `tarkin-dns` (`resolvectl`), `tarkin-dpms` (`hyprctl`), `tarkin-lock` (`swaylock` for Hyprland) | tied to systemd-resolved / Hyprland; the equivalents here are `dhcpcd` + `rc-service` |
| Firefox Widevine helper, pacman repair scripts | out of scope for a base port; noted, not implemented |

## Deliberate gaps (stated, not hidden)

1. **No device package in pmaports.** `device/deviceinfo` exists for tooling
   compatibility, but a real `pmbootstrap` port needs a mainline MT8189 kernel
   that does not exist upstream. Building one is a kernel project, not an
   installer project.
2. **No accelerated desktop.** The stock ChromeOS kernel only provides the
   vendor KBase GPU interface (`/dev/mali0`) and has no `CONFIG_DRM_PANFROST`, so
   there is no DRM render node for Mesa. libc (glibc vs musl) is *not* the
   blocker. The way out is a mainline MT8189 kernel + DRM/panfrost, not proven
   bootable on a CM1406 — see `docs/GRAPHICS.md` and `docs/KERNEL.md`.
3. **Suspend untested**, therefore disabled.
4. **Bluetooth configured but untested**; `bluez` is installed and the firmware is
   copied, nothing more is claimed.
5. **No reproducible pinning** of package versions (rolling repositories).

Final report (French, one change per problem): [docs/RAPPORT.md](RAPPORT.md).

## Tests that remain to be run on a physical CM1406

Everything marked **IMPL** above. Concretely, after the first boot:

```sh
sudo tarkin-bootcheck          # modules, firmware, DRM
sudo tarkin-touchpad --status  # must say hid-multitouch
sudo tarkin-audio --test       # speakers
sudo tarkin-gpu-check          # expect "render node: none"
sudo tarkin-wifi --list        # MT7925 present
sudo tarkin-diag               # everything else, one page
```

Plus, from ChromeOS before/after: `scripts/preflight-tarkin.sh`,
`scripts/check-usb.sh --full`, and `scripts/repair-boot.sh` after a ChromeOS
update.
