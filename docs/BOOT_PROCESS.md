# Boot process — how postmarketOS starts on the CM1406

This document describes the chain from power-on to the postmarketOS console, and
why each step must be exactly as the firmware expects.

> ⚠️ Unverified on real hardware. Nothing in this document claims a boot has been
> observed on a physical CM1406.

## The chain

```
Ctrl+U (or Ctrl+D menu)
    │
    ▼
coreboot (RO)  ─►  Depthcharge  ─►  ChromeOS kernel partition (p1 of USB stick)
                                       │  FIT image: kernel + mt8189-skywalker-tarkin.dtb
                                       │  + DTBOs (keyboard, backlight, touchscreen)
                                       ▼
                                  Linux 6.6 (ChromiumOS)
                                       │  cmdline: root=PARTUUID=%U/PARTNROFF=1
                                       │                  rootwait rw noinitrd ...
                                       ▼
                                  ext4 root on p2 (label PMOS)
                                       │  /sbin/init = OpenRC
                                       ▼
                              seatd ─► tarkin-console (cage + foot) on eDP
```

## Step 1 — Firmware: coreboot + Depthcharge

Unchanged, never written. Depthcharge loads a **signed ChromeOS kernel
partition**, not a loose kernel file. The partition contains a vboot keyblock,
a preamble, and the FIT blob.

## Step 2 — Kernel recovery (install time)

The project never ships a kernel and never downloads one. At install time,
`install-usb.sh` reads the running ChromeOS kernel partition from the machine's
own storage, repacks it with `futility` and the device's own developer keys, and
writes it to the USB stick's kernel partition.

- Body is preserved verbatim (never rebuilt).
- Device tree, overlays and panel wiring remain the vendor's.
- `--flags 0` is mandatory on this board.

## Step 3 — Boot from the stick

The signed kernel partition is p1 on the USB stick. The root filesystem is p2
(ext4, label `PMOS`). `PARTNROFF=1` selects p2 as the root. After the kernel
boots, OpenRC starts as PID 1.

## Step 4 — OpenRC services

The services start in dependency order: `tarkin-setup` (keymap, sysctl,
modules), `tarkin-wifi` (MT7925), `tarkin-bluetooth` (MT7925 combo),
`seatd`, `tarkin-dm` (display manager), and `tarkin-firstboot` (zRAM,
diagnostics, battery via EC, thermal, CPUfreq).

## Step 5 — Console

`tarkin-console` runs `cage` + `foot` on the eDP panel. This is what works
today. Desktops (XFCE / KDE / GNOME) may be installed but KDE and GNOME cannot
start because the ChromeOS kernel exposes no DRM render node.
