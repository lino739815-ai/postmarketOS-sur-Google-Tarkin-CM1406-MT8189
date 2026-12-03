# Report — phase 10: the installer under audit, and what a test can prove

> **Historical document.** This records what was decided and built during
> phase 10. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


Phase 10 had one job: take the eMMC installer written in phase 9 — never run
anywhere but its own unit tests — and find out what it would actually do.

It found a defect that would have destroyed a machine's partition table and left
nothing behind to boot from. That is the substance of this phase, and everything
else here is smaller than it.

---

## A. The defect

`install/install-emmc.sh` built the new partition table with `cgpt`:

```
WRITE_STARTED=1
dd if=/dev/zero of="$TARGET" bs=1M count=1 conv=fsync   # <-- disk start erased
...
cgpt create "$TARGET" || die "cgpt create failed on $TARGET"
```

`cgpt` is the ChromeOS partition tool. It is **not** part of the postmarketOS
image this project builds — the same finding that forced the image builder onto
`sgdisk` in phase 9 — and the installer never checked for it.

So on the one machine this script exists for, the sequence was:

1. every check passes;
2. the user types `ERASE mmcblk0` and means it;
3. the old ChromeOS partition table is zeroed;
4. `cgpt: command not found`;
5. the script exits with the eMMC holding no partition table at all.

ChromeOS would be gone, and the replacement would not exist. Recovery from that
state needs external media. The installer's own safety story — "refuses rather
than guesses" — was true of every refusal it had, and false about the one thing
that mattered: it did not refuse, it *started*.

### The fix

Three changes, in the order that matters:

1. **Tools are checked before anything is written.** A new step lists what the
   install needs (`cgpt` or `sgdisk`, `mkfs.ext4`, `tar`, `mount`, `blockdev`)
   and stops with `Nothing was written` if any is missing. It runs before the
   dry-run exit, so `--dry-run` is a true rehearsal.
2. **The table is built with `cgpt` or `sgdisk`.** Both produce the same table;
   the installer prefers `cgpt` when it exists and says so when it falls back.
3. **The attribute bits have one definition.** `KERNEL_ATTR_PRIORITY_BITS`,
   `KERNEL_ATTR_TRIES_BIT` and `KERNEL_ATTR_SUCCESSFUL_BIT` moved into
   `scripts/lib-tarkin.sh`, where the image builder and the installer both read
   them. Phase 9 already had one bug from a duplicated idea of this word (tries
   at bit 57); a second copy would have been an invitation to a third.

---

## B. A second defect, in the module check

`tarkin_layout_report` accepted a usr-merged root in check 1 — "`/lib` is a
symlink to `usr/lib` (usr-merged tree; paths still resolve)" — and then failed
the same root in check 5: "`/usr/lib/modules` contains 6.1.158+: modprobe does
not read that path (stale pre-phase-8 layout)".

On a usr-merged root those are the same directory. The check was written for
Alpine, which is not usr-merged, and phase 9's installer calls it against
whatever root it is running on. Check 5 is right as a rule and wrong as a
conclusion when check 1 has already accepted the layout.

Fixed, and both branches now have a test: a usr-merged root is not called stale,
and a real `/lib/modules` with a stray copy under `/usr/lib` still is (that is
the phase-7 defect, still caught).

---

## C. What now runs, and what still does not

`tests/test-phase10-emmc-runtime.sh` runs the real installer against disposable
loop devices, with a fake sysfs describing the disks it just made. Seven cases:

| Case | What it establishes | Run here |
|---|---|---|
| a USB-transport target is refused | a stick is never the eMMC | yes |
| an absent target is refused | a missing node is not a write | yes |
| a wrong confirmation phrase stops it | the disk is byte-identical afterwards | needs `gdisk` |
| a dry run leaves the partition table alone | `--dry-run` writes nothing | needs `gdisk` |
| missing tools stop it before any write | the phase-9 defect, as a test | yes |
| a full install completes and verifies | a real table, a real ext4, an `init`, `PARTNROFF=1` in fstab | needs `gdisk` |
| an interrupted install reports failure | an interrupt is never reported as success | yes |

"Needs `gdisk`" is not a caveat about the installer: the installer refuses
without a partition tool, which is the fixed behaviour. It is a statement about
the machine. The cases that need one skip with that reason and are counted as
skips, never as passes.

The full-install case reads the resulting table back with `tests/tools/gpt.py`
and compares it with the shared layout: p1 type = ChromeOS kernel GUID, attributes
`0x011f000000000000` (priority 15, tries 1, successful), p2 type = data. It then
mounts p2 read-only and checks `/sbin/init` and `/etc/fstab`'s `PARTNROFF=1`.

