# Order of the patch stack, and what depends on what

The kernel is built from **one** base tree plus the series and patches below,
applied in this order. The order is not cosmetic: three of the dependencies are
file-level (a patch edits a file that another patch *creates*), and one is a
symbol that only exists once an earlier patch has added it.

`kernel/mainline/scripts/mainline-patch.sh --plan` prints this order, checks
that every file is present, checks the hashes in `quigon/PROVENANCE.txt`, and
runs `lib-patchcheck.py` on each patch. It refuses to apply anything if a
dependency below is not satisfied.

| # | Step | Kind | Files it creates | Depends on |
|---|------|------|------------------|------------|
| 1 | `series/10-dtsi.series` | upstream series (URL) | `arch/arm64/boot/dts/mediatek/mt8189.dtsi`, `mt6359.dtsi` | — |
| 2 | `series/20-clocks.series` | upstream series (URL) | `drivers/clk/mediatek/clk-mt8189*.c` | 1 |
| 3 | `series/30-pinctrl.series` | upstream series (URL) | `include/dt-bindings/pinctrl/mt8189-pinfunc.h` | — |
| 4 | `patches/quigon/mainline-mt8189-gpu.patch` | local | `clk-mt8189-mfg.c`, `mediatek,mt8189-clk.h` | **2** (Kconfig/Makefile context), 3 |
| 5 | `patches/quigon/mainline-mt8189-gpu-ref-mux-mainpll.patch` | local | — | **2** (`clk-mt8189-topckgen.c` must exist) |
| 6 | `patches/quigon/mainline-panfrost-mt8189-suspend.patch` | local | — | **4** (`GPU_PM_DOMAINS_FOR_CLK` is introduced here, and 4 adds the compatible that uses it) |
| 7 | `series/40-display.series` | upstream series (URL) | `drivers/gpu/drm/mediatek/*`, `clk-mt8189-mmsys.c` | **2** |
| 8 | `series/24-scp-clock.series` | upstream series (URL) | `clk-mt8189-scp.c`, `COMMON_CLK_MT8189_SCP` | — |
| 9 | `series/75-scp.series` | upstream series (URL) | `mtk_scp.c` platform data, `mt8189-scp` compatible | **8** (the clock this node consumes) |
| 10 | `series/50-vcodec.series` | upstream series (URL) | `mt8189-vcodec-dec` compatible, decoder pdata | **1** (the node using it), **9** (the SCP phandle) |
| 11 | `patches/quigon/mainline-mt8189-vcodec.patch` | local | `clk-mt8189-vcodec.c`, both video bindings, MT8189 vcodec pdata, **MT8189 SCP of_data** | **2** (Kconfig/Makefile + `mediatek,mt8189-clk.h`), **10** |
| 12 | `patches/quigon/mainline-mt8189-vdec-gce-fixes.patch` | local | — | **11** (same files, later hunks; the GCE/IPI half) |
| 13 | `patches/quigon/mainline-mt8189-vcodec-wip.patch` | local | — | **12** |
| 14 | `patches/quigon/mainline-mt8189-vdec-working.patch` | local | — (quigon DTSI stripped) | **13** |
| 15 | `patches/quigon/mainline-mt8189-display.patch` | local | `mtk_dvo.c`, `phy-mtk-edp.c`, `mt8189-mmsys.h` | **7** |
| 16 | `patches/quigon/mainline-mtk-crtc-route-priv.patch` | local | — | **15** (`mtk_crtc.c`) |
| 17 | `patches/quigon/mainline-mt8189-rdma-golden.patch` | local | — | **16** (`mtk_disp_rdma.c`) |
| 18 | `series/60-pcie.series` | upstream series (URL) | T-PHY bindings | — |
| 19 | `patches/quigon/mainline-pcie-gen3-chromeos-init.patch` | local | — | **18** |
| 20 | `series/70-smi.series` | upstream series (URL) | `mtk-smi` MT8189 data, `mediatek,mt8189-memory-port.h` | **2** |
| 21 | `patches/quigon/mainline-mt8189-smi-bus-sel.patch` | local | — | **20** |
| 22 | `patches/quigon/mainline-mtk-wdt-arm-at-boot.patch` | local | — | — |
| 23 | `patches/quigon/mainline-mtk-wdt-stop-in-sleep.patch` | local | — | **22** (same file, later hunk region) |
| 24 | `patches/quigon/mainline-mt8189-suspend.patch` | local | — | **15**, **18** (`mtk_dp.c`, `pcie-mediatek-gen3.c`) |
| 25 | `dts/mt8189-tarkin.dts` | ours | — | **1, 2, 3, 4, 7, 18, 20, 24** |

