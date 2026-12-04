# Hardware video decoding on the CM1406: what exists, what is missing, and why

> **Status: not available.** No frame has been decoded in hardware by this
> project, on either kernel path. This page exists because the question is
> reasonable, the answer is more interesting than "no", and a vague "no" gets
> replaced by a hopeful "it should work" the moment somebody installs ffmpeg.
>
> Every claim below is tagged with how it was established:
> **[SRC]** read from a named source, **[TEST]** produced by a command in this
> repository, **[OPEN]** not established by anything yet.

---

## 1. The short answer

There are **four different questions** that get collapsed into the single phrase
"hardware decoding", and they have four different answers here:

| Question | Answer | Evidence |
|---|---|---|
| Does the MT8189 silicon have a video decoder? | **Yes**, and a capable one | **[SRC]** MediaTek's own cover letters |
| Does the kernel we boot contain a driver for it? | **Yes**, built in | **[SRC]** `chromiumos-mediatek.flavour.config` |
| Does that driver bind on this board? | **On the stock ChromeOS kernel, yes** — the board device tree enables the SCP and hands it firmware. **On the mainline kernel this repository ships, no** | **[SRC]** `mt8189-skywalker.dtsi`, `mt8189.dtsi` |
| Has this project decoded a frame in hardware? | **Never.** No CM1406 has run this project's software | **[TEST]** `tarkin-video` |

The last line is the one that matters, and it is the only one that this project
is in a position to assert. Note what the third line does *not* say: the hardware
path is not broken on ChromeOS, it is simply not something this project has
taken over. That distinction is worth the whole page, because "the board
disables it" and "we have not ported it" lead to completely different work.

## 2. What the hardware can decode

The authoritative source here is not a marketing table but the platform data
that the driver carries for this SoC. `[PATCH v9 0/9]`, 2026-04-24, adds:

```c
const struct mtk_vcodec_dec_pdata mtk_vdec_8189_pdata = {
        MTK_STATELESS_DEC_DATA,
        .hw_arch = MTK_VDEC_PURE_SINGLE_CORE,
        .chip_model = 8189,
        .h264_params = {
                .level = V4L2_MPEG_VIDEO_H264_LEVEL_5_2,
                .profile = V4L2_MPEG_VIDEO_H264_PROFILE_HIGH_10,
        },
        .h265_params = {
                .level = V4L2_MPEG_VIDEO_HEVC_LEVEL_4,
                .profile = V4L2_MPEG_VIDEO_HEVC_PROFILE_MAIN_STILL_PICTURE,
        },
        .vp9_params = {
                .level = V4L2_MPEG_VIDEO_VP9_LEVEL_5_2,
                .profile = ...,
        },
};
```

Which gives a codec table that is **narrower than the one this page first
carried**, and the difference matters:

| Codec | Declared in the driver (v13) | Can it play video? |
|---|---|---|
| H.264 | level 5.2, profile **High 10** | **yes** |
| VP9 | level 5.2, **profile 2 only**, `VP9_4K_PROB_BUF_SIZE` | **yes, with a caveat** — see below |
| H.265 / HEVC | level 4, profile **Main Still Picture** | **no** — still pictures only |
| VP8 | **no entry at all** | **no** |
| MPEG-4 | **no entry at all** | **no** |
| **AV1** | not present | **no** |

Three corrections belong here. The first draft of this page got two of them
wrong by trusting summary text instead of the struct, and one of them is the
mistake the brief explicitly warns about — carrying a neighbouring SoC's answer
across to this one.

1. **HEVC is not video.** `V4L2_MPEG_VIDEO_HEVC_PROFILE_MAIN_STILL_PICTURE` at
   `LEVEL_4` is the still-image profile. An `.mkv` of H.265 will not be
   hardware-decoded. The earlier "H.265 Main L5.1" line was borrowed from the
   MT8192/MT8195 spec sheets.
2. **There is no VP8 and no MPEG-4 entry for MT8189.** MediaTek's cover letters
   for all thirteen revisions report fluster runs for H.264 and VP9 only, and
   the platform data declares exactly three codecs. Phase 15 listed VP8 and
   MPEG-4 as `[OPEN]` "product-sheet claims"; the honest state is stronger than
   that — nothing in the driver advertises them, so a stateless client cannot
   negotiate them. They are **not supported**, not "unconfirmed".
