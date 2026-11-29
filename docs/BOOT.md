# Boot chain of the CM1406, step by step

This is the chain that has to work for postmarketOS to start on this machine.
Every step lists: what happens, what it requires, and how this project checks it.

```
coreboot (RO)  ─►  Depthcharge  ─►  ChromeOS kernel partition (p1 of the USB stick)
                                        │  FIT image: kernel + mt8189-skywalker-tarkin.dtb
                                        │  + DTBOs (keyboard, backlight, touchscreen)
                                        ▼
                                   Linux 6.6 (ChromiumOS)
                                        │  cmdline: root=PARTUUID=<p2>/PARTNROFF=1 noinitrd
                                        ▼
                                   ext4 root on p2 (label PMOS)
                                        │  /sbin/init = OpenRC
                                        ▼
                             seatd ─► tarkin-console (cage + foot) on eDP
```

## 1. Firmware: coreboot + Depthcharge

- Write-protected coreboot, no user-visible boot menu change.
- In **Developer Mode** (`devsw_boot=1`) the firmware allows booting a kernel
  signed with the **developer keys** stored in the ChromeOS root filesystem
  (`/usr/share/vboot/devkeys/`), provided `dev_boot_signed_only=0`.
- USB/removable boot is gated by `dev_boot_external` (newer firmware) or
  `dev_boot_usb` (older). We set whichever the firmware reports and read it back.

`scripts/lib-chromeos.sh:tarkin_enable_usb_boot` does exactly that and fails
loudly if the read-back does not match.

## 2. Kernel partition (p1 of the stick)

| Attribute | Value | Why |
|---|---|---|
| type GUID | `fe3a2a5d-4f32-41a7-b725-accc3285a309` (ChromeOS kernel) | Depthcharge only looks for this type |
| start / size | sector 8192, 131072 sectors (64 MiB) | matches the stock layout, leaves room for the 14 MB FIT |
| label | `KERN-A` | cosmetic, helps `cgpt show` |
| attributes | `S=1 T=1 P=15` | successful, 1 try left, highest priority |

The kernel written there is the **stock kernel, re-signed, unmodified inside**:

```sh
futility vbutil_kernel --repack out.bin \
    --oldblob stock.bin \
    --keyblock /usr/share/vboot/devkeys/kernel.keyblock \
    --signprivate /usr/share/vboot/devkeys/kernel_data_key.vbprivk \
    --config cmdline.txt --flags 0
```

`--flags 0x1` freezes the board after "jumping to kernel". `--flags 0` boots.

Because the kernel is stock, **the DTB and DTBOs are stock too**. There is
nothing to compile, nothing to sign by hand, and no risk of a mismatched device
tree. This is deliberate: the reference project proved it works, and any
replacement kernel would lose the KBase GPU driver, the MT8189 display
controller and the codec wiring on this board.

## 3. Kernel command line

```
console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw
noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo
irqchip.gicv3_pseudo_nmi=1
```

- `%U` is filled in by vboot with the kernel partition's PARTUUID; `PARTNROFF=1`
  selects the next partition, the rootfs. The stick can be plugged in any port.
- `noinitrd`: no initramfs is loaded. The kernel has built-in USB, SCSI and ext4
  support, mounts `/` itself, then execs `/sbin/init`.
- `lsm=…`: the ChromeOS kernel enables loadpin, safesetid and selinux by default;
  a postmarketOS rootfs has no policy for them, so the list is narrowed.
- `net.ifnames=0`: the interface is `wlan0`, as the configuration files expect.

Changing it later, without reinstalling:

```sh
sudo bash scripts/set-cmdline.sh --show
sudo bash scripts/set-cmdline.sh --add "loglevel=8"
sudo bash scripts/set-cmdline.sh --reset
```

## 4. Root filesystem (p2)

- ext4, label `PMOS`, no separate `/boot`, no LVM, no encryption.
- `/etc/fstab` has one line: `PARTUUID=<p2> / ext4 defaults,noatime 0 1`.
- Kernel modules and firmware come from ChromeOS and land in
  `/usr/lib/modules/<uname -r>` and `/usr/lib/firmware/updates/`. **They must
  match the kernel exactly**: the kernel is not rebuilt, so its modules cannot be
  replaced by an `apk` upgrade. `apk` is told to leave the kernel alone.

## 5. Userspace init

`/sbin/init` → OpenRC:

| runlevel | services |
|---|---|
| sysinit | `devfs`, `dmesg`, `hwdrivers`, `udev`, `udev-trigger`, `udev-settle` |
| boot | `modules`, `sysctl`, `hostname`, `bootmisc`, `swap` |
| default | `networking`, `wpa_supplicant`, `dhcpcd`, `seatd`, `tarkin-touchpad`, `tarkin-bootcheck`, `tarkin-firstboot`, `tarkin-console` |
| shutdown | `killprocs`, `mount-ro`, `savecache` |

No getty on tty1: `tarkin-console` owns the screen. tty2 and tty3 keep a rescue
getty. There is **no display manager and no login prompt**: the machine boots
straight to a terminal running as `user`, and `sudo` asks for the password.

## 6. What can go wrong, and the check that finds it

| Failure | Symptom | Check |
|---|---|---|
| kernel not signed with devkeys | firmware refuses, falls back to ChromeOS | `scripts/check-usb.sh` → `signature:` |
| `--flags 0x1` used | freeze after "jumping to kernel" | `scripts/check-usb.sh` prints the preamble flags |
| p1 attributes lost | firmware skips the partition | `tarkin-bootcheck` reads GPT attributes at boot |
| `dev_boot_signed_only=1` | nothing but ChromeOS boots | `crossystem dev_boot_signed_only` |
| modules/kernel mismatch | boots, no Wi-Fi, no GPU | `tarkin-bootcheck`, `scripts/check-usb.sh` |
| wrong PARTUUID | kernel panic "unable to mount root" | boot log, `scripts/check-usb.sh` |
| missing group for the console | black screen after boot | `tarkin-bootcheck`, installer checks every group |

## 7. Where this differs from the reference project

The reference project builds an **initramfs-free Arch rootfs** and installs
`cage`, `foot`, `seatd` with `pacman`, then adds Hyprland and the Mali vendor
blob. This project keeps the same boot chain (that part is not negotiable on this
hardware) and replaces the userspace: Alpine + postmarketOS packages, OpenRC,
`doas`/`sudo`, UCM audio from ChromeOS, and an optional Sway session.

The GTK-based compositors are not used because they need Wayland-EGL from Mesa,
which this kernel does not provide for the Mali GPU.
