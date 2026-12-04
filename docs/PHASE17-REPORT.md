# Phase 17 — the reference projects, and the two corrections they force

> **Historical document.** This records what was decided, measured and built
> during phase 17, against commits `487cdee`–`1d890f1`. It is kept because the
> audit and the measurements are worth reading, but it is **not** the current
> state of the project. The living documents are
> [`VENDOR-GPU.md`](VENDOR-GPU.md),
> [`REFERENCE-PROJECT-AUDIT.md`](REFERENCE-PROJECT-AUDIT.md),
> [`REFERENCE-PROJECT-COMPARISON.md`](REFERENCE-PROJECT-COMPARISON.md) and
> [`HARDWARE-VIDEO-DECODING.md`](HARDWARE-VIDEO-DECODING.md).

Four commits. 44 files, +4493 / −182. Five findings changed the plan; the rest
is the work that follows from them.

---

## 1. Reference files inspected

Both repositories cloned and read at source level, every file accounted for in
[`REFERENCE-PROJECT-AUDIT.md`](REFERENCE-PROJECT-AUDIT.md) (R1 = 84 files, R2 =
229 files). The ones that mattered:

**`codebutnotnerd/…CM1406…` (R1: Arch, this board, MIT)**
`R1:install-hyprland.sh` (1859 lines — the whole Mali path in one script),
`R1:install-gpuapp.sh` (784, Zink launcher), `R1:install-niri.sh`,
`rootfs/usr/local/bin/tarkin-gpu-check`, `R1:scripts/lib-chromeos.sh`,
`docs/REFERENCE.md`, `CHANGELOG.md`.

**`zoan37/…lenovo-slim3…` (R2: Omarchy, MT8189 Lenovo, MIT, 27ba99f3)**
`R2:bringup/egl-mali-shim.c`, `R2:bringup/mali-probe.c`,
`R2:bringup/gbm-linear-shim.c`, `R2:bringup/scplog.c`,
`R2:bringup/vdec-dump.sh`, `R2:port/quigon/patches/libva-v4l2-request-mtk-mm21.patch`
(1040 lines), `R2:scripts/build-libva-v4l2-request.sh`,
`R2:scripts/patch-cros-relr.py`, `R2:notes/gpu-20261008.md`,
`R2:notes/video-decode-20261009.md`.

Note on B: R1 does not *have* the shim as a file — it embeds an earlier copy of
R2's inside its installer as a heredoc. We took the source from R2 and the
on-hardware results from R1, and the audit says so rather than blurring it.

## 2. Reusable code identified

| Reused | As |
|---|---|
| EGL device-shim technique | `rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-egl-shim.c`, **changed** (see §4) |
| DMA-BUF probe design | `…/tarkin-gpu-probe.c`, restructured into 8 reported steps |
| `GBM_ALWAYS_SOFTWARE=1` allocation | the documented session environment |
| MM21 patch + `libva-v4l2_request` 1.3 | `scripts/hardware/build-libva-mtk.sh`, hash-pinned |
| SCP log + decoder register dump | `vendor/mali-reference/src/{scplog.c,vdec-dump.sh}` |
| Clearing `LD_PRELOAD` in the constructor | kept verbatim in the shim |

Originals vendored verbatim under `vendor/mali-reference/` with `PROVENANCE.md`
(commit, SHA-256 per file) and the MIT text. A test fails if a hash drifts.

## 3. Licence compatibility

MIT ↔ this repository: compatible, notice kept, licence text vendored.
`libmali.so` is **proprietary** and is never committed, patched or redistributed
— a test enforces the first of those. `libva-v4l2_request` and
`vulkan-wsi-layer` are MIT and built out of tree. No device tree from R2 is
used: it is a different machine.

## 4. Five findings

### 4.1 The render node in the reference result list is fabricated

`notes/gpu-20261008.md` and `egl-mali-shim.c` show the shim returning
`"/dev/dri/renderD128"` as `EGL_DRM_RENDER_NODE_FILE_EXT` **whether or not the
node exists**, and the same notes say buffers are allocated by Mesa's
`kms_swrast` under `GBM_ALWAYS_SOFTWARE=1`. The GPU work is real; that one line
was a string, not a kernel fact, and it is the reason phase 15's "no render
node" and the reference's "/dev/dri/renderD128 works" looked irreconcilable.

