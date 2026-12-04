# Report — phase 13: one command, and the installer does the rest

> **Historical document.** This records what was decided and built during
> phase 13. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


Phase 13 had one job: make `sudo bash install/install-usb.sh` the entire
instruction, and make it safe to type.

Before this phase, installing on a stick meant running four things in order —
`preflight-tarkin.sh`, `extract-kernel.sh`, `repack-kernel.sh`, then
`install-usb.sh /dev/sdX` — and getting the order wrong, or the device wrong,
was the user's problem. The last one is the dangerous one: the installer would
erase whatever disk it was handed.

---

## The claim levels, kept apart

The single most important thing in this report is that these six are not the
same claim, and only the first five can be made from here.

| # | Claim | Status | Evidence |
|---|-------|--------|----------|
| 1 | **It builds** — the tree is consistent, scripts parse, the suite passes | **Verified**, CI green | 22 suites, 409 tests; run 46982660917 |
| 2 | **Kernel extraction works** — the running ChromeOS kernel partition is found and read | **Verified against a mock Chromebook** | Phase 12 suite + phase 13 e2e |
| 3 | **Signing works** — a repacked blob is produced with the developer keys | **Verified in format, not in firmware trust** | Phase 11 verifier, vboot's own test data |
| 4 | **FIT validation works** — a payload without the Tarkin DTB or an overlay is refused | **Verified** | 6 tests, including a validly-signed bad payload |
| 5 | **USB installation works** — the stick is partitioned, written and read back | **Verified against fixtures, never on a stick** | 14 end-to-end tests |
| 6 | **It boots on a CM1406** | **NOT TESTED. NOT CLAIMED.** | — |

There is no physical CM1406 behind this work. Nothing in this repository says
postmarketOS has booted on one, and the installer's own success message says so
to the user's face.

---

## A. What the audit found before anything was written

Four things in the existing code would have broken, or been dangerous, on the
real machine. All four are fixed in this phase; each one had a test added.

### A1. The "is anything using the stick?" check died on every normal run

`lib-chromeos.sh`'s `tarkin_devnum` split a device number on `:` — `8:16` —
but sysfs writes it with a space. The value went into an arithmetic expression
whole (`8 16`), which is a syntax error, which made the caller return non-zero,
which fired the installer's `ERR` trap. The installer stopped with

```
[-] Error on line 852 (exit 1): busy="$(busy_list)"
```

on a machine where **nothing was using the stick** — that is, on every normal
run. The message named a shell line, not a problem, so a user would have had
nothing to act on.

### A2. The mounted-stick check never matched

`tarkin_disk_has_mounts` compared integer device numbers against the decimal
string form `8 116`. It could never match, so it always answered "no mounts".
That is the check that is supposed to stop the installer writing to a mounted
stick, and it was silently answering "fine" every time. Its fixture had the
same bug (it wrote `8 116` where mountinfo has `8:116`), so the tests agreed
with the bug.

### A3. Nothing derived the disk ChromeOS was running from

`lib-usb-select.sh` refused a disk whose path equalled `$TARKIN_ROOTDISK`.
**Nothing ever set `TARKIN_ROOTDISK`.** The check was dead code that could not
refuse anything.

This was found by the end-to-end suite, not by reading: the installer accepted
`/dev/sda` as a target on a machine whose root was `/dev/sda3`, printed
`ChromeOS stays: /dev/sda2 is only READ`, and went on to the confirmation
prompt. On the real machine that is the disk holding ChromeOS — the one thing
this project must never erase.

`tarkin_root_disk` now derives it, from `rootdev -s -d` and, if that is
unavailable, from the mount table by device number.

### A4. The documented entry point had its own, unaudited chooser

`install.sh` ran `install/go.sh`, and `go.sh` was a device chooser of its own:
it listed `/sys/block/sd*`, made the **first** disk the default, and took one
prompt as the answer. It also built its own list of USB disks rather than asking
`lib-usb-select.sh`, so it knew nothing about the eMMC, running-disk, mounted or
ambiguity checks.

That is the exact failure mode this phase exists to remove, sitting in the file
the README told users to run. Two choosers is two answers to "is this disk safe
to erase", and they were already different answers: `go.sh` would have accepted
a disk that `install-usb.sh` refuses.