3. **VP9 profile 2 only is narrower than it sounds.** `profile = ..._PROFILE_2`
   means the driver advertises profile 2. Most VP9 web video is profile 0. A
   profile-0 stream is expected to be rejected rather than mis-decoded, and
   whether MediaTek's firmware actually decodes p0 anyway is a hardware
   question this repository cannot answer. Do not promise VP9 "works" on the
   strength of the fluster number: the 276/305 was measured on whatever the
   GStreamer-VP9-V4L2SL test harness offered, which is not the same as "all VP9".

**There is no AV1 decoder here.** AV1 arrives with MT8196, a different block.
MT8192 and MT8195 have their own arrangements, which is precisely why this page
does not extrapolate from them.

The *encode* side (H.264/H.265) is a separate block, `venc@17020000`, and is out
of scope: nothing here encodes.

**[SRC]** `[PATCH v9 0/9] Enable video decoder & encoder for MT8189`, Kyrie Wu,
linux-mediatek, 2026-04-24, platform data quoted above.

## 3. The driver is already in the kernel we boot

This is the surprising part, and it is worth stating precisely because it makes
the problem *smaller* than it looks.

The ChromeOS 6.6 kernel that boots this machine is configured with:

```
CONFIG_VIDEO_MEDIATEK_VCODEC=y
CONFIG_VIDEO_MEDIATEK_MDP=y
CONFIG_VIDEO_MEDIATEK_VPU=y
CONFIG_V4L2_MEM2MEM_DEV=y
CONFIG_VIDEOBUF2_DMA_CONTIG=y
```

