# Phase 21 — Complete Mali-G57 MT8189 Panfrost integration

Baseline `9c467c6` (phase 20). Branch
`arena/928e7073-postmarketos-sur-google-tarkin`.

> **Historical document.** This records what was built, read and checked during
> phase 21, against baseline `9c467c6`. No CM1406 was available: nothing below
> was run on the board, and **no kernel was compiled here** — this environment
> has neither a kernel source tree nor an aarch64 toolchain. Everything stated
> is about code, about upstream sources read at a named commit, and about
> checks that can run without silicon. It is kept for the audit; the current
> state is the README.

> **What "done" means in this phase.** The success criterion was the best
> software Panfrost MT8189 integration that can be built and checked without a
> board — not a claim that the GPU works. Two statements are kept strictly
> apart throughout: *the pieces agree with each other and with upstream* (which
> is checked here) and *the GPU renders* (which is not).

## 1. What was actually wrong at baseline

Phase 20 left four defects, all of the "compiles, boots, no render node" family.
Each was found by reading the code, not by booting.

### 1.1 The driver borrowed another SoC's platform data

`mediatek,mt8189-mali` was bound to `mediatek_mt8370_data`. MT8370 is a
different SoC (a lower-binned MT8188 with one GPU core fused out). The fields
happen to agree — both are Mali-G57/Valhall-JM with two MFG domains, and both
need the AARCH64 page-table quirk — but that agreement is not a reason to share
the symbol, and it is not what upstream does: `mediatek_mt8192_data`,
`mediatek_mt8188_data`, `mediatek_mt8370_data` are all spelled out separately
even where they are nearly identical.

### 1.2 The binding was never patched

No patch in the stack added `mediatek,mt8189-mali` to
`Documentation/devicetree/bindings/gpu/arm,mali-bifrost.yaml`. `make dtbs_check`
therefore rejects our GPU node with "compatible: ... is not one of the enum".
Phase 20's audit asserted the driver table entry and stopped there; the binding
half had never been checked.

### 1.3 Two patches owned one symbol

`mainline-panfrost-mt8189-suspend.patch` both *created*
`mediatek_mt8189_data` and *changed its `pm_features`*. The GPU patch was
supposed to introduce the compatible. That split means the GPU patch could not
be tested on its own, and it made the phase-20 documents describe the
`arm,mali-valhall-jm` fallback incorrectly (see §4).

### 1.4 The kernel fragment described the GPU in three lines

`CONFIG_DRM_PANFROST=y`, `CONFIG_PM_DEVFREQ=y`,
`CONFIG_DEVFREQ_GOV_SIMPLE_ONDEMAND=y` — and nothing about the OPP table, the
thermal hook, the regulator provider, or the driver that actually registers
MFG2/MFG3. Each missing piece fails silently and looks like a driver problem.

## 2. The driver: what changed and why the fields are what they are

`mediatek_mt8189_data`, added by `mainline-mt8189-gpu.patch`:

```c
static const struct panfrost_compatible mediatek_mt8189_data = {
	.num_supplies = ARRAY_SIZE(default_supplies) - 1,
	.supply_names = default_supplies,
	.num_pm_domains = 2,
	.pm_domain_names = mediatek_pm_domains,
	.pm_features = BIT(GPU_PM_CLK_DIS) | BIT(GPU_PM_VREG_OFF),
	.gpu_quirks = BIT(GPU_QUIRK_FORCE_AARCH64_PGTABLE),
};
```

Every field is justified by a named upstream source, not by resemblance:

| Field | Value | Why, and where it comes from |
|---|---|---|
| `supply_names` | `{"mali"}` | The node has exactly one rail, `mali-supply` (buck_vgpu). Same as MT8186/8188/8192/8370. |
| `num_pm_domains` | `2` | `panfrost_pm_domain_init()` counts `power-domains` phandles and **returns `-EINVAL` on a mismatch**. MT8370's DT in `mt8370.dtsi` uses MFG2+MFG3 named `core0`/`core1`; MT8189's hierarchy is `mfg0 > mfg1 > {mfg2, mfg3}` per `mt8189-pm-domains.h`. |
| `pm_domain_names` | `mediatek_pm_domains` | Not optional when there is more than one: the driver calls `dev_pm_domain_attach_by_name()` per domain. Only the first two entries (`core0`, `core1`) are used, so sharing the array is correct. |
| `pm_features` | `CLK_DIS \| VREG_OFF` (later cleared, §2.1) | Same power-management shape as MT8370. |
| `gpu_quirks` | `FORCE_AARCH64_PGTABLE` | `21fc936cae38` ("Force AARCH64_4K page table format on MediaTek MT8188") documents Mali-G57 Valhall-JM faulting with `ARM_MALI_LPAE`; `81645377c231` (MT8370) states the flag is "only enabled for MediaTek SoC that are Mali G57 based (compatible with mediatek,mali-mt8188 or mediatek,mali-8192)". MT8189 is a G57 MC2. |

