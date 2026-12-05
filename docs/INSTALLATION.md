# Installation guide — postmarketOS on the ASUS Chromebook CM1406

English technical installation guide. A shorter French version is at
[`docs/INSTALLATION-SANS-PC.md`](docs/INSTALLATION-SANS-PC.md). The eMMC path is at
[`docs/EMMC_INSTALLATION.md`](docs/EMMC_INSTALLATION.md).

Everything below happens **on the CM1406 itself**, in ChromeOS Developer Mode,
from VT2. Nothing from another machine, nothing over SSH, nothing that opens the
device.

> ⚠️ **Experimental, not verified on real hardware.** No independent person has
> booted postmarketOS on a CM1406. Do not run the eMMC installer unless you have
> read `docs/EMMC_RECOVERY.md` first — it destroys ChromeOS and your personal
> data, and recovery needs external media.

## 1. Prerequisites

| Requirement | Detail |
|---|---|
| Machine | ASUS Chromebook CM1406 (google-tarkin, MT8189) |
| Developer mode | enabled (`Esc + Refresh + Power`, then `Ctrl+D`) |
| USB stick | 8 GB or more (16 GB comfortable); it will be erased |
| Network | internet access from ChromeOS — rootfs and packages are downloaded |
| Time | about 10 minutes plus first boot |

## 2. Get the project

ChromeOS usually has no `git`. The reliable route is to download the ZIP from
GitHub in Chrome and unzip it:

```sh
cd ~/Downloads
# after downloading the ZIP:
unzip postmarketOS-sur-Google-Tarkin-CM1406-MT8189-*.zip
cd postmarketOS-sur-Google-Tarkin-CM1406-MT8189-*
```

If `git` happens to be present, cloning works the same way:

```sh
git clone https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
cd postmarketOS-sur-Google-Tarkin-CM1406-MT8189
```

## 3. Enter VT2

The installer needs `sudo`. Two shells exist in ChromeOS:

| Shell | How | `sudo` | Keyboard |
|---|---|---|---|
| crosh terminal (`Ctrl+Alt+T`, then `shell`) | browser window | no | correct layout |
| VT2 (`Ctrl+Alt+Refresh`, login `chronos`) | real console | yes | US QWERTY only |

Downloads are shared between both shells, so unzip in crosh and install in VT2.

## 4. Preflight check (no write)

Before anything is erased:

```sh
sudo bash scripts/preflight-tarkin.sh
```

It checks the board, the tools, the developer keys, the running kernel, free
space and network reachability — and changes nothing.

To see which disks are usable and why, without writing:

```sh
sudo bash install.sh --select-only
```

## 5. Install to USB

Plug in the USB stick, then:

```sh
sudo bash install.sh
```

This is one command. It:

1. Lists USB disks only — the internal eMMC is never offered.
2. Asks which disk to erase (never automatic).
3. Asks which desktop: XFCE, KDE Plasma, GNOME, or Minimal.
4. Recovers the running ChromeOS kernel from the machine itself.
5. Repacks and signs it with the developer keys already on the device.
6. Downloads and extracts the Alpine postmarketOS rootfs.
7. Installs the chosen desktop and its services.
8. Writes the kernel partition, sets boot flags, verifies.

A dry run writes nothing:

```sh
sudo bash install.sh --dry-run
```

### Desktop choice

| Choice | What can start on this kernel |
|---|---|
| XFCE | software-rendered X11 — the one that can start |
| KDE Plasma | cannot start (no DRM render node; KWin 6 has no CPU compositor) |
| GNOME | cannot start (mutter requires EGL_KHR_platform_gbm) |
| Minimal | shell, no desktop — always usable |

KDE and GNOME packages are still installed as asked; their session is not
enabled. The machine boots to console with an explanation, and
`sudo tarkin-desktop --xfce` switches to the session that can start.

## 6. Boot from the stick

Reboot and press `Ctrl+U` at the firmware screen (Boot from external disk), or
use the Developer Mode boot menu. The stick's signed kernel partition boots
first; otherwise ChromeOS boots.

## 7. After first boot

```sh
sudo tarkin-doctor   # START HERE: one screen, every subsystem
tarkin-hwinfo        # what is supported and how far each claim is proven
sudo tarkin-diag     # one-screen report to paste into a bug report
```

## 8. eMMC installation (destructive, separate)

Installing to the internal eMMC erases ChromeOS and your personal data. It is a
separate script that must be typed explicitly, booted from USB first:

```sh
sudo bash install/install-emmc.sh
```

It refuses to run from ChromeOS, refuses a USB target, and demands an exact
typed confirmation before formatting. Read [`docs/EMMC_INSTALLATION.md`](docs/EMMC_INSTALLATION.md)
and [`docs/EMMC_RECOVERY.md`](docs/EMMC_RECOVERY.md) before running it.

## 9. Safety

- USB installation erases the selected USB stick — never the internal eMMC.
- eMMC installation erases ChromeOS and personal data — exact typed confirmation required.
- No firmware, GBB or write-protect state is ever written.
- Signing uses the developer keys already present in ChromeOS. No key material is stored in this repository.
- No image is published as bootable unless its boot has been verified.
