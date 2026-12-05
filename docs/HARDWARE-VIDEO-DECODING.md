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
`kernel/mainline/`, and that kernel has these separate gaps (three series and a
clock provider; the firmware is no longer one of them):

| Gap | State | Consequence |
|---|---|---|
| `mediatek,mt8189-vcodec-dec` compatible | Series posted to v9, **not merged** | the driver does not know the SoC |
| `mediatek,mt8189-scp` platform data | Series posted, **not merged** | the SCP node has no driver |
| `mediatek/mt8189/scp.img` | **not a gap any more** — redistributable and packaged (§5) | nothing: `apk add linux-firmware-mediatek` |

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

## 6. The userspace half — and phase 16 got this wrong

MediaTek's decoder is **stateless**. The kernel does not parse slice headers; the
client supplies per-frame metadata (H.264 SPS/PPS/slice params, VP9 tile and
probability data) through V4L2 requests. That much was right.

What was wrong: phase 16 listed "VA-API | there is no VA-API driver for
mtk-vcodec | **no**" and shipped `gst-plugins-bad` as the only client. There *is*
a VA-API driver that works on this decoder, and it is the reason Chrome decodes
on the GPU on this hardware. It is `sofus13/libva-v4l2_request` 1.3, patched.

### The driver that actually works

`zoan37`'s project carries `port/quigon/patches/libva-v4l2-request-mtk-mm21.patch`
(1040 lines, MIT) against `libva-v4l2_request` tag **1.3** (sha256
`3670a1712f9f0a5a61bd44a781eba81dd9b2e0fd8271417ca8a9fbbed9dccfe9`). It is not a
few compatibility fixes; each hunk is a real gap that stops the generic V4L2
request driver from working on `mtk-vcodec-dec`:

| Hunk | Why it is needed |
|---|---|
| MM21 format entry + CPU detiler | the decoder's CAPTURE format is **MM21 only** — tiled luma 16×32, interleaved chroma 16×16 — and VA has no MM21 fourcc, so it goes through the conversion chain |
| `convert_cpu()` detailes into NV12 | NEON, 64-byte loads; 6 ms → 1.7 ms per 1080p frame once CAPTURE is allocated `V4L2_MEMORY_FLAG_NON_COHERENT` |
| NV12 backing from `/dev/dma_heap/system` | the driver would otherwise allocate NV12 on the decoder's own CAPTURE queue, which only does MM21 |
| multi-planar CAPTURE QBUF/DQBUF | `length` was hardcoded to 1; MM21 has 2 planes, so every queue returned `EINVAL` |
| H.264 `pic_num` = `FrameNumWrap` | the driver passed the raw `frame_num`; with B-pyramids it wraps at 16 refs and the firmware picks wrong references (visible smears from ~frame 25) |
| no 10-bit/HEVC profiles | a MM21-only decoder advertises none. 10-bit VP9 fails to select a format; **HEVC trips the SCP watchdog and wedges the decoder until reboot** |

Verified by its author with `ffmpeg -hwaccel vaapi … -f framemd5` against
software decode: **VP9 1080p60 and H.264 High 1080p60 with B-pyramids, bit-exact
for all 600 frames each**. Chrome's own `VaapiVideoDecoder` then uses it:
1080p60 VP9 went from **1.97 cores to 0.49 cores**.

### The correct client table

| Client | API | Can it use MT8189? |
|---|---|---|
| Chrome / Chromium `VaapiVideoDecoder` | VA-API, via the patched driver | **yes — measured bit-exact, on this SoC** |
| `ffmpeg -hwaccel vaapi` with the patched driver | VA-API | **yes** — and it is the verification tool |
| GStreamer `v4l2codecs` (`v4l2slh264dec`, `v4l2slvp9dec`) | V4L2 requests, stateless | **decodes**, but the frames read back wrong on this kernel (an `mmap` of the exported CAPTURE dma-buf is zero past the first 4 KiB page) |
| ffmpeg `v4l2_m2m`, `v4l2h264dec` | V4L2 mem2mem, **stateful** | **no** — the decoder is stateless |
| VA-API *without* the patch | — | no: no MM21, no NV12 backing |

### Building it

`scripts/hardware/build-libva-mtk.sh` is that recipe, with the patch's
provenance and hash pinned:

```sh
scripts/hardware/build-libva-mtk.sh --check      # node? firmware? tools? patch?
scripts/hardware/build-libva-mtk.sh --build --patch /path/to/mm21.patch
scripts/hardware/build-libva-mtk.sh --test       # vainfo through the driver
```

It refuses a patch whose SHA-256 is not the audited one, builds into its own
prefix, and installs nothing system-wide. `--test` reports the profiles the
driver advertises and then says, in as many words, that **a profile list is not
a decode** — the bit-exactness check is the `framemd5` comparison the reference
performed, not a `vainfo` line.

### What the package set is and is not for