### Why this suite is not in CI

It executes `install-emmc.sh`. The standing rule for this project is that the
eMMC installer is unreachable from automation — no workflow, no script, no test
runner. So this suite is run **by hand**, as root, and:

* it is not registered in `tests/run-all.sh`, which is what CI runs;
* no workflow mentions it;
* a structure test (`the runtime installer suite is manual by design`) fails if
  either of those becomes untrue.

That is a deliberate gap in coverage, accepted for a reason that is stronger than
coverage. `docs/EMMC_INSTALLATION.md` says how to run it and what it does and
does not prove.

### The archive that is not a partition table tool

The development sandbox has neither `cgpt` nor `sgdisk` and no working package
manager, so `tests/tools/gpt.py` exists: a minimal GPT writer/reader used **only**
to build fixtures. It is validated against the image verifier that phase 9 wrote,
which reads the same entry bytes — two independent implementations agreeing on
the same image is a stronger check than either alone. It is not shipped in the
image and nothing outside `tests/` uses it.

---

## D. The interruption path

An interrupt after the point of no return cannot be undone by a cleanup routine,
so the installer does not pretend it can. It now:

* marks `WRITE_STARTED=1` before the first destructive command, and clears it
  after the last;
* traps `INT` and `TERM`, unmounts, flushes, prints `STOPPED AFTER THE POINT OF
  NO RETURN` with what is on the disk and what to do next, and exits with the
  original status (130 / 143);
* flushes `$part2` and `$TARGET` with `sync` and `blockdev --flushbufs` **before**
  verification, because checking a filesystem that is still in the page cache
  verifies the wrong thing.

Three tests hold this: the marker comes before the erase, the flush comes before
the first read-back check, and the trap preserves the exit code.

The closing message also lost a paragraph that contradicted itself about
`Ctrl+D` and `Ctrl+U` — it said one thing, then corrected itself mid-sentence.
An instruction nobody can follow is worse than none, because it looks like one.

---

## E. What is verified, and where

| Statement | Basis |
|---|---|
| the installer refuses a non-internal target | test, on real block devices |
| the installer refuses a wrong confirmation phrase | test |
| the installer stops before writing when a tool is missing | test (the phase-9 defect) |
| a full install produces the intended table and root | test, with `sgdisk` |
| the same layout is what the image builder produces | shared constants, plus a builder test that forbids a second copy |
| an interrupt is reported as a failure, not a success | test |
| the closing advice names a tool the image does not ship | test, in the docs and the script |
| the published FIT configuration names nodes that resolve | test, and a negative control: the old line is rejected |
| a bare `Image` in p1 is refused unless `--allow-unsigned` | test, both directions, on a real assembled image |
| a failed build removes its half-written image | test, as root, with a simulated `mke2fs` failure |
| two builds agree on the MBR, the GPT and the kernel partition | test, as root; the ext4 metadata is known to differ |
| the artefact records which inputs produced it | test, and the step's body was run against a fixture `dist/` |

## F. What is still not claimed

* **No hardware.** No Chromebook was written to. The loop devices are not an
  eMMC and the fake sysfs is not `mtk-sd`.
* **The `mmcblk` naming.** The installer requires it and the tests fake it. That
  the board's kernel exposes the internal disk as `mmcblk0` is taken from
  `&mmc0 { bus-width = <8>; }` in the pending MT8189 device tree, not observed.
* **`cgpt` on the image.** The `cgpt` path is now the *preferred* one and is
  exercised by no test — the tests use `sgdisk`. If a future image ships `cgpt`,
  that branch is untested. This is stated rather than hidden; `cgpt` is not in
  any Ubuntu package, so CI could not run it either.
* **`crossystem`.** The installer prints the three commands that change firmware
  flags and no longer implies the tool is present. Which Alpine package would
  provide it has not been established, and the flags' effect on this firmware
  version is documented ChromeOS behaviour, not something observed here.
* **The image is not byte-reproducible.** Measured: 1398 bytes differ between
  two builds of identical inputs, all of them ext4 metadata inside p2. The
  partition table and the entire kernel partition are byte-identical. What a
  user can check is the sha256 published with each artefact, not a rebuild.
* **The stage-9 checklist is not a boot test.** Nothing in this document moves
  the project's central claim: postmarketOS has not been booted on a CM1406.

## G. The compatibility audit, against the method that is known to work

The reference project,
`codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh` (v1.60), boots
Arch on this exact board. Its notes record what it took. Comparing them with
what this repository builds gives three findings, in order of how much they
matter:

### G1. The published image is not bootable, by construction

The image CI produces has, in p1, a **4 MiB synthetic payload**: `dd` from
`/dev/zero` with the arm64 `Image` magic at offset 56 and plausible
`text_offset`/`image_size`. Everything about the GPT is real — type GUID,
priority 15, tries 1, successful bit, partition sizes — and the root partition
is a real ext4 filesystem. But:

* there is no kernel in it, so there is nothing to run;
* there is no vboot signature, so depthcharge would refuse p1 even if there
  were;
* the synthetic bytes are not a FIT, so there is no device tree for the board.

It is published as `usb-image` with a `VALIDATION.md` that says `real=no`, and
the label, the README in the artefact and the workflow all say it is not
bootable. That is honest, and it is still the most important thing to
understand about that artefact: **it demonstrates the pipeline, not a system.**

### G2. A signed repack is mandatory, and the docs did not say so

CI cannot produce a bootable p1: the signing keys are the Chromebook's
(`/usr/share/vboot/devkeys/`). What a real build needs is the stock kernel
partition, repacked:

```
futility vbutil_kernel --repack out.bin --oldblob stock.bin \
    --keyblock kernel.keyblock --signprivate kernel_data_key.vbprivk \
    --config cmdline --flags 0
```

`docs/PHASE9-BUILD.md` used to describe taking the partition with `dd` and
handing the result to the assembler, and the verifier used to accept a bare
arm64 `Image` as a valid p1. Both are now fixed: the doc says plainly that a
`dd` copy is not enough and why, and the verifier refuses a bare `Image` unless
`--allow-unsigned` is given, which exists only for the CI test image. `--flags 0`
matters: the reference project records that `--flags 0x1` froze the board right
after "jumping to kernel".

### G3. The FIT must hold the board's device tree, and ours did not name it

The stock kernel partition on this board is a FIT containing
`mt8189-skywalker-tarkin.dtb` plus overlays (`tarkin-touchscreen`,
`tarkin-kb-cm1406`, `tarkin-kb-cm1406-backlight`, `tarkin-ca-kb-cm1406`,
`tarkin-ca-kb-cm1406-backlight`). Our `.its` described those, but its
configuration listed the images' **descriptions** where node names belong, so
five of the six names resolved to nothing and depthcharge would have skipped the
configuration. Fixed in the generator, and the validator now checks that every
name resolves — a check it did not have, which is why the defect survived phase
9.

Without this, a correctly signed kernel would boot without a device tree: no
display, no keyboard, no eMMC. With it, the payload is at least the shape the
reference project boots.

### G4. What this does not settle

* **The DTB is not in this repository.** `fit-prepare.sh` expects
  `dtbs/mt8189-skywalker-tarkin.dtb`; the MT8189 device tree is still pending
  upstream (the series that adds Tarkin was posted 2026-11-28, tested on a
  CM1405, and a reviewer says it does not apply). The `.itb` is therefore not
  built by CI, and `mkimage` is skipped with a message rather than faked.
