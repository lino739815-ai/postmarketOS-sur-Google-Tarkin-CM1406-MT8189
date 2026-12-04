# Phase 7 — USB layout: partitions, signatures, boot flags, rollback

> **Historical document.** This records what was decided and built during one
> phase of the project. It is kept because the reasoning and the measurements
> are still worth reading, but it is **not** the current state of the project
> and its instructions may no longer work. For the current documentation start
> at [../README.md](../README.md) and [INSTALL.md](INSTALL.md).

How the stick is organised so that the **internal storage is never touched**,
the **boot components are separate from the rootfs**, the rootfs can be replaced
**without re-signing the kernel**, and nothing is ever written to a USB device
automatically.

Everything here is either read from the reference project's notes **[REF]**,
from depthcharge and kernel source **[SRC]**, or is this repository's existing
implementation **[OURS]**. Section 8 records what is not yet known.

---

## 1. GPT layout

| # | Type | Label | Start | Size | Priority / tries / successful | Role |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | ChromeOS kernel (`fe3a2a5d-4f32-41a7-b725-accc3285a309`) | `KERN-A` | sector 8192 | 131072 sectors (64 MiB) | `-P 15 -T 1 -S 1` | the signed FIT: kernel + DTB + overlays + cmdline |
| 2 | `data` | `PMOS` | sector 139264 | rest of the disk (min. 2048 sectors reserved at the end) | — | the root filesystem |
| 3 *(optional)* | ChromeOS kernel | `KERN-EXP` | last 131072 sectors before the 2048-sector tail | `-P 4 -T 1 -S 1` | a second slot for an experimental kernel; never tried by default |

**[OURS]** `install/install-usb.sh:789-798`.

Three decisions in that table matter:

**Partition 1 first, at 8 MiB.** ChromeOS reserves the first sectors for the
GPT and for the firmware; `8192` sectors is the same start this repository
already uses for its kernel-partition constant (`TARKIN_KPART_START`). Starting
lower risks the firmware ignoring the partition or, worse, the table.

**64 MiB for the kernel partition.** The stock FIT is ~14 MB **[REF]** and the
phase-5 `Image` is 34 MB **[OURS]**, so 64 MiB leaves room for a FIT built
around a mainline kernel plus an uncompressed initramfs if that experiment
happens. It is also what the reference uses.

**The rootfs partition is `data`, not `kernel`.** Depthcharge only ever looks
for kernels in kernel-type partitions; a rootfs in a `data` partition can never
be mistaken for a bootable image, and can be reformatted without touching the
boot slot.

### 1.1 Sizing

`install/install-usb.sh:786` refuses a device smaller than
`139264 + 4 × 2097152` sectors (~4 GiB), recommends 8 GiB and calls 16 GiB
comfortable. **[OURS]** A postmarketOS userspace with a compositor is larger
than the Alpine base; 8 GiB is the realistic minimum.

---

## 2. Why the kernel partition is *signed*, and what signs it

The body of partition 1 is a vboot2 blob:

```
[ keyblock ][ preamble ][ body = FIT image ][ padding ]
                          └ kernel + DTB + overlays + cmdline
```

Rebuilt with developer keys from the stock blob, in place:

```bash
futility vbutil_kernel --repack  out.bin \
        --oldblob stock.bin \
        --keyblock KEYBLOCK --signprivate SIGNPRIVATE \
        --config cmdline --flags 0
futility vbutil_kernel --verify  out.bin
```

**[REF]** three rules, all learned the hard way:

1. **`--flags 0`.** A non-zero preamble flag made this board freeze silently
   right after "jumping to kernel". The stock kernel also uses 0.
2. **`--verify` every time.** A blob that does not verify is a blob the firmware
   refuses; catching it on the workstation beats catching it at the devmode
   screen.
3. **`--oldblob`, not a rebuild from parts.** The FIT holds the DTB and the
   board-specific overlays. Only the *command line* is replaced; the payload is
   carried over byte for byte.

The command line is therefore **inside** the signature and cannot be edited
afterwards. `scripts/set-cmdline.sh` is the only sanctioned way to change it, and
it never touches the rootfs. **[OURS]**

---

## 3. Firmware settings (not firmware modifications)

| Setting | Value | Meaning |
| --- | --- | --- |
| `dev_boot_external` (older firmware: `dev_boot_usb`) | `1` | allow booting from an external disk in developer mode |
| `dev_boot_signed_only` | `0` | accept a developer-signed kernel |

**[REF]** `/usr/local/bin/crossystem` writes these into the ChromeOS *firmware
NVRAM*, not into the flash image. The distinction is deliberate and is the
boundary this project does not cross: **no firmware image is written, no
internal partition is modified.** The reference project's installer sets both
via `crossystem`; this repository's `scripts/lib-chromeos.sh` probes for
`dev_boot_external` then `dev_boot_usb` and **reads each value back** rather than
trusting the write. **[OURS]**

Boot procedure: at the "OS verification is OFF" screen, press **`Ctrl+U`**
(boot from external). A normal power-on still boots ChromeOS from the internal
disk.

### 3.1 The honest security statement

`dev_boot_signed_only=0` + developer mode means the machine will boot *any*
correctly-signed-by-us kernel from a USB stick. This is a real weakening of the
ChromeOS chain of trust, it is required for the whole approach, and it must be
stated in the README rather than buried. Unplugging the stick and pressing
`Ctrl+D` returns to the stock system.

---

## 4. Rootfs partition: what goes where, and the one rule

