# Desktop environments — XFCE, KDE Plasma, GNOME

> postmarketOS-sur-Google-Tarkin-CM1406 — ASUS Chromebook CM1406 (Google
> Tarkin, MediaTek MT8189). Phase 27.

This document describes the three desktop environments that the installer can
install, what each one costs, what renders on which kernel, and how to choose
one when preparing the USB stick.

It does not promise that any desktop "works" on the CM1406 today. What works
today is the on-screen console (cage + foot). Every desktop below is reported
honestly: installed, configured, startable, or unsupported.

---

## 1. The three desktops

| Choice | Display manager | Session service | Renders with | Status on the ChromeOS kernel |
|--------|----------------|-----------------|--------------|-------------------------------|
| `xfce` | lightdm | tarkin-dm | X11 / pixman (CPU) | can start (unverified greeter) |
| `kde` | sddm | tarkin-dm | GLES (Mali-G57 via Panfrost) | installed, does not start (no render node) |
| `gnome` | gdm | tarkin-dm | GLES (Mali-G57 via Panfrost) | installed, does not start (no render node) |
| `minimal` | none | tarkin-x | X11 / pixman (CPU) | can start (unverified) |

KDE and GNOME are **GL-only**: KWin 6 has no CPU compositor, and mutter needs
`EGL_KHR_platform_gbm` which Mesa's llvmpipe software rasteriser does not
provide. Without a `/dev/dri/renderD*` node they install but cannot present a
frame. That is reported, never hidden.

The ChromeOS kernel (6.6) exposes no DRM render node on this board, so today
only XFCE and Minimal have a path to the panel — and that path has not been
validated on a real CM1406 either.

---

## 2. Package sets

The package lists live in `packages/desktops/<desktop>/packages` and are sourced
by `packages/manifest.sh`:

- `packages/desktops/xfce/packages` — xfce4, xfce4-session, xfce4-panel,
  xfce4-terminal, thunar, lightdm, lightdm-gtk-greeter, xorg-server,
  xf86-input-libinput, elogind, polkit, font-noto
- `packages/desktops/plasma/packages` — plasma-desktop, plasma-workspace,
  sddm, sddm-kcm, konsole, dolphin, xorg-server, xf86-input-libinput,
  elogind, polkit, font-noto
- `packages/desktops/gnome/packages` — gnome-shell, gnome-session,
  gnome-control-center, gnome-terminal, nautilus, gdm, xorg-server,
  xf86-input-libinput, elogind, polkit, font-noto

Each name is checked against the Alpine aports tree by
`tests/check-packages.sh` and by `tests/test-phase27.sh`.

---

## 3. Choosing a desktop at install time

`install/install-usb.sh` asks which desktop to install after the stick is
chosen and before the confirmation:

```
sudo bash install/install-usb.sh --desktop xfce
```

or interactively:

```
sudo bash install/install-usb.sh
# -> choose 1-4 at the desktop menu
```

The four choices are `kde` (default), `gnome`, `xfce`, `minimal`.

The choice is recorded in `/etc/tarkin/desktop` on the stick, and exactly one
screen-owning service is enabled:

- `tarkin-dm` for kde, gnome, xfce (starts sddm / gdm / lightdm)
- `tarkin-x` for minimal (starts startx + .xinitrc)
- `tarkin-console` when no desktop can own the screen

A desktop that cannot start on this kernel is still installed if asked for, but
the console owns the screen at boot. The installer prints the reason.

---

## 4. Changing the desktop after install

On the booted stick, as root:

```
tarkin-desktop              # menu
tarkin-desktop --status     # what starts at boot
tarkin-desktop --xfce       # switch to XFCE
tarkin-desktop --none       # back to the console only
```

`tarkin-desktop` refuses to make a GL-only desktop the boot session when no
render node exists (it would be a black panel and a respawning service).
Nothing was changed in that case.

---

## 5. Hardware integration

All three desktops reuse the same hardware integration from earlier phases:

- **Display / backlight**: `brightnessctl` (in `TARKIN_PKGS_CONSOLE`); the
  eDP panel is driven through the MediaTek DRM driver (no render node today).
- **Keyboard**: libinput; Chromebook special keys (brightness, volume,
  multimedia) through the cros_ec keyboard device.
- **Touchpad**: libinput, two variants (hid-over-i2c at i2c7:0x15 and
  elan,ekth3000 at i2c7:0x2c), tap-to-click, scrolling, speed configured via
  `/etc/libinput/local-overrides.quirks`.
- **Audio**: ALSA/UCM from Phase 23; PipeWire + WirePlumber optional
  (`--with-pipewire`).
- **Power**: upower + elogind (Phase 25); battery info shown by desktops that
  query org.freedesktop.UPower.

No DRM device is invented; no panel mode is claimed.

---

## 6. Services OpenRC

The following OpenRC services are part of the desktop integration:

- `tarkin-dm` — starts the chosen display manager (sddm/gdm/lightdm), needs
  `seatd`, respawn bounded to 5 attempts.
- `tarkin-x` — starts the minimal X session (startx + .xinitrc), needs
  `seatd`, respawn bounded to 5 attempts.
- `tarkin-console` — the fallback: cage + foot on tty1.
- `seatd`, `dbus`, `elogind`, `upower` — enabled by default when a desktop
  owns the screen.

Exactly one program owns the screen at a time: installing a session disables
`tarkin-console`, and `--session console` re-enables it.

---

## 7. Diagnostics

- `tarkin-desktop-doctor` — why the chosen desktop is not on the screen
  (package, DM, service, render path).
- `tarkin-session-doctor` — what sessions exist, which is active, what each
  one needs.

Both support `--json` for machine-readable output and use the state values:
`installed`, `configured`, `session_available`, `service_missing`,
`dependency_missing`, `driver_missing`, `unsupported`, `not_validated`.

---

## 8. Limitations

- **No GPU rendering today.** The ChromeOS kernel exposes no DRM render node.
  KDE and GNOME cannot draw. XFCE and Minimal draw through X11 + pixman (CPU)
  but have not been validated on a real CM1406 panel.
- **lightdm's greeter was never verified here.** The reference project reports
  a black GDM greeter on this board; lightdm is the best available option but
  is experimental.
- **No HDMI / external display.** The ITE IT61620 DSI-to-HDMI bridge has no
  upstream driver; USB-C DP Alt Mode has no mt8189-dp-tx driver. Both are
  unsupported.
- **A render node is not proof a frame scans out.** Even when a mainline
  kernel with Panfrost boots, a session is "available", not "validated", until
  it has been seen running on the board.
