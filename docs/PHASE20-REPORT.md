# Phase 20 — hardware integration and desktop enablement

Baseline `0d1f71a` (phase 19.1). Branch
`arena/928e7073-postmarketos-sur-google-tarkin`.

> **Historical document.** This records what was built and measured during phase
> 20, against baseline `0d1f71a`. No CM1406 was available: every statement below
> is about code and about other people's sources, never about a running machine.
> It is kept for the audit and the numbers; the current state is the README.
>
> **Read this before the status table.** No CM1406 was available for this phase,
> and none of the work below was run on the board. Everything labelled
> IMPLEMENTED, BUILT or DETECTED is a statement about code and about what other
> people's sources say; nothing here is FUNCTIONAL or HARDWARE-VERIFIED.
> `HARDWARE-VERIFIED` appears in this document only as the name of a status the
> tooling can report, never as a thing that happened.

---

## 1. What this phase actually found

Four defects, in the order they matter. Two were in the repository and would
have cost a physical test session each; two were in my own new code and were
caught by its tests before they were committed.

### 1.1 The MT8189 GPU patch did not parse

`kernel/mainline/patches/quigon/mainline-mt8189-gpu.patch`, present since
phase 15:

```
$ git apply --numstat mainline-mt8189-gpu.patch
error: corrupt patch at line 23

$ patch -p1 < mainline-mt8189-gpu.patch
patch: **** malformed patch at line 18: +	  Enable this together with DRM_PANFROST...
```

Two hunk headers disagreed with their own bodies: the Kconfig hunk claimed
`-883,6 +883,12` and carried 17 added lines; the `dt_match` hunk claimed
`-1152,7 +1163,7` with 8 lines on each side.

That patch is the one that teaches panfrost the `mediatek,mt8189-mali`
compatible. Without it the GPU node binds to nothing — or, because the node's
second compatible is `arm,mali-valhall-jm`, it falls through to panfrost's
`default_data`: **one optional power domain, no domain names**.

> **Correction (phase 21).** This section first claimed that the fallback then
> "probes, looks alive, and sequences the wrong rails". That is wrong. Upstream
> `panfrost_pm_domain_init()` refuses a DT whose `power-domains` count differs
> from the platform data:
> `if (num_domains != pfdev->comp->num_pm_domains) ... return -EINVAL;` with
> `Incorrect number of power domains: %d provided, %d needed` in `dmesg`.
> With two domains in the node and one in `default_data`, the probe **fails
> cleanly**: no render node, an explicit error. The fallback only misbehaves
> silently on a DT that also declares <= 1 domain. Phase 21 keeps the accurate
> version in `docs/GPU-PANFROST.md` section 3.1 bis and backs it with the named
> `mediatek_mt8189_data` platform data.

Nothing in the suite had ever read a patch as a patch. Fixed, and now asserted.

### 1.2 Hashing the wrong copy

`PROVENANCE.txt` pinned the sha256 of the working patches. That made a correct
rebase impossible to land honestly: either the build failed for a good fix, or
somebody edits the recorded hash until it matches and the record becomes a lie.
Phase 20 split the two: `reference/` holds the eleven patches byte for byte as
the reference project wrote them, `PROVENANCE.txt` hashes *those*, and the one
rebased working patch is recorded as rebased with its reason. Both checkers
(`mainline-patch.sh --check`, `mainline-check.sh --chain`) now read
`reference/` and print which working patches diverge.

### 1.3 Two bugs in `tarkin-doctor`, caught by its own tests

- Board detection used `case "$MODEL" in *"[Tt]arkin"*)`, which is a **glob**:
  a bracket expression matches one character from the set, but the quoting made
  it match the literal text `[Tt]arkin`. On a real board it would have said "not
  a Tarkin" and stopped.
- The `--json` output was hand-built with `printf`. `/proc/device-tree/
  compatible` is NUL-separated, so the string arrives with trailing spaces and
  embedded NULs, and the result was not JSON. It goes through `python3` now and
  says so if `python3` is missing rather than emitting something that only
  looks like JSON.

