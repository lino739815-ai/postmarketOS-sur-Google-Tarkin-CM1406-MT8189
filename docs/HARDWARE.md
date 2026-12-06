# CM1406 / Google Tarkin hardware facts

Everything below comes from the reference project's on-device findings
(`notes/tarkin-findings.md` of `codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh`)
and from this repository's design decisions. Each item is labelled with its
evidence level, because a README is not a test:

- **[device]** observed on a real CM1406 (by the reference project's author)
- **[testers]** reported by third parties, not reproduced
- **[kernel]** implied by the ChromeOS 6.6 kernel sources / DT node names
- **[assumed]** used by this project, not yet verified on hardware

## Board

| Item | Value | Evidence |
|---|---|---|
| machine compatible | `google,tarkin`, `mediatek,mt8189` | [device] |
| model string | "Google Tarkin board" | [device] |
| SKU | `0x1005` (FIT group `google,tarkin-sku4101/4103/4104/4106`) | [device] |
| SoC | MediaTek Kompanio 540 (MT8189): 2x Cortex-A78 + 6x Cortex-A55 | [device] |
| GPU | Mali-G57 MC2, driven by the proprietary **KBase** driver (no `panfrost`) | [device] |
| RAM | 8 GB LPDDR5X soldered | [device] |
| Storage | eMMC `mmcblk0` 116 GiB. `ufshci` node exists, unused | [device] |
| Firmware | coreboot + depthcharge, Developer Mode, kernel must be signed | [device] |
| Kernel | ChromiumOS **6.6.147**, active LSMs: capability, landlock, yama, **loadpin**, safesetid, chromiumos, selinux, bpf | [device] |

The LSM list matters: a root filesystem that expects to load its own policy will
fail. Our kernel command line forces `lsm=capability,landlock,yama,bpf`.

## Kernel image

The stock kernel partition holds a **FIT image of about 14 MB** containing
`mt8189-skywalker-tarkin.dtb` plus the overlays:

`tarkin-touchscreen`, `tarkin-kb-cm1406`, `tarkin-kb-cm1406-backlight`,
`tarkin-ca-kb-cm1406`, `tarkin-ca-kb-cm1406-backlight`
(and the cm1405 / cm1505 variants).

Consequences for this project:

1. **The DT is not separable from the kernel.** Depthcharge loads the DT from the
   FIT image. A postmarketOS device package that ships its own DTB cannot be used
   with this boot path; the kernel and its DT come from ChromeOS and are
   re-signed, unchanged, except for the command line.
2. **No `boot.img`, no initramfs.** The kernel mounts the root filesystem
   directly (`noinitrd`).
3. The DT overlays already select the CM1406 keyboard, its backlight and the
   panel: nothing has to be picked at boot by U-Boot or by an extlinux config,
   which is why this port does not use `depthcharge-tools`.

## Kernel command line used by this project

```
console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw
noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo
irqchip.gicv3_pseudo_nmi=1
```

`%U` is replaced by vboot with the PARTUUID of the kernel partition, so
`PARTNROFF=1` addresses the rootfs whatever device name the stick gets.

`--flags 0` when re-signing is mandatory: with `0x1` the machine freezes right
after depthcharge prints "jumping to kernel" ([device], 2026-11-10).

## Display

| Item | Value | Evidence |
|---|---|---|
| panel | eDP, EDID manufacturer `CSW`, product `0x143f`, 1920x1200 (and 1600x1200) | [device] |
| controller | `edp-tx@11b70000`, `dp-tx@11b60000`, `pwm@1100e000` + `/backlight` | [kernel] |
| DRM node | `/dev/dri/card0`, driver path contains `mediatek` | [device] |
| backlight | via `pwm-bl`; `brightnessctl` works | [testers] |
| GPU userspace | ChromeOS ships `libmali.so.0.54.1` (r54p1-12eac0); the kernel exposes no DRM render node usable by Mesa | [device] |

**Acceleration is not available out of the box.** The only accelerated path is
the vendor blob, which needs an EGL shim and, on Alpine/musl, a different loader
than the glibc build ChromeOS ships. This project therefore ships a software
renderer by default and documents the vendor-blob path as experimental
(`docs/GRAPHICS.md`), never as "GPU accelerated".

## Audio

| Item | Value | Evidence |
|---|---|---|
| ALSA card | `mt8189_rt5650` (RT5650 codec on `i2c@11b20000/audio-codec@1a`) | [device] |
| PCMs | 0 speaker, 1 headphone, 2 internal DMIC, 3 headset mic, 5 DP, 6 HDMI | [device] (UCM taken from ChromeOS) |
| UCM | `mt8189_rt5650` profile, copied from ChromeOS and shipped in `packages/tarkin-config` | [kernel] |
| amplifier / speaker EQ | not established | [assumed] |

## Input

| Item | Value | Evidence |
|---|---|---|
| touchpad | Elan I2C-HID `04F3:31C6` on `i2c@11f30000/trackpad@2c` / `@15` | [device] |
| driver | `hid-generic` claims it first; `hid-multitouch` must be bound by hand | [device] |
| pressure | libinput quirk `AttrPressureRange=15:10` needed for reliable dragging | [device] |
| keyboard | `cros-ec-keyb`, the CM1406 layout comes from the DT overlay | [device] |
| touchscreen | **none** on this model | [device] |
| other input | `cros_ec_buttons`, `gpio-keys`, headset/DP/HDMI jacks | [device] |

## Power, EC, sensors

| Item | Value | Evidence |
|---|---|---|
| battery | `sbs-10-000f` at I2C address `0x0f` | [device] |
| charger / USB-C | `ucsi` on the EC (SPI `spi@11010800/ec@0`, `spi@11011800/ec@0`) | [device] |
| EC | CrosEC, keyboard backlight LEDs exposed under `/sys/class/leds/*kbd_backlight*` | [testers] |
| proximity | `i2c@11d72000/proximity@28` | [kernel] |
| TPM | `i2c@11d70000/tpm@50` | [kernel] |
| suspend | **never verified**; the reference project disables it and so do we | [assumed] |
| thermal | no thermal zone verified on a generic userspace | [assumed] |

## Network

| Item | Value | Evidence |
|---|---|---|
| Wi-Fi | PCIe `14c3:7925` (MT7925) behind `14c3:8189`, interface `wlan0` | [device] |
| firmware | `mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin`, `WIFI_RAM_CODE_MT7925_1_1.bin` | [kernel] |
| Bluetooth | USB `13d3:3602`, probably the BT half of the combo; `BT_RAM_CODE_MT7925_1_1_hdr.bin` | [assumed] |
| driver | `mt7925e` (PCIe) in the ChromeOS kernel | [kernel] |

## ChromeOS tool availability (from the reference project)

Present in the ChromeOS shell: `cgpt`, `futility`, `bsdtar`, `dtc`, `mkfs.ext4`,
`chroot`, `curl`. **Absent: `python3`, `git`, `dumpimage`, `mosys`.**

This project only relies on the present ones, and does not use `python3`
anywhere in the install path.