`go.sh` is now four lines that `exec` the installer with its arguments, and a
test fails if any disk-listing, prompting or `CONFIRM_ERASE` logic reappears in
it. `install.sh` is unchanged: `sudo bash install.sh` and
`sudo bash install/install-usb.sh` are the same command.

### A5. `PMOS_URLS` was never initialised

Under `set -u`, `${#PMOS_URLS[@]}` on an array that was never assigned is an
unbound-variable error, not an empty array. Every fresh run without `--pmos`
died there.

---

## B. What the installer does now, in order

The order is the safety property, so it is stated as an order:

```
 1  board, tools, devkeys, kernel source, developer mode, space   read-only
 2  choose the stick (or validate the one named)                  read-only
 3  report what will be erased                                    read-only
 4  read the kernel partition, repack it, validate the FIT        read-only on ChromeOS
 5  ask for the exact device path — once, last                    nothing written yet
 6  enable the two developer-mode USB switches                    NVRAM, not firmware
 7  partition, format, extract, configure                          first write
 8  write the kernel, read it back, verify                         write
 9  summary: what was verified, what was not                       —
```

Nothing before stage 7 touches the stick. Every failure before it can say, and
does say, that the stick is exactly as it was.

### The kernel stage, which is the reason the ordering changed

Stage 4 is everything that used to be three separate scripts. It reads the
running kernel partition, keeps the untouched copy, repacks it with the
developer keys and `--flags 0`, verifies the result, and then validates the
payload with `inspect-fit.sh`: the FIT kind, the board DTB, and all five
overlays, parsed from the flat device tree rather than grepped for.

If the FIT is wrong — a validly signed blob for another board, a bare arm64
Image — the run stops here, with the stick untouched. Signing cannot fix a body
that does not carry the device tree, and the message says so.

If the devkeys cannot be read, the run stops with a diagnostic and **does not
fall back to an unsigned kernel**. There is no path in this installer that
produces an unsigned or synthetic kernel partition.

---

## C. Choosing the stick

No argument means the installer lists every disk it can see, with size, bus,
model and mount points, and marks each unusable one with the first reason it is
unusable:

```
   #  device      size        bus   model
   -  ----------  ----------  ----  ---------------------------------------
   1  /dev/sda    14.9 GiB    usb   SanDisk Ultra
   2  /dev/mmcblk0 29.7 GiB   mmc   eMMC 5.1
      not usable: mmcblk0 has the naming of internal storage; the USB
      installer only writes USB disks
```

Three rules hold it together, and each has a test that would fail without it:

* a disk is offered only if every check in `lib-usb-select.sh` passed;
* **nothing is chosen automatically**, not even when there is exactly one stick;
* the destructive confirmation is the exact device path, typed, once.

Two sticks and no argument is refused, not resolved — the message names both
and the user picks. A refusal is never a guess.

The internal eMMC is refused in **every** mode: named explicitly, `--dry-run`,
`--resume`, `--fresh`, `--select-only`, `--yes`. That is tested as a loop over
all six.

---

## D. Failure reporting

If the run fails, the report says which stages finished, whether the stick was
written to, and how to restart:

* before the first write: *"The USB stick has NOT been written to. It is exactly
  as it was. ChromeOS and the internal eMMC were not modified."*
* after it: *"The USB stick HAS been written to, partially. It is NOT bootable
  as it stands."* — followed by how to resume or start over.

It never claims bootability after a failure. A stage is recorded as done only
**after** it finished: an earlier version pushed `stage "kernel written"` before
the `dd`, so a failed write would have been reported as a completed stage.

`SIGINT`, `SIGTERM` and `SIGHUP` all take the same path. ChromeOS closing the VT
on a lid close is `SIGHUP`, and it used to kill the installer silently.

---

## E. Tests

Two suites, both offline, both mocked, no block device and no network.

| Suite | Tests | What it covers |
|-------|-------|----------------|
| `test-phase13-installer.sh` | 37 | the decisions in isolation: which disks are refused and why, the confirmation, the ordering, the failure report |
| `test-phase13-e2e.sh` | 14 | the whole script against a mock Chromebook and a fake stick |

The end-to-end suite runs the real installer, as root, with a mock `rootdev`,
`cgpt`, `futility`, `crossystem` and `blockdev`, a fake sysfs, fake devkeys, and
the "stick" as a sparse file at `/dev/sda`. The `futility` is the one that
really builds a vboot partition (shared with phase 12), so the installer's own
verifier accepts the blob for the right reason.

