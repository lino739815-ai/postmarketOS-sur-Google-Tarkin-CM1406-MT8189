# Report — phase 9: the build pipeline, the installer, and what neither proves

> **Historical document.** This records what was decided and built during
> phase 9. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


Date: 2026-11-29. Branch: `arena/928e7073-postmarketos-sur-google-Tarkin`.
Previous commit: `e813ac9` (phase 8).

The premise of this phase is a change of working conditions: there is no longer
a Linux PC. Anything that needs to be computed is computed on a GitHub-hosted
runner, and the Chromebook is reserved for what only it can do — providing a
signed kernel and, eventually, booting.

**Nothing was run on a Chromebook. No firmware, internal storage or USB device
was written. No image was built anywhere: the sandbox this was developed in has
neither `cgpt` nor `mke2fs`.**

---

## A. What was audited, and what the audit changed

Phases 1–8 were read again looking for missing implementation, wrong
assumptions and unconnected pieces. Findings in this phase:

| Finding | Consequence | Fix |
| --- | --- | --- |
| `assemble-usb-image.sh` checked the protective MBR with `od -c` compared against `"55ee"` | the check could never pass: `od -c` renders 0x55 as `U` and 0xEE as octal `356`, so **every** correct image would have failed its own verification | reads the type byte as hex (`od -tx1`); `tests/test-phase9-build.sh` pins it, and the mutation is caught |
| `rootfs-stage.sh` had a "no base" mode that invented an empty skeleton marked incomplete | a tree that looks like a rootfs and is not one (no init, no shell, no libc) could be staged and, with a warning missed, installed | the mode is removed: `--base` is required, and a missing or corrupt base creates **no directory at all** |
| `rootfs-stage.sh` never checked for a `community` repository | `cage`, `foot`, `mesa-*` live in `community`; an install against a main-only list fails package by package | the base's list is kept (not rewritten to `latest-stable`) and `community` is ensured |
| `tarkin_target_base /dev/mmcblk0` returned `mmcblk` | partitioning helpers would have built `/dev/mmcblk` paths | whole-disk names are matched before the `[a-z]+[0-9]+` fallback |
| `tarkin_part_name`, `tarkin_is_whole_disk`, `tarkin_is_usb_disk` and `tarkin_disk_hosts_system` ended up **defined twice** — in `lib-tarkin.sh`/`lib-chromeos.sh` and in the new `lib-target.sh` — with different answers | the USB installer and the eMMC installer could disagree about what "internal" and "hosts the system" mean, which is how a disk gets overwritten | `lib-target.sh` is the only definition; `lib-tarkin.sh` and `lib-chromeos.sh` include it, with guards in both directions so the mutual include cannot recurse. A test that listed duplicate definitions was run by hand and is now clean |
| `lib-tarkin.sh` would have re-sourced `lib-target.sh` on every include, and each includes the other | a sourcing loop, invisible until someone runs it on a machine with disks | both includes are guarded by a loaded-flag; sourcing in either order was verified |
| `tarkin_is_whole_disk` no longer looked for a `/dev` node, and the eMMC installer relied on it | an installer that passes every rule and then has nothing to write to | the node check moved into the installer, in the same gate as the sysfs rules and before the point of no return, with a test on its position |
| the installer's closing text said "press Ctrl+D... no:" | a self-correcting sentence in an instruction is an instruction nobody can follow | rewritten |
| `tarkin_is_whole_disk` required a `/dev` block node | every safety rule was untestable off-hardware, which is where the rules matter most | judged from sysfs; device-node existence is not the question the rule asks |
| `tarkin_disk_has_mounts` scanned `<disk>/<disk>*` | partitions named `mmcblk0p1` were missed by a `mmcblk0` prefix scan when reached through a fixture, and the rule silently did nothing | scans every child `dev` under the disk |
| the eMMC installer documented saving the old partition table; it did not | a documented recovery aid that does not exist is worse than none | implemented before the erase, with a file that states it is not a backup, and a test on the ordering |

