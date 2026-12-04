# The experimental vendor-Mali path

This is the second of our three graphics stacks, and the only one that can put a
renderer on the screen **today** on the kernel this project boots.

| Stack | Where it lives | Status |
|---|---|---|
| **System Mesa (llvmpipe)** | the Alpine packages, untouched | works; software |
| **Vendor Mali (this page)** | `/usr/local/lib/tarkin-vendor-gpu` | experimental; needs a physical test |
| **Mainline Panfrost** | `kernel/mainline/`, experimental kernel | nothing to test yet, no kernel boots |

The three never share a directory and installing one never changes another. That
is a test requirement, not a convention — `tests/test-vendor-gpu.sh` fails if a
system `libEGL`/`libGLESv2`/`libgbm` is ever written.

---

## 1. Why this path exists at all

Phase 15 and 16 concluded that GPU acceleration was out of reach, because Mesa
needs a DRM render node and KBase does not provide one. The conclusion was
correct **for Mesa** and wrong as a statement about the GPU. `libmali` — ARM's
vendor userspace for KBase — does not need a render node. It talks to
`/dev/mali0` and renders. Two reference projects do exactly that on MT8189:

- `codebutnotnerd/…CM1406…` on **this board**, Hyprland on the Mali;
- `zoan37/…lenovo-slim3…` on a Lenovo MT8189, with the sources in readable form.

Full audit, file by file, in `docs/REFERENCE-PROJECT-AUDIT.md`.

## 2. What is and is not true about the render node

This distinction cost a phase, so it gets its own section.

| Claim | True? |
|---|---|
| KBase creates `/dev/mali0` | **yes**, if the kernel has the driver |
| A DRM render node exists on KBase | **no** — KBase is not a DRM driver |
| Upstream `mediatek-drm` makes a render node | **no** — its `driver_features` is `DRIVER_MODESET \| DRIVER_GEM \| DRIVER_ATOMIC`, with no `DRIVER_RENDER` |
| The reference shim *reports* `/dev/dri/renderD128` | **yes** — it returns that string when asked |
| That string is a node the kernel created | **no** |

The reference project's result list puts `/dev/dri/renderD128` beside
`/dev/mali0` as though both were kernel facts. Its own notes then say buffers
come from Mesa's `kms_swrast` under `GBM_ALWAYS_SOFTWARE=1`, which is only
possible **because** there is no render-capable DRM driver in the path. The
allocation is software; the rendering into those buffers is the Mali.

Whether the *ChromeOS* 6.6 kernel's out-of-tree `mediatek-drm` sets
`DRIVER_RENDER` is not verifiable from this repository — the ChromeOS kernel
source is not reachable from the build sandbox. It is one command on the machine,
and `tarkin-gpu-mali status` performs it and reports a node as present only when
the file is really there.

**Our shim does not repeat the original's choice.** It answers
`EGL_DRM_RENDER_NODE_FILE_EXT` from the filesystem: `TARKIN_DRM_RENDER` if it
exists, else the first real `/dev/dri/renderD*`, else `NULL`. A compositor that
can work without one (wlroots can — it allocates through GBM) carries on; one
that cannot fails for the right reason instead of chasing a path that was never
there.

## 3. The pieces

| Piece | Path | Licence |
|---|---|---|
| Shim source | `rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-egl-shim.c` | MIT, adapted from zoan37 |
| Probe source | `rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-gpu-probe.c` | MIT, adapted from zoan37 |
| Originals, verbatim | `vendor/mali-reference/src/` | MIT, hashes in `PROVENANCE.md` |
| Tool | `rootfs/usr/local/bin/tarkin-gpu-mali` | this project |
| Built objects | `/usr/local/lib/tarkin-vendor-gpu/{lib,bin}` | — |
| The DDK itself | **never in this repository** | proprietary |

### The EGL shim

`libmali` offers only the EGL default display: no `EXT_platform_device`, no
`KHR_platform_gbm`, no enumeration. wlroots' Aquamarine asks for one of those
before it will start. The shim adds them, hands back the default display for any
platform request, denies nothing it is asked, and — in the constructor, inside
the compositor process only — clears `LD_PRELOAD` and `LD_LIBRARY_PATH` so the
programs the compositor starts use the system Mesa.

### The probe

Eight steps, each reported `PASS` / `FAILED` / `ABSENT` / `SKIPPED`, never folded
together:

```
 1  kbase device (/dev/mali0)      ABSENT  -> exit 77, nothing to test
 2  drm render node                PRESENT/ABSENT (a fact, not a verdict)
 3  vendor library (libmali)       ABSENT  -> exit 2
 4  egl initialise
 5  gles context + renderer        FAILED if the renderer is llvmpipe
 6  framebuffer read-back
 7  dma-buf render target          1920x1200 dumb buffer, PRIME, EGLImage
 8  compositor EGL platform        is a wlroots compositor able to start
```

