# Phase 18 — closing report

> **Historical document.** This records what was built and measured during phase
> 18, against commits `7a2b8d6`–`495395f`, and the state of the physical
> validation as it stood on 2026-11-29: **not started, because it needs the
> machine.** It is kept because the audit and the test numbers are worth reading,
> but it is **not** the current state of the project. The living documents are
> [`PHASE-18-DEVICE-TEST.md`](PHASE-18-DEVICE-TEST.md) — the guide that is still
> to be executed — [`VENDOR-GPU.md`](VENDOR-GPU.md) and
> [`HARDWARE-VIDEO-DECODING.md`](HARDWARE-VIDEO-DECODING.md).

**Runtime integration and physical validation preparation.**
2026-11-29. Branch `arena/928e7073-postmarketos-sur-google-tarkin`, base `8c569e16`.

The honest one-line summary: **everything that can be built, integrated and
tested without the machine has been, and nothing has been declared working on
the machine.** No GPU acceleration is claimed. No hardware video decode is
claimed. The eight things to check on the CM1406 are in
`docs/PHASE-18-DEVICE-TEST.md`.

---

## 1. What this phase was asked to do, and where each part stands

| Part | Asked | State |
|---|---|---|
| 1 | audit phase 17, fix defects first | **done** — `docs/PHASE18-AUDIT.md`, two defects found and fixed |
| 2 | GPU tooling in the rootfs, plus a diagnostic report | **done** — `tarkin-gpu-report`, `tarkin-device-test gpu` |
| 3 | reproducible musl VA-API build | **done as far as this host allows** — see §5, the musl question is open and stated |
| 4 | the three device scripts | **done** — `scripts/device/`, JSON + text |
| 5 | USB integration, opt-in only | **done** — tools ship in `rootfs/`, experimental packages behind a flag |
| 6 | automated tests | **done** — 25 tests, nothing simulates a hardware success |
| 7 | the guide for the tester | **done** — `docs/PHASE-18-DEVICE-TEST.md` |
| 8 | full suite, CI, this report | **this document** |

## 2. What changed

Four commits, 16 files, +3066/−59:

```
495395f  feat(phase18): the physical test guide, and the musl question stated plainly
a70edbc  feat(gpu): a GPU report command, and three device scripts for the physical test
813a071  docs: label the phase 18 audit as a historical record
7a2b8d6  fix(gpu): the probe could test Mesa and call it libmali, and could exit 0
             over an untested scanout path
```

New, and what each is for:

| File | Purpose |
|---|---|
| `scripts/device/test-gpu-runtime.sh` | eight separate GPU questions, JSON + text, exit 0/1/2/3/4/77 |
| `scripts/device/test-video-runtime.sh` | seven separate video questions, decode test with `--decode FILE` |
| `scripts/device/collect-phase18-report.sh` | one directory, 12 files, with `SHA256SUMS` and a `PRIVACY.txt` |
| `rootfs/usr/local/libexec/tarkin/device/*.sh` | byte-identical copies, because only `rootfs/` reaches the stick |
| `rootfs/usr/local/bin/tarkin-device-test` | `gpu` / `video` / `report` front door |
| `rootfs/usr/local/bin/tarkin-gpu-report` | the summary verdict, `--json`, `--out` |
| `docs/PHASE-18-DEVICE-TEST.md` | the guide |
| `docs/PHASE18-AUDIT.md` | the audit |

Modified: `tarkin-gpu-probe.c` (eight steps, no link-time EGL), `build-libva-mtk.sh`,
`packages/manifest.sh` (`gcc`, `musl-dev`, `libdrm-dev` added to the experimental
set only), `PROVENANCE.md`, `tests/run-all.sh`, `tests/test-phase18.sh`.

## 3. The audit (part 1) found two real defects

Both were in code from phase 17, and both would have produced a wrong answer on
the machine rather than an error:

- **D1 — the probe could pass on Mesa.** It resolved `libEGL`/`libGLESv2` by
  soname, so on a system without libmali it could load Mesa, render through
  **llvmpipe**, and report success. It now resolves the vendor library by an
  explicit path first and rejects `llvmpipe`/`softpipe`/`swrast` as a renderer.
