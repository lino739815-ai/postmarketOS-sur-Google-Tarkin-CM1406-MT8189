# Reference projects, ours, and what transfers

A component-by-component comparison of the two reference projects and this one.
The file-level audit is in `docs/REFERENCE-PROJECT-AUDIT.md`; this page is the
decision table that came out of it.

- **R1** = `codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh`
  (Arch, **this board**, MIT).
- **R2** = `zoan37/lenovo-slim3-chromebook-omarchy` (Omarchy, MT8189 Lenovo, MIT).
- **Ours** = this repository: Alpine/postmarketOS rootfs on the stock ChromeOS
  kernel.

---

## 1. The table

| Component | R1 (Arch, CM1406) | R2 (Omarchy, Lenovo) | Ours |
|---|---|---|---|
| **Kernel** | ChromeOS 6.6, its own signed kernel, kept | same | **same**, re-signed from the machine, never rebuilt |
| **Kernel modules** | distro `linux-aarch64` **excluded** from updates | same | not a factor: no modules of ours are loaded |
| **Mali driver** | KBase, in-kernel, `/dev/mali0` | KBase `r54p1-12eac0` | KBase, **present but untested by us** |
| **Mali DDK** | `libmali.so.0.54.1` copied from ROOT-A, LIEF-patched for glibc | same, from `/opt/quigon-gpu/mali/lib` | **copied from the machine's own ChromeOS partition, or supplied; never patched, never committed** |
| **EGL** | ARM's EGL 1.5 through libmali + an `LD_PRELOAD` shim | same shim, standalone source | **our adaptation of that shim**, with the render-node answer fixed |
| **GLES** | 3.2, `GL_RENDERER=Mali-G57` | 3.2 | measured by our probe, **not yet run on hardware** |
| **Mesa** | system Mesa kept for apps; llvmpipe by default | same, plus Zink for per-app | **untouched, stays the default for everything** |
| **DRM** | `card0` = mediatek-drm; render node string from the shim | same | `card0`; **whether a real renderD exists is a one-command check we do not assume** |
| **DMA-BUF** | dumb buffer → PRIME → `EGLImage`, 300/300 frames exact | same | **same test, step 7 of our probe** |
| **Wayland** | Hyprland (Aquamarine) on the Mali; apps on llvmpipe | Hyprland, niri | **labwc** is the target; wlroots needs the same shim, **untested** |
| **Video decoder** | **none — no video code in the repository at all** | V4L2 stateless → patched `libva-v4l2_request` → VA-API, **bit-exact, measured** | **documented and credited**; build recipe is the next step, not shipped |
| **FFmpeg / GStreamer** | GStreamer is the distro's; unused for decode | ffmpeg VA-API used **as the verification tool** | ffmpeg + `gst-plugins-bad` installed for probing and software decode; **§6 of the video doc explains what that does and does not buy** |
| **Firefox** | on the GPU **through Zink**, per-program, optional | Ghostty blocked; Zink gives GL 3.2 | **CPU only**; we ship none of the WSI/Zink machinery |
| **Boot** | Arch on a USB stick, ChromeOS kernel re-signed | same idea, systemd on the stick | **same idea, postmarketOS**; unchanged by this phase |
| **Proprietary blobs** | not redistributed; copied from the machine | same | same, and a test enforces it |

## 2. Reuse, precisely

### Reusable as is

| Thing | Why it transfers |
|---|---|
| The EGL-shim **technique** | pure EGL semantics: add the extensions, hand back the default display. Nothing glibc-specific. |
| The DMA-BUF probe design | `CREATE_DUMB` → `PRIME_HANDLE_TO_FD` → `EGLImage` → renderbuffer → `mmap` and check pixels. Kernel ABI, identical on any libc. |
| `GBM_ALWAYS_SOFTWARE=1` for allocation | it is the **only** way a driver with no GBM platform produces scanout buffers; removing it removes the buffers. |
| The `libva-v4l2_request` + MM21 patch | 1040 lines, MIT, and each hunk fixes a named failure. The best-validated artifact in either project. |
| SCP firmware log reading | where decoder failures actually show up (`scplog`, SRAM `0x2ca8c`). |
| Clearing `LD_PRELOAD` in the compositor's constructor | the isolation mechanism, and it is two lines. |

### Must be adapted

| Thing | What changes |
|---|---|
| The shim's render-node answer | the original **fabricates** `/dev/dri/renderD128`; ours reports what exists. §2 of `docs/VENDOR-GPU.md`. |
| The installer | R1 is 1859 lines of Arch: `pacman`, `systemctl`, GDM, Hyprland. Ours is a `sh` tool that builds two objects and prints an environment. |
| "find libmali on ROOT-A" | R1 needs `lsblk`/`blkid`/mount namespaces. **We do not mount a ChromeOS partition at all**; we take a path or refuse. |
| The compositor launcher | Hyprland/Aquamarine → **labwc/wlroots**, which has a different allocation path and is untested with this shim. |
| The probe | one PASS for the whole DMA-BUF loop → eight separately reported steps, because "the node is missing" and "the test failed" are different answers. |

### Cannot transfer

| Thing | Why |
|---|---|
| **The DT_RELR patch** | a glibc symbol-versioning fix. musl has no version needs. It is also a modification of a proprietary binary. |
| Systemd unit drop-ins for GPU env | our session is an OpenRC console; the equivalent is the printed environment from `tarkin-gpu-mali session`. |
| `libgbm.so.1` shim for Chrome | we have no Chrome/Electron target, and no minigbm on the rootfs. |
| R2's MT8189 device trees | a **different machine** (Lenovo Slim 3). Only patterns are useful. |
| The Zink/`vulkan-wsi-layer` per-app launcher | it is R1's answer to "apps on the GPU", and a real result — but it is a second project's worth of work, and shipping half of it would be worse than shipping none. |

## 3. Where we are stricter than the references

Stated deliberately, since "the reference does it" is not an argument:

1. **We never fabricate a device path.** The reference shim's answer made a
   README list a node as a kernel fact. Ours reports `ABSENT`.
2. **We never patch a proprietary binary.** No LIEF step, and the reason is
   given rather than hidden.
3. **We never mount a ChromeOS partition.** R1 mounts ROOT-A read-only in a
   private namespace, which is careful and is still an operation on another
   system's disk. We take a path or stop.
4. **We do not equate EGL working with a desktop being accelerated.** All three
   projects have apps on llvmpipe by default; only the references' READMEs put
   the GPU claim first. `docs/VENDOR-GPU.md` §6 has the table.
5. **We do not ship an unverified driver.** The libva patch is documented with
   its provenance and evidence, and the build recipe is a separate task because
   the driver dir must follow `libva`'s driver ABI.

## 4. Where they are ahead of us, plainly

- **They have run it on hardware.** We have not. Every GPU number in these
  documents is theirs.
- **They have video decoding working.** We have the analysis and the credit.
- **R1 has a desktop that boots into the GPU session.** We have a console and an
  environment block.
- **They are glibc.** Which means that for all their work, the one question that
  decides our path — does this DDK load on musl — is unanswered by both.
