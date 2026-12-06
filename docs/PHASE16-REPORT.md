# Phase 16 — MT8189 GPU and hardware video decode

> **Historical document.** This records what was decided, measured and built
> during phase 16, against commit `ed13c97`. It is kept because the reasoning and
> the upstream states it records are worth reading, but it is **not** the current
> state of the project and its instructions may no longer work. For the current
> documentation start at [../README.md](../README.md) and [INSTALL.md](INSTALL.md).
> The two living documents are [HARDWARE-VIDEO-DECODING.md](HARDWARE-VIDEO-DECODING.md)
> and [SCP-FIRMWARE.md](SCP-FIRMWARE.md); `scripts/hardware/verify-upstream.sh`
> re-checks the upstream claims below against torvalds/linux.

Five commits, branch `arena/928e7073-postmarketos-sur-google-tarkin`, based on
`596981d` (Phase 15). CI run `47334618805` on `ed13c97`: **conclusion
`success`**. 25 files, +1663 / −137.

The short version: **the GPU and video conclusions of phase 15 were both
wrong, in opposite directions.** The GPU one was too harsh about the
userspace (it is fine; the kernel is the problem) and the video one was too
harsh about the firmware (it is fine; the kernel is *also* the problem, with a
dependency we had not noticed). What is genuinely blocked is narrower and
better documented than it was.

---

## 1. Final commit and branch

`ed13c97` on `arena/928e7073-postmarketos-sur-google-tarkin`. Working tree
clean. Five commits:

| Commit | What |
|---|---|
| `83e5ee0` | the firmware is redistributable; rewrite the series and the codec table |
| `e69d6f6` | the SCP clock dependency, and the double-applied GPU hunk |
| `efbf6d7` | test the DTS against panfrost's actual contract |
| `2344027` | the three series, quoted from the reviewers |
| `ed13c97` | the last six places that still said the firmware blocks us |

## 2. GPU architecture, and driver compatibility

Mali-G57 MC2, **Valhall JM** (job-manager, pre-CSF). That is the decisive
fact: JM parts are **Panfrost**; CSF parts (G610 and later) are **Panthor**.
There is no choice to make. `mediatek,mt8189-mali` is not in torvalds/master,
but `mediatek_mt8370_data` is present and is the right platform data for this
core — MT8370 is the same Valhall JM generation.

The ChromeOS 6.6 kernel ships kbase r54p1, which exposes `/dev/mali0` and **no
DRM render node**. Mesa cannot speak kbase.

## 3. Is Mesa acceleration now possible?

**Not on the kernel we boot today, and yes in principle on the one this
repository builds.** The layer that decides is the render node, not the
userspace: `mesa` + `mesa-vulkan-panfrost` on the rootfs are correct and
already installed. There is no `renderD*`, so panfrost cannot bind, so
`eglinfo` reports llvmpipe. `tarkin-gpu-check` was already careful to keep
those two verdicts apart; a new test now pins that it stays careful.

## 4. Render node feasibility — the four names that decide it

Panfrost matches `mediatek_mt8370_data` **by name**, not by index:

| panfrost asks for | the DTS must say | status |
|---|---|---|
| a supply called `mali` | `mali-supply` | present |
| two power domains | `power-domain-names = "core0", "core1"` | present |
| IRQs in firmware order | `interrupt-names = "job", "mmu", "gpu"` | present |
| AArch64-only page tables | a quirk in platform data, not a DT property | n/a |

`tests/test-gpu.sh` checks these, and it fails when `core0`/`core1` are
swapped (verified). That failure mode is worth the test: a swapped domain
name does not error, it binds wrong, and the symptom is "no render node" —
the same thing you see when panfrost is not compiled in at all.

## 5. Decoder status

| Kernel | Decoder node | Why |
|---|---|---|
| stock ChromeOS 6.6 | **expected, untested physically** | board enables `&scp`, driver `=y`, firmware packaged |
| this repository's mainline | **no** | three series unmerged |

Phase 15 said the ChromeOS device tree disables the SCP. That was wrong —
`mt8189-skywalker.dtsi` enables `&scp`. This is exactly the sort of claim that
only a physical test settles, and it is item 12.

## 6. Required patches and their status

| # | Series | State | Blocker |
|---|---|---|---|
| 8 | `24-scp-clock` | **linux-next only** | none known; queued |
| 9 | `75-scp` | v3, 2025-11-10 | Poirier: rename the shared helpers first |
| 10 | `50-vcodec` | **v13**, 2026-11-28 | Herring: binding schema, open |

Quoted in `docs/HARDWARE-VIDEO-DECODING.md` §7 rather than paraphrased.