`TARKIN_PKGS_HWVIDEO` still ships `gst-plugins-bad` and ffmpeg, and that is
right for probing and software decode. What it must not do is imply that
installing them is the fix. The fix is a driver built against `libva` and
pointed at the decoder.

### What this means for the kernel decision

Everything above runs on the **ChromeOS kernel this project already boots**. No
mainline series, no Panfrost, no SCF clock provider. The mainline picture in §7
is real and unchanged, but it is the *long-term* path, not the gate on hardware
video decode.

## 7. The mainline path: three series, none merged -- and phase 22's import

**Phase 22 changed the conclusion of this section.** The three series below are
still unmerged and still have no stable URL, so the decoder would have stayed
unreachable indefinitely. It no longer has to: the four patches the reference
port actually runs are now vendored in this repository, hashed, and placed in the
stack. Everything in this section about *why upstream has not taken them* is
still true and still worth knowing; read it as the reason the patches are
imported rather than fetched.

The four are `mainline-mt8189-vcodec.patch`, `-vdec-gce-fixes`, `-vcodec-wip`
and `-vdec-working`, at `kernel/mainline/patches/quigon/`, positions 11-14 in
`ORDER.md`, hashes in `PROVENANCE.txt`. They chain on each other file by file.
They also carry the MT8189 SCP `of_data` that `series/75-scp` was supposed to
provide, so the two empty series are now superseded in practice rather than
merely stuck.

This is where phase 15 was thinnest. It said "two posted series". Reading the
list properly, and checking torvalds/master directly, there are **three**
dependencies and one of them was not being applied at all.

| # | Series | State (2026-12-04) | What stops it landing |
|---|---|---|---|
| 8 | `series/24-scp-clock` | in **linux-next**, not in a release | nothing known; it is queued |
| 9 | `series/75-scp` | posted to **v3** (Huayu Zong, 2025-11-10) | maintainer asked for generic helper names |
| 10 | `series/50-vcodec` | posted to **v13** (Kyrie Wu, 2026-11-28) | devicetree-binding objection, open |

`scripts/hardware/verify-upstream.sh` re-checks this against torvalds/linux, so
the table cannot rot silently. At the time of writing it reports the highest
decoder compatible upstream as `mt8195` — there is no `mt8189` entry.

### The series phase 15 did not know about

`clk-mt8189-scp.c`, "clk: mediatek: Add MT8189 SCP clock support"
(Louis-Alexis Eyraud, Collabora). `mtk_scp` requests its clock **before** it
loads firmware, so with no provider it fails at that point and the decoder never
appears. The symptom is identical to the missing platform data, which is why this
cost a whole phase to notice. Our fragment had been setting
`CONFIG_COMMON_CLK_MT8189_SCP=y` since phase 15, which reads like the
dependency was handled; it was not, because a CONFIG symbol only selects a driver
that some series has to add first, and torvalds/master has no MT8189 clock files
at all. The stack now applies this series first (step 8).

### What the reviewers actually said

Not summarised — quoted, because "in review" flatters both of them:

- **`mtk_scp.c`**, Mathieu Poirier, 2025-11-17: *"This is the last patchset I
  accept for this driver where the name of the functions don't match the
  mt\*\*\*\*_of_data. [...] Functions that are re-used need to be given generic
  names."* The MT8189 platform data calls `mt8192_scp_irq_handler`,
  `mt8195_scp_clk_get` and friends. Renaming them touches every SoC's of_data,
  which is why it has not happened.
- **`mtk8189-vcodec-dec` binding**, Rob Herring, 2026-12-02 on v13: *"If this was
  based on my fix, there is no allOf... Why define the names twice?"* The
  binding re-adds an if/then schema he had removed and lists the MT8189
  clock-names in two places. Until that is fixed the binding half will not be
  taken.

So "posted" is doing a lot of work in the phase 15 table. Both series need
rework that is not ours to do.

### What the mainline fragment now enables

`kernel/mainline/config/tarkin-mainline.fragment` sets the decoder, the SCP, the
clock provider and the rpmsg transport, with the `depends on` chain written out
next to them — because a missing parent silently drops the driver from the build
rather than failing it.

### And the firmware is not the problem any more

Phase 15 treated `scp.img` as the hardest blocker. It is a `licence` line and a
package name: see `docs/SCP-FIRMWARE.md`. The ordering of what remains is
entirely kernel-side:

1. `24-scp-clock` — queued, should just apply.
2. `75-scp` — needs the helper rename, by someone with the time to touch every
   MediaTek SoC's SCP data.
3. `50-vcodec` — needs the binding argument resolved.

None of the three is in this repository's gift. What *is* in its gift — naming
them, ordering them, and making their absence a testable fact rather than a
memory — is done.

### What phase 22 does about it

The import makes the decoder *bindable*. It does not make it *sufficient*: the
stack stops at the driver, and the parts that are still missing are listed in
`docs/PHASE22-REPORT.md` rather than papered over. The two that matter:

