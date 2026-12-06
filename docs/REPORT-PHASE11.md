# Report — phase 11: the boot chain, checked instead of asserted

> **Historical document.** This records what was decided and built during
> phase 11. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


Phase 11 had one job: find out what the firmware on this board actually loads,
and make the pipeline refuse to produce anything else.

It found that phases 9 and 10 were building an image around a payload the
firmware would never have touched, and that the project's own tests could not
tell. Everything below follows from that.

---

## A. The defect

`assemble-usb-image.sh` accepted any file as `--kernel` and wrote it into p1.
CI, having no real kernel, supplied 4 MiB of zeros with the bytes `ARMd` at
offset 56 — the arm64 `Image` magic — and published the result as `usb-image`.

That payload is not a ChromeOS kernel partition. Depthcharge verifies the
keyblock first; with no keyblock there is nothing to verify, so the partition is
rejected before the magic is ever read. The image could not boot, and the magic
is precisely what made it look as though it could.

The failure was not "CI cannot build a kernel". That is true and unavoidable.
The failure was that the pipeline had no notion of what a kernel partition *is*,
so it could not refuse the wrong thing.

## B. What a kernel partition is

Established from the reference project's own scripts and notes, and from the
vboot source, then checked against vboot's published test data:

```
keyblock  "CHROMEOS" v2.1, signed by the kernel subkey; carries the data key
preamble  v2.2, signed by the data key; carries the body signature and flags
body      kernel blob, signed by the data key; a FIT holding the kernel Image,
          mt8189-skywalker-tarkin.dtb and the five CM1406 overlays
```

The reference project does not build this from scratch. It **repacks** the stock
partition:

```
futility vbutil_kernel --repack out.bin --oldblob stock.bin \
    --keyblock /usr/share/vboot/devkeys/kernel.keyblock \
    --signprivate /usr/share/vboot/devkeys/kernel_data_key.vbprivk \
    --config cmdline --flags 0
```

`--flags 0` is not a preference. The notes record that `--flags 0x1` froze the
board silently right after *"jumping to kernel"*.

## C. The verifier

`scripts/vboot/vboot_blob.py` parses and verifies the three structures;
`scripts/vboot/vboot_kernel.py` is the CLI over it (`verify`, `inspect`, `pack`,
`selftest`).

Its correctness is anchored on `tests/futility/data/kernel_part.bin` — a real
signed partition shipped by vboot itself — not on the format documentation.
**Four field offsets in the first version were wrong**, and the real fixture is
what found them: `data_size` is bytes from the block start, offsets are relative
to their own struct, the preamble signature starts at +8, and the packed key is
`{arrsize, n0inv, n[], rr[]}` in little-endian limbs. A verifier validated
against its own author's understanding would have agreed with itself forever.

## D. Where the verifier is now enforced

| Entry point | What it does |
| --- | --- |
| `assemble-usb-image.sh` | verifies the input blob **before** the image exists, then verifies p1 again by reading the image back. A bare arm64 `Image` is refused outright. `--allow-unsigned` exists for local experiments only, prints `[warn] test image only`, and CI never passes it. |
| `install-emmc.sh` | verifies p1 before copying anything; there is no override. The command line is read back with whichever tool did the verifying, so the `PARTNROFF=1` check no longer depends on futility being installed. |
| CI | no verified blob, no image. A supplied blob is verified first and a failure stops the job. |

## E. Three defects the verification exposed

These were latent, not introduced by phase 11. Each was found by running the
installer against a real signed partition for the first time.

1. **`local b` at top level** in the `sgdisk` branch of `install-emmc.sh`. Bash
   rejects it with `local: can only be used in a function`, which aborted every
   install through that backend — after the partition table had been written.
   The runtime suite had been *skipping* that branch, so it never fired.
2. **A symlinked `/dev/mmcblk0`** produces partition nodes named after the real
   device (`/dev/loop0p1`, not `/dev/mmcblk0p1`). The installer died after the
   point of no return. It now resolves the link, runs `partx -u` on the real
   device, and prints a `[note] … resolves to … (same bytes)` line.
3. **The runtime suite's own fixture was an unsigned blob** — `ARMd` at offset
   56 and nothing else. The new gate correctly refused it. The fixture now
   builds a genuinely signed partition with a throwaway key and a rootfs with
   one hand-built aarch64 module, so the suite proves a real install rather than
   a series of refusals.

## F. What the tests show

`tests/run-all.sh`: **19 suites, all passing.** `test-phase11-vboot.sh` alone is
20 tests, 18 of which assert a refusal. `test-phase9-build.sh` 47 (2 skipped),
`test-phase9-emmc.sh` 31, `test-phase10-emmc-runtime.sh` 7 as root with the
`sgdisk` shim.

## G. What is still not true

* **Nothing has booted.** `postmarketOS has not been booted on a CM1406` remains
  literally true at the end of this phase, and no off-device test can change it.
* **The board's signing key cannot be obtained here.** Every signature this
  repository makes is with throwaway keys or vboot's published test devkeys.
  They prove the *format* is handled correctly, nothing about a given device.
* **The trust relationship is unverifiable off-device.** Even a perfectly signed
  blob may be refused, because whether the firmware trusts the signing subkey
  is a property of the GBB on the machine. Every check here can pass and the
  board can still say no.
* **The bootable blob is a repack of the stock ~14 MB FIT.** Neither the stock
  blob nor the MT8189 DTB is in this tree, so the pipeline can carry and verify
  a blob; it cannot make one.
* **The installer has not run on the board**, the `cgpt` backend is untested,
  and `crossystem`'s Alpine provenance is unknown.
* The FIT description is validated; `mkimage` is **skipped**, not faked, because
  the DTB is absent.

## H. The three categories

**A — verified by test or by a real tool run, reproducible here:** the vboot
format (against vboot's own signed fixture); 18 refusals, each with a negative
test; the order of checks in both entry points; p1 re-verified from the
finished image; the three defects above, each fixed with a test that fails
without the fix; 19/19 suites.

**B — evidence that is test-only, or the result of reading someone else's
findings:** that the repack method boots *this board* (the reference project
booted an Arch install on a CM1406 with it — that is their evidence, not ours);
that `--flags 0x1` freezes it; that the stock blob carries the Tarkin DTB and
five overlays; the partition numbering.

**C — unverified claims, stated so they can be attacked:** that a blob signed
with the board's devkeys is accepted by depthcharge in developer mode; that the
installer completes on the board; that the resulting system reaches a shell.

## I. The commitment

CI publishes the rootfs, the FIT description and its validation, and the boot
chain tools. It publishes an image **only** when a verified kernel partition is
supplied. There is no synthetic-payload image any more, because with no way to
obtain the board's key, a fabricated p1 can never be correct, and publishing it
would only produce an unbootable stick that looked finished.

For the same reason there is no `usb-image` artefact in a normal run. That is
the honest shape of what can be built without a CM1406 in the room.
