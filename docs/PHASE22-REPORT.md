# Phase 22 — MT8189 hardware video decode

Baseline `132bb03` (phase 21). Branch
`arena/928e7073-postmarketos-sur-google-tarkin`.

> **Historical document.** This records what was built, read and checked during
> phase 22, against baseline `132bb03`. No CM1406 was available: nothing below
> was run on the board, and **no kernel was compiled here** — this environment
> has neither a kernel source tree nor an aarch64 toolchain, nor `dtc`. Every
> statement is about code, about upstream sources read at a named ref, and about
> checks that run without silicon. It is kept for the audit; the current state is
> the README.

> **What "done" means in this phase.** Not "video decodes". The criterion was
> that every layer between the silicon and a decoded frame is either **present
> and traceable to a real source**, or **named as missing with the reason**. A
> phase that produced a decoder node, a config option and a package list and
> called it working would have failed this bar, because each of those three can
> be present while no frame ever decodes — and on this SoC, three of them are.

## 1. Phase 21 result, for the handoff

| | |
|---|---|
| Phase 21 commits | `6871935`, `82c619e`, `21d3d05`, `132bb03` |
| CI | run `47512156430` @ `21d3d05` — **success ×3** |
| Local suite | 32 suites, **540 tests, 533 passed, 0 failed, 7 skipped** |

## 2. What this phase did, in one paragraph

The MT8189 decoder was reachable in principle and unreachable in practice: the
two series that would have supplied it (`series/50-vcodec`, `series/75-scp`)
have no fetchable URL — both are still under review with open maintainer
objections — and both were empty stubs. Phase 22 vendored the four patches the
reference port actually runs on this SoC, verified they chain onto each other
file by file, verified they still apply to current upstream, registered them at
positions 11–14 of the patch stack, added the SCP device tree node whose every
dependency exists, completed the kernel configuration including the one symbol
this project's own patches create, added the VA-API userspace packages with the
tiled-format backend declared and isolated, and wrote a capability reporter that
states the three real limits of this hardware instead of the driver's advertised
set.

## 3. The patches

`kernel/mainline/patches/quigon/`, byte-identical in `reference/`.

| # | Patch | SHA-256 | Files | Hunks |
|---|---|---|---|---|
| 11 | `mainline-mt8189-vcodec.patch` | `0d0f453df4ad…` | 13 | 27 |
| 12 | `mainline-mt8189-vdec-gce-fixes.patch` | `6000763f9647…` | 4 | 9 |
| 13 | `mainline-mt8189-vcodec-wip.patch` | `057a3ff794b1…` | 7 | 13 |
| 14 | `mainline-mt8189-vdec-working.patch` | `528c7d832858…` | 4 | 7 |

Origin: `github.com/zoan37/lenovo-slim3-chromebook-omarchy` @ `27ba99f3`,
`port/quigon/patches/`. GPL-2.0 (derivative of the kernel). Recorded in
`quigon/PROVENANCE.txt` with the full hashes, the role of each patch, and the
note that they are **not** rebased — unlike the phase-20/21 patches, these four
needed no work, because they apply as written.

**They chain exactly.** For every file, patch *n*'s pre-image hash equals patch
*n−1*'s post-image hash. Checked programmatically, and pinned by
`tests/test-phase22.sh`.

**They apply to current upstream.** Verified with `git apply --check` against
`torvalds/linux` master: every media, remoteproc, mailbox and both devicetree
binding hunks apply. The only failures are
`drivers/clk/mediatek/{Kconfig,Makefile}` and the missing
`include/dt-bindings/clock/mediatek,mt8189-clk.h` — all three created by
`series/20-clocks`, i.e. an ordering constraint already documented in
`ORDER.md`, not damage.

They supersede `series/50-vcodec` and `series/75-scp` in practice: patch 11
contains `mt8189_of_data` and the `mediatek,mt8189-scp` match entry, so the SCP
binds from the import rather than from a series that cannot be fetched.

## 4. What is implemented

**Device tree** (`kernel/mainline/dts/mt8189-tarkin.dts`)
- `scp@1c400000` — `mediatek,mt8189-scp`, sram `0x1c400000+0x60000` plus cfg
  `0x1cb20000+0xe0000`, `GIC_SPI 516`, clock `"main"` = `CLK_VLP_CK_SCP_SEL`
  from `vlpckgen`, `firmware-name = "mediatek/mt8189/scp.img"`,
  `memory-region = <&scp_mem_reserved>`, **`status = "disabled"`**.
- `dt-bindings/memory/mediatek,mt8189-memory-port.h` included — the decoder's
  `iommus` are M4U_L4 port numbers and there is no way to write them without it.

**Kernel**
- `kernel/mainline/config/tarkin-mainline.fragment`: `CONFIG_COMMON_CLK_MT8189_VCODEC=y` added
  with the reason written next to it. This is the symbol that is *not upstream*:
  patch 11 creates it. Without it the decoder's clocks never resolve and larb4
  does not probe.
- `kernel/mainline/scripts/mainline-config.sh`: nine video symbols added to `REQUIRED`, so the
  config gate now rejects a tree that has the driver but not the co-processor,
  the transport, the IOMMU/SMI path or the vdec clock.