Covered, each with a positive control:

* full flow through the write path
* kernel-extraction failure
* signing failure (missing private key)
* FIT failure — a validly-signed blob with no board DTB, and a bare Image
* missing utility
* unsupported Chromebook
* USB detection, eMMC rejection in all six modes, running-disk rejection
* mounted stick: unmounted before the first write, or refused
* ambiguity (two sticks), no stick at all
* cancellation, wrong confirmation, `CONFIRM_ERASE` mismatch
* `--dry-run` writes nothing
* write failure, final-verification failure
* interruption (SIGTERM mid-write): reported, non-zero, no success claim

### What the tests caught, in order of severity

1. the running-disk check was dead code (§A3) — the installer would erase the
   disk ChromeOS boots from;
2. the `ERR` trap killed every normal run (§A1);
3. the mounted check never matched (§A2);
4. the documented entry point kept a second chooser that defaulted to a disk
   (§A4) — the same defect the phase was written to remove, in the file the
   README named;
5. `PMOS_URLS` crashed every run without `--pmos` (§A5);
6. `stage` recorded the kernel write before performing it (§D);
7. `make-fit.py --no-board-dtb` left the board name in the FIT's description,
   so the fixture meant to prove the payload gate worked was proving it did not.

The full suite is **22 suites, 409 tests**:

| environment | passed | failed | skipped |
|---|---|---|---|
| root-capable | 405 | **0** | 4 |
| unprivileged, no `sudo` | 353 | **0** | 56 |

The four skips in the first row are environmental and named: two need root to
build an image, two need vboot's published test data, which this sandbox does
not have. In the second row the two Phase 13 suites skip entirely (37 + 14 + the
one installer test in `test-scripts.sh`), because they run the installer under
`sudo`; anything else that skips is the same root or test-data gap. **No skip is
a pass, and no skip hides a failure** — a suite in which nothing ran exits 77,
which `run-all.sh` reports as skipped.

### What CI found that the local run could not

The suite was green locally and red in CI for nine consecutive runs. The cause
was not in the installer at all:

**The end-to-end fixture hardcoded its kernel version.** `setup_machine` built
`lib/modules/6.1.158+` — which is `uname -r` on the machine the fixture was
written on. The preflight looks for `lib/modules/$(uname -r)`. On the runner
that is `7.0.0-1020-azure`, so the preflight correctly reported

```
[FAIL] no .../lib/modules/7.0.0-1020-azure: the installer copies those to the
       stick, and without them the system has no drivers at all
```

and stopped. It now derives the version from `uname` and asserts the directory
it made.

That one line produced a failure pattern that was genuinely misleading: **every
test that needs the installer to make progress failed at the preflight, while
every test that expects a refusal passed** — because a preflight failure *is* a
refusal, so those tests were satisfied for the wrong reason. Eight failures,
one cause, and it read as eight installer bugs.

Finding it took longer than the fix, and the reason is worth recording. The
Actions job log is served from an object store that this environment cannot
reach, so the failure had to be reconstructed from annotations, and annotations
are capped at about seven per step. Four attempts at annotating failed in the
same way, each time keeping what I predicted was relevant and discarding the
line that said why. What finally worked was making the *harness* report:

* `run_install` tees the installer's output to a per-test file, so a failure can
  quote what the installer actually said (`tee`, not a redirect, because the
  interruption test watches the stream live; `PIPESTATUS`, not `$?`, because a
  pipe reports `tee`);
* each suite emits one `FAILURE|name|reason` line per failing test and one
  `SAID|name|what the installer said` line, which fits an annotation;
* `run-all.sh` brackets a failing suite and prints its full output in verbose
  mode too, which it only did in compact mode.

Two further harness defects came out of the same investigation, and both were
the kind that hides results:

* **`setup_machine`'s failure was discarded.** A test whose fixture could not be
  built carried on and failed later, somewhere else. It is now `|| return 1`
  everywhere, and an unbuildable kernel fixture stops the suite with the
  builder's own error.
* **`fail()` wrote to stdout, and the runner captured only stderr.** Every
  annotation came out as `name -- ` with the reason missing. The reason had
  always been there, one line above where it was needed.

