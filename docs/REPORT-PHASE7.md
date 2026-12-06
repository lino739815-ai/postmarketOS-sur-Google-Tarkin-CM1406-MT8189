# Report — phase 7: postmarketOS USB boot integration

> **Historical document.** This records what was decided and built during
> phase 7. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


Date: 2026-11-29. Branch: `arena/928e7073-postmarketos-sur-google-tarkin`.
Base: `60336d1` (phase 6).

Phase 7 answers one question — **which boot architecture to implement first,
and why** — and produces the documents and read-only checks that make the
answer actionable. It writes nothing to any device.

## A. What was analysed

| Subject | Source | What was extracted |
| --- | --- | --- |
| Reference project | `codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh`, GitHub API | kernel handling, signing, partitions, cmdline, modules/firmware, repair and recovery |
| depthcharge | `coreboot/depthcharge`, `src/boot/fit.c`, `src/boot/dt_util.c` @ `ebd0ed6` | the FIT contract: kernel **and** fdt per config; `none`/`lzma`/`lz4` only; ramdisk → `linux,initrd-*` as u32 |
| Linux 6.6 | `torvalds/linux` @ `v6.6`, `drivers/base/firmware_loader/main.c` | firmware search path is `/lib/firmware/...` — **no** `/usr/lib/firmware` |
| kmod 34.4 | `kmod-project/kmod` | `MODULE_DIRECTORY` defaults to `/lib/modules`; Alpine passes no override |
| Alpine layout | `alpinelinux/aports`, `main/alpine-baselayout` 3.8.0 | `/lib` is a **real directory**, not a symlink: Alpine is not usr-merged |
| Our project | phases 4–6 artefacts, `install/install-usb.sh`, `scripts/`, `tests/` | see §B |

## B. What the audit of our own project found

**A concrete defect in the existing installer.** `install/install-usb.sh:914-916`
copies the kernel set to `$MNT/usr/lib/modules` and
`$MNT/usr/lib/firmware/updates`. On the Alpine minirootfs that this same
installer extracts:

* `modprobe` searches `/lib/modules` only (kmod's compiled-in default), so the
  modules are invisible;
* the 6.6 firmware loader searches `/lib/firmware/...` only, so the firmware is
  invisible.

The stick would boot — the root partition is mounted by built-in drivers — and
then behave as if the Wi-Fi, display and GPU hardware were absent, with no
visible cause. `scripts/check-usb.sh` would additionally print "no modules" for
a stick that has them, sending a tester after the wrong problem.

**Why the tests were green anyway.** `tests/test-kernel.sh` builds its fixture
at `$usr/lib/modules` and asserts that path, i.e. the fixture was derived from
the implementation. A fixture copied from the code can only confirm the code.

**Not fixed in this phase.** The fix touches the installer, the kernel-set
constants, the sync script and the checker, and it needs a test whose fixture
mirrors Alpine's real layout. That is a reviewable change of its own, so it is
the first item of the implementation plan (`docs/PHASE7-IMPLEMENTATION-PLAN.md`
§1, W1) rather than an unreviewed edit inside a documentation phase.

## C. The decision

**Architecture A — re-signed ChromeOS kernel + postmarketOS rootfs — is
implemented first.**

Five reasons, in the architecture document §7: it is the only path with a
recorded boot on this board; its unknowns are reducible offline from source
(which is how §B was found); it leaves the firmware and the internal eMMC
untouched; its failures are recoverable from ChromeOS in minutes; and it buys
the userspace, packaging and boot tooling that Architecture B will need anyway.

**Architecture B — our MT8189 kernel + our DTB — is not a candidate today**, and
no document here claims it boots: Linux 6.6 has no MT8189 clock, pinctrl or eDP
PHY driver; the board DTS does not compile; and no FIT has ever been built.
depthcharge would also reject the naive attempt (no FDT in the config, gzip not
supported).

## D. Deliverables

| Path | Role | Lines |
| --- | --- | --- |
| `docs/PHASE7-BOOT-ARCHITECTURE.md` | the two architectures, the depthcharge contract read from source, the decision | 380 |
| `docs/PHASE7-KERNEL-COMPATIBILITY.md` | kernel set, path contract, command line, initramfs, LSMs | 250 |
| `docs/PHASE7-USB-LAYOUT.md` | GPT layout, signing, firmware flags, rootfs replacement, safety | 250 |
| `docs/PHASE7-IMPLEMENTATION-PLAN.md` | ordered work W1–W7, gates, risks | 190 |
| `scripts/validate/boot-architecture.sh` | read-only: FIT contract, kernel-set paths, document consistency, `--self-test` | 330 |
| `tests/test-phase7.sh` | 16 offline cases | 200 |
| `docs/REPORT-PHASE7.md` | this file | — |

`bash tests/run-all.sh` → **15 suites, 0 failed** (phase 7: 16/16).

## E. What the validator enforces

```
$ bash scripts/validate/boot-architecture.sh --self-test
  [ok]   self-test: a valid FIT config is accepted
  [ok]   self-test: gzip compression is refused
  [ok]   self-test: a config with no fdt is refused
  [ok]   self-test: payload under /lib is accepted
  [ok]   self-test: payload only under /usr/lib is refused
  [ok]   self-test: a dangling /lib symlink is refused
  [ok]   self-test: a usr-merged tree is accepted
  [ok]   self-test: the phase-7 documents pass their own consistency check
== 7 checks, 0 failed
```

The last case is the one that will keep working: the documents must keep their
"no byte was written to a Chromebook" statement, the architecture document must
keep stating the decision, and it must keep refusing a boot claim for
Architecture B. A later edit that turns the plan into a claim fails the suite.

## F. What this phase does not claim

* Not that a postmarketOS userspace has run on a CM1406. Nothing was run.
* Not that Architecture B boots, or is close to it.
* Not that the reference project's Arch-based results transfer to Alpine
  unchanged — §B is a case where they did not.
* Not that this board's firmware is depthcharge with FIT support. The documents
  say which read-only command answers it, and every conclusion survives either
  answer.
* Not that LoadPin is harmless. It is dropped from the command line; that is a
  decision with a stated security cost, and §5 of the compatibility document
  names the command that confirms the result.

No flash or install script was created in this phase, on purpose.

## G. Commands to run on the physical Chromebook (read-only)

None of these write. Run them in the ChromeOS developer shell and keep the
output; it is the evidence phase 8 needs.

```bash
# 1. what the firmware is
crossystem fwid ro_fwid fw_tried mainfw_type dev_boot_external dev_boot_usb
crossystem dev_boot_signed_only

# 2. the internal disk layout (the stock kernel partition size is the
#    firmware's own answer to "how big may partition 1 be?")
sudo cgpt show /dev/mmcblk0

# 3. the payload type, if cbfstool exists; record its absence otherwise
command -v cbfstool && sudo cbfstool /dev/mmcblk0 layout | head

# 4. the installed kernel release, for the module manifest
uname -r
ls /lib/modules/

# 5. on a booted stick, later: which LSMs are actually enabled
cat /sys/kernel/security/lsm

# 6. a stick plugged in, read-only report
sudo bash scripts/check-usb.sh /dev/sdX
```

No byte was written to a Chromebook in the making of this document.