None of these are new features. All of them are connections that were missing or
wrong, which is what an audit is for.

---

## B. What was built

| Path | What it is |
| --- | --- |
| `scripts/lib-target.sh` | **new** — transport classification, whole-disk test, mount/holder/swap detection, running-system detection, the `usb`/`emmc` role assertions, internal-disk enumeration. Reads `$TARKIN_SYS`/`$TARKIN_PROC`, which is what makes it testable |
| `install/install-emmc.sh` | **new** — the manual eMMC installer: gates, dry run, typed confirmation, partition table save, layout, kernel, rootfs, fstab by PARTUUID, verification, printed `crossystem` instructions |
| `scripts/build/rootfs-stage.sh` | **new** — extracts a real Alpine minirootfs and overlays `rootfs/`; writes the package list, `apk` metadata, the account, console defaults |
| `scripts/build/fit-prepare.sh` | **new** — writes and validates the FIT source: one config, kernel, Tarkin DTB, five CM1406 overlays |
| `scripts/build/assemble-usb-image.sh` | **new** — builds the GPT image (`cgpt` + `mke2fs -E offset`) and reads it back |
| `.github/workflows/build.yml` | **new** — three jobs: static checks, rootfs, image; artefacts and checksums |
| `tests/lib-fake-sysfs.sh` | **new** — describes a machine in a directory: an eMMC, a stick, mounts, swap, holders |
| `tests/test-phase9-emmc.sh` | **new** — 23 tests of the installer's judgement |
| `tests/test-phase9-build.sh` | **new** — 30 tests of the image verifier, the FIT description, the rootfs stage and the workflow |
| `docs/PHASE9-BUILD.md`, `PHASE9-BOOT.md`, `EMMC_INSTALLATION.md`, `EMMC_RECOVERY.md` | **new** |

The suite is now **18 files, 275 tests, 0 failed**.

---

## C. The safety model, restated as what is actually enforced

Two roles, opposite answers:

| Role | Accepts | Refuses |
| --- | --- | --- |
| `usb` (`install-usb.sh`) | a disk on the USB transport | anything on the `mmc` bus, anything classified internal, any `mmcblk*` name |
| `emmc` (`install-emmc.sh`) | a whole disk on the platform MMC controller, named `mmcblk*` | USB disks, other transports, anything that is not a whole disk |

Both refuse, before anything else: an empty target (**never guesses**), a target
that hosts `/` or `/usr`, a target with a mounted partition, a target used by
device-mapper or RAID, a target carrying active swap. `tarkin_resolve_single_internal`
errors on zero internal disks and on more than one; an explicit `--target` must
still be an internal disk.

Each rule is tested by describing a machine that violates it and asserting the
refusal, and the tests were mutation-checked: removing the mount check,
removing the running-system check, removing the swap check, letting `emmc` accept
a USB disk, resolving ambiguity instead of refusing, and moving the GPT save
after the erase each produce a **failing** test. Two of them initially did not —
the mount test survived because a mutation left an empty `e.g.` message, which
was itself caught — and the assertions were tightened until they did.

Automation cannot reach the installer: it is invoked by nothing in the tree, and
`build.yml` cannot execute it (the workflow's own guard, and a test with four
mutation variants of how an invocation could be spelled).

---

## D. What the FIT work establishes

`fit-prepare.sh --its` writes a description with one configuration naming the
kernel and six fdt entries: `mt8189-skywalker-tarkin` plus the five CM1406
overlays (`tarkin-touchscreen`, `tarkin-kb-cm1406`, `tarkin-kb-cm1406-backlight`,
`tarkin-ca-kb-cm1406`, `tarkin-ca-kb-cm1406-backlight`).

The contract it is written against is depthcharge's, read from source
(`src/boot/fit.c`): a configuration must name a kernel **and** an fdt or it is
skipped. `--validate` enforces exactly that, and the two negative cases — a
config with no fdt, a config with no kernel — are tests.

