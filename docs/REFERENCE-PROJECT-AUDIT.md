# Reference project audit — what was actually inspected

Two projects, read at the source level rather than from their READMEs, because
the READMEs and the code disagree on one important point (§2.3).

| | |
|---|---|
| **R1** | `codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh` — Arch Linux on **this same board** (ASUS CM1406, MT8189). MIT. |
| **R2** | `zoan37/lenovo-slim3-chromebook-omarchy` — Omarchy on an MT8189 Lenovo Slim 3. MIT, commit `27ba99f3`. |

R1 is the board match; R2 is the engineering match. R1 tells us what the
hardware does on a CM1406. R2 tells us *how*, in readable standalone sources
instead of heredocs. R1 embeds an earlier copy of R2's shim and probe inside its
installer, which is why we take the code from R2 and the results from R1.

Every claim below was produced by reading the file at the path given. Where I
could not verify something from source, it says so.

---

## 1. Inventory

Paths inside the reference trees are written `R1:…` / `R2:…`; a bare path means
this repository.

Legend for **Reuse**: `yes` = take as is, `adapt` = the idea transfers but the
code does not (wrong libc, wrong distro, wrong compositor), `no` = not
applicable here, `verify` = needs a measurement we cannot make in this sandbox.

### 1.1 R1 — `codebutnotnerd/...` (84 files)

| Path | Purpose | Deps | Licence | Reuse | On-hardware? |
|---|---|---|---|---|---|
| `R1:install-hyprland.sh` (1859 lines) | The whole Mali path: find/copy `libmali`, RELR-patch it, embed the shim + two probes as heredocs, build them, run them, write the `hyprland-mali` launcher and the session file | bash, gcc, LIEF, `readelf`, `lsblk`/`blkid` | MIT | **adapt** | yes, CM1406 |
| `install-gpuapp.sh` (784) | Per-program launcher `gpuapp`: Zink on libmali's Vulkan through ARM's `vulkan-wsi-layer` | cmake, git, vulkan headers | MIT | **verify** | yes, 2026-11-18 |
| `install-niri.sh` | Second compositor; needs a *rebuilt* shim that also returns itself from `eglGetProcAddress` and is linked `-Bsymbolic` | same | MIT | **adapt** | partly |
| `rootfs/usr/local/bin/tarkin-gpu-check` (114) | Reports `/dev/mali0`, `/dev/dri/renderD128`, module, stack files, `GLIBC_ABI_DT_RELR`, runs both probes | bash, readelf | MIT | **adapt** | yes |
| `R1:scripts/lib-chromeos.sh` | Read-only discovery of ROOT-A/ROOT-B: `lsblk` → `blkid -p` → `mount -o ro,noload` in a private namespace | bash | MIT | **adapt** | yes |
| `R2:scripts/install-desktop.sh` (604) | Desktop selection | pacman | MIT | no | — |
| `docs/REFERENCE.md` (703) | The status tables quoted in §2 | — | MIT | reference | — |
| `CHANGELOG.md` | Dates and regressions; the SIGPIPE/`readelf` bug at v1.4x is described here | — | MIT | reference | — |
| `notes/tarkin-findings.md` | Board facts | — | MIT | reference | — |
| `R2:tests/test_v140_gpuapp.py`, `test_v150.py` | Tests for the launchers | python3 | MIT | **adapt** | CI-style |
| `choose-desktop.sh`, `rootfs/**` (audio, input, systemd) | Not graphics | — | MIT | no | yes |

Search results worth recording, because their *absence* is the finding:

- `grep -rIn 'v4l2\|V4L2\|ffmpeg\|gstreamer\|vaapi\|hwdec\|vcodec\|scp'` over the
  whole repository → **no matches**. R1 contains no video code of any kind.