Rows 11-14 are the MT8189 video stack, and they exist because rows 9 and 10
never had URLs to fetch. `series/50-vcodec.series` and `series/75-scp.series`
are still empty stubs: the vcodec series (v13) and the SCP series (v3) are both
still under review, and the patchers refuse to guess a URL. Rather than leave
the decoder unreachable, the four patches the reference port measures on real
hardware are imported verbatim and hashed into `quigon/PROVENANCE.txt`. They
supersede rows 9 and 10 where they overlap -- these four also carry the MT8189
SCP `of_data`, so the SCP binds from a local patch instead of a posted series.

**Row 11 needs row 2 first, and that is the one real constraint.** The vcodec
patch edits `drivers/clk/mediatek/{Kconfig,Makefile}` and needs
`include/dt-bindings/clock/mediatek,mt8189-clk.h`; all three are created by
`series/20-clocks.series`. Verified by `git apply --check` against current
master: every media, remoteproc, mailbox and binding hunk applies, and only
those three files fail. That is an ordering fact, not damage to the patch.

## Why the video decoder is now seven rows and not one

Steps 8, 9, 10 and 11-14 add the MT8189 video decoder, and the split is not
cosmetic. (Steps 9 and 10 are the posted series that never got URLs; step 11
is the imported patch that replaces them in practice. Read the paragraph below
as the reason the *ordering* looks like this, then note that row 11 already
contains what rows 9 and 10 promised.)
Step 8 is the SCP's clock provider, which is a real dependency and the one that
is easiest to miss: `mtk_scp` probes for its clock before it looks for firmware,
so without a registered provider it fails early and the only symptom is a
decoder that never appears. A `CONFIG_COMMON_CLK_MT8189_SCP=y` in our fragment
does nothing unless a series adds the driver that symbol selects.

Steps 9 and 10 then split the co-processor from the decoder. The
decoder node in the device tree says `mediatek,scp = <&scp>`; the vcodec driver
probes that phandle and returns `-EPROBE_DEFER` when nothing has bound it. So a
tree with the decoder compatible and no SCP platform data builds a kernel whose
decoder node silently never binds -- the symptom is "no /dev/video*" and no
error, which is precisely the kind of failure that gets misdiagnosed as a
missing config option. Row 9 (`mtk_scp.c` platform data) comes before row 10 for
that reason, and row 8 comes before both.

The SCP firmware itself (`mediatek/mt8189/scp.img`) is not part of any of these
series and is not in this repository -- but it is no longer a blocker. It is in
linux-firmware marked "Licence: Redistributable", and Alpine ships it in
`linux-firmware-mediatek`, so it is installed as a package rather than
republished here. `docs/SCP-FIRMWARE.md` has the licence text and the reasoning;
phase 15's "not redistributable" conclusion was wrong.

## Why the quigon DTS files are not in this table

`patches/quigon/mainline-mt8189-suspend.patch` touches `mt8189-quigon-*.dts*`.
Those files belong to *another board*: they must not be applied to a Tarkin
tree, and the patcher strips them (`mainline-patch.sh --no-dts`), leaving the
driver hunks. The four driver hunks it does carry (DP, PCIe, xHCI, pm-domains
header) are wanted; the DTS hunks are not. This is why the stack is applied file
by file and hunk by hunk rather than with a blanket `git apply`.

## What is *not* here, deliberately

* **No ethernet/audio/HDMI/USB-C-DP/codec patches.** They exist in quigon
  (16 more files) and none of them is needed to reach a console, a panel, a GPU
  or a video decoder. Applying them would add review surface and failure modes
  for no result. Note that video is *not* in that list any more: the decoder is
  rows 8-9 above, because it is reachable with two posted series rather than a
  local port.
  `docs/QUIGON-ANALYSIS.md` lists them with the reason each was left out.
* **No modification of `panfrost_gpu.c`.** Adding MT8189 to the GPU ID table is
  the one thing that would make a wrong GPU "work" silently. It is not done, and
  `mainline-patch.sh --check` fails if such a hunk appears. See
  `docs/GPU-COMPATIBILITY.md`.
* **No `--flags 1`, no firmware write, no eMMC node.** Not a patch subject.