### 1.4 A test that skipped when it should have failed

`tests/test-phase12-recovery.sh` cached its busybox-only `PATH` in the same
directory its `EXIT` trap deletes. On a second run the directory existed but was
empty, the guard `[[ ! -x "$bb/grep" ]]` never fired, and the test returned
"skip" — which `run-all.sh` counts as skipped, not failed. It now rebuilds
whenever an applet is missing.

---

## 2. GPU — status, with the sources behind it

Verified in `torvalds/master`, by reading the files:

| Fact | Where | Consequence |
|---|---|---|
| panfrost declares `DRIVER_RENDER \| DRIVER_GEM \| DRIVER_SYNCOBJ` | `drivers/gpu/drm/panfrost/panfrost_drv.c` | **the render node comes from panfrost binding**, not from mediatek-drm |
| mediatek-drm declares only `DRIVER_MODESET \| DRIVER_GEM \| DRIVER_ATOMIC` | `mtk_drm_drv.c` | KMS alone never produces `/dev/dri/renderD*` |
| `mediatek,mt8370-mali` is in `dt_match[]` with `mediatek_mt8370_data`, `.num_pm_domains = 2`, names `core0/core1` | `panfrost_drv.c` | the data MT8189 needs already exists upstream |
| `arm,mali-valhall-jm` maps to `default_data`, `.num_pm_domains = 1`, `pm_domain_names = NULL` | `panfrost_drv.c` | the fallback silently under-provisions the domain list |
| `mediatek,mt8189-mali` is **not** in `dt_match[]` | `panfrost_drv.c` | the DT compatible binds to nothing without our patch |
| the binding's valhall `oneOf` lists mt8188, mt8192, mt8370 and not mt8189 | `arm,mali-bifrost.yaml` | `dtbs_check` rejects our DT until the binding patch lands |

**Status: BLOCKED UPSTREAM**, precisely: panfrost needs one `of_match` entry and
the binding needs one enum member. Both are one-liners, both are in the local
stack, and neither is in a release tree.

### The render node, and where it comes from

This is worth stating because two phases of documents have been slightly wrong
about it. On the ChromeOS kernel, `/dev/dri/card0` exists as a KMS device and
`mediatek-drm` does not ask for `DRIVER_RENDER`, so **there is no render node and
Mesa has no device**. The reference project's `/dev/dri/renderD128` comes from
its EGL shim: `bringup/egl-mali-shim.c` returns that literal string for
`EGL_DRM_RENDER_NODE_FILE_EXT`. Phase 20 does not do this, and could not: a
string returned by a shim is not a node the kernel created.

### What was added to check it

`tarkin-gpu-preflight --tree <kernel> [--config .config]` reads a prepared
source tree and refuses when these disagree:

1. the DT's first GPU compatible exists in `panfrost_drv.c`;
2. the data symbol it points at declares as many power domains as the node lists;
3. `power-domain-names` has one name per domain (the driver matches by name);
4. the binding permits the string;
5. `CONFIG_DRM_PANFROST` and `CONFIG_PM_DEVFREQ` are set.

It exits 1 with the file and line to fix, and on success prints "this says the
pieces AGREE, not that the GPU works". Both directions are tested.

---

## 3. Video decoding — status

| Step | State | Evidence |
|---|---|---|
| decoder in the SoC | yes | the MT8189 has a VDEC; the ChromeOS DT describes it |
| driver merged | **no** | `mtk_vcodec_dec_drv.c` `dt_match[]` stops at `mediatek,mt8188-vcodec-dec` |
| series posted | yes, v13 | open review: the binding re-adds an `allOf` schema the maintainer removed |
| SCP platform data merged | **no** | `mtk_scp.c` has of_data for 8183/8186/8188/8192/8195; not 8189 |
| SCP firmware redistributable | yes | `linux-firmware` `WHENCE` says Redistributable; Alpine packages it |
| stateless client packaged | yes | `gst-plugins-bad` provides the v4l2codecs plugin |
| frames decoded in hardware | **not on this project** | reference project measured it on the ChromeOS kernel; we have not |

