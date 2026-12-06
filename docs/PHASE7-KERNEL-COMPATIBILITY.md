# Phase 7 — Kernel compatibility: what the ChromeOS kernel gives us, and what it does not

> **Historical document.** This records what was decided and built during one
> phase of the project. It is kept because the reasoning and the measurements
> are still worth reading, but it is **not** the current state of the project
> and its instructions may no longer work. For the current documentation start
> at [../README.md](../README.md) and [INSTALL.md](INSTALL.md).

This document asks one question and answers it with sources:

> **If we run a postmarketOS userspace on the CM1406, which kernel do we run,
> and what exactly does that kernel require of the userspace?**

It covers the two candidates (Architecture A and B of
`docs/PHASE7-BOOT-ARCHITECTURE.md`), the module and firmware contract, the
command line, the initramfs question, and the LSM question. Every claim is
tagged with where it comes from; nothing was measured on a board.

Legend for the evidence column:

* **[SRC]** read from source code (pinned tag/commit, quoted),
* **[REF]** the reference project's own notes,
* **[OURS]** this repository's own artefacts,
* **[OPEN]** not established — with the check that would establish it.

---

## 1. The two kernels, in one table

| | ChromeOS 6.6.147 | our phase-5 mainline 6.6 |
| --- | --- | --- |
| Where it comes from | the board's own kernel partition | `/tmp/kb7/arch/arm64/boot/Image` (not in the repo, rebuildable) |
| Size | ~14 MB FIT (kernel + DTB + overlays) | 34,351,176 B bare `Image` |
| Drivers for MT8189 | complete | **none** (`CONFIG_ARCH_MEDIATEK_MT8189`, `PINCTRL_MT8189`, `COMMON_CLK_MT8189`, `PHY_MTK_EDP` absent from 6.6) **[OURS]** |
| DTB | inside the FIT, with the CM1406 overlays **[REF]** | our DTS does not compile **[OURS]** |
| GPU | proprietary KBase, `libmali` **[REF]** | `panfrost`, unproven **[OURS]** |
| Bootable today? | yes, via a re-signed copy **[REF]** | **no evidence at all** |

The rest of this document is about the left column, because that is the kernel
Architecture A runs.

---

## 2. What must travel with the ChromeOS kernel

A kernel is not a file, it is a **set**. The set for this board, as this
repository already defines it in `scripts/lib-kernel.sh`:

| Piece | Where it is on the stick | Why it must match `uname -r` exactly |
| --- | --- | --- |
| modules | `/lib/modules/<ver>/` | a module of another build either fails to load or, worse, loads and misbehaves |
| firmware | `/lib/firmware/updates/` | the MT7925 blobs, the display blobs, the Mali blob |
| the signed FIT | kernel partition 1 | it *is* the kernel, DTB and overlays |
| the command line | inside the signed FIT | it cannot be edited without re-signing |

The reference project reached the same conclusion from the other direction:
its `tarkin-update` pins back every package that owns `/boot`, `/lib/modules`,
`/usr/lib/modules` or `/usr/src`, i.e. it refuses to let a package manager
touch the kernel set. **[REF]**

### 2.1 The path contract — and the defect it exposes

Both loaders have hard-coded search paths, and they are not the same path.

**Firmware** — `torvalds/linux` @ `v6.6`, `drivers/base/firmware_loader/main.c`:

```c
static const char * const fw_path[] = {
        fw_path_para,
        "/lib/firmware/updates/" UTS_RELEASE,
        "/lib/firmware/updates",
        "/lib/firmware/" UTS_RELEASE,
        "/lib/firmware"
};
```

**[SRC]** `/usr/lib/firmware` does not appear. A firmware dropped only there is
never found.

**Modules** — `kmod` 34.4 `meson.build`:

```meson
['moduledir',   '/lib/modules',     'MODULE_DIRECTORY'],
```

**[SRC]** and `meson_options.txt` documents the default as *"Directory to look
for kernel modules. Default: /lib/modules"*. Alpine's `kmod` APKBUILD does not
pass `-Dmoduledir`, so Alpine's `modprobe` searches `/lib/modules` **only**.

**Alpine's filesystem** — `main/alpine-baselayout` 3.8.0 **[SRC]**:

```
create dirs:  ... lib  lib/firmware  lib/modules-load.d  lib/sysctl.d  ...
              ... usr  usr/lib  usr/lib/modules-load.d  usr/lib/sysctl.d ...
symlinks:     ln -s ../run var/run ; ln -s ../run/lock var/lock
```