* **No `larb4`, no GCE node, no `vdec_core_clk` node in our DTS yet.** They are
  in `ORDER.md` rows 20 (SMI) and 11 (vdec clock), and the decoder node that
  would consume them is deliberately *not* written into `mt8189-tarkin.dts` —
  a node pointing at a label that does not exist does not compile, and a node
  pointing at a larb that is not defined does not probe. The SCP node *is*
  written, because every one of its dependencies exists.
* **`mediatek,mt8189-memory-port.h` is not in this tree.** The decoder's
  `iommus` are M4U_L4 port numbers and they come from `series/70-smi`. The DTS
  includes that header, so the tree does not compile until row 20 is applied.
  That is intentional and is stated in the DTS comment, not discovered at build
  time.

### The capability ceiling, which is not a bug

Whatever the driver advertises, three limits stack and each one alone produces a
silent software fallback:

1. **Pure single core.** MT8189's decoder is `MTK_VDEC_PURE_SINGLE_CORE`; the
   HEVC and AV1 backends only implement the LAT+core flow. The imported patch
   clears those capability bits. That is correct, not a regression: addressing
   them anyway crashes the SCP firmware (below).
2. **CAPTURE is MM21 and nothing else.** MM21 is MediaTek's 8-bit block-tiled
   NV12. There is no MDP node in this SoC's mainline tree to convert it, so
   userspace must detile on the CPU. Stock libva has no V4L2-stateless driver at
   all; `libva-v4l2_request` does, but as packaged it does not know MM21.
3. **MM21 here is 8-bit.** VP9 Profile 2 is 10-bit and is refused at CAPTURE
   format negotiation. YouTube serves Profile 2 for many sources, so "VP9
   hardware decode" is true for Profile 0 and false for Profile 2.

So the honest statement is **H.264 8-bit and VP9 Profile 0 decode in hardware;
HEVC, AV1 and 10-bit VP9 decode in software.** `tarkin-video-capabilities`
reports exactly this per machine and distinguishes "advertised" from "possible".

**HEVC must stay unadvertised, and this is not caution.** On the reference
port, HEVC fails at OUTPUT `CREATE_BUFS` with `EINVAL` and then crashes the SCP
firmware; the watchdog restarts it, `ap_inst_addr` is left `NULL`, and *every*
subsequent decode times out until the machine reboots. That is a whole-system
failure caused by offering a codec we cannot serve.

Two more measured hazards from the same port, both of which look like a broken
decoder rather than a tooling bug: GStreamer's `v4l2sl*dec` elements decode but
read back zeros past the first 4 KiB page (an mmap-of-exported-dmabuf bug on
this kernel), and unbinding/rebinding `mtk-vcodec-dec` while `/dev/video5` is
held wedges the machine. Neither is ours to fix here; both are written down so
they are not re-diagnosed from scratch.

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
- `series/24-scp-clock.series` — **phase 16**: the SCP clock provider, a
  dependency neither of the other two series names (§7).
- `rootfs/usr/local/bin/tarkin-firmware` — **phase 16**: the firmware check,
  separate from `tarkin-video` because "no decoder node" and "no firmware" are
  different problems with different fixes.
- `scripts/hardware/verify-upstream.sh` — **phase 16**: turns §7's table into a
  command, so it cannot go stale.
- `linux-firmware-mediatek` in `TARKIN_PKGS_HWVIDEO` — **phase 16**: the
  decoder's co-processor firmware, installed as a package (docs/SCP-FIRMWARE.md).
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

**On the stock ChromeOS kernel, this is the test that matters**, and it needs no
mainline kernel at all:

```sh
apk add linux-firmware-mediatek     # or: tarkin-firmware --install
tarkin-firmware                    # the SCP image must be present
sudo tarkin-video                  # a mtk-vcodec-dec node is EXPECTED here
sudo tarkin-video --probe clip.h264
v4l2-ctl --list-devices            # the node, by name
gst-inspect-1.0 v4l2codecs         # the only client that can drive it
```

If the node is **missing** on ChromeOS, that is the interesting result: the
board enables `&scp`, so something in the firmware path is broken, and
`dmesg | grep -i -e scp -e vcodec -e rproc` will say which.

On the **mainline kernel in this repository**, no node is expected until all
three series of §7 are applied. Seeing one without them would be surprising
enough to check `uname -r`.

Either way, record `uname -r`, the full output, and
`dmesg | grep -i -e vcodec -e scp -e rproc`.

Do not report "hardware decoding works" from a `gst-launch` that ran without
error: a pipeline that falls back to a software decoder also succeeds. The only
acceptable evidence is `v4l2slh264dec` doing the work (which `tarkin-video
--probe` checks by using that element and nothing else) plus the absence of a
software decoder in `GST_DEBUG=3` output.
