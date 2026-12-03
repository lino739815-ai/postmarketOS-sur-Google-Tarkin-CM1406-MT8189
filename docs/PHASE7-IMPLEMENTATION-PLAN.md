# Phase 7 — Implementation plan for Architecture A

> **Historical document.** This records what was decided and built during
> phase 7 (the implementation plan). It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


**Decision (see `docs/PHASE7-BOOT-ARCHITECTURE.md` §7): implement
Architecture A first** — the re-signed ChromeOS kernel in a ChromeOS kernel
partition, with a postmarketOS rootfs in the next partition.

This plan is the ordered work that follows from that decision. It is a plan, not
a log: **nothing in phase 7 flashes, partitions, formats or installs anything.**
Phase 7 delivers four documents and a read-only consistency checker.

---

## 0. Where we actually start from

Phase 7's audit found that this repository already implements most of
Architecture A — the installer is `install/install-usb.sh`, 1228 lines, and it
already repacks the stock kernel, signs it, verifies it, sets the devmode flags,
lays out the GPT and extracts an Alpine root. That is good news, and it is also
the reason the audit mattered: **an implementation that exists is not an
implementation that is correct.**

Two facts, both proven from source in
`docs/PHASE7-KERNEL-COMPATIBILITY.md` §2.1, drive the first work item:

* the Linux 6.6 firmware loader searches `/lib/firmware/{updates,...}` and
  nothing under `/usr/lib`,
* Alpine's `kmod` searches `/lib/modules` only, and `alpine-baselayout` 3.8.0
  creates `/lib` as a real directory (Alpine is not /usr-merged),

while `install/install-usb.sh:914-916` writes `$MNT/usr/lib/modules` and
`$MNT/usr/lib/firmware/updates`.

---

## 1. Work items

Ordered by dependency. Each item names its **gate** — the thing that must be
true before the next one starts — and its **evidence** — how we know.

### W1 — Fix the kernel-set path contract *(DONE in phase 8)*

> **Completed.** `scripts/lib-modules.sh` defines the paths once and installs
> the set under `/lib`; the installer, `kernel-sync.sh`, the mainline module
> installer and the checker all use it. `tests/test-phase8.sh` covers the
> layout, the vermagic, the architecture, the depmod indexes, the dependency
> closure and the firmware references against fixtures built from Alpine's real
> layout. Kept below as the original specification.

| | |
| --- | --- |
| **What** | Place the kernel set where both loaders find it: `/lib/modules/<uname -r>/` and `/lib/firmware/updates/` must resolve on the booted stick. |
| **Touches** | `install/install-usb.sh` (copy step), `scripts/lib-kernel.sh` (`TARKIN_MODULES_DIR`, `TARKIN_FIRMWARE_DIR`), `scripts/kernel-sync.sh`, `scripts/check-usb.sh` (its diagnostic currently reads `$MNT/lib/modules`) |
| **Why it is first** | every later test is meaningless if modules and firmware are invisible |
| **Gate** | a fixture root built like Alpine's real tree — a real `lib/`, **no** `usr/lib` symlink — has `/lib/modules/<ver>` and `/lib/firmware/updates/...` present after the copy step |
| **Evidence** | `v6.6 drivers/base/firmware_loader/main.c` `fw_path[]`; `kmod` 34.4 `meson.build:206` + `meson_options.txt`; `alpine-baselayout` 3.8.0 `package()` |

The test that must accompany it is the important half: `tests/test-kernel.sh`
currently asserts the wrong path because its fixture was built from the
implementation. A fixture built from **Alpine's own package layout** would have
failed. That is the general rule for phase 8: for any external contract, the
fixture comes from the external source, never from our code.

### W2 — Read-only board survey *(phase 8, first thing on the board)*

| | |
| --- | --- |
| **What** | Answer the four open questions of `docs/PHASE7-USB-LAYOUT.md` §8 and `docs/PHASE7-BOOT-ARCHITECTURE.md` §2.5 |
| **Commands** | `crossystem fwid ro_fwid fw_tried`, `cgpt show` of the internal disk, `cbfstool /dev/mmcblk0 layout` (or record that it is absent), `cat /sys/kernel/security/lsm` on a booted stick |
| **Writes nothing** | no `crossystem <x>=<y>`, no `cgpt add`, no `futility --repack` |
| **Gate** | a written record: payload type, kernel partition size, LSM list |
| **Why it is not W1** | it can run in parallel, and it is the only item that needs the physical machine |

### W3 — Prove the boot chain with the *stock* kernel *(phase 8)*

| | |
| --- | --- |
| **What** | Put the **unmodified stock** kernel blob on a stick's partition 1 and boot it. The expected outcome is a `dm-verity` panic after ~4 s. |
| **Why** | that panic is the proof that the USB boot path works *before* anything of ours is involved. The reference project used exactly this as its first milestone. |
| **Gate** | the "jumping to kernel" line followed by a kernel message; the *content* of the failure is the success criterion |
| **Rollback** | none needed: partition 1 of the stick, nothing internal |

### W4 — Sign in place and boot to `init` *(phase 8)*

| | |
| --- | --- |
| **What** | Repack the stock blob with our command line, `--flags 0`, verify, write to partition 1; boot with `noinitrd` and a minimal Alpine root |
| **Gate** | PID 1 starts; the console appears; `/sys/kernel/security/lsm` matches the command line |
| **Failure diagnosis** | `console-ramoops-0` after a **warm** reset (`scripts/set-cmdline.sh --probe` forces the panic that fills it) |
| **Evidence so far** | the reference project recorded exactly this first boot on this board |