**Our shim answers from the filesystem**: env override if it exists, else the
first real `/dev/dri/renderD*`, else `NULL`, and it only advertises
`EGL_EXT_device_drm_render_node` when one is there. Verified against a fake
libEGL in three cases: no node → `NULL`; real node → the path; path that does
not exist → `NULL`.

### 4.2 The DT_RELR adjustment does not apply to us

It is a glibc symbol-versioning fix (`GLIBC_ABI_DT_RELR` need added to
`libc.so.6`). musl has no version needs, so the documented failure cannot happen
here — **and therefore cannot be the explanation if libmali fails**. We do not
patch the binary: unnecessary, and it would be a modified proprietary artifact.

### 4.3 There are two GPU paths, not one chain

Phase 15 modelled Mesa only, which made acceleration look unreachable. The
vendor path bypasses the render node entirely. `docs/GPU-ACCELERATION.md` now
has both columns, and the README status row no longer says "not possible".

### 4.4 R1 has no video decoding; R2 has it working and bit-exact

`grep -rIn 'v4l2|V4L2|ffmpeg|gstreamer|vaapi|hwdec|vcodec|scp'` over the whole of
R1: **zero matches**. R2's `notes/video-decode-20261009.md` has the decoder
working through a patched `libva-v4l2_request`, on the **ChromeOS kernel we
already boot**, verified `framemd5`-bit-exact on 600 frames of VP9 and of H.264
with B-pyramids, and 1.97 cores → 0.49 cores in Chrome.

### 4.5 Phase 16's video document had a false negative in it

It said "VA-API: no driver exists for mtk-vcodec". That table is rewritten;
§6 now leads with the driver that works, the six hunks that make it work, and the
honest limits R2 records (HEVC trips the SCP watchdog and wedges the decoder;
VP9 profile 0 only; no AV1).

## 5. GPU tests reproduced

**None on hardware** — there is no CM1406 here, and this report will not pretend
otherwise. What is reproduced is the *mechanism*, offline:

| Step | State |
|---|---|
| 1 KBase detection | tool reports presence/absence; `ABSENT` here, exit 77 |
| 2 DRM render node | reported as a fact, separately, never inferred |
| 3 vendor library loads | `ABSENT` here, exit 2 — a skip, not a failure |
| 4 EGL init | needs hardware |
| 5 GLES renderer | probe **fails the step** if `GL_RENDERER` is llvmpipe |
| 6 framebuffer read-back | needs hardware |
| 7 DMA-BUF render target | needs hardware |
| 8 compositor platform | the shim's answer, tested against a fake libEGL |

## 6–8. The three questions that must not be answered optimistically

| | Answer |
|---|---|
| **Does EGL work in postmarketOS?** | **Unknown.** It works on glibc for both reference projects. musl is untested by anyone, and the one documented failure mode does not apply — which is encouraging and is not evidence. `tarkin-gpu-mali probe` answers it in eight steps on the machine. |
| **Does DMA-BUF work?** | **Unknown here.** It is a kernel ABI (dumb buffer → PRIME → `EGLImage`) and it works on the reference hardware, 300/300 frames. Our probe tests exactly that in step 7. |
| **Can labwc/wlroots use the GPU?** | **Unknown, and less likely than for Hyprland.** wlroots needs the same `EXT_platform_device`/GBM affordances the shim supplies, and the references force `GBM_ALWAYS_SOFTWARE=1` for allocation. labwc's `wlr_scene` allocation path was not exercised by either project. |
| **Can Firefox use the GPU?** | **No, not with what we ship.** The reference measured it **through Zink on libmali's Vulkan**, with ARM's `vulkan-wsi-layer` rebuilt on the device and a per-program launcher. We ship none of that. |
| **Is hardware video decoding available?** | **Yes on the ChromeOS kernel — not yet built by us.** The kernel half is already in the kernel we boot (§4.4); the userspace half now has a hash-pinned build script and a test that prints *and qualifies* what the driver claims. |