### The other thing CI caught

`shellcheck` had been `|| true` — informational — and had drifted to a real
error: `local` at top level in `scripts/build/assemble-usb-image.sh`. It is now
a gate (`shellcheck -S error`), and the tree passes it clean.

### What the tests cannot show

The mock `futility` uses this project's own writer (`scripts/vboot/vboot_blob.py`).
That writer's format is checked against vboot's published fixture by
`test-phase11-vboot.sh`, but the mocks do not sign with anything a
**Chromebook's firmware** would trust. Nothing here proves the GBB root key on
any particular machine trusts the developer subkey — that is a property of the
machine and cannot be checked off it.

---

## F. Against the reference project

The reference
(`codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh`, `f2dbc48`)
splits the job in two: `install/go.sh` chooses the stick interactively, then
`exec`s `install/install-usb.sh` with a `CONFIRM_ERASE` variable. Its
one-command feel comes entirely from `go.sh`; its installer still requires a
device argument.

Phase 13 absorbs the chooser, which is what makes the single command possible,
and changes three things it does:

| Reference | Here | Why |
|-----------|------|-----|
| defaults to the **first** USB disk | refuses when there is more than one | a default is a guess, and the guess erases a disk |
| confirmation is echoed | typed, and it is the full device path | an echoed prompt can be answered by reflex |
| `go.sh` validates against its own list | one refusal function, used by every mode | two lists drift, and a drift here is a wiped disk |

The parts that are reused rather than rewritten: the repack command (same
`futility vbutil_kernel --repack --oldblob --flags 0`), the GPT layout, the
`logical-block size 8192 / 131072 sectors` kernel partition, the five overlays,
and the `PARTNROFF=1` command line.

### On the boot switches

The reference sets `crossystem dev_boot_usb=1 dev_boot_signed_only=0`. Those are
ChromeOS **NVRAM developer-mode switches**, not GBB flags, not write
protection, and not firmware. This installer sets the same two, after the kernel
exists and after the user has confirmed, and reads them back. It never touches
the GBB, write protection, hardware WP or the ChromeOS bootloader — there is a
test that fails if any script mentions `flashrom`, `gbb_set` or `wp_screen`.

---

## G. Limitations, stated plainly

* **Never run on a CM1406.** The installer has not been executed on the
  hardware. Stages 1–5 are exercised only against fixtures.
* **The firmware's trust in the subkey is unchecked and uncheckable off the
  machine.** A stick built by this installer may still be rejected by the
  firmware on a machine whose GBB does not trust the developer keys.
* **No stick built here has been booted.** Level 6 in the table at the top is
  not claimed.
* Stage 6 (the two `crossystem` switches) is the only write outside the stick,
  it is NVRAM, and it is performed after the confirmation.
* The end-to-end suite cannot reach the package install or the password step,
  because this sandbox has no Alpine rootfs and no network. Those paths are
  covered by `test-packages.sh` and phase 9's suites. The fixture stubs
  `chroot`, so the step that would run `adduser` and `passwd` inside the stick
  is recorded rather than executed.
* **The suite is only as portable as its fixtures.** The one defect that kept CI
  red for nine runs was a hardcoded kernel version in a test fixture — not in
  the installer. Tests that run the real script still have to make assumptions
  about the machine; when those assumptions are wrong, the tests report the
  installer as broken. That is what happened here, and the mitigations are now
  in place (derive, do not hardcode; assert the fixture; stop the suite when the
  fixture cannot be built), but the class of failure remains possible.

## H. Verification, as performed

```
shellcheck 0.11.0  -S error -e SC1091,SC2034   scripts/ install/ tests/   clean
bash -n            every *.sh in the tree                                  clean
yaml               .github/workflows/build.yml                             valid
run-all.sh         root-capable        405 passed, 0 failed, 4 skipped
run-all.sh         unprivileged         353 passed, 0 failed, 56 skipped
GitHub Actions     run 46982660917      success - all three jobs
```

The three jobs are *offline tests and static checks*, *rootfs (Alpine aarch64)*
and *FIT and USB image*. The second and third had been skipped on every run
before this one, because the first failed and they depend on it.

---

## I. The command

```
sudo bash install/install-usb.sh
```

Nothing else. Then, with the stick still plugged in, `Ctrl+U` at the developer
screen.