What this does *not* establish: that depthcharge accepts this FIT on this
machine. It describes the payload; it does not replace the stock FIT the
ChromeOS kernel image carries, and the command line still has to reach the
kernel the way phase 7 established.

---

## E. Architecture A is preserved, B is unchanged

The kernel is still the stock ChromeOS one, re-signed. Nothing in this phase
builds a kernel, and `assemble-usb-image.sh` takes the blob as an input and
refuses one that does not verify.

The MT8189 mainline series (Aryan Sinha, 28 Nov 2026, `[PATCH 0/6] arm64: dts:
mediatek: Add MT8189 Skywalker based Tarkin Chromebook`) was assessed for
Architecture B:

- it adds **device tree only** — explicitly not display, GPU, audio, USB, UFS or
  PCIe;
- it was tested on a **CM1405**, not this board;
- a reviewer (Mark Brown) replied that it **does not apply** against current
  trees, and it depends on roughly five unmerged series.

It therefore cannot replace A, and nothing in this phase depends on it. One fact
from it is used and cited: `&mmc0` enabled with `bus-width = <8>` for the eMMC,
which is the evidence that the internal disk is `mmcblk0`.

---

## F. What is verified, and where

| Claim | Verified how | Level |
| --- | --- | --- |
| 18 suites, 275 offline tests pass | `tests/run-all.sh`, in this sandbox | **verified** |
| the image verifier accepts correct images and rejects five kinds of wrong one | synthetic images built byte by byte in `test-phase9-build.sh` | **verified** |
| the rootfs stage extracts, overlays, creates the account, keeps `/lib` real | a genuine tar as the base, in `test-phase9-build.sh` | **verified** |
| the installer refuses every unsafe target | fixture sysfs, 23 tests, mutation-checked | **verified** (offline) |
| the workflow is valid YAML with three jobs and no secrets | parsed with PyYAML; grep assertions | **verified** |
| the image builder works with `cgpt`/`mke2fs` | **never run** — not available here | **unverified** |
| the workflow runs green on GitHub | **never run** — this branch has not been pushed through CI yet | **unverified until the first run** |
| the rootfs is complete after `apk add` | the package set is recorded and validated by name; installation in CI may fail on a moved mirror, and is reported as a warning rather than hidden | **partly verified** |
| it boots | never | **unverified** |

The distinction between the third and fourth rows is the whole point: building
the image is the one step that could not be exercised before CI, and it is
labelled as such in `docs/PHASE9-BUILD.md` rather than described as tested.

---

## G. What is still not claimed

* **No boot.** No CM1406 has run this. The build being green says the pieces are
  shaped correctly, not that the machine starts.
* **No hardware write.** The eMMC installer has never run against a disk. Its
  rules are tested; its steps are reviewed and ordered; its verification has
  never printed `[ok]` on real hardware.
* **No ChromeOS-return test.** `EMMC_RECOVERY.md` says plainly which parts are
  standard ChromeOS behaviour and unverified here, and it does not promise that
  the saved partition table restores anything.
* **Architecture B remains unbootable**, unchanged.
* **Reproducibility is partial.** The Alpine release and the kernel geometry are
  pinned; tool versions and filesystem UUIDs are not.

## H. What phase 9 needs next

1. **Push the branch and watch the first CI run.** It is the first execution of
   `assemble-usb-image.sh` anywhere. Expect the `cgpt`/`futility` package names
   to need adjusting (`vboot-utils` on 24.04); the `confirm the tools` step fails
   loudly rather than producing a wrong image.
2. **Take the kernel blob from the Chromebook** (`docs/PHASE9-BUILD.md`), attach
   it to a run, and get an image that is a candidate rather than a test.
3. **Run `docs/PHASE9-BOOT.md`** and report what happens, in quotes.

No byte was written to a Chromebook in the making of this document.
