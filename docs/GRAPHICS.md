# Graphics on the CM1406: what is proven, what is not, and why

This page replaces the earlier conclusion "no acceleration because glibc vs
musl". That conclusion was **wrong in its reasoning** (even if the practical
result on a stock ChromeOS kernel is the same). The blocker is the **kernel GPU
driver interface**, not the C library. Below is the evidence chain, then the two
possible routes, then what this project actually ships.

---

## 1. The hardware

| Element | Fact | Source |
|---|---|---|
| SoC | MediaTek MT8189 (Kompanio 540), 2×A78 + 6×A55 | MediaTek / board DTS |
| GPU | **Mali-G57 MC2**, Valhall generation, **Job Manager** (pre-CSF) | `arch/arm64/boot/dts/mediatek/mt8189.dtsi`, ChromeOS kernel |
| GPU node | `gpu@13000000`, compatible `"mediatek,mt8189-mali", "arm,mali-valhall-jm"`, IRQs job/mmu/gpu | same file |
| Upstream Mali ID | `0x9093` = Mali-G57 | Mesa `panfrost` docs |

The `"arm,mali-valhall-jm"` compatible is the *upstream* one: it is exactly what
`drivers/gpu/drm/panfrost` binds to. So the device tree is not the obstacle.

## 2. The kernel side — this is where it stops