Nothing else was touched: no `resets` (legal — `panfrost_reset_init()` uses
`devm_reset_control_array_get_optional_exclusive`, and the node declares none),
no `bus`/`bus_ace` clocks (optional in `panfrost_clk_init()`, and the DT has a
single nameless clock, which is what `devm_clk_get(dev, NULL)` needs).

### 2.1 The suspend patch, now with one concern

`mainline-panfrost-mt8189-suspend.patch` keeps the machinery it names —
`GPU_PM_DOMAINS_FOR_CLK`, `panfrost_pm_domains_hold()` — and the one-line
decision that is the whole point of the patch:

```c
	.pm_features = 0,
```

That decision is the reference author's, measured on a quigon board: the MFG
clock gate sits inside the GPU power domains, so re-enabling the gate or
restoring the OPP on resume faulted or hung. System sleep therefore only
runtime-suspends the GPU. Phase 21 did not change that behaviour; it moved the
struct definition into the patch that owns the compatible, so the GPU patch is
testable alone and the suspend patch reads as what it does.

## 3. Device tree: unchanged, and that is the finding

The GPU node was already correct and is **identical to the quigon reference
board's**. Phase 21 verified it field by field against the driver and the
binding rather than rewriting it:

* `compatible = "mediatek,mt8189-mali", "arm,mali-valhall-jm"` — SoC first.
* `interrupts` 271/270/269, `interrupt-names = "job", "mmu", "gpu"` — the order
  matters; panfrost maps index 0 to the job interrupt.
* `clocks = <&mfgcfg CLK_MFG_BG3D>` — one **nameless** clock.
* `power-domains = <&spm MT8189_POWER_DOMAIN_MFG2>, <... MFG3>`,
  `power-domain-names = "core0", "core1"`.
* `operating-points-v2`, `mali-supply`, `#cooling-cells = <2>`.

Two facts worth recording:

* The **ChromeOS 6.6 Tarkin DTS has no GPU node at all** (checked: 453 lines,
  zero matches). The node is a mainline addition, not a firmware carry-over.
* The OPP table tops out at 900 mV and `&mt6359_vproc1_buck_reg` has
  `regulator-max-microvolt = <900000>`. They agree exactly; a higher OPP would
  have been a runtime `-EINVAL` after a successful probe. This is asserted in
  the suite (§6).

The kernel-side dependency that is easy to miss: the MFG domains are registered
by **`MTK_SCPSYS_PM_DOMAINS`** (mtk-pm-domains.c, `mt8189_scpsys_data`), *not*
by `MTK_MFG_PM_DOMAIN` (the separate mfgcfg/mailbox driver used on MT8195).
With the wrong symbol the GPU phandles do not resolve, the domain count is 0,
and probe stops with `Incorrect number of power domains: 0 provided, 2 needed`.

## 4. Correcting a phase-20 error

Phase 20 wrote that the `arm,mali-valhall-jm` fallback "probes anyway with one
domain and sequences the wrong rails". **That was wrong**, and it is corrected
here in `docs/PHASE20-REPORT.md` §1.1 and `docs/GPU-PANFROST.md` §3.1 bis. From
`panfrost_device.c`:

```c
if (num_domains < 2 && pfdev->comp->num_pm_domains < 2)
	return 0;
if (num_domains != pfdev->comp->num_pm_domains) {
	dev_err(..., "Incorrect number of power domains: %d provided, %d needed\n", ...);
	return -EINVAL;
}
```