- R1's own status table says `Hardware video decoding | Not available (Firefox
  reports its decoding test failed)`.

### 1.2 R2 — `zoan37/lenovo-slim3-chromebook-omarchy` (229 files)

| Path | Purpose | Deps | Licence | Reuse | On-hardware? |
|---|---|---|---|---|---|
| `R2:bringup/egl-mali-shim.c` (129) | The EGL device/platform shim | libdl, EGL headers | MIT | **yes** | yes |
| `R2:bringup/mali-probe.c` (96) | EGL + GLES3 + FBO readback + DMA-BUF render target | libdrm, EGL/GLES headers | MIT | **yes** | yes |
| `bringup/gbm-linear-shim.c` (168) | `GBM_BO_IMPORT_FD_MODIFIER` constant mismatch + `LINEAR` for YUV | Mesa/minigbm | MIT | **adapt** | yes, Chrome |
| `bringup/gles-bench.c` | GLES benchmark | — | MIT | yes | yes |
| `bringup/procs-check.c` | Library resolution audit of a live process | — | MIT | yes | yes |
| `bringup/scplog.c` (47) | Reads the SCP firmware printf buffer at SRAM `0x2ca8c` | `/dev/mem` | MIT | **yes** | yes |
| `bringup/vdec-dump.sh` (17) | Register/clock/genpd snapshot of the decoder | `memdump` | MIT | **yes** | yes |
| `bringup/memdump.c`, `devmem.c` | Physical memory reads | `/dev/mem` | MIT | yes | yes |
| `port/quigon/patches/libva-v4l2-request-mtk-mm21.patch` (1040) | **The video decoder.** MM21→NV12, NV12 from dma-heap, multi-planar CAPTURE, H.264 `pic_num`, profile masking | libva 1.3 | MIT | **adapt** | yes, bit-exact |
| `R2:scripts/build-libva-v4l2-request.sh` | Fetches `sofus13/libva-v4l2_request` tag **1.3**, sha256 `3670a171…`, applies the patch, meson build to `/opt/quigon-gpu/va` | meson, libdrm | MIT | **adapt** | yes |
| `R2:scripts/build-chrome-lib.sh` | Builds the gbm shim as Chrome's `libgbm.so.1` | — | MIT | no (no Chrome here) | yes |
| `R2:scripts/build-mesa-panfrost.sh`, `build-mesa-zink.sh`, `build-vulkan-wsi-layer.sh` | Custom Mesa/Zink/WSI builds | meson | MIT | **verify** | yes |
| `R2:scripts/patch-cros-relr.py` | Adds `GLIBC_ABI_DT_RELR` to a ChromeOS `.so` with LIEF | LIEF | MIT | **no — glibc only** | yes, on Arch |
| `R2:scripts/test-video-decode.sh` | Frame-MD5 comparison, VA-API vs software | ffmpeg | MIT | **adapt** | yes |
| `notes/video-decode-20261009.md` (110) | The measurement record for §3 | — | MIT | reference | yes |
| `notes/gpu-20261008.md` (273) | The GPU record, and the honest version of "renderD128" | — | MIT | reference | yes |
| `port/quigon/mainline/*.dts{,i}` | MT8189 board trees for a **different** machine | — | MIT | no | — |

---

## 2. What the reference actually demonstrates

### 2.1 GPU — real, measured, and narrower than it sounds

From `notes/gpu-20261008.md`, with the numbers it gives:

| Result | Evidence it exists |
|---|---|
| libmali loads and initialises EGL on kbase | `mali-probe`: EGL 1.5, vendor ARM, `GL_RENDERER=Mali-G57`, GLES 3.2 |
| Framebuffer clear + read-back | probe reports `PASS` |
| DMA-BUF render into a DRM dumb buffer | **300/300 frames pixel-exact, 1.02 ms per 1920×1200 clear** |
| A compositor renders through it | Hyprland idles at ~5 % CPU vs llvmpipe peaking ~400 % |

That is a genuine GPU acceleration result for the compositor, and it is the
single most valuable thing either project produced. It is also limited in ways
the headline list does not say:

- **R1:** *"By default only Hyprland uses the GPU; every application renders on
  the CPU (Mesa llvmpipe), because libmali has no Wayland EGL for applications."*
  Applications need a separate `gpuapp` launcher that goes through **Zink on
  libmali's Vulkan** — a different mechanism from the compositor's EGL.
- **R1:** X11 programs fail under `gpuapp`; Chromium/Electron fall back to the
  CPU; Qt Quick crashes under Zink.
- **R2:** the same, plus "Ghostty on the GPU: blocked" (needs GL 4.3, Zink gives
  3.2).
- Neither project claims Firefox *can't* use the GPU — R1 measured it working
  through Zink on 2026-11-18 — but it is per-program and through Vulkan, not
  "the desktop is accelerated".

### 2.2 The `DT_RELR` adjustment — and why it does not apply to us

`R1:install-hyprland.sh` lines 284–368 and `patch-cros-relr.py`:

1. ChromeOS builds **its** glibc with RELR relocations but without the
   `GLIBC_ABI_DT_RELR` symbol-version dependency, because it knows its own glibc.
2. Upstream glibc (≥ 2.36) checks for that version *need* and refuses to load a
   library that has RELR sections without it.
3. The fix uses **LIEF** to append a `GLIBC_ABI_DT_RELR` auxiliary requirement
   under the `libc.so.6` version requirement, with the exact ELF hash
   (`0xfd0e42`) Arch's `libc.so.6` records, writing a **new file**
   `libmali.so.0.54.1.relr` and keeping the original.

That is entirely a glibc-versioning problem. Our root filesystem is Alpine/musl.
musl has no symbol versioning at all, so the check cannot fail, and the patch is
both unnecessary and meaningless. **This also means the patch cannot be the
reason libmali fails here** — if it fails, it fails for a different reason, and
the reason has to be measured rather than guessed. R2's own note says
libmali's only extra dependency on Arch is `libc++`, and Arch supplies it; we
have `libc++` in Alpine, but whether the DDK links cleanly against musl is
**unverified** and is one of the two things that decides this whole path.

### 2.3 The render node claim

R1's README and `docs/REFERENCE.md:511` list `/dev/dri/renderD128` next to
`/dev/mali0` as a demonstrated result. R2's `notes/gpu-20261008.md` is explicit
about what that node is used for:

> `eglQueryDevicesEXT` returns one fake device whose `EGL_DRM_DEVICE_FILE_EXT` is
> `/dev/dri/card0` and `EGL_DRM_RENDER_NODE_FILE_EXT` is `/dev/dri/renderD128`;

and `R2:bringup/egl-mali-shim.c` shows it literally:

```c
case EGL_DRM_RENDER_NODE_FILE_EXT: return render ? render : "/dev/dri/renderD128";
```

So the shim **reports** that path when asked. That is not the same as a DRM node
the kernel created for a render-capable driver. Upstream `mediatek-drm`
declares `DRIVER_MODESET | DRIVER_GEM | DRIVER_ATOMIC` and **no `DRIVER_RENDER`**
(verified in `drivers/gpu/drm/mediatek/mtk_drm_drv.c` from torvalds/master), so
on a mainline-style kernel `/dev/dri/renderD128` does not exist at all.

What makes R2's Hyprland work anyway is the paragraph after that in its own
notes: buffers come from **`GBM_ALWAYS_SOFTWARE=1`**, i.e. Mesa's `kms_swrast`
allocating linear dumb buffers, which libmali then imports as DMA-BUFs. The
allocation is software; the rendering into them is Mali.

Whether the *ChromeOS 6.6* kernel's out-of-tree `mediatek-drm` adds
`DRIVER_RENDER` is the one fact that decides our situation, and **it could not be
verified from this sandbox** — the ChromeOS kernel is on googlesource, which is
not reachable here. It has to be read off the machine:

```sh
ls -l /dev/dri/                       # is there a renderD* node that is not a shim string?
ls /sys/class/drm/                    # renderD128 present?
cat /sys/class/drm/renderD*/device/driver 2>/dev/null
```

`tarkin-gpu-mali probe` reports which of the two situations it finds, and says
"absent" rather than "missing" when it cannot tell.

### 2.4 Video — the reversal, and it is R2 not R1

R1 has **no video decoding**, at all, in any form (§1.1). Its README is right
about that.

R2 has it **working and measured** (`notes/video-decode-20261009.md`):

- `/dev/video5`, `mtk-vcodec-dec`, "MT8189 video decoder", media `/dev/media1`.
  **Stateless** `S264`, `VP9F`, `S265`. CAPTURE is **MM21 only**.
- Firmware on the SCP: `mediatek/mt8189/scp.img`.
- The stack: V4L2 stateless → **patched `libva-v4l2_request` 1.3** (`MM21` entry
  plus a CPU/NEON detiler into NV12, NV12 backing from `/dev/dma_heap/system`,
  multi-planar CAPTURE, H.264 `pic_num` = `FrameNumWrap`) → Chrome's
  `VaapiVideoDecoder` → dma-buf → ANGLE/libmali.
- **Verified bit-exact**: `ffmpeg -hwaccel vaapi … -f framemd5` vs software,
  VP9 1080p60 and H.264 High 1080p60 with B-pyramids, **600/600 frames each**.
- Cost: Chrome 1080p60 VP9 went from **1.97 cores to 0.49 cores**.
- Honest limits, which R2 states: HEVC is **not** advertised (a 10-bit VP9
  stream fails, HEVC trips the SCP watchdog and wedges the decoder until
  reboot); no AV1; VP9 profile 0 only; the detile costs 1.7–4 ms per 1080p frame
  depending on cache hints; Chrome needs a `libgbm.so.1` shim because Mesa's and
  minigbm's `GBM_BO_IMPORT_FD_MODIFIER` constants differ.

And critically, for the decision in `docs/KERNEL-STRATEGY.md`:
`R2:scripts/build-libva-v4l2-request.sh` and R2's `notes/video-decode-20261009.md` are
both plainly about **the ChromeOS kernel on the device**. Nothing in R2's video
path involves mainline. This is a *userspace* win on the kernel we already boot.

---

## 3. Licence compatibility

| Item | Licence | Compatible with this repository? |
|---|---|---|
| R1, R2 code | **MIT** | Yes. MIT ↔ our licence: keep the copyright notice; vendored copies carry `vendor/mali-reference/LICENSES/`. |
| `libmali.so.0.54.1` | **proprietary** (Arm/MediaTek DDK) | **Not redistributable.** Neither reference redistributes it: R1 copies it from the machine's own ROOT-A at install time, R2 from the same. We do the same and never commit it. |
| `libva-v4l2_request` 1.3 | MIT | Yes, as an out-of-tree build. |
| `vulkan-wsi-layer` | MIT (Apache-2.0 in parts) | Yes, out-of-tree. |
| The RELR patch method | MIT | Yes, but irrelevant on musl (§2.2). |
| MT8189 device trees in R2 | MIT/GPL-2.0 dual | Not used: different machine. |

Attribution is kept in three places so a reader cannot miss it: the vendored
files are verbatim, `PROVENANCE.md` carries the commit and hashes, and the
comparison document cites paths.

---

## 4. What transfers, and what does not

| Component | Transfers | Why |
|---|---|---|
| EGL device shim idea | **yes** | Pure EGL semantics; not glibc-specific. Must be compiled against our headers and must report the truth about the render node. |
| `mali-probe` | **yes** | GLES + libdrm only. Our build has no `-I/usr/include/libdrm` assumption to make. |
| DMA-BUF test | **yes** | `DRM_IOCTL_MODE_CREATE_DUMB` → PRIME → `EGLImage` is kernel ABI, identical on any libc. |
| RELR patch | **no** | glibc-only; musl has no version needs. |
| `GBM_ALWAYS_SOFTWARE=1` allocation | **yes, but say it out loud** | It is the reason a "no GBM platform" driver still produces scanout buffers. It is not a bug and not a fallback to the CPU for *rendering*. |
| Whole-binary relocation (live on the ChromeOS partition) | **no** | We never write to a ChromeOS partition; and any *patched* copy is a modified proprietary binary, which §5 refuses. |
| `libva-v4l2_request` + MM21 patch | **adapt** | The patch is the work; the build is 20 lines. It is the best-validated part of either project. |
| Hyprland launcher | **adapt** | Our session is a plain console; keep the same variable set but under our own name and reversible prefix. |
| Chimera/Chrome gbm shim | **no** | No Chrome/Electron target here. |
| SCP firmware log reader | **yes** | The decoder's firmware is where the failures show up. |

---

## 5. The three things neither project proves

1. **That the desktop is GPU accelerated.** Both say the compositor is; both say
   applications are not, by default. "A genuinely accelerated desktop" in the
   brief is one compositor plus a per-program path, not a global one.
2. **That Firefox can use the GPU out of the box.** R1 measured it through Zink
   with a per-program launcher. That is a result; a stock Firefox is not.
3. **Anything about musl.** Both projects are glibc/Arch or glibc/Omarchy. Every
   single GPU result above is on glibc. Our root filesystem is Alpine/musl, and
   whether the DDK loads there is **the** open question, not a detail. §2.2 shows
   the one documented failure mode does not apply, which is encouraging and is
   not evidence.