The ChromeOS kernel on this machine is built with the **proprietary ARM kbase
driver**, not with drm/panfrost. Proof, from the ChromeOS kernel tree
(`chromeos/config/chromeos/arm64/chromiumos-mediatek.flavour.config`,
branch `chromeos-6.6`, the branch this board's 6.6.147 kernel comes from):

```
CONFIG_MALI=y
CONFIG_MALI_EXPERT=y
CONFIG_MALI_PLATFORM_NAME="mediatek"
```

and, in the same file, **no `CONFIG_DRM_PANFROST`**: the symbol is not set, not
`=y`, not `=m`. The kernel therefore exposes:

* `/dev/mali0` — kbase ioctl interface (proprietary ABI, per kbase release);
* **no `/dev/dri/renderD128`** — the generic DRM render node Mesa uses;
* no `DRM_IOCTL_PANFROST_SUBMIT`, no `DRM_IOCTL_PANTHOR_*`.

Every Mesa driver for Mali goes through the DRM subsystem, not kbase:

| Mesa component | Kernel interface required | Available here |
|---|---|---|
| `gallium/panfrost` (GLES 3.1, GL 3.1 on G57) | `/dev/dri/renderD*` + `DRM_IOCTL_PANFROST_SUBMIT` | **no** |
| `vulkan/panfrost` = panvk | same, via `pan_kmod` | **no** |
| `panthor` (CSF GPUs only, not ours) | `/dev/dri/renderD*` + panthor ioctls | no (wrong generation) |
| vendor `libmali` (blob) | `/dev/mali0` ioctls of *its own* kbase release | only with the matching blob |

So on a stock ChromeOS kernel, **libc is not the blocker**: even a perfectly musl-built
`libmali` can only drive the GPU if it was built for the exact kbase release the
kernel ships (`r54p1` here), and Mesa cannot drive it at all because there is no
DRM render node to open. The reference project worked around this with the
glibc blob (`libmali.so.0.54.1`) plus a patched `GLIBC_ABI_DT_RELR` version
symbol, an `LD_PRELOAD` EGL shim and Zink; that path is a *userspace* workaround
for the *same* kernel limitation. It is not "what Arch can do and musl cannot".

It is therefore not true that acceleration is impossible *because Alpine is
musl*: the same code cannot use this GPU on glibc either without the vendor blob
for this exact kbase release.

**Consequence for any desktop:** KWin, Mutter and Xwayland compositing all need a
GL/EGL implementation with a real renderer. Without a render node the choice is
`llvmpipe`/`pixman` (CPU). That is usable for a terminal, a file manager and a
text editor; it is not usable for a plasma shell with blur effects. That is why
KDE Plasma and GNOME are not offered (section 5).

## 3. What Mesa offers for this GPU, and how to get it here

Alpine's `main/mesa` (26.3.1 at the time of writing) builds, for `aarch64`,
gallium drivers including **`panfrost`**, and the subpackage
**`mesa-vulkan-panfrost`** (panvk). Verified in the aports tree:

```
case "$CARCH" in
aarch64)
	_gallium_drivers="$_gallium_drivers,vc4,v3d,freedreno,lima,panfrost,etnaviv,tegra,asahi,svga"
	...
	$pkgname-vulkan-panfrost:_vulkan
```

So the *userspace* driver is one `apk add` away. What is missing is the kernel
half. Which brings us to the only real route to acceleration.

## 4. The route to hardware acceleration (not taken, on purpose)

Mainline Linux now has an MT8189 port in progress — this is new, and it changes
the outlook compared to an audit done in 2025:

* a `mt8189.dtsi` and MT8189 DSI/SMI/PCIe/scpsys bindings are going through
  review on the lists (MediaTek + Collabora), and drm/mediatek gained MT8189 DSI
  support;
* a third party runs mainline (linux-next + the posted MT8189 series) as a daily
  driver on a **sibling skywalker board** (Lenovo IdeaPad Slim 3 / "quigon"),
  including graphics and an upstream-submitted ALSA UCM profile;
* the mainline GPU node keeps `"arm,mali-valhall-jm"`, so **drm/panfrost is
  supposed to bind** on mainline — that is the whole point of the compatible.

Turning that into acceleration on the CM1406 needs, in this order:

1. **a mainline-based kernel** built with `CONFIG_DRM_PANFROST=y`, the
   `mt8189-skywalker-tarkin` device tree, and the panel/codec/touchpad/EC
   bindings for *this* board (the sibling "quigon" DTS is not Tarkin's);
2. **depthcharge acceptance**: the kernel must be packed as a ChromeOS FIT image
   and signed with the developer keys (`futility vbutil_kernel`), exactly like
   the stock one, or the firmware refuses it;
3. **an unbrick path**: this is a test kernel on removable media, so a failure
   means "unplug the stick", not "recovered Chromebook";
4. then `mesa-dri-gallium` binds panfrost, `/dev/dri/renderD128` appears, and
   `WLR_RENDERER=gles2` / a Plasma session become *testable* propositions.

**None of steps 1–3 has been done here.** Building a kernel we cannot boot and
shipping it as "supported" is precisely the failure this project refuses.
The honest status is therefore: *the hardware can very likely be accelerated one
day, with a mainline kernel; on the stock ChromeOS kernel it cannot.*

There is also a documented dead end worth recording: **panvk on kbase**. Several
forks patch Mesa's panvk to talk to `/dev/mali0` instead of `/dev/dri` (for
Android). They target other kbase releases and, more importantly, upstream Mesa
rejects the approach. Do not expect `mesa-vulkan-panfrost` to work against the
kbase kernel: it is compiled for `pan_kmod` (DRM), so without a render node it
will simply fail to enumerate. That is why the Vulkan set is opt-in.

## 5. The staged path this project ships

| Stage | What it is | Status |
|---|---|---|
| 1. Console | `cage` + `foot` on the panel, `WLR_RENDERER=pixman`, `LIBGL_ALWAYS_SOFTWARE=1` | **default, works per the reference project** |
| 2. Wayland session | `install-session.sh --session sway` (wlroots, pixman) | implemented, unverified on hardware |
| 2b. Minimal X11 | `install-session.sh --session desk-min` (xfwm4, no compositor) | implemented, unverified; no GL needed at all |
| 3. Hardware acceleration | needs a mainline kernel with drm/panfrost (section 4) | **not available**; tools detect it if it ever appears |
| 4. XFCE | X11 + lightdm, modesetting, CPU rendering | experimental, unverified |
| 5. KDE Plasma / GNOME / Hyprland | need GL with a real renderer | **refused in code** unless a render node exists (see `docs/SESSIONS.md`) |

> **Phase 3 pointer.** Stage 3 is the whole subject of `docs/GPU-PANFROST.md` (is
> the Mali-G57 usable by Mesa, and what does the kernel still need?) and
> `docs/KERNEL-MAINLINE.md` (how a mainline kernel would be built and booted on
> this board without touching the working one). Stage 5 is gated in
> `scripts/install-session.sh` — the refusal is code, not a promise — and the
> ladder is described step by step in `docs/SESSIONS.md`.

Switching stages is explicit, one service owner at a time
(`scripts/install-session.sh`). Nothing silently upgrades to GPU rendering:
`tarkin-console` takes the renderer from the environment and *defaults* to
software, so a render-node-less boot can never end in a black screen caused by
a hopeful `WLR_RENDERER=gles2`.

## 6. What is proven, and what is not

**Proven by reading the sources named above**

- The GPU is a Valhall-JM Mali-G57 with the upstream compatible in the DT.
- The ChromeOS 6.6 kernel that boots this board has `CONFIG_MALI=y` and no
  `CONFIG_DRM_PANFROST`.
- Alpine ships panfrost (gallium) and panvk (Vulkan) for aarch64.
- Mesa's Mali drivers need a DRM render node; kbase is not one.

**Not proven (needs the board, and mostly a different kernel)**

- That drm/panfrost binds cleanly on MT8189 (nobody has booted a mainline
  Tarkin kernel publicly).
- That panfrost is stable on this GPU/IOMMU combination.
- Anything about a Plasma or GNOME session here.

**Do not trust any screenshot of "KDE on CM1406" that does not print the output
of `sudo tarkin-gpu-check` next to it.** On this kernel it will say
`render node: none`.

## 7. Commands

```sh
sudo tarkin-gpu-check          # DRM nodes, render node, GL/EGL/Vulkan vendors
sudo tarkin-gpu-check --json   # same, machine readable (for a report)
glxinfo -B; eglinfo -B         # Mesa drivers actually loaded (mesa-utils if installed)
cat /proc/device-tree/model    # "Google Tarkin board"
```

If `tarkin-gpu-check` prints a render node, the kernel in use is no longer the
stock one: record `uname -r` and re-read section 4 before enabling anything.

## 8. References

- Mesa panfrost documentation (GL/GLES 3.1 on G57, hardware ID 0x9093).
- ChromeOS kernel `chromeos-6.6`: `chromiumos-mediatek.flavour.config`,
  `arch/arm64/boot/dts/mediatek/mt8189.dtsi`, `mt8189-skywalker-tarkin.dts`.
- Alpine aports `main/mesa/APKBUILD` (aarch64 gallium + vulkan subpackages).
- LKML: `dt-bindings: gpu: mali-bifrost: Add compatible for MT8188/MT8192/MT8370`
  series, `drm/mediatek` MT8189 DSI series.
- Public skywalker mainline reports (sibling boards; **not** this one).