With two domains in the node and `default_data`'s one, probe **fails cleanly**:
no render node, and `dmesg` carries the count. The fallback only misbehaves
silently on a DT that declares ≤ 1 domain. This matters for the next phase: the
symptom is an explicit error, not a subtly wrong power sequence.

## 5. Build integration

Patch order is unchanged and enforced by `ORDER.md`: the GPU patch is row 4
(depends on the MT8189 clock series), the ref-mux patch row 5, the suspend patch
row 6. Nothing was reordered.

The GPU patch now carries four hunks instead of three: Kconfig, Makefile,
`clk-mt8189-mfg.c`, `panfrost_drv.c`, the **new binding hunk**, and the clock
binding header. The binding hunk is pinned to the base the patch was written
against (blob `9db9f84ad`, the YAML as of `ae72b9c39d28`) and inserts the
compatible into the same `arm,mali-valhall-jm` enum as mt8188/mt8192/mt8370.

`kernel/mainline/config/tarkin-mainline.fragment` now states the whole GPU
contract, with the reason for each line, and `mainline-config.sh --verify`
checks it so a later defconfig change cannot silently drop it:

```
CONFIG_DRM_PANFROST=y        the driver
CONFIG_PM_OPP=y              the operating-points-v2 table
CONFIG_PM_DEVFREQ=y          devfreq, the DVFS engine
CONFIG_DEVFREQ_THERMAL=y     the #cooling-cells hook
CONFIG_REGULATOR=y
CONFIG_REGULATOR_MT6359=y    buck_vgpu, the only rail provider on this board
CONFIG_MTK_SCPSYS_PM_DOMAINS=y  registers MFG2/MFG3
CONFIG_COMMON_CLK_MT8189_MFG=y  the BG3D gate, which needs runtime PM
```

Two symbols this phase nearly shipped do not exist and would have broken
`merge_config.sh`: `CONFIG_MTK_PM_DOMAINS` and `CONFIG_MTK_MFG_SRAM`. They were
found by checking every name against the Kconfig files that define them; the
suite now does that check (§6).

The existing `clk-mt8189-mfg.c` needed no change: `.need_runtime_pm` exists in
`struct mtk_clk_desc` (`clk-mtk.h:262`) and `mtk_clk_simple_probe()` honours it,
and the gate layout matches `clk-mt8188-mfg.c`. Nothing was invented.

## 6. Mesa and userspace

Verified against the Alpine aports tree (Mesa 26.3.1), not from memory:

* aarch64 builds `panfrost` in `_gallium_drivers` → shipped by
  `mesa-dri-gallium` (the gallium megadriver).
* aarch64 builds `panfrost` in `_vulkan_drivers` and declares the
  `mesa-vulkan-panfrost` subpackage → **PanVK exists for this GPU class in a
  distro package**, so Vulkan needs no blob and no local build.
* `vulkaninfo` is in `main/vulkan-tools`. It is **not** in `mesa-utils`: Mesa
  demos' `_utils` subpackage ships `eglinfo`, `es2_info` and `glxinfo` only.

That last point was a live bug. `tarkin-gpu-check` told the user
`apk add mesa-utils` for `vulkaninfo`, and `TARKIN_PKGS_GPU_EXPERIMENTAL` did
not include `vulkan-tools`, so the Vulkan branch of the checker could report
"ICD present, vulkaninfo not installed" forever: PanVK was unmeasurable on the
machine. Fixed in both places.

Two more real bugs came out of the same audit:

* `TARKIN_PKGS_GPU_EXPERIMENTAL` had **never been validated** against aports —
  `check-packages.sh` checked the mandatory, optional and session lists only.
  Once checked, three names turned out to be subpackages: `mesa-utils`
  (community/mesa-demos), `musl-dev` (main/musl), `libdrm-dev` (main/libdrm).
  They are now declared in `TARKIN_SUBPACKAGE_PARENTS`, and the checker's
  subpackage lookup no longer assumes a subpackage is named after its parent.
* `tarkin-gpu-check` could not tell "the kernel gave us a render node" from
  "Mesa can drive this GPU". It now reports whether `panfrost_dri.so` and
  `libgbm.so.1` are present, because without them Mesa silently falls back to
  llvmpipe.

No system Mesa library is overwritten and the vendor blob stays isolated; the
suite asserts the first of those.

## 7. Tests

