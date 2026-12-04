# Phase 18 — audit of the phase 17 work

> **Historical document.** This is the phase 18 audit of the phase 17 work,
> carried out against commit `4611a83`. The defects it records are fixed; the
> measurements are kept because they say what was wrong and why it survived.
> For the current state see [`VENDOR-GPU.md`](VENDOR-GPU.md) and
> [`PHASE-18-DEVICE-TEST.md`](PHASE-18-DEVICE-TEST.md).

This is the "correct any defects before proceeding" step, done first and
committed separately so the defect and its fix are visible in one place.

Each of the eight checks in the brief, what was run, and the outcome.

## 1. Vendored sources match their recorded hashes

**Method:** every row of `vendor/mali-reference/PROVENANCE.md` re-hashed, and the
set of files on disk compared with the set of documented files, so a file added
without a hash is caught as well as a hash that drifted.

```
ok src/egl-mali-shim.c      ok src/gles-bench.c      ok src/vdec-dump.sh
ok src/mali-probe.c         ok src/procs-check.c
ok src/gbm-linear-shim.c    ok src/scplog.c
7 files on disk, 7 documented, 0 undocumented, 0 mismatched
```

**Verdict:** pass.

## 2. MIT attribution and licences preserved

`vendor/mali-reference/LICENSES/zoan37-lenovo-slim3-MIT.txt` carries the full MIT
text with `Copyright (c) 2026 zoan37`. Both adapted sources in
`rootfs/usr/local/src/tarkin-vendor-gpu/` name the author and the licence in
their header comment. `PROVENANCE.md` names the commit (`27ba99f3`) and the
upstream project.

**Verdict:** pass.

## 3. No proprietary Mali library committed

`git ls-files | grep -i 'libmali\|\.relr$'` → nothing. The DDK is only ever
referenced as a path on the user's machine. `tests/test-vendor-gpu.sh` enforces
this (`no proprietary library is committed`).

**Verdict:** pass.

## 4. No ChromeOS partition is mounted or modified

`grep 'mount ' rootfs/usr/local/bin/ scripts/hardware/` → no matches. Phase 17's
tool takes `TARKIN_MALI_SO` or a path that is already readable, and refuses when
neither exists. This is stricter than the reference project, which mounts
ROOT-A read-only in a private namespace.

**Verdict:** pass.

## 5. No system Mesa library can be overwritten

`grep 'libEGL\.so|libGLESv2\.so|libgbm\.so'` over `rootfs/`, `scripts/`, `install/`
→ only two hits, both in `tarkin-gpu-check`, and both are `-e` existence tests
for reporting. Nothing writes, copies or symlinks a system graphics library.

**Verdict:** pass.

## 6. The EGL shim never fabricates device paths

Read the source: `find_node()` returns a path only when `access(path, F_OK)`
succeeds, for both `TARKIN_DRM_RENDER` and the `/dev/dri/renderD*` glob, and
`eglQueryDeviceStringEXT` returns `NULL` when nothing was found.
`EGL_EXT_device_drm_render_node` is only advertised when a node exists.

**Verified by execution**, against a fake libEGL: no node → `render: (null)`,
extensions `EGL_EXT_device_drm` only; existing node → the path and both
extensions; `TARKIN_DRM_RENDER` pointing at a nonexistent path → `(null)`.

**Verdict:** pass.

## 7. Diagnostics distinguish software from hardware rendering

The probe fails step 5 when `GL_RENDERER` contains `llvmpipe`, `softpipe` or
`swrast`, and its message says "software renderer: not the vendor stack".
Verified by execution with a fake libmali that returns `llvmpipe`: exit 1.

**Verdict:** pass.

## 8. The video build script uses the right V4L2 Request implementation

`sofus13/libva-v4l2_request` tag **1.3**, tarball SHA-256
`3670a171…dccfe9`, patch SHA-256 `d52cd6a7…0fb4d`, both compared before use.
This is the same implementation the reference project builds and the same one
Omarchy's `libva-v4l2_request-avd` is derived from — not a substitute.

**Verdict:** pass.

## 9. No unsupported capability reported as functional

The GPU document, the README status row and the video document were read for
claims of working hardware. Every hardware result is attributed to a reference
project, and our own state is "untested". `tests/test-vendor-gpu.sh` checks the
documents keep the honest framing.

---

## Defects found, and fixed in this phase

Two real defects, both in the GPU probe, both found by running it rather than
reading it.

### D1 — a green exit code over an untested scanout path

With a vendor GPU that renders but with **no DRM card**, the probe printed
`PASS` for steps 1–6, `SKIPPED` for 7 and `ABSENT` for 8, and then **exited 0**.
A caller — including the physical test scripts this phase adds — would read
exit 0 as "the accelerated path works", when the scanout path that a compositor
needs had not been tested at all.

**Fix:** the exit code is now a small contract, not a boolean:

| code | meaning |
|---|---|
| 0 | vendor GPU rendered **and** dma-buf verified |
| 1 | a step failed (including: the renderer was software) |
| 2 | libmali absent; nothing was attempted |
| 3 | rendered, but there was no DRM card, so scanout is **unverified** |
| 4 | rendered and dma-buf fine, but the driver offers no device/GBM platform |
| 77 | no `/dev/mali0`; nothing to test |

`--json` carries `"exit"` and `"meaning"` alongside the steps so a script does
not have to map numbers back to prose.

### D2 — the probe could test Mesa and call it libmali

The probe was linked with `-lEGL`. On a machine with Mesa installed — which our
rootfs has — the dynamic loader resolves `libEGL.so` from the system, so **every
EGL call would go to Mesa**, not to the dlopen'd libmali. It also made exit code
2 ("libmali absent") unreachable: on such a machine `libEGL` always exists.

This was not visible in the phase 17 fixtures because they had no system Mesa to
resolve, which is exactly why it survived. It is the most dangerous kind of bug
here: the tool would have printed a perfectly healthy EGL/GLES report from the
wrong driver, on the one machine the whole test depends on.

**Fix:** the probe now has **no link-time dependency on EGL or GLES**. It
`dlopen`s libmali and resolves all 27 entry points explicitly from that handle
with `dlsym`, falling back to libmali's own `eglGetProcAddress` for the two
extension functions. `bind_mali()` refuses with `FAILED` if the symbols do not
resolve. Verified: `ldd` shows no `libEGL`; with Mesa present and no libmali the
probe reports `ABSENT` and exits 2; with libmali present it runs all eight steps.

Both fixes were confirmed by rebuilding the probe and running it against four
fixtures: no KBase (77), no libmali (2), a fake libmali with a software renderer
(1), and a fake libmali with a Mali renderer and no DRM card (3).
