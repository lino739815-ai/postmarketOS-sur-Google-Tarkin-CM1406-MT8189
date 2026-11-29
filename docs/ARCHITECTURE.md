# Architecture

## Layers

```
┌───────────────────────────────────────────────────────────────────────┐
│ ChromeOS firmware (coreboot + Depthcharge)                            │
│   reads the GPT of the USB stick, loads partition 1 if it is signed   │
└──────────────────────────────┬────────────────────────────────────────┘
                               │ FIT image (kernel + DT + DTBOs), re-signed
┌──────────────────────────────▼────────────────────────────────────────┐
│ Linux 6.6 (ChromiumOS, MT8189) — NOT rebuilt, NOT replaced            │
│   drivers used: mediatek-drm (eDP), KBase (Mali), mt7925e, rt5650,    │
│   i2c-hid (Elan touchpad), cros-ec (keyboard/EC), sbs-battery, ucsi    │
└──────────────────────────────┬────────────────────────────────────────┘
                               │ root=PARTUUID=<p2>/PARTNROFF=1, noinitrd
┌──────────────────────────────▼────────────────────────────────────────┐
│ ext4 root (label PMOS) — Alpine + postmarketOS                         │
│   OpenRC → udev → seatd → tarkin-console (cage + foot)                 │
│   modules and firmware copied from ChromeOS: /usr/lib/modules, /lib/…  │
└───────────────────────────────────────────────────────────────────────┘
```

The single most important architectural decision: **the kernel is a passenger**.
It is copied from ChromeOS, re-signed with the developer keys (so Depthcharge
accepts it) and given a command line that mounts our root filesystem. Nothing in
this repository compiles, patches or replaces it. That is what makes the port
possible at all, and it also sets the rules:

- no initramfs, no `boot.img`, no DTB of our own;
- kernel modules and firmware must be copied from ChromeOS and match `uname -r`;
- a ChromeOS update changes `uname -r` and invalidates the copy → `repair-boot.sh`.

## Repository layout

```
install.sh                 entry point (wraps install/go.sh)
install/go.sh              device selection, resume, confirmation, then exec
install/install-usb.sh     the whole install: GPT, rootfs, packages, kernel, checks
build.sh                   offline checks + release tarball
verify.sh                  read-only verification of a stick (delegates to check-usb)
diagnose.sh                on-device diagnosis (wraps tarkin-diag)
repair.sh                  re-sign / repair a stick without erasing it
update.sh                  safe apk upgrade (never touches the kernel)

boot/                      boot-chain reference material (cmdline, layout, checks)
device/                    postmarketOS device package (deviceinfo + APKBUILD)
packages/
  manifest.sh              the exact package lists used by the installer
  tarkin-config/           UCM audio, quirks, foot config, /etc/tarkin defaults
  tarkin-tools/            the /usr/local/bin tools as an apk package
  linux-tarkin/            documented stub: why there is no kernel package
scripts/                   ChromeOS-side helpers (preflight, check, repair, cmdline)
rootfs/                    files copied verbatim onto the stick
tests/                     offline test suite, runnable without hardware
docs/                      this documentation set
```

## Data flow of an install

1. `go.sh` lists USB disks (`/sys/block/sd*` with a `/usb` path), refuses the
   internal eMMC and the disk ChromeOS runs from, and asks for confirmation.
2. `install-usb.sh` downloads the Alpine minirootfs (SHA256, resumable), builds a
   ChromeOS GPT on the stick, formats p2 ext4 with label `PMOS`, extracts it.
3. `rootfs/` is copied on top; `/etc/fstab`, `hostname`, keyboard layout,
   `/etc/tarkin/*` are written from the install parameters.
4. Package lists from `packages/manifest.sh` are installed in a chroot over the
   stick (Alpine main+community, then pmaports one by one).
5. ChromeOS `/lib/modules/$(uname -r)` and `/lib/firmware` are copied.
6. The running kernel is re-signed (`--flags 0`), written to p1, read back and
   verified, then marked `S=1 T=1 P=15`.
7. `dev_boot_external`/`dev_boot_usb` = 1 and `dev_boot_signed_only` = 0.

Every step records completion in `/var/tmp/tarkin-install/state`, so an
interrupted install resumes instead of restarting (the stick is not erased
twice, and the 200 MB of packages are not downloaded twice).

## Why not a pmbootstrap device port for the kernel?

A full `pmbootstrap` port would build `linux-google-tarkin` from the mainline
tree and flash it with `depthcharge-tools`. Two blockers:

1. Mainline 6.6/6.12 has no MT8189 support: `mt8189-skywalker-tarkin.dts` does
   not exist upstream, and the panel, the KBase GPU, the codec and the EC wiring
   are ChromeOS-only.
2. Depthcharge on this board verifies the signature against the *developer* keys
   and boots the FIT that the stock partition contains; the DT comes from the
   signed image, not from a separate file.

`device/deviceinfo` therefore exists for compatibility with postmarketOS tooling
and to document the constraints, and `packages/linux-tarkin/` explains why it is
empty. Nothing in the install path needs `pmbootstrap`; the stick is built from
ChromeOS with the tools already present there (`cgpt`, `futility`, `bsdtar`,
`mkfs.ext4`, `chroot`, `curl`) — deliberately **no `python3`, no `git`, no
`dumpimage`**, because the reference project established they are absent.