`lib` is a **real directory**. `/lib → /usr/lib` exists only after the pending
usr-merge, which the same package describes as future work (`usr_merge_nag.sh`:
*"The current system is not /usr-merged. In the future, the /usr-merge will be
compulsory"*).

**Therefore** the payload must be reachable at `/lib/modules/<ver>` and
`/lib/firmware/...` on the **booted** stick. This repository's installer
(`install/install-usb.sh:914-916`) writes it to `$MNT/usr/lib/...` and creates no
`/lib` link:

```bash
mkdir -p "$MNT/usr/lib/modules" "$MNT/usr/lib/firmware/updates"
cp -a "/lib/modules/$KVER" "$MNT/usr/lib/modules/"
cp -a /lib/firmware/. "$MNT/usr/lib/firmware/updates/"
```

**Consequence:** the stick would boot (root is mounted by built-in drivers) and
then find no module and no firmware. Wi-Fi, display stack and GPU would all be
missing, with no obvious cause on screen. This is a **defect, not a preference**,
and it is recorded here rather than silently patched, because the fix belongs in
a commit that can be reviewed against this evidence.

A second, smaller symptom of the same defect: `scripts/check-usb.sh` prints
`ls "$MNT/lib/modules"`, so the diagnostic would report *no modules* on a stick
that has them — a false alarm that would send a tester hunting the wrong bug.
**[OURS]**

### 2.2 What the test suite got wrong, and why it matters for phase 8

`tests/test-kernel.sh` builds its fixture at `$r/usr/lib/modules/...` and then
asserts the manifest mentions `usr/lib/modules/...`. Implementation and test
share one assumption, so the suite is **green and wrong**. The lesson is
general and is why phase 8 needs a test whose fixture mirrors Alpine's real
layout (a real `lib/`, no `usr/lib` link) — a fixture that is a copy of the
implementation can only test the implementation against itself.

---

## 3. The command line

In use today (`scripts/lib-tarkin.sh:25`, identical to the reference **[REF]**):

```
console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw
noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo
irqchip.gicv3_pseudo_nmi=1
```

`%U` is substituted by vboot with the PARTUUID of the kernel partition, so
`PARTNROFF=1` addresses the rootfs whatever name the stick gets. **[REF]**

Four entries carry real weight:

| Entry | Why | If it is wrong |
| --- | --- | --- |
| `root=PARTUUID=%U/PARTNROFF=1` | the only form that survives vboot's rewrite | panic, "unable to mount root" |
| `noinitrd` | there is no initramfs, and the kernel has built-in USB/SCSI/ext4 (§4) | harmless if absent, fatal if a bad initramfs *is* present |
| `lsm=capability,landlock,yama,bpf` | drops `loadpin`, `safesetid`, `chromiumos`, `selinux` (§5) | modules/firmware refused with `denied` in `dmesg` |
| `cpuidle.governor=teo`, `irqchip.gicv3_pseudo_nmi=1` | carried over from ChromeOS's own cmdline | power/IRQ behaviour differs from the proven configuration |

The command line lives **inside the signed body**, so changing it is a re-sign,
not an edit: `scripts/set-cmdline.sh` repacks with `futility vbutil_kernel
--repack`. The reference's debugging recipe — `--probe` (init = `/bin/false`,
forces a panic whose log survives in `/sys/fs/pstore/console-ramoops-0` on a
**warm** reset), `--debug` (`rootdelay=20 panic=5`), `--same`, `--normal` — is
the reason a headless failure is debuggable at all. **[REF]**

### 3.1 The signing flag is not a detail

`--flags 0`. A non-zero preamble flag made this board freeze silently right
after depthcharge printed "jumping to kernel". **[REF]**
`--verify` after every write is therefore mandatory, and this repository's
installer already does it (`install/install-usb.sh:720-722`). **[OURS]**

---

## 4. The initramfs question

postmarketOS normally boots through an initramfs built by `mkinitfs` and
installed by `boot-deploy` into `/boot`. On this board:

* **`noinitrd` is the proven configuration** — it is what the reference boots
  with, and it works because the ChromeOS kernel has USB storage, SCSI and ext4
  built in. **[REF]**
