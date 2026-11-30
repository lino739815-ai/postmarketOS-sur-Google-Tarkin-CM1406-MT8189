# Report — phase 10: the installer under audit, and what a test can prove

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
* **The stage-9 checklist is not a boot test.** Nothing in this document moves
  the project's central claim: postmarketOS has not been booted on a CM1406.

No byte was written to a Chromebook in the making of this document.