* **The ChromeOS kernel version.** The reference project booted a 6.6.147
  ChromeOS kernel. The image our own rootfs targets (Alpine 3.22, modules built
  for whatever kernel the stock blob carries) must match the module vermagic or
  the system boots without modules — no Wi-Fi, no display driver, no sound. The
  reference project added a check for exactly this ("ChromeOS now runs kernel
  $kv, but the stick only has modules for ..."). We do not have that check; our
  `check-usb.sh` verifies the module set against the *running* kernel, which is
  the right thing on the board but cannot be run here.
* **Whether the resulting image boots.** Nothing in this document says it does.
  See §A of `docs/PHASE9-BOOT.md` for the procedure, and `docs/HARDWARE_TESTING.md`.

---

---

## H. The run this report refers to

Run **[46398894939](https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/runs/46398894939)**,
commit `569c93c`, all three jobs green:

| Job | Outcome |
| --- | --- |
| offline tests and static checks | success — including "the build suite again, as root" and "no CI job runs the eMMC installer" |
| rootfs (Alpine aarch64) | success |
| FIT and USB image | success — including "record where every input came from" |

Artefacts (30-day retention, run page → Artifacts):

| Name | Size | Contents |
| --- | --- | --- |
| `usb-image` | 139 MiB | `tarkin-usb.img`, `tarkin.its`, `fit-validation.txt`, `image-verification.txt`, `PROVENANCE.txt`, `SHA256SUMS`, `VALIDATION.md`, the test-image README, the installer and its two recovery docs |
| `rootfs` | 129 MiB | `tarkin-rootfs.tar.gz`, its sha256, the Alpine filename and sha256, the apk-tools version |
| `build-logs` / `build-log-rootfs` | 1–5 KiB | the step logs, kept because the job log is not reachable from every environment |

**What was not checked, and cannot be from here:** the artefact blobs. Downloading
them redirects to `productionresultssa18.blob.core.windows.net`, which this
sandbox has no route to — `gh api .../artifacts/<id>/zip` fails with `EOF`. So the
contents listed above are what the workflow *declares* it uploads and what the
green steps above produced, not a listing of the downloaded archive. Downloading
and inspecting the zip is the one remaining check that needs a machine with
GitHub access.

---

## I. The three categories, stated plainly

### A — facts verified, with the check that verified them

| Fact | How it was verified |
| --- | --- |
| the published FIT configuration named five non-existent nodes | generated the `.its` locally and read the `fdt` line |
| that line makes depthcharge skip the configuration | read `src/boot/fit.c`; a configuration without a resolvable `fdt` is skipped |
| the generator now emits `fdt-1` / `fdt-overlay-N`, and all 7 references resolve | `fit-prepare.sh --its` then `--validate`, 7 × `resolves` |
| the validator rejects the old line | a copy of the `.its` with the old line back → `[FAIL] … does NOT exist` |
| the verifier accepted a bare arm64 `Image` in p1 without `--allow-unsigned` | read the script; the branch was gated on `futility`'s absence, not on the flag |
| it now refuses that image and says why | ran it: `[FAIL] p1 holds a bare arm64 Image with no vboot signature` |
| a failed build left a multi-gigabyte image behind | made `mke2fs` fail on purpose: `[-] build failed: removed the partial image` |
| MBR, GPT and the kernel partition are identical between two builds | two builds, `cmp` over the first 71,303,168 bytes: equal |
| the image as a whole is not byte-identical | `cmp -l`: 1398 differing bytes, all inside p2 |
| the image CI publishes is not bootable | it holds a 4 MiB synthetic payload, no vboot signature and no FIT |
| the CI run this report cites is green | run 46399619215, three jobs, success |
| a workflow does not run the installer | `test-structure.sh`, and the `static` job's own step |

### B — verified by test only (the test is the evidence, not the world)

| Statement | Caveat |
| --- | --- |
| the installer refuses `/dev/sda` and accepts `mmcblk` | the sysfs is a fixture; `sgdisk` is a shim |
| an interrupt exits non-zero and says so | loop devices and a fake journal, never a real eMMC write |
| `PARTNROFF=1` is what makes `root=PARTUUID=…` correct | the arithmetic is tested; the firmware's parsing is not |
| the layout matches the image builder's | both read `scripts/lib-tarkin.sh`; the builder test forbids a second copy |
| the `sgdisk` backend writes the ChromeOS attribute bits | the verifier reads them back, and CI used it for real — but on a file, not on a stick |

### C — not verified, and not to be assumed

1. **Nothing has booted.** postmarketOS has never started on a CM1406, with this
   installer or any other. This is the project's central unproven claim and this
   phase did not change it.
2. **`cgpt` has never run.** The preferred backend is in no Ubuntu package; a
   sandbox run used `sgdisk` behind a shim. If `cgpt` mis-handles the attribute
   word, no test here would notice.
3. **The installer has never touched an eMMC.** Every path was exercised against
   files and loop devices.
4. **The MT8189 device tree is not in this tree.** The series that adds Tarkin is
   pending; `mkimage` is skipped rather than faked. The FIT is therefore valid
   *and incomplete* until that DTB exists.
5. **The kernel version is unchecked against the module set.** The reference
   project added exactly this check after being bitten; we have not.
6. **No Alpine package for `crossystem` has been identified**, and the firmware
   flags' behaviour is documented ChromeOS behaviour, not something observed.
7. **The artefact archive was never downloaded.** Blob storage is unreachable
   from the development sandbox; the file list in §H is what the workflow
   declares.

**§D — what is left, in order.** (i) download the `usb-image` artefact on a
machine with GitHub access and confirm the file list and `PROVENANCE.txt` with
your own eyes; (ii) obtain the stock kernel partition from the Chromebook,
repack it with `--flags 0`, and build a real image; (iii) put the pending MT8189
DTB into `dtbs/` and let `mkimage` produce a `.itb`; (iv) add the module/
vermagic check the reference project has; (v) boot it, and only then remove the
sentence "postmarketOS has not been booted on a CM1406" from this document.

---

No byte was written to a Chromebook in the making of this document.