- **D2 — exit 0 conflated "rendered" with "usable".** A successful offscreen
  render with no DRM card to scan out to was reported as success. Exit codes are
  now 0 verified / 1 step failed / 2 no library / 3 rendered but scanout
  unverified / 4 needs the shim / 77 no `/dev/mali0`.

Everything else the audit checked passed: vendored hashes, MIT attribution, no
proprietary libraries in the tree, no partition access, no system Mesa paths, the
shim never fabricates a path in *our* copy, and the MediaTek V4L2 Request
implementation is the right one.

## 4. Tests

```
tests/run-all.sh      28 suites, 509 passed, 0 failed, 6 skipped
tests/test-phase18.sh 25 tests,  24 passed, 0 failed, 1 skipped
tests/test-static-lint.sh  3 passes over 101 files, clean
```

The six skips are all "this host cannot do it": no EGL/libdrm headers to compile
the probe, no Alpine/Docker to build a rootfs, no ARM64 machine. They are
**skipped**, never passed, and one of them is the real-probe compile test —
the probe's *behaviour* is tested against a fake prefix and a fake library, but
its compilation against real EGL headers has not been exercised here.

The tests deliberately cover the failure directions: missing Mali libraries,
missing `/dev/mali0`, a software renderer, missing V4L2 nodes, a VA-API driver
that will not load, JSON validity, and leftover temp files after an interrupted
run. **No test fakes a hardware success.** The fixtures that do simulate a GPU
use `TARKIN_FAKE_KBASE`, which is documented in the tool as test-only and which
still cannot produce a HARDWARE verdict without a real library to `dlopen`.

## 5. The musl question (part 3) — open, and why

The reference project proved hardware VP9 and H.264 decoding on this SoC, bit-
exact, on the ChromeOS kernel. Both reference projects are **glibc**. This rootfs
is **musl**. Three things could break: libva's driver ABI version, the 1040-line
patch compiling at all, and the detiler's NEON code (compiler, not libc).

I could not answer it here: this host has no libva headers and no network route
to Alpine, so the driver cannot be built or even configured. **I did not switch
the rootfs to glibc**, and I will not — that trades a validated base for an
unvalidated one to make a single driver build. Instead:

- `build-libva-mtk.sh --check` reports the libc and the installed libva version,
  and exits 2 if a prerequisite is missing.
- `build-libva-mtk.sh --explain` writes out the question above in full.
- The guide asks the tester for **the compiler error**, which is the answer.

So part 3 is complete as build tooling — pinned revisions, hash-checked patch,
preflight, isolated install path, `--test` — and **unverified for musl**, which
is what the task asked to be reported rather than papered over.

## 6. What is not claimed, and why

| Not claimed | Why |
|---|---|
| GPU acceleration | never run on the hardware; the probe has not been compiled against real EGL headers here |
| the desktop is GPU accelerated | requires part C5 on the machine, and even then only for the compositor |
| hardware video decoding | requires a real decode on the machine (part D5) |
| a render node exists | upstream mediatek-drm sets no `DRIVER_RENDER`; part A3 settles it |
| libmali works on musl | untested, §5 |

`docs/PHASE-18-DEVICE-TEST.md` part A is the important one: it is **read-only on
stock ChromeOS** and answers three of these questions with no stick at all.

## 7. Risks, in the order I would worry about them

1. **The tester's ChromeOS does not expose a readable `libmali`.** Then part C
   cannot proceed without the library being supplied on the stick. This is a
   licensing decision, not something to improvise, so the guide says to stop.
2. **`/dev/mali0` is absent** from our kernel. Then both GPU paths end at step 1
   and the answer is a kernel-side one.
3. **No network on the stick.** Parts C and D both need `apk add`. The installer
   can bake the packages in with `--experimental-gpu`, but then the *image* is
   non-default, which is a choice for the person building it.
4. **The patch is not on the stick.** It is pinned by SHA-256 and deliberately not
   vendored; part D3 stops without it.

## 8. The next action is physical, not code

Give the tester `docs/PHASE-18-DEVICE-TEST.md`. The six answers in its last
section decide what Phase 19 is: if A1 shows the decoder node and A3 shows no
render node, the video path is a userspace problem and the GPU path is a kernel
one, which is roughly what the source reading predicted. If they show something
else, the source reading was wrong and that matters more than any amount of
further integration.