**The finding nobody had:** `mtk_scp` requests its clock before it loads
firmware. No SCP clock provider ⇒ SCP fails early ⇒ **no decoder**, with the
same symptom as missing platform data. Our fragment had been setting
`CONFIG_COMMON_CLK_MT8189_SCP=y` since phase 15, which *looks* handled;
torvalds/master has no MT8189 clock file and **no `MT8189` Kconfig symbol at
all**, so that CONFIG selected nothing. This cost a phase to find, and it is
now step 8 of the stack with a test on its ordering.

## 7. SCP licensing conclusion

`mediatek/mt8189/scp.img` was added to linux-firmware on 2025-08-13. WHENCE
says **Redistributable**, and `LICENCE.mediatek` grants redistribution for
MediaTek-chipset devices, **"but not as part of the Linux kernel"**. So:
installable as `linux-firmware-mediatek`, and never vendored into the kernel
tree. Both halves are tested — the `apk` package path, and the absence of a
blob in the repo.

## 8. The exact codecs

The only claims the posted data supports:

- **H.264** High-10, L5.2 — full coverage.
- **HEVC** Main Still Picture L4 — still images only.
- **VP9 Profile 2** L5.2 — note the profile: most web VP9 is profile 0.

**No VP8, no MPEG-4, no AV1.** "VP9 works" would be an overstatement, and the
docs say profile 2 explicitly.

## 9. What was implemented

- `series/24-scp-clock.series` — the missing dependency, applied first.
- 20-step patch stack, `ORDER.md` renumbered 1..21 and pinned by a test.
- `scripts/hardware/verify-upstream.sh` — turns "not merged" into a command.
  It found the `mt195` decoder typo, then its own author check was too loose
  and accepted the word " by " as attribution.
- `rootfs/usr/local/bin/tarkin-firmware` + `mainline-firmware.sh` — firmware
  presence as its own question, separate from "no decoder node", because the
  fixes differ. Copy-only; neither downloads anything.
- `docs/KERNEL-STRATEGY.md` — Part C, three strategies.
- `fetch-series.sh` — the GPU compatible was applied **twice** (it lives in
  both the quigon GPU patch and a standalone reference copy). Guarded.
- `tests/test-phase16.sh` (20 tests) and two GPU tests.

**Three bugs the new tests found in my own work**, which is the argument for
writing them: `set -o pipefail` in two `#!/bin/sh` scripts that must run under
dash/busybox sh; a verifier that passed on a file naming no author because
`\| by \|` matches ordinary English; and a firmware `--install` path that told
stderr nothing while exiting 2.

## 10. Part C — ChromeOS 6.6 vs mainline

| | ChromeOS 6.6 | mainline from this repo |
|---|---|---|
| Boot | **works today** | does not (no MT8189 clock/pinctrl/arch) |
| GPU | kbase, `/dev/mali0`, no render node | panfrost, render node plausible, untested |
| Video | decoder plausibly binds | three series unmerged |
| USB boot | **works** | n/a |

Verdicts in `docs/KERNEL-STRATEGY.md` §3: **A** (ChromeOS kernel + userspace)
**rejected — physically impossible**, the ABIs differ and kbase is not a DRM
driver. **B** (dedicated mainline kernel) **chosen**. **C** (graft mainline
patches into the ChromeOS kernel) **rejected — it would put the stable boot
path at risk** for a feature, which the constraints forbid.

The video path inverts phase 15's plan: hardware decode **works on ChromeOS
today**. Mainline is the long-term path, not the gate.

## 11. Test results

`tests/run-all.sh`: **all 26 suites passed** (static-lint skipped in-loop;
run separately: 3 passes over 89 files, clean). `test-phase16.sh` 20/20,
`test-gpu.sh` 16/16, `test-video.sh` 15/15, `test-structure.sh` 30/30,
`test-mainline-phase4.sh` 19/19, `test-hardware-matrix.sh` 13/13.

Suite tests were verified to **bite**: swapping `core0`/`core1`, moving a step
in the patch stack, and duplicating a row number in `ORDER.md` each fail the
relevant test.

## 12. For the physical tester

ChromeOS VT2, nothing to install beyond one package:

```sh
apk add linux-firmware-mediatek
tarkin-firmware                        # SCP image present?
sudo tarkin-video                      # EXPECT a mtk-vcodec-dec node here
sudo tarkin-video --probe clip.h264    # H.264 High-10 / VP9 p2 / HEVC MSP
tarkin-gpu-check                       # expect: no render node (kbase)
sudo tarkin-gpu-check --json
```

Record `uname -r`, full output, and
`dmesg | grep -i -e vcodec -e scp -e rproc`.

**The one result that would change everything:** a decoder node on stock
ChromeOS. If it appears, item 5 becomes "works, needs no mainline port for
video" and only the GPU remains. If it does not, the firmware path is broken
rather than missing, and dmesg names it.

Nothing here touches eMMC, firmware WP, or the install path. No physical
device was assumed at any point, so every suite's hardware tests report
**skipped**, not passed.
