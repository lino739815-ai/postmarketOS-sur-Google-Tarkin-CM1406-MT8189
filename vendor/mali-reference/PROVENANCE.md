# Vendored reference sources — provenance

These files are **third-party code, copied verbatim**, kept here so the audit in
`docs/REFERENCE-PROJECT-COMPARISON.md` can be checked against the exact bytes it
describes. Nothing in the build or the runtime uses them from this directory:
the installers compile their own copies into `/usr/local/lib/tarkin-vendor-gpu/`,
and a test asserts the hashes below still match.

Do not edit these files. If a change is needed, add a patch in the integrating
script and say so in `docs/REFERENCE-PROJECT-COMPARISON.md`.

## Where they came from

| | |
|---|---|
| Project | `zoan37/lenovo-slim3-chromebook-omarchy` |
| Commit | `27ba99f3475e14cd7e5cff7388cdcbc0aea41ac2` (2026-10-13) |
| Licence | MIT — full text in `LICENSES/zoan37-lenovo-slim3-MIT.txt` |
| Copyright | (c) 2026 zoan37 |

The second reference project,
`codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh` (MIT),
does not carry these sources: it embeds an *earlier* copy of the EGL shim, the
probe and the shim probe as C heredocs inside `install-hyprland.sh`, copied from
zoan37. We take the code from its origin, not from the copy, to keep one
attribution chain instead of two.

## Files

| File | SHA-256 | What it is |
|---|---|---|
| `src/egl-mali-shim.c` | `6f68c2119da2df24c82ec3384dcfa673100b9e22bb664c873e8e551d3e600875` | `LD_PRELOAD` shim adding `EGL_EXT_device_*` / `EGL_EXT_platform_device` / `KHR_platform_gbm` to libmali, with a **synthetic** device whose render-node string is `/dev/dri/renderD128` |
| `src/mali-probe.c` | `95d9cf05ec327293593aa672fd4be0ec67ca1983364ce6b897cbdec4c0fed988` | EGL + GLES3 surfaceless context, FBO clear and read-back, then a DRM dumb buffer exported as a DMA-BUF and used as a render target |
| `src/gbm-linear-shim.c` | `0b3fb323e19f9fe9206a944c254891337aa0f92a366735bc72424cc793267d29` | `libgbm.so.1` in front of minigbm; maps Mesa's `GBM_BO_IMPORT_FD_MODIFIER` (0x5504) to minigbm's (0x5505) and adds `LINEAR` to implicit-only modifier lists for YUV formats |
| `src/gles-bench.c` | `39e6b8ca5300048584ad2c8a16a1fcc7c60cd9f03f7f475b200d4c047cf68eb4` | GLES throughput benchmark |
| `src/procs-check.c` | `e5d37799ea8f0877498e63e3dd01959519a634531f535c48c38248374a96b7ff` | resolves every library a process has loaded, to catch a partially shimmed stack |
| `src/scplog.c` | `77ff0da5853f94bb2734ad7c68fdc0ded66d61088999cf1632ec08b0279d36d6` | polls the SCP firmware's 256-byte printf buffer at SRAM `0x2ca8c` and prints new lines |
| `src/vdec-dump.sh` | `147cc437166a3136c9dd3068da6ef7c89e138040c42e853fd3f83c2b86151520` | snapshots the decoder's registers, clocks and power domains while a decode runs |

## Our own derivatives of these files (not verbatim, listed for the chain)

Two files in `rootfs/usr/local/src/tarkin-vendor-gpu/` are **adapted** from the
vendored sources above rather than copied. They are not third-party code, but
they carry that code's copyright and they are the files that actually run, so
they are listed here to keep one attribution chain:

| Our file | Derived from | What changed | SHA-256 |
|---|---|---|---|
| `tarkin-egl-shim.c` | `src/egl-mali-shim.c` | the synthetic device **no longer invents `/dev/dri/renderD128`**: it reports the render node only if one exists, and otherwise reports a device-backed node with no path, so no caller can be handed a path that is not there | `97daacfd5d84f44a4ba405b7cb7f349c2fb0d8ab061d9eec29a5c1d8e305fff7` |
| `tarkin-gpu-probe.c` | `src/mali-probe.c` | rebuilt as eight separately reported steps with distinct exit codes (0/1/2/3/4/77) instead of one pass/fail; links no EGL or GLES at build time (`dlsym` only); rejects `llvmpipe`/`softpipe`/`swrast` as a renderer | `609e6c4799a80c6b92163bb5313af195dcbdfbe2f1c805e8245fb9b5c594af78` |

Both remain MIT, copyright (c) 2026 zoan37, with our modifications noted in each
file's header. They are not vendored copies and are edited freely; the "do not edit" rule above
applies only to `vendor/mali-reference/src/`.

## What is deliberately **not** vendored

| Not here | Why |
|---|---|
| `libmali.so.0.54.1` and the RELR-patched copies | proprietary MediaTek/Arm binaries; see `docs/VENDOR-GPU.md` and the licence discussion in `docs/REFERENCE-PROJECT-COMPARISON.md` §6 |
| `port/quigon/patches/libva-v4l2-request-mtk-mm21.patch` | 1040 lines, MIT, and it is the *whole* video decode path. Referenced by URL and SHA-256 (`d52cd6a7194ea0b98fcde132877627280fe0d603272a6baef44f1fc47320fb4d`) rather than copied, because it patches a specific upstream tag and will need rebasing. See `docs/HARDWARE-VIDEO-DECODING.md` §7. |
| `mt8189-quigon-*.dts` / `.dtsi` | board device trees for a *different* MT8189 machine (Lenovo Slim 3). Only the patterns are useful here, not the files. |

## The one thing to read before reusing any of this

`egl-mali-shim.c` does not discover a render node. It **invents** one:

```c
case EGL_DRM_RENDER_NODE_FILE_EXT: return render ? render : "/dev/dri/renderD128";
```

The reference project's README lists "`/dev/dri/renderD128`" as a demonstrated
result next to "`/dev/mali0`". Those are not the same kind of fact. `/dev/mali0`
is a device node the kernel created. The render node is a string the shim
returns when asked, and the same file documents that buffers are still
allocated through Mesa's GBM with `GBM_ALWAYS_SOFTWARE=1`. See
`docs/VENDOR-GPU.md` §2 and `docs/GPU-ACCELERATION.md`.