The Kconfig chain was verified against upstream rather than assumed:
`VIDEO_MEDIATEK_VCODEC` depends on `V4L_MEM2MEM_DRIVERS`, `MTK_IOMMU`,
`MTK_SMI` and `VIDEO_MEDIATEK_VPU || MTK_SCP`. The fragment sets all of them.

**Status: IMPLEMENTED in the build, BLOCKED UPSTREAM in the kernel.** No new
claim is made. `tarkin-video --probe FILE` remains the only thing that can
establish a decoded frame, and it has never been run on this board.

---

## 4. Audio — status, and the honest blocker

| Half | State |
|---|---|
| codec | **exists upstream.** `sound/soc/codecs/rt5645.c` `rt5645_of_match[]` lists `realtek,rt5650`, verified in source |
| SoC platform | exists upstream: `sound/soc/mediatek/mt8189/` has the AFE, DAI and register definitions |
| machine driver | **does not exist.** That directory contains `mt8189-nau8825.c`; `mt8189-rt5650.c` is a 404 |
| UCM | written, DPCM-aware (two back ends, `I2SOUT0_BE` / `I2SIN0_BE`) |

So the sound card cannot bind on mainline, and the ChromeOS kernel is where the
reference project's working audio comes from. Writing an mt8189-rt5650 machine
driver here would be inventing a patch to work around missing upstream, which
this phase is explicitly not allowed to do, and it could not be verified.

**Status: BLOCKED UPSTREAM.** The device tree keeps the codec node, because the
hardware is there and the codec binds by itself; the node's comment says it
proves no sound card.

---

## 5. Desktop status

Unchanged decisions, now with an upstream reason attached:

| Desktop | On the ChromeOS kernel | On a mainline kernel with the GPU stack applied |
|---|---|---|
| XFCE | can start (X11, software) | can start |
| Minimal X11 | can start | can start |
| KDE Plasma | **cannot start** — KWin 6 has no CPU compositor; `QPainterCompositing` is an empty branch in `Compositor::createRenderer()` | can start *if* a render node exists |
| GNOME | **cannot start** — mutter needs `EGL_KHR_platform_gbm`, which llvmpipe does not provide | can start *if* a render node exists |

Phase 20's GPU work does not remove the blocker on the kernel we boot, because
that kernel's render node needs the upstream entries in §2. What it does is make
the blocker checkable before a build and reportable after one. `respawn_max=5`,
the console fallback and `desktop-cannot-start` are all untouched from 19.1.

**No silent substitution, still.** Choosing Plasma installs Plasma.

---

## 6. Diagnostics

`tarkin-doctor`, new, ships in `rootfs/usr/local/bin/` (the installer copies
`rootfs/.` wholesale, so no installer change was needed).

Six statuses, defined in the tool's own header and enforced by a test:

`IMPLEMENTED` · `BUILT` · `DETECTED` · `FUNCTIONAL` · `HARDWARE-VERIFIED` · `BLOCKED`

Sections: board, kernel, GPU, video, audio, network, power/battery/thermal,
desktop, missing dependencies. Modes: `--short`, `--section`, `--json`.

Its rules, which the tests check rather than assume:

- no `FUNCTIONAL` line without a measurement in that run (the GPU renderer is
  *asked for*, not inferred from a node's existence);
- `BLOCKED` always carries a reason;
- `/dev/mali0` is described as "vendor kbase, NOT a DRM renderer" and never
  counted as a render node;
- a board that is not a Tarkin exits 3 while still printing the report, because
  a report about the wrong machine is worse than none.

---

## 7. Installer

**No change.** `bootstrap.sh`, `install-usb.sh` and `install-emmc.sh` are
untouched. The only installer-relevant fact is that new files under `rootfs/`
are copied by the existing `cp -R "$REPO_ROOT/rootfs/." "$MNT/"`, which is why
this phase could add two tools without touching a script that has spent two
phases being hardened. eMMC remains unclaimed and untouched.

---

## 8. Tests

`tests/test-phase20.sh` — **21 assertions**:

- every kernel patch parses (`git apply --numstat`)
- the reference copies are the originals, and all are in PROVENANCE
- the GPU patch is a recorded rebase, not a silent divergence
- every patch is named in `ORDER.md`
- panfrost is taught the MT8189 compatible, and the DT keeps the valhall fallback
- the DT lists as many GPU power domains as the driver data expects
- the preflight rejects an unpatched tree, accepts a coherent one, refuses a missing one
- the doctor refuses a foreign board; spots a missing render node; never claims
  FUNCTIONAL unmeasured; uses only the six statuses; does not mistake kbase for
  a renderer; honours `--section`; emits valid JSON
- the fragment pins the GPU and video Kconfig chain, and does not enable config
  symbols for drivers that do not exist
- the gap analysis exists and cites its sources; the report separates proof from packaging

Two existing suites were amended, neither to hide a failure:

- `test-mainline-phase4.sh`: provenance now checked against `reference/`;
- `test-phase12-recovery.sh`: rebuilds its busybox `PATH` (defect §1.4).

Full suite: **31 suites, 602 assertions passed, 0 failed, 6 skipped** (~160 s),
plus static lint clean over 111 files. The six skips are the ones that need a
physical machine or a socket only present on it (`vendor-gpu` 1, `phase18` 1,
`phase9-build` 2, `phase11-vboot` 2); they are reported as skipped, never as
passed. The totals are counted per suite, not taken from the harness summary.

---

## 9. Everything still needing a real CM1406

In the order that gets the most information per unit of effort:

1. `sudo tarkin-doctor` — one screen, and the first thing anyone should capture.
2. `bash bootstrap.sh` from VT2 — the one-command install on the machine it was
   written for.
3. Choose XFCE; report whether a greeter appears. This is the first desktop
   that has any business starting.
4. `sudo tarkin-video` then `sudo tarkin-video --probe <file>` — the gap between
   "a node exists" and "a frame came out".
5. `sudo tarkin-gpu-report` — renderer string, and whether a render node exists
   at all on the ChromeOS kernel (the one fact no sandbox could settle).
6. Suspend/resume, then `dmesg | tail`.
7. `sudo tarkin-device-test`, and the phase 18 questionnaire.

## 10. Remaining upstream blockers, named exactly

| Feature | Blocker |
|---|---|
| GPU render node | `mediatek,mt8189-mali` missing from panfrost `dt_match[]` and from the bifrost binding |
| GPU clock | `clk-mt8189-mfg.c` not upstream; the gate lives inside the MFG domain and needs runtime PM |
| Video decoder | `mediatek,mt8189-vcodec-dec` not in `mtk_vcodec_dec_drv.c`; series v13 in open review |
| Video SCP | MT8189 `of_data` not in `mtk_scp.c`; maintainer requires generic helper names first |
| Audio | no `mt8189-rt5650` machine driver upstream; only `mt8189-nau8825` |
| mt8189 base DT | `mt8189.dtsi` and the clock controllers are series, not releases |

None of these is worked around here. Each is a named dependency a future build
fills by fetching the series it is waiting for.

## 11. CI

**Run 47395977110 on `9a2935b`: `conclusion: success`, all three jobs** —
offline tests and static checks, rootfs (Alpine aarch64), FIT and USB image.

One earlier run on the same commit, 47390966606, was **cancelled at GitHub's
20-minute job cap** with no failing step. It was re-run unchanged and passed,
so the first result was infrastructure, not code. Both are recorded here
because a cancelled run quietly replaced by a green one is exactly the silence
this project keeps trying to remove.

What came out of it: `tests/run-all.sh` now prints a per-suite duration
(`== phase13-e2e   91s`), so a job that dies of its time budget names its own
slow suite instead of leaving a log nobody can fetch. Measured here: 156 s of
suite time in total, `phase13-e2e` 91 s and nothing else above 20 s — the
headroom is real, and the next run will show where it went without guessing.

**A green CI does not make any of §2–§5 true.** It compiles and it tests; it
does not boot, and it has never seen this hardware.