### W5 — postmarketOS userspace on that kernel *(phase 8/9)*

| | |
| --- | --- |
| **What** | Replace the minimal root with the pmOS/Alpine tree; neutralise what cannot work (see below) |
| **Must be neutralised** | `boot-deploy` and anything writing a kernel to `/boot`; a pmOS package that installs a kernel; `mkinitfs` as a *requirement* (an initramfs is optional and, if used, uncompressed inside the FIT — `docs/PHASE7-KERNEL-COMPATIBILITY.md` §4) |
| **Gate** | Wi-Fi comes up (`modprobe mt7925e` succeeds and firmware loads), which is simultaneously the test for W1 |
| **Measured by** | `scripts/check-usb.sh` before boot; `dmesg` and `modprobe` on the stick after |

### W6 — Rollback rehearsal *(phase 8)*

| | |
| --- | --- |
| **What** | Deliberately break the stick three ways and recover: bad signature, wrong `PARTNROFF`, missing module. |
| **Gate** | each break is diagnosable from `check-usb.sh` or `console-ramoops`, and recovery is a re-sign, not a reinstall |
| **Why** | a design that cannot be broken on purpose cannot be trusted when it breaks by accident |

### W7 — Documentation of results *(phase 8)*

The phase-6 rule applies unchanged: a result without its log is not a result.
`docs/REPORT-PHASE8.md` must contain the command, its output and the date for
every claim, and must keep the "nothing was tested" statement wherever it is
still true.

---

## 2. What phase 7 itself delivers

| Path | Role |
| --- | --- |
| `docs/PHASE7-BOOT-ARCHITECTURE.md` | the two architectures, the depthcharge contract, the decision and why |
| `docs/PHASE7-KERNEL-COMPATIBILITY.md` | the kernel set, the path contract, the command line, initramfs, LSMs |
| `docs/PHASE7-USB-LAYOUT.md` | GPT layout, signing, firmware flags, rootfs replacement, safety rules |
| `docs/PHASE7-IMPLEMENTATION-PLAN.md` | this file |
| `scripts/validate/boot-architecture.sh` | **read-only** consistency checker (see §3) |
| `tests/test-phase7.sh` | offline tests for the documents and the checker |

**Not delivered, on purpose:** no flash script, no install script, no partition
tool, no signing automation. The brief says "do not create a flash/install
script yet", and the existing `install/install-usb.sh` is not extended in this
phase either — W1 is a phase-8 change with its own test.

---

## 3. The one script: `scripts/validate/boot-architecture.sh`

Read-only, no root, no device. Three checks, each of which would have caught a
real defect:

1. **Depthcharge FIT contract, asserted on a description, not a binary.**
   Given an `.its`-style description or a JSON list of `/images` and
   `/configurations`, refuse: a config without both `kernel` and `fdt`; a
   compression other than `none`/`lzma`/`lz4`; a compressed ramdisk. Each refusal
   quotes the depthcharge line it enforces.

2. **Kernel-set path contract.** Given a *tree* (a directory), report whether
   `/lib/modules/<ver>` and `/lib/firmware/updates/...` resolve, and whether the
   tree is usr-merged (`/lib` a symlink) or not. It reads the tree the way the
   booted system would.

3. **Document consistency.** Every claim-bearing doc must keep its "not tested
   on hardware" statement, and the architecture doc must still name the chosen
   architecture. This is what stops a later edit from turning a plan into a
   claim.

The script never writes, never needs a block device, and exits non-zero when a
check fails so it can be wired into `tests/run-all.sh` through
`tests/test-phase7.sh`.

---

## 4. Risks and how each is retired

| Risk | Retired by |
| --- | --- |
| The firmware is not depthcharge-with-FIT | W2 (read-only), before any write |
| The path defect is not the only userspace/kernel mismatch | W5, with `dmesg` captured; the method (read the external contract from source) extends |
| `noinitrd` is insufficient for pmOS | keep it as default, treat an initramfs as an experiment with its own rollback (W6) |
| LoadPin reappears via a ChromeOS update's default cmdline | the stick's cmdline is ours and is signed with it; W4 checks `/sys/kernel/security/lsm` |
| A tester bricks their ChromeOS install | nothing in the plan writes to the internal eMMC; the only persistent change is two `crossystem` flags on the stick's *firmware NVRAM*, revertible with `crossystem dev_boot_external=0` |
| Someone reads the docs as a promise | §3 check 3, plus the closing section of every phase-7 document |

---

## 5. Explicitly out of scope

* Architecture B: no MT8189 driver work, no DTB adaptation, no FIT from our
  `Image`. It stays documented as unbootable.
* Firmware modification of any kind.
* Writing to the internal eMMC.
* Any automatic USB write.
* Claiming any result that was not produced by a command whose output is
  recorded.

---

## 6. Definition of done for this phase

- [x] reference project analysed: kernel handling, signing, partitions,
      command line, modules/firmware, board detection, repair and recovery
- [x] our project re-audited: phase-5 kernel, phase-6 validators, DTB status,
      pmOS/Alpine packaging, existing boot scripts, existing commits
- [x] two architectures compared, with an explicit decision and the reasoning
- [x] kernel constraints recorded, including the one defect the audit found and
      its source-level evidence
- [x] USB architecture: internal storage untouched, boot separated from rootfs,
      rootfs replaceable without re-signing, rollback described, no automatic
      write
- [x] four documents, one read-only validation script, offline tests
- [x] no flash/install script created

No byte was written to a Chromebook in the making of this document.
