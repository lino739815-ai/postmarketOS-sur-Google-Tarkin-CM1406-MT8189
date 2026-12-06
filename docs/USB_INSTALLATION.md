# USB installation — install-usb.sh from ChromeOS VT2

This document covers `install/install-usb.sh`, the normal installation path.
It runs **in ChromeOS VT2** and installs postmarketOS onto a USB stick. It never
touches the internal eMMC.

> ⚠️ Not verified on real hardware. No independent person has booted
> postmarketOS from this USB image on a CM1406.

## What it does, in order

1. **Preflight.** Checks board (`google,tarkin`), tools (`futlity`, `vboot_kernel.py`,
   `crossystem`, `curl`, `sha256sum`), developer keys in ChromeOS rootfs, free
   disk space and network reachability. Refuses to proceed if anything is missing.

2. **Disk selection.** Lists every disk whose sysfs path contains `/usb`. The
   internal eMMC (`mmcblk*`) is never offered — it is refused by name, by bus,
   and by being the running disk, independently.

3. **User confirmation.** The user picks a disk by name. No automatic selection
   ever happens. The script asks again before erasing.

4. **Kernel recovery.** Reads the running ChromeOS kernel partition from the
   machine's own storage (never downloads a kernel). Repacks it with `futility`
   and the device's own developer keys, preserving the FIT image verbatim.

5. **Rootfs.** Downloads the Alpine minirootfs from a real mirror, extracts it,
   overlays this repository's `rootfs/` tree (OpenRC services, diagnostic tools,
   keymap, sysctl), installs packages from the manifest, installs the chosen
   desktop, enables its OpenRC service.

6. **Write + verify.** Writes the signed kernel to the stick's kernel partition,
   writes boot flags via `crossystem`, reads back and verifies with
   `vboot_kernel.py`.

## Running it

From VT2:

```sh
sudo bash install.sh            # forwarder to install/install-usb.sh
```

or directly:

```sh
sudo bash install/install-usb.sh
```

Options:

| Option | Meaning |
|---|---|
| `--select-only` | List candidate disks and stop before writing anything |
| `--dry-run` | Full read-only preparation check |
| `--desktop xfce\|kde\|gnome\|minimal` | Skip the desktop question |
| `--resume` | Resume an interrupted install from state files |
| `--fresh` | Ignore any previous state and start over |

## Safety rules (enforced by code, not by convention)

- **Never auto-selects a disk.** The user must pick from the listed candidates.
- **Never writes to internal eMMC.** The internal disk is refused at three
  independent layers: transport (`/usb` not in path), mount check (root disk),
  and explicit name match.
- **Explicit confirmation before format.** The device name must be re-typed.
- **No unattended wipe.** Every destructive step pauses for confirmation.

## What it does NOT do

- It does not download a kernel. The kernel is the machine's own ChromeOS kernel.
- It does not modify the ChromeOS firmware, GBB, or write-protect state.
- It does not write to the internal eMMC under any path.
- It does not install all three desktops at once — exactly the chosen one.

## Desktop choice on the USB stick

The same table applies as [`docs/INSTALLATION.md`](docs/INSTALLATION.md) §5:

| Choice | Can start on this kernel |
|---|---|
| XFCE | yes (software-rendered X11) |
| KDE Plasma | no (no DRM render node) |
| GNOME | no (no EGL_KHR_platform_gbm) |
| Minimal | yes (shell only) |

KDE/GNOME packages are installed as asked; their session is not enabled. The
machine boots to console with `/var/lib/tarkin/desktop-cannot-start` explaining
why, and `sudo tarkin-desktop --xfce` switches to the session that can start.
