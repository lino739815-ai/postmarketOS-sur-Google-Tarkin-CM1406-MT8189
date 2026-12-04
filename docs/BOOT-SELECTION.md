# Dual-kernel boot: stable ChromeOS + experimental mainline

Goal: be able to try a mainline kernel on the CM1406 **without ever endangering**
the working ChromeOS kernel, and **without touching the firmware or the internal
eMMC**.

> This is an optional experiment. It is not what the project boots by default, no
> mainline kernel has been proven bootable on a CM1406, and nothing here is
> installed unless you pass `--kernel-slot` and then `kernel-select.sh --arm`.

---

## 1. What is already true today

The Tarkin stick uses ChromeOS's native mechanism:

* partition **1** of type `kernel` (GUID `fe3a2a5d-4f32-41a7-b725-accc3285a309`),
  a **signed FIT** image made with the developer keys, `--flags 0`;
* depthcharge boots **only** partitions of that type whose signature verifies;
* `cgpt add -i 1 -S 1 -T 1 -P 15` marks the partition "successful", priority 15.

None of this changes. The ChromeOS kernel remains the stick's primary kernel in
position 1.

## 2. Room for a second kernel

A **third** partition of type `kernel`, 64 MiB, is added after the filesystem:

```
p1  kernel  4 MiB    64 MiB   KERN-A    priority 15, S=1 T=1   <- ChromeOS kernel (status quo)
p2  data    68 MiB   rest     PMOS      file system
p3  kernel  end-64M  64 MiB   KERN-EXP  priority 4,  S=1 T=1   <- experimental kernel
```

Created at install time by `install/install-usb.sh --kernel-slot`, which calls
`cgpt add` (explicit permission is asked, as for everything else).

**Why priority 4 when parked, and not 15?** Because 15 is the stable kernel's, and
the experimental slot must not compete with it except during a single armed
attempt. The values live in [`kernel/mainline/lib-mainline.sh`](../kernel/mainline/lib-mainline.sh)
and are the source of truth for this document:

| Constant | Value | Meaning |
|---|---|---|
| `TARKIN_ML_PRIO_PARKED` | **4** | the slot's priority at rest: it is never tried |
| `TARKIN_ML_PRIO_ARMED` | **15** | set by `--arm`, so the next boot tries it |
| `TARKIN_ML_PRIO_STABLE_DURING_TEST` | **10** | the ChromeOS kernel, lowered while the test is armed |
| `TARKIN_ML_TRIES` | **1** | one attempt; vboot decrements it |

> **Measured on real hardware by the sibling MT8189 port, and the reason the
> priority matters.** On a USB stick, depthcharge does not simply try "the highest
> priority" the way it does on internal storage: it boots the stick's highest
> priority `kernel` partition. So to make the experimental kernel be tried at all,
> `--arm` raises **it** to 15 and lowers the ChromeOS kernel to 10:
>
> ```
> cgpt add -i 3 -S 1 -T 1 -P 15 /dev/sdX     # tried at the next boot
> cgpt add -i 1 -S 1 -T 1 -P 10 /dev/sdX     # ChromeOS still bootable, just after
> ```

After **one** unsuccessful attempt, vboot decrements `-T`, the partition drops to
zero tries, and the next boot returns to partition 1. `kernel-select.sh --restore`
puts the original priorities back (1 → 15, 3 → 4) without erasing anything.

The quigon port validated this mechanism on **MT8189** with exactly these fields
("boot-once dry run passed, 2026-10-09"). We reuse it as-is, with the same rule:
the experimental kernel is **never** marked "successful", so it cannot steal the
boot permanently.

## 3. Signature: not negotiable

A mainline kernel must be packaged and signed **exactly** like ChromeOS's:

```sh
futility vbutil_kernel --repack kernel.bin \
  --keyblock /usr/share/vboot/devkeys/kernel.keyblock \
  --signprivate /usr/share/vboot/devkeys/kernel_data_key.vbprivk \
  --config cmdline --version 1 --flags 0
```

* `--flags 0`: **never `0x1`**, which freezes this machine at the boot screen;
* the FIT contains `Image` (lz4-compressed) + **the DTB** + the DTBOs; the FIT
  configuration must announce a `compatible` the firmware recognises
  (`google,tarkin` for us — quigon uses `google,obiwan`);