Step 5 is where a half-installed stack shows itself: if `GL_RENDERER` contains
`llvmpipe` or `swrast`, the vendor library is not in use and the step says
`FAILED` rather than printing a green renderer string from the wrong library.

## 4. The `DT_RELR` adjustment, and why we do not do it

The reference installers patch `libmali.so` with LIEF, adding a
`GLIBC_ABI_DT_RELR` version requirement under `libc.so.6`. The reason is exact:

- ChromeOS builds its own glibc with RELR relocations but without the
  `GLIBC_ABI_DT_RELR` version *need*;
- upstream glibc ≥ 2.36 checks for that need and refuses such a library;
- Arch's glibc is upstream glibc, so the library fails to load, and the patch
  appends the missing requirement with the hash Arch records.

**None of that applies to musl.** musl has no symbol versioning, so there is no
check to fail. Two consequences:

1. We do not patch the library. Apart from being unnecessary, a patched binary is
   a modified proprietary artifact, and this project does not redistribute or
   silently modify those.
2. **The documented failure mode cannot be the reason libmali fails here.** If it
   fails on Alpine it fails for some other reason — a `libc++` ABI difference, a
   missing symbol, an `rpath` — and the probe will show which. Guessing would
   have produced a confident wrong answer, which is the exact mistake phase 15
   made about the firmware.

Neither reference project has run this on musl. That remains the biggest open
question in this document.

## 5. Using it

```sh
apk add gcc musl-dev libdrm-dev mesa-dev     # to build the two objects
tarkin-gpu-mali install                      # builds into the vendor prefix
```
`install` will **not** copy a proprietary library from a location you did not
name. Supply one of:

```sh
TARKIN_MALI_SO=/path/to/libmali.so.0.54.1 tarkin-gpu-mali install
# or place it yourself:
#   /usr/local/lib/tarkin-vendor-gpu/mali/libmali.so.0.54.1
```

The usual source is the machine's own ChromeOS partition, mounted read-only —
the same method both reference projects use. **This project never mounts a
ChromeOS partition itself and never writes to one.** If it is not already
mounted and readable, that is where this path stops, and the message says so.

Then:

```sh
tarkin-gpu-mali status           # kernel + stack, separately
tarkin-gpu-mali probe            # the eight steps
tarkin-gpu-mali renderer         # one line: which EGL renderer libmali gives
eval "$(tarkin-gpu-mali session labwc)"
labwc
```

`session` **prints** an environment; it never exports into your shell by itself.
That is deliberate: a compositor started from here must be the only process that
sees the vendor stack.

Undo:

```sh
tarkin-gpu-mali remove           # deletes the vendor prefix, nothing else
```

## 6. The desktop question, answered honestly

| Question | Answer |
|---|---|
| Does a compositor render on the Mali? | **On the reference projects, yes.** On ours: **untested**; the two things that decide it are whether `libmali` loads on musl and whether the compositor accepts the shim. |
| Can **labwc** use it? | labwc is wlroots, so it needs exactly what the shim provides. **Untested here.** There is one extra risk the references do not have: labwc uses `wlr_scene` with its own buffer allocation, and their working configuration forced `GBM_ALWAYS_SOFTWARE=1`. If labwc's allocation path differs, it may not find a usable buffer. |
| Can **foot** use it? | No — foot is a client, and the shim clears `LD_PRELOAD` for children on purpose. Clients render through Mesa (llvmpipe) unless launched separately with Zink, which is what the reference project's `gpuapp` does, and which we do **not** ship. |
| Can **Firefox** use it? | Not out of the box. The reference measured Firefox on the GPU **through Zink on libmali's Vulkan** with a per-program launcher and ARM's `vulkan-wsi-layer` rebuilt in place. We ship none of that. Firefox therefore stays on the CPU here, and this document will not pretend otherwise. |
| Is the desktop "GPU accelerated"? | If the compositor runs on the Mali, the *compositor* is. Applications are not. Both reference projects say the same thing in their own docs; the README summary is the part that overstates it. |

The rule this project applies: **a successful EGL test is not an accelerated
desktop**. The probe can pass all eight steps and the desktop can still be
llvmpipe for every program you run, which is precisely the state both reference
projects are in by default.

## 7. Risks

- **`libmali` is a proprietary binary.** Never committed, never patched, never
  redistributed. `tests/test-vendor-gpu.sh` fails if one appears in the tree.
- **An unverified libc.** All reference results are glibc. musl is untested for
  this library.
- **A vendor driver is a black box.** It can regress on a kernel or firmware
  change with no source to read, and the kernel side (KBase) is also vendor.
- **`GBM_ALWAYS_SOFTWARE=1` looks like a contradiction.** It is not: it selects
  the *allocator*, not the renderer. Removing it removes the buffers.
- Nothing here touches KBase's firmware, the ChromeOS partition, or the boot
  path.