**[SRC]** `chromeos/config/arm64/chromiumos-mediatek.flavour.config`, branch
`chromeos-6.6` (the branch this board's 6.6.147 kernel comes from).

And `arch/arm64/boot/dts/mediatek/mt8189.dtsi` in that same tree declares the
decoder properly:

```dts
vdec: video-codec@16000000 {
        compatible = "mediatek,mt8189-vcodec-dec";
        reg = <0 0x16000000 0 0x1000>;
        dma-ranges = <0x1 0x0 0x0 0x40000000 0x0 0xfff00000>;
        iommus = <&mm_iommu M4U_L4_P0_HW_VDEC_MC_EXT>;
        mediatek,scp = <&scp>;

        vcodec_core: video-codec@16025000 {
                compatible = "mediatek,mtk-vcodec-core";
                interrupts = <GIC_SPI 488 IRQ_TYPE_LEVEL_HIGH 0>;
                clocks = <&vdec_core_clk CLK_VDEC_CORE_VDEC_CKEN>,
                         <&vdec_core_clk CLK_VDEC_CORE_LARB_CKEN>;
                power-domains = <&scpsys MT8189_POWER_DOMAIN_VDE0>;
                mediatek,scp = <&scp>;
        };
};
```

**[SRC]** the same dtsi, verified line by line.

So the kernel has the driver and the SoC has the node. Whether that is enough
depends entirely on which kernel is booted, and the two cases are different
enough to need their own section.

## 4. The actual blocker: the board *enables* the SCP, and mainline cannot

This section was wrong in the first draft of this page, and the correction is
the most useful thing in it. The draft claimed the board device tree left the
SCP disabled. It does not. `mt8189-skywalker.dtsi` contains, verbatim:

```dts
&scp {
        firmware-name = "mediatek/mt8189/scp.img";
        memory-region = <&scp_mem_reserved>;

        status = "okay";
};
```

with a reserved region `scp@50000000` of 0x2900000 bytes declared in the same
file. **[SRC]** `mt8189-skywalker.dtsi`, read in full. `mt8189.dtsi` does declare
`scp@1c400000` as `status = "disabled"`; the board overrides it. That is how
device trees are supposed to work, and a reviewer who only reads the SoC
description will get this wrong, which is exactly what happened here.

There is no `&vdec` or `&venc` override in the board file, and none is needed:
unlike `scp`, `video-codec@16000000` has no `status` property in `mt8189.dtsi`,
so it is enabled by default. MediaTek's own testing confirms the result — their
series reports `v4l2-compliance` against a bound decoder:

```
Compliance test for mtk-vcodec-dec device /dev/video3:
        Driver name : mtk-vcodec-dec
        Card type   : MT8189 video decoder
        Bus info    : platform:16000000.video-codec
        Driver version : 6.6.88
        Detected Stateless Decoder
Total for mtk-vcodec-dec device /dev/video3: 48, Succeeded: 48, Failed: 0
```

**[SRC]** `/dev/video3` on `platform:16000000.video-codec` at kernel 6.6.88 — a
6.6 kernel, the same series as the 6.6.147 this board runs.

So on the **stock ChromeOS kernel** hardware decoding is reachable: the driver is
built in, the node is enabled, the SCP is enabled and gets its firmware from the
ChromeOS root filesystem. Whether ChromeOS's browser actually uses it is a
ChromeOS question and not one this project changes.

### Why it still does not work here

This project does not ship the ChromeOS kernel. `kernel/` contains **only**
`kernel/mainline/`, and that kernel has three separate gaps:

| Gap | State | Consequence |
|---|---|---|
| `mediatek,mt8189-vcodec-dec` compatible | Series posted to v9, **not merged** | the driver does not know the SoC |
| `mediatek,mt8189-scp` platform data | Series posted, **not merged** | the SCP node has no driver |
| `mediatek/mt8189/scp.img` | MediaTek binary, **not redistributable** (§5) | even a bound SCP has nothing to run |

The decoder is also not standalone hardware: it is driven through the SCP
co-processor over IPI, and the kernel's own reasoning is visible in the vcodec
driver:

```c
} else if (!of_property_read_u32(pdev->dev.of_node, "mediatek,scp",
                                 &rproc_phandle)) {
        fw_type = SCP;
}
...
scp = scp_get(dev->plat_dev);
if (!scp) {
        mtk_v4l2_err("could not get vdec scp handle");
        return ERR_PTR(-EPROBE_DEFER);
}
```

On mainline, with neither series applied, `scp_get()` cannot succeed, the probe
defers forever, and **no `/dev/video*` node is created**. Not a degraded
decoder: no decoder.

> **Why we do not just patch the DTS.** Enabling `&scp` in a mainline overlay
> without the platform-data series would produce a node that cannot bind, and
> with it we would have to ship firmware we may not redistribute (§5) over
> power domains we have not described. On ChromeOS the SCP is already enabled by
> the board, which is another reason our job is smaller there than it looks.

## 5. The firmware: resolved, and it was never the wall

Phase 15 said this firmware could not be redistributed and therefore capped the
whole feature. That was wrong. `mediatek/mt8189/scp.img` is in linux-firmware,
`WHENCE` marks it `Licence: Redistributable. See LICENCE.mediatek for details.`,
and Alpine ships it in **`linux-firmware-mediatek`**. `docs/SCP-FIRMWARE.md` has
the licence text, the permitted use, and why the file stays a package instead of
being vendored here.

So the ordering of the remaining blockers is now: kernel first, kernel second,
and the firmware already installed. Details in §7.

## 6. The userspace half: it must be a *stateless* client

MediaTek's decoder is **stateless**. The kernel does not parse slice headers; the
client supplies per-frame metadata (H.264 SPS/PPS/slice params, VP9 tile and
probability data) through V4L2 requests. Two consequences that decide which
program can drive it:

| Client | API | Can it use MT8189? |
|---|---|---|
| GStreamer `v4l2codecs` (`v4l2slh264dec`, `v4l2slvp9dec`, …) | V4L2 requests, stateless | **yes** — this is the supported client |
| ffmpeg `v4l2_m2m` | V4L2 mem2mem, stateful | **no** — it needs a stateful decoder |
| GStreamer `v4l2h264dec` (the old `gstv4l2` plugin) | V4L2 mem2mem, stateful | **no** |
| VA-API | a driver would have to exist for this SoC | **no** — there is no VA-API driver for mtk-vcodec |

**[SRC]** MediaTek's series sets `.uses_stateless_api = true` in its platform
data and reports fluster results from `GStreamer-H.264-V4L2SL-Gst1.0`. The
`v4l2codecs` element names are from GStreamer's own plugin.

This is why `TARKIN_PKGS_HWVIDEO` ships `gst-plugins-bad` (which contains
`v4l2codecs` in 1.28) and **not** a VA-API stack: installing `ffmpeg` and
declaring victory is precisely the mistake this page is written to prevent.
ffmpeg is in the set for software decoding and for probing, and the tool says so.

## 7. The mainline path, and what it would take

The experimental kernel in `kernel/mainline/` is where this becomes possible,
because it is a kernel we configure. It is now configured for it: the fragment
in `kernel/mainline/config/tarkin-mainline.fragment` has a "video decoding"
block that enables the decoder, the SCP, the rpmsg transport, and the Kconfig
dependencies (`V4L_MEM2MEM_DRIVERS`, `MTK_SMI`) whose absence would silently
drop the driver from the build.

Three things are still missing, and the patch stack names them as two series:

1. **`series/75-scp.series`** — the `mediatek,mt8189-scp` platform data in
   `drivers/remoteproc/mtk_scp.c`. Posted (v2/v3), **not merged**. Without it the
   SCP node has no driver and the decoder still never binds.
2. **`series/50-vcodec.series`** — the `mediatek,mt8189-vcodec-dec` compatible
   in the vcodec driver. Posted (v9), **not merged**.
3. **the SCP firmware**, §5.

Both series are in the stack, so `mainline-patch.sh --plan` lists them and
`--apply` refuses with a named reason rather than producing a kernel whose
decoder node binds to nothing. Both `.series` files are empty on purpose: they
hold URLs of the latest revision, fetched rather than vendored, so their
provenance cannot rot.

## 8. What was changed in this phase

- `rootfs/usr/local/bin/tarkin-video` — new. Reports the four layers separately
  and refuses to call any of them "working". `--probe FILE` runs the stateless
  hardware path and reports what actually happened.
- `TARKIN_PKGS_HWVIDEO` + `install-usb.sh --hwvideo` — the userspace half, opt-in.
- `kernel/mainline/config/tarkin-mainline.fragment` — the decoder, SCP and their
  Kconfig dependencies, with the dependency chain written down.
- `kernel/mainline/series/75-scp.series`, `series/50-vcodec.series` — the two
  posted dependencies, in the stack and in `ORDER.md` rows 8-9.
- `rootfs/usr/share/tarkin/hardware.json` — the `video-decode` feature, with
  `compiled` and `integrated` claimed and `detected` onwards **null**.
- `tests/test-video.sh` — the offline checks (§9).
- **This page's conclusion, corrected.** The first draft said the board disables
  the SCP. §4 now says the opposite, with the quote. The mainline gap is
  unchanged; what changed is that the ChromeOS path is not broken and this
  project simply has not ported it. A test pins the corrected claim.

Nothing here makes a claim about the board. `detected`, `initialised`,
`on_hardware` and `functional` stay null until someone runs a command on a
CM1406 that produces a decoder node, and then decodes a frame through it.

## 9. How the software is tested, and what that proves

`tests/test-video.sh` runs with no Chromebook. It builds fixture sysfs trees and
fake `gst-inspect-1.0` / `v4l2-ctl` binaries and asserts that `tarkin-video`:

- reports "no decoder node" when there is none, and does **not** infer one from
  a loaded module or an installed package;
- reports the decoder node when a fixture provides one, and still says that
  nothing has decoded anything;
- refuses to claim a working hardware path when the node exists but no stateless
  client is installed;
- exits 3 off-board, so CI can never turn it into a hardware result;
- never reports hardware decoding as confirmed without `--probe`;
- keeps the documents honest: the page must still quote the board's `&scp`
  override, must not drift back to "the board disables it", and the inventory
  must agree with it;
- never lets a vendor `scp.img` into the tree, and never has the installer fetch
  one it is not allowed to fetch.

That is a test of the *tool's honesty*, not of the hardware. It is the only kind
of test that can run here, and it is stated as such.

## 10. For the physical tester

```sh
sudo tarkin-video                 # the four layers, on your machine, with your kernel
sudo tarkin-video --json          # the same, for a report
sudo tarkin-video --probe clip.h264   # only meaningful if a decoder node exists
```

What you should see depends on the kernel, and the two differ:

- **Stock ChromeOS kernel (6.6.147):** a `mtk-vcodec-dec` node is *expected* —
  the board enables the SCP. If it is missing, something is wrong (firmware
  absent, or the SCP failed to boot) and `dmesg | grep -i scp` will say which.
- **The mainline kernel in this repository:** no node is expected until
  `series/50-vcodec`, `series/75-scp` and `scp.img` are all supplied. Seeing one
  without them would be surprising enough to warrant checking `uname -r`.

Either way, record `uname -r`, the full output, and
`dmesg | grep -i -e vcodec -e scp -e rproc`. "Software decoding is what is
available" is only the right conclusion on mainline.

Do not report "hardware decoding works" from a `gst-launch` that ran without
error: a pipeline that falls back to a software decoder also succeeds. The only
acceptable evidence is `v4l2slh264dec` doing the work (which `tarkin-video
--probe` checks by using that element and nothing else) plus the absence of a
software decoder in `GST_DEBUG=3` output.