## 9. What was implemented

- `docs/REFERENCE-PROJECT-AUDIT.md` — both projects, file by file, with reuse
  verdicts, licences, and whether each was tested on a CM1406.
- `docs/REFERENCE-PROJECT-COMPARISON.md` — the component table (Part 5).
- `docs/VENDOR-GPU.md` — the experimental stack: what it needs, what it cannot
  do, how to undo it, and the Desktop/Firefox table.
- `rootfs/usr/local/bin/tarkin-gpu-mali` — `status`, `probe`, `renderer`,
  `install`, `remove`, `session`. Never copies an unnamed library, never mounts a
  ChromeOS partition, `remove` touches only its own prefix.
- `rootfs/usr/local/src/tarkin-vendor-gpu/` — the shim and the probe, adapted.
- `scripts/hardware/build-libva-mtk.sh` — the video driver recipe, hash-pinned.
- `vendor/mali-reference/` — verbatim sources, MIT text, pinned hashes.
- `tests/test-vendor-gpu.sh` — 16 tests.

**The three graphics stacks stay separate**: system Mesa (untouched),
vendor Mali (`/usr/local/lib/tarkin-vendor-gpu`), mainline panfrost
(`kernel/mainline`). A test fails if a system `libEGL`/`libGLESv2`/`libgbm` is
ever written, and if the vendor prefix is a system Mesa path.

## 10. What remains blocked

1. **A physical test.** Everything above is mechanism without a measurement.
2. **musl.** The one question neither reference answers.
3. **labwc's allocation path.** Untested with this shim by anyone.
4. **The mainline path** — unchanged from phase 16: three series, none merged.
5. **HEVC and AV1** — not in the decoder's data, and HEVC trips the SCP watchdog.

## 11. Commits and CI

| Commit | What |
|---|---|
| `487cdee` | repair a documentation table row phase 16 broke |
| `6364185` | audit both reference projects at the source level |
| `939991f` | the experimental vendor-Mali path, kept apart from Mesa |
| `1d890f1` | the libva build recipe; narrows an over-broad phase 16 test |

`tests/run-all.sh`: **27/27 suites passed** (static-lint run separately: 3
passes over 92 files, clean). `test-vendor-gpu.sh` 16 (1 skipped: no EGL
headers), `test-video.sh` 15, `test-gpu.sh` 16, `test-structure.sh` 30,
`test-phase16.sh` 20, `test-rootfs.sh` 15.

CI: see the run on `1d890f1` — reported in the conversation, with its
`conclusion` read from the API rather than inferred from a green icon.

## 12. The physical test, in order

```sh
# 0. what the kernel actually has — settles the render-node question
ls -l /dev/dri/
ls /sys/class/drm/

# 1. video: the kernel half is already there
apk add linux-firmware-mediatek
tarkin-firmware
sudo tarkin-video
sudo tarkin-video --probe clip.h264

# 2. video: the userspace half
apk add gcc musl-dev meson ninja pkgconf libdrm-dev libva-dev libva-utils
scripts/hardware/build-libva-mtk.sh --check
scripts/hardware/build-libva-mtk.sh --build --patch /path/to/mm21.patch
scripts/hardware/build-libva-mtk.sh --test

# 3. GPU: the vendor path, with libmali taken from the machine's own ChromeOS
apk add gcc musl-dev libdrm-dev mesa-dev
TARKIN_MALI_SO=/path/to/libmali.so.0.54.1 tarkin-gpu-mali install
tarkin-gpu-mali status
tarkin-gpu-mali probe          # the eight steps; step 5 is the real one
tarkin-gpu-mali renderer       # one line, the renderer libmali gives

# 4. GPU: a compositor, if the probe gets that far
eval "$(tarkin-gpu-mali session labwc)"
labwc
```

Record `uname -r`, the full output of each, and
`dmesg | grep -i -e mali -e vcodec -e scp -e rproc`.

**Do not report the desktop as GPU accelerated** unless step 3 passes *and* the
compositor in step 4 renders — and even then, applications are still on
llvmpipe, because that is the state both reference projects are in.