`tests/test-phase21.sh`, 22 tests: **21 passed, 0 failed, 1 skipped**.

The skip is `test_the_gpu_driver_compiles_if_a_tree_exists`, which returns 77
when there is no kernel tree or no `aarch64-linux-gnu-gcc`. It passes nothing:
it says so and exits. Compilation is not claimed.

What the suite does check, all without a board:

| Area | Check |
|---|---|
| patch syntax | both patches parse with `git apply --numstat`, and `lib-patchcheck.py` reports no derived counts |
| apply order | the patched hunks are applied to a **reconstructed `ae72b9c39d28` tree** (fetched file by file) with `git apply`, GPU patch then suspend patch, and the composed result is inspected |
| required compatibles | `mediatek,mt8189-mali` in `dt_match[]` **and** in `arm,mali-bifrost.yaml` |
| platform data | the struct is named, has two domains, non-NULL names, the quirk, one supply; and does **not** alias MT8370 |
| patch separation | the suspend patch no longer defines the struct but keeps the feature bit, the helper and `.pm_features = 0` |
| power domains | node lists 2 domains, names `core0`/`core1`, MFG2+MFG3, matching the driver |
| clock/IRQ | nameless MFG BG3D clock, no `clock-names`, `job,mmu,gpu` order |
| OPP | highest OPP voltage ≤ regulator maximum |
| Kconfig | the GPU contract is present; the config verifier checks it; the MFG symbols come from the right driver; the symbols that exist upstream are checked against fetched Kconfigs, and `COMMON_CLK_MT8189_MFG` is asserted to be **ours**, since upstream has no such symbol |
| Mesa | the GPU package list is complete, subpackage declarations exist, `vulkaninfo`→`vulkan-tools`, no system Mesa overwrite |
| regression | eMMC guard and installer untouched, the corrected fallback story is in both documents |

`tests/run-all.sh` runs it as suite `phase21`.

Whole suite after this phase, measured: **32 suites**, 540 tests,
**533 passed, 0 failed, 7 skipped**. The skips are the machine-bound ones —
six inherited from phase 20 (vendor-gpu, phase18, phase9-build x2,
phase11-vboot x2) plus this phase's compile test. `static-lint` is reported as
skipped because shellcheck is absent from this environment; it is not counted
as a pass. The same suite runs in CI, where shellcheck exists.

## 8. What was not done, and why

* **No kernel was compiled.** No tree, no aarch64 toolchain in this
  environment. The skip says exactly that. `mainline-patch.sh --apply` and
  `mainline-config.sh --prepare` are the commands to run where a toolchain
  exists.
* **No `dtbs_check` run.** It needs a kernel tree and dt-schema. The binding
  hunk exists so that it *can* pass; that is not the same as having run it.
* **No device was booted.** No render node has ever been observed on this
  board. `tarkin-gpu-preflight` passing means the pieces agree.
* **Three chain breaks remain** in the wider stack (mtk_crtc.c, mtk_wdt.c,
  pcie-mediatek-gen3.c). They predate this phase, are recorded in `ORDER.md`,
  and are untouched here.
* **`bluez-deprecated` does not resolve** in aports. Pre-existing, unrelated to
  graphics, left visible rather than silenced.

## 9. State at the end of the phase

Commits: `6871935` (driver, binding, Kconfig, docs), `82c619e` (package list,
checker, `tarkin-gpu-check`) and `21d3d05` (the suite, the report, and the
config-gate bug the suite found). All three pushed to
`arena/928e7073-postmarketos-sur-google-tarkin`.

**CI:** run
[`47512156430`](https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/runs/47512156430)
on `21d3d05` — **success**, all three jobs (offline tests and static checks;
rootfs (Alpine aarch64); FIT and USB image). The two earlier phase-21 commits
failed that job on `test-mainline-phase4.sh`'s config-gate fixture, which is
the bug `21d3d05` fixes; the correcting commit is the one that is green.

`mainline-patch.sh --check`: stack verified, 11 local patches, hashes pinned.
`mainline-check.sh --chain`: 3 ok, 0 failed. `check-packages.sh`: 77 names
resolve, the one pre-existing failure remains.

Nothing has booted, and nothing here says the GPU draws a frame. What changed
is that the four defects which would have prevented it are gone, and each one
now has a test that fails if it comes back.