| Path | Content | Rule |
| --- | --- | --- |
| `/` | the pmOS/Alpine tree (ext4) | replaceable, see §5 |
| `/lib/modules/<uname -r>/` | the ChromeOS kernel's own modules | **must match the signed kernel exactly** |
| `/lib/firmware/updates/` | firmware copied from ChromeOS | **must be on the kernel's search path** |
| `/etc/tarkin/kernel-release` | `uname -r` of the signed kernel | the manifest anchor |
| `/etc/tarkin/kernel-packages.conf` | packages that must never be installed | enforced by `tarkin-update` |

**[OURS]** The second and third rows are where `docs/PHASE7-KERNEL-COMPATIBILITY.md`
§2.1 finds a real defect: the kernel's firmware search path and Alpine's module
search path are `/lib/...`, and the installer writes `/usr/lib/...` on a
non-usr-merged Alpine root. On the booted stick the payload must resolve under
`/lib`.

This is a **layout** fact as much as a packaging fact, so it belongs here too:
a stick that is structurally perfect — right partitions, right signature, right
flags — still fails if the kernel set is not where the loaders look.

---

## 5. Replacing the rootfs without re-signing the kernel

The design goal, stated by the phase-7 brief, is satisfied by the split itself:

* the kernel lives in partition 1 and is **never** rewritten when the rootfs
  changes;
* the rootfs lives in partition 2 and can be re-extracted, upgraded or replaced
  in place;
* nothing on the stick references the rootfs by device name — the command line
  uses `root=PARTUUID=%U/PARTNROFF=1`, so the kernel finds "the partition after
  me" **[REF]**.

What *must* be re-verified after a rootfs replacement, because the kernel set
lives on the rootfs and not on the boot slot:

1. `/lib/modules/$(uname -r)` exists and came from the same ChromeOS build as
   the signed kernel;
2. `/lib/firmware/updates/` is populated;
3. `/etc/tarkin/kernel-release` matches the kernel on the stick.

`scripts/check-usb.sh` is the read-only tool for all three. **[OURS]**

### 5.1 The two-slot option

`KERNEL_SLOT=1` reserves partition 3 (`KERN-EXP`, priority 4, never tried by
default) so an experimental kernel can be added **without** endangering the
working slot 1. **[OURS]** Priority decides which kernel depthcharge tries
first; a kernel that fails its tries is demoted by the firmware, which is
ChromeOS's own rollback mechanism and the reason "tries" and "successful" exist
in the table above.

---

## 6. Never write the USB automatically

Five separations, all present in this repository's implementation and all worth
keeping:

1. **Device selection is explicit and guarded.** `tarkin_is_safe_usb_disk`
   refuses anything that is not a USB-attached whole disk, refuses anything
   whose path contains `mmcblk` (the internal eMMC), refuses the disk ChromeOS
   itself is running from, and refuses a disk that hosts `/`, `/usr/local`,
   `/home`, `/var` or the stateful partition **[OURS]**.
2. **Confirmation is by naming the device.** `CONFIRM_ERASE` must equal the
   device path; a non-interactive run without it is refused **[OURS]**.
3. **"Busy" is a hard stop.** The installer enumerates what holds the stick —
   mounts in any namespace, open file descriptors, swap, device-mapper holders —
   and stops instead of forcing **[OURS]**.
4. **The rootfs is not authoritative.** A stick is (re)built from ChromeOS; the
   ChromeOS side is read-only except for `crossystem` flags on the stick's disk
   entries.
5. **No step in phase 7 writes anything.** This phase ships documents and
   read-only checks only; there is no flash or install script in it.

---

## 7. Diagnosing a stick without booting it

`scripts/check-usb.sh` mounts the rootfs **read-only**, and reports:

* GPT (`cgpt show`), partition 1 type/label/size and `S`/`T`/`P` attributes,
* whether the kernel verifies (`futility vbutil_kernel --verify`) and what
  command line it carries,
* partition 2 label, PARTUUID, usage,
* the kernel set on the stick (`/etc/tarkin/kernel-release`, modules dirs,
  firmware presence),
* the console configuration.

**[OURS]** The reference project's equivalent tool additionally reads the crash
log from `/sys/fs/pstore/` and checks that every group named in
`SupplementaryGroups=` exists in the stick's `/etc/group` — that check exists
because a missing group made a systemd unit fail with `216/GROUP` and produced a
**black screen on a headless board**, which is invisible unless you look for it.
**[REF]** This repository runs OpenRC rather than systemd, so the exact failure
does not transfer, but the *class* does: a service that cannot start must be
detectable from the stick, not from a serial cable.

---

## 8. What is not established

| Question | Why it matters | How to answer (read-only) |
| --- | --- | --- |
| Does this firmware accept a 64 MiB kernel partition? | a bigger FIT (kernel + uncompressed initramfs) may need more | `cgpt show /dev/mmcblk0` on the internal disk — the stock kernel partition size is the firmware's own answer |
| Is the payload type recognised by *this* firmware build? | see `docs/PHASE7-BOOT-ARCHITECTURE.md` §2.5 | `cbfstool`, `crossystem fwid` |
| Does a postmarketOS rootfs on partition 2 reach PID 1 on this board? | the whole point of Architecture A | boot it and read `console-ramoops-0` after a warm reset |
| Does `PARTNROFF=1` hold when the stick is not `sda`? | it is the reason the cmdline does not hard-code a device | boot with the stick as `/dev/sdb` (an SD reader alongside, for instance) |

None of these are answered by anything in this repository. They are answered on
the board, and they belong in a phase-8 report once they are.

---

## 9. What this document does not claim

* Not that a stick built to this layout boots postmarketOS. The layout is the
  proven ChromeOS layout; the userspace on it is the open question.
* Not that partition 3 is tested — it is reserved, never tried by default.
* Not that `check-usb.sh` proves a stick will boot: it proves structure,
  signature and payload presence, nothing about hardware bring-up.

No byte was written to a Chromebook, and none to a USB device, in the making of
this document.