* **depthcharge *can* pass an initramfs**, but only from inside the FIT, only
  uncompressed, and it records the extent as **u32** in `/chosen`
  (`dt_add_ramdisk` → `linux,initrd-start` / `linux,initrd-end`, with the source
  comment *"Warning: this assumes the ramdisk is currently located below 4
  GiB"*). **[SRC]** See `docs/PHASE7-BOOT-ARCHITECTURE.md` §2.3.
* **So `boot-deploy` has nowhere to write.** `/boot` is not a directory the
  firmware reads; it is a signed partition. A pmOS package that installs a
  kernel into `/boot` installs a file nothing will ever load.

Verdict: the pmOS boot path is **neutralised, not satisfied**. `noinitrd`
stays the default; an initramfs is a separate, reversible experiment.

---

## 5. LSMs and LoadPin

The ChromeOS kernel's active LSMs are `capability, landlock, yama, **loadpin**,
safesetid, chromiumos, selinux, bpf` **[REF]**. LoadPin restricts module and
firmware loading to a pinned filesystem; `safesetid` restricts setuid;
`chromiumos` adds ChromeOS-specific policy.

Our command line overrides the order with
`lsm=capability,landlock,yama,bpf`. **An LSM not listed is not enabled**, so
`loadpin`, `safesetid`, `chromiumos` and `selinux` are off on the stick. That is
what makes a rootfs on a *different* filesystem than ChromeOS's able to load
modules at all.

This is a design decision with a security cost, and it is stated as such:
the stick runs without LoadPin and without SELinux. It is acceptable for a
developer-mode USB system that already requires `dev_boot_signed_only=0`, and it
must not be described as "the same security as ChromeOS".

**[OPEN]** Whether LoadPin would actually have blocked these loads has not been
tested. Check on a booted stick: `cat /sys/kernel/security/lsm` should print the
four enabled names. If it prints more, the override did not take.

---

## 6. ChromeOS updates vs the stick

A ChromeOS update does not change an existing stick: the stick carries its own
signed kernel and its own modules. **[REF]** What changes is the *source* the
next rebuild copies from.

Two hazards, both already handled in this repository:

| Hazard | Handling | Evidence |
| --- | --- | --- |
| modules copied from a newer ChromeOS than the signed kernel on the stick | `scripts/kernel-sync.sh --verify` compares the manifest; `--update` re-signs and recopies together | **[OURS]** |
| a package manager replaces the modules | `tarkin-update` refuses kernel packages and re-checks `/lib/modules` after upgrading | **[OURS]** |

The reference project also refuses to write the *current* ChromeOS kernel to a
stick that lacks its modules. **[REF]** Same idea, opposite direction.

---

## 7. Why Architecture B's kernel is not a fallback

Restating the three facts that make B unusable today, because the temptation to
"just try it" is strong:

1. **No drivers.** Linux 6.6 has no MT8189 clock, pinctrl, or eDP PHY driver.
   `scripts/validate/kernel.sh` reports them as absent from the tree, not as
   build failures. A kernel with no clock and no pinctrl driver does not bring
   up storage or display.
2. **No buildable DTB.** `docs/BOOT_COMPATIBILITY.md` §1: the DTS inherits from
   two disagreeing trees, and the mainline Genio bindings were unreachable from
   this environment.
3. **No FIT, and depthcharge requires a DTB per config**
   (`fit.c`: *"config %s has no FDT, skipping"*), refuses gzip
   (`none`/`lzma`/`lz4` only). **[SRC]**

Any one of these makes B unbootable. All three are true at once.

What B would eventually give — Panfrost instead of the KBase blob — is real, and
`docs/KERNEL-MAINLINE.md` remains the plan for it.

---

## 8. Summary of claims

**Claimed:** Architecture A's kernel set is fully specified by four sources
(kernel firmware loader, kmod, alpine-baselayout, depthcharge) and is checkable
offline; the current installer places the payload where neither loader looks;
the command line and the signing flag that are known to work on this board are
recorded and reproduced by this repository.

**Not claimed:** that a postmarketOS userspace has run on this board; that the
CM1406 firmware is depthcharge with FIT support; that an initramfs works; that
LoadPin is harmless (it was removed from the command line, which is a decision,
not a result); anything about Architecture B.

**Open, with a named check for each:** firmware payload type (§2.5 of the
architecture doc), LSM list (§5), whether the fixed module path is sufficient
(§2.1), whether the reference's Arch results transfer to Alpine (§5.2 of the
architecture doc).

No byte was written to a Chromebook in the making of this document.