**Userspace**
- `packages/manifest.sh`: `libva`, `libva-utils` added to `TARKIN_PKGS_HWVIDEO`.
  New `TARKIN_PKGS_HWVIDEO_VAAPI_V4L2_REQUEST` (`libva-v4l2_request`) as a
  separate opt-in list, because it is in Alpine `testing/` and cannot decode
  MM21 without the tiled-format patch. New `TARKIN_VAAPI_DRIVERS_PATH`
  (`/opt/tarkin-va/dri`), so the patched backend never overwrites a system
  libva or Mesa file.

**Tooling**
- `rootfs/usr/local/bin/tarkin-video-capabilities` — new, POSIX sh. Reports the
  decoder node, the OUTPUT/CAPTURE formats actually enumerated, whether MM21 is
  present, the SCP and firmware state, the loaded VA-API driver, whether the
  patched backend is installed, and any SCP crash lines in the log. Then states,
  per codec, what is *advertised* versus what is *possible*. `--json` for
  reports. Exit 0 = node found and read, 1 = no node, 3 = not a CM1406.
  It never claims a decode; a format listed is not a frame decoded.

**Tests** — `tests/test-phase22.sh`, 26 tests, registered in `run-all.sh`.

## 5. What is NOT implemented, and why

This is the part that matters as much as §4.

### The decoder node itself is not in the DTS

`video_decoder@16000000`, `video-codec@16025000`, `smi_larb4@1602e000`,
`vdec_core_clk@1602f000` and the two GCE nodes (`gce_d`, `gce_m`) are **absent**.
Three of their dependencies do not exist in this tree:

| Node | Missing dependency | Why not written |
|---|---|---|
| `video_decoder` | `larb4` in `mm_iommu`'s `mediatek,larbs` | A decoder whose larb is not in the SMMU's list faults on its first buffer. The larb id `SMI_L4_ID` comes from `series/70-smi`, which is an empty stub. |
| `video-codec` | `DRM_FORMAT`-style M4U port numbers from `mediatek,mt8189-memory-port.h` | Same series. The header is included, so the tree will not compile until row 20 is applied — deliberately, so the gap fails at build time rather than as a silent probe deferral. |
| `gce_d`/`gce_m` | `driver`/`mediatek,gce-events` bindings and the cmdq mailbox `of_data` for MT8189 | Patch 12 adds the mailbox hunks; whether the *node* is correct for Tarkin is not attested anywhere I could verify. Writing it would be invention. |
| `vdec_core_clk` | `series/20-clocks` for `mediatek,mt8189-clk.h` | The provider exists in patch 11, but its compatible's `#clock-cells` and gate list are checked against the binding, and I could not run `dtbs_check` here. |

A node pointing at a label that does not exist does not compile; a node pointing
at a hardware block whose data is guessed does not probe, and produces exactly
the "no `/dev/video*`, no error" symptom that cost this project a phase already.
So the SCP node — whose every dependency *is* present — is written, and the rest
is named in a DTS comment and in `ORDER.md`. This is a real gap, not a design
choice, and it is the first item in §7.

### The firmware could not be verified as shipping

`docs/SCP-FIRMWARE.md` and `ORDER.md` both state that
`mediatek/mt8189/scp.img` is in `linux-firmware` under a redistributable licence
and that Alpine's `linux-firmware-mediatek` subpackage carries it. **I could not
confirm that this phase.** `linux-firmware/linux-firmware` returns 404 on the
GitHub API (the project is not mirrored there), `armbian/firmware` has no
`mediatek/mt8189` directory, and no code search for `filename:scp.img mt8189`
returned a hit. The `linux-firmware-mediatek` *subpackage* certainly exists in
aports — that part is verified — but whether it contains this file is not.

So: the package is a real dependency, correctly named, and the path is the one
the reference port uses. Whether `apk add linux-firmware-mediatek` actually puts
a file at that path on this board **is unverified**, and `tarkin-video-capabilities`
reports the file's presence rather than assuming it. This must not be described
as solved until someone checks on a real rootfs.

### The VA-API backend needs a patch that is not packaged here

`libva-v4l2_request` 1.3 exists in Alpine `testing/`, `arch="aarch64"` — checked
against aports. But packaged as-is it has no MM21 support, and this decoder's
CAPTURE queue is MM21-only, so it cannot drive it. The reference port carries a
35.7 KB patch adding the MM21 format, a CPU detile (NEON, banded), DMA-heap
backing, multi-planar CAPTURE handling and H.264 `pic_num` fixups.

**That patch is not imported in this phase.** Stacking it means an APKBUILD in
this repo and a build that this environment cannot run (`meson`, no aarch64
toolchain here) — shipping it unbuilt and untested would be worse than declaring
it missing. The package name and the isolated driver path are declared so the
work has somewhere to land; the patch itself is §7 item 3.

## 6. The capability ceiling — say it plainly

Three independent limits, each of which alone produces a *silent* software
fallback rather than an error:

1. **Pure single core.** MT8189 is `MTK_VDEC_PURE_SINGLE_CORE`. The HEVC and AV1
   backends implement only the LAT+core flow, so the imported patch clears both
   capability bits. This is correct behaviour.
2. **CAPTURE is MM21 only.** MediaTek 8-bit block-tiled NV12. There is no MDP
   node in this SoC's mainline tree, so userspace must detile on the CPU.
3. **MM21 here is 8-bit.** VP9 Profile 2 is 10-bit; it is refused at CAPTURE
   format negotiation.

**Therefore: H.264 8-bit and VP9 Profile 0 decode in hardware. HEVC, AV1 and
10-bit VP9 decode in software.** Not a defect, not a TODO — the shape of the
silicon.

**HEVC must never be advertised**, and that is a safety statement, not caution.
On the reference port HEVC fails at OUTPUT `CREATE_BUFS` (`EINVAL`) and then
crashes the SCP firmware; the watchdog restarts it, `ap_inst_addr` is left
`NULL`, and every subsequent decode times out until reboot. Advertising a codec
we cannot serve costs the user the whole video path, not one file.

Two measured hazards from the same port, recorded so they are not re-diagnosed
from scratch: GStreamer's `v4l2sl*dec` elements decode but read back zeros past
the first 4 KiB page (mmap of an exported CAPTURE dma-buf), and unbinding or
rebinding `mtk-vcodec-dec` while the node is held wedges the machine.

Evidence for all of the above is the reference port's own measured notes
(2026-10-09/10, VA-API output verified bit-exact against software for VP9 and
H.264 1080p60 on the same SoC) plus the driver sources read directly. **None of
it is a measurement on a CM1406.**

## 7. Remaining blockers, in the order they must be cleared

1. **`series/70-smi.series` is empty.** It must supply `smi_larb4`'s
   `SMI_L4_ID`, the `mediatek,mt8189-memory-port.h` header and the MT8189
   `mtk-smi` data. The DTS already includes the header, so the tree will not
   compile until this lands. This is the gate on the decoder *node*.
2. **`series/20-clocks.series` is empty.** Patch 11 edits its Kconfig/Makefile
   and needs its clock header. Row 2 of `ORDER.md`. (`24-scp-clock` is separate
   and in linux-next.)
3. **The MM21 patch for `libva-v4l2_request`** — see §5. Without it VA-API
   cannot drive the decoder at all, whatever the node says.
4. **`mt8189/scp.img` in a redistributable package** — unverified, see §5.
5. **The GCE nodes and the decoder nodes themselves** — attestation needed, see
   §5. Not inventable.
6. Nothing has been compiled, booted, or decoded. The first person with a
   CM1406 and this kernel should expect to debug the DT before expecting a
   frame, and should trust `tarkin-video-capabilities` over this document.

## 8. Files

Added: `kernel/mainline/patches/quigon/mainline-mt8189-{vcodec,vdec-gce-fixes,vcodec-wip,vdec-working}.patch`
(+ `reference/` copies), `rootfs/usr/local/bin/tarkin-video-capabilities`,
`tests/test-phase22.sh`, this file.

Modified: `kernel/mainline/dts/mt8189-tarkin.dts` (SCP node, memory-port include,
video section), `kernel/mainline/config/tarkin-mainline.fragment`,
`kernel/mainline/scripts/mainline-config.sh` (REQUIRED),
`kernel/mainline/scripts/mainline-patch.sh` (STACK),
`kernel/mainline/patches/ORDER.md` (rows 11–14, renumbered tail),
`kernel/mainline/patches/quigon/PROVENANCE.txt` (hashes + rationale),
`packages/manifest.sh`, `docs/HARDWARE-VIDEO-DECODING.md` (§7),
`tests/run-all.sh`, `tests/test-mainline-phase4.sh` (step count, config fixture),
`docs/PHASE22-REPORT.md`.

## 9. Test results

`tests/test-phase22.sh`: **26 tests, 25 passed, 1 skipped.**
The skip is `test_a_compile_happens_if_possible`, which needs a kernel tree and
`aarch64-linux-gnu-gcc`; it skips with that reason rather than passing.

The suite checks, among other things: the four patches parse, chain, and carry
each claimed symbol; the single-core capability mask clears HEVC *and* AV1; they
apply to upstream master with the three known clock failures and no others; the
SCP node's compatible, clock name, firmware path, `reg-names` and memory region
match the driver; the SCP node has **no** `power-domains` (MT8189 has no SCP_SYS
domain — inventing one fails probe with `-EINVAL`); the decoder node is **absent**
so long as larb4 is; no firmware blob is committed or downloaded anywhere; the
capability tool is POSIX sh, invents no value, claims no decode, and states all
three limits.

Full suite: see §10.

## 10. What changed in existing tests, and why it is not weakening

- `tests/test-mainline-phase4.sh` — the plan step count moved 20 → 24 (four
  imported patches) and the "complete config" fixture gained the nine video
  symbols. Both are the *point* of those tests: they exist so the count cannot
  drift silently and so the config gate cannot be loosened. Neither assertion
  was relaxed; both were made stricter in the sense that they now encode the new
  contract.
- Nothing else was loosened, and no test was deleted.