* size matters: depthcharge decompresses into a fixed-size buffer. The ChromeOS
  kernel is about 33 MiB decompressed; stay below that.

`kernel/mainline/scripts/package-fit.sh` builds this FIT from an `Image` and a `.dtb`, with
a configuration whose `compatible` is **parameterised** and checked
(`compatible = "google,tarkin", "mediatek,mt8189"`), and refuses to produce a FIT
whose DTB does not contain `google,tarkin`.

## 4. Command line

The test kernel's command line differs from the installed system's — deliberately:

```
console=tty0 loglevel=7 panic=5 mtk_wdt.start_timeout=31 \
clk_ignore_unused pd_ignore_unused regulator_ignore_unused \
irqchip.gicv3_pseudo_nmi=1 root=/dev/disk/by-partuuid/<p2 uuid> rootwait rw
```

* `panic=5`: a crash reboots instead of hanging (the ChromeOS kernel has no
  `panic=` — a known trap from the quigon port);
* `mtk_wdt.start_timeout=31`: the watchdog is armed early, so a freeze before
  userspace causes a clean reset, which consumes the single attempt and hands
  control back to the ChromeOS kernel;
* the three `*_ignore_unused`: without them the kernel gates clocks the firmware
  left running and the SoC freezes (a quigon lesson);
* the root is named **by partition UUID**, not by `PARTNROFF`: the experimental
  kernel is not in the same position as the ChromeOS one.

## 5. The log, when there is no screen

An experimental kernel that fails often displays nothing. Two safety nets:

1. **pstore/ramoops**: depthcharge describes a `reserved-memory/ramoops` region in
   the DT it passes to *any* kernel. With `CONFIG_PSTORE_RAM=y`, the experimental
   kernel's log is readable **after** returning to the stable system, in
   `/sys/fs/pstore/`. This is the mechanism quigon uses, and it works on MT8189.
2. **The screen**, if display support is already ported (step 3 of
   [KERNEL-MAINLINE.md](KERNEL-MAINLINE.md)).

`scripts/kernel-select.sh --log` reads and clears `/sys/fs/pstore`.

## 6. What is never touched

| Item | Status |
|---|---|
| firmware (RO/GBB, developer mode) | **never** modified; the only thing already set is `crossystem dev_boot_usb=1`, by the installer |
| internal eMMC / ChromeOS | **never** written; `kernel-select.sh` refuses any non-USB disk |
| partition 1 (ChromeOS kernel) | never rewritten; only its GPT priorities change, and `--restore` puts them back |
| partition 2 (system) | never written by `kernel-select.sh` |

## 7. Procedure on the board

```sh
# once, at install time
sudo bash install/install-usb.sh --kernel-slot   # creates p3 (64 MiB), nothing else

# on each attempt
sudo bash scripts/kernel-select.sh --status
sudo bash scripts/kernel-select.sh --install /path/to/image.fit
sudo bash scripts/kernel-select.sh --arm      # p3 P15/T1, p1 P10
sudo reboot                                    # Ctrl+U; the experimental kernel is tried once

# if it boots: note it down, then return deliberately
sudo bash scripts/kernel-select.sh --restore

# if it does not boot: do nothing, two reboots are enough
# (vboot exhausts the attempt, ChromeOS takes over), then:
sudo bash scripts/kernel-select.sh --status
sudo bash scripts/kernel-select.sh --log       # pstore of the last attempt

# abandon for good
sudo bash scripts/kernel-select.sh --remove    # p3 deleted, p1 restored
```

`--status` shows, for every `kernel` partition on the stick: index, size,
priority, tries, the "successful" flag, and the `compatible` read from the FIT when
`dtc`/`fdtget` is available.

## 8. Sources

* Boot-once / priority / tries mechanism validated on MT8189: quigon notes,
  "Stage 0 progress" —
  <https://github.com/zoan37/lenovo-slim3-chromebook-omarchy/blob/main/notes/mainline-20261009.md>
* FIT packaging and the `compatible` configuration: quigon's own `mainline-pack.sh`
  (in that repository, not this one); our equivalent is
  `kernel/mainline/scripts/package-fit.sh`.
* ChromeOS GPT field specification (`-S`, `-T`, `-P`): `cgpt(1)`, vboot_reference.
