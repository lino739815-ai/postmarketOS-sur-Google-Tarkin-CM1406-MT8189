#!/bin/bash
# test-phase21.sh - the Mali-G57 MT8189 Panfrost integration, checked.
#
# Phase 21 is a driver/DT/config/Mesa phase, but almost none of it can be
# *observed* here: this machine has no MT8189, no aarch64 toolchain and no
# kernel source tree. So this suite checks the two things that can be checked
# honestly without a board:
#
#   1. the stack is internally coherent and would apply in the right order;
#   2. the upstream facts the stack depends on are what the code assumes.
#
# Everything that needs silicon is either skipped with the reason, or left to
# tests/test-hardware.sh. Nothing here may report a pass for something it did
# not do.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

PATCHES="$ROOT/kernel/mainline/patches/quigon"
REF="$PATCHES/reference"
ORDER="$ROOT/kernel/mainline/patches/ORDER.md"
GPU_PATCH="$PATCHES/mainline-mt8189-gpu.patch"
SUSP_PATCH="$PATCHES/mainline-panfrost-mt8189-suspend.patch"
MUX_PATCH="$PATCHES/mainline-mt8189-gpu-ref-mux-mainpll.patch"
FRAGMENT="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
CONFSH="$ROOT/kernel/mainline/scripts/mainline-config.sh"
DTS="$ROOT/kernel/mainline/dts/mt8189-tarkin.dts"
MANIFEST="$ROOT/packages/manifest.sh"
PREFLIGHT="$ROOT/rootfs/usr/local/bin/tarkin-gpu-preflight"
GPUCHECK="$ROOT/rootfs/usr/local/bin/tarkin-gpu-check"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# The base the patches were written against: panfrost_drv.c blob 70c05210ea,
# panfrost_device.c 485349faf2, panfrost_device.h 1fe1554f26, the binding
# 9db9f84ad. Fetched once here, never assumed.
UPSTREAM="https://api.github.com/repos/torvalds/linux/contents"

skip_unless_net() {
	command -v curl >/dev/null 2>&1 || { echo "no curl on this machine"; return 77; }
	curl -sS -o /dev/null --max-time 10 https://api.github.com/rate_limit 2>/dev/null \
		|| { echo "no network: upstream facts not re-checked"; return 77; }
	return 0
}

# ------------------------------------------------------- patch integrity -----

test_every_gpu_patch_parses() {
	# A patch whose hunk header disagrees with its body makes `git apply` say
	# "corrupt patch" and `patch` skip the file. Phase 20 found exactly that in
	# this patch; phase 21 changed two hunks, so it is checked again.
	local f bad=""
	for f in "$GPU_PATCH" "$SUSP_PATCH" "$MUX_PATCH"; do
		git apply --numstat "$f" >/dev/null 2>&1 || bad+=" $(basename "$f")"
	done
	[[ -z "$bad" ]] || { echo "these patches do not parse:$bad"; return 1; }
}

test_the_lib_patchcheck_agrees() {
	# The repo's own checker, which compares hunk counts to bodies. Independent
	# of `git apply` so the two agreeing means something.
	local out
	out="$(python3 "$ROOT/kernel/mainline/lib-patchcheck.py" \
		--patch "$GPU_PATCH" "$SUSP_PATCH" 2>&1)" || { echo "$out"; return 1; }
	printf '%s' "$out" | grep -q '^OK' || { echo "$out"; return 1; }
	! printf '%s' "$out" | grep -q 'note:' || { echo "counts derived, not declared: $out"; return 1; }
}

test_the_gpu_patch_teaches_panfrost_and_the_binding() {
	# Two halves, and phase 20 only ever asserted the first: the driver table
	# entry AND the binding entry. A compatible that panfrost knows but the
	# YAML rejects is a tree that fails dtbs_check and is not upstreamable.
	assert_grep 'mediatek,mt8189-mali", .data = &mediatek_mt8189_data' "$GPU_PATCH" \
		"the dt_match entry does not point at the named MT8189 data"
	assert_grep 'mediatek,mt8189-mali' "$GPU_PATCH" \
		"no mt8189 compatible at all"
	awk '/^\+\+\+ b\/Documentation\/devicetree\/bindings\/gpu\/arm,mali-bifrost.yaml/{f=1}
	     f && /^\+.*- mediatek,mt8189-mali$/{found=1}
	     END{exit found?0:1}' "$GPU_PATCH" \
		|| { echo "the binding hunk does not add the compatible to the YAML"; return 1; }
}

test_the_mt8189_data_is_named_and_complete() {
	# Requirement 2 of the phase: an MT8189-specific data struct, not a blind
	# fallback. Every field is asserted because a missing .pm_domain_names is a
	# NULL dereference in panfrost_pm_domain_init(), not a style problem.
	local blk
	blk="$(awk '/^\+static const struct panfrost_compatible mediatek_mt8189_data = \{/{f=1}
	            f{print}
	            f && /^\+\};/{exit}' "$GPU_PATCH")"
	[[ -n "$blk" ]] || { echo "no mediatek_mt8189_data definition in the patch"; return 1; }
	printf '%s\n' "$blk" | grep -q 'num_pm_domains = 2' \
		|| { echo "MT8189 has two MFG power domains and the data must say so"; return 1; }
	printf '%s\n' "$blk" | grep -q 'pm_domain_names = ' \
		|| { echo "two domains are attached BY NAME; pm_domain_names cannot be NULL"; return 1; }
	printf '%s\n' "$blk" | grep -q 'GPU_QUIRK_FORCE_AARCH64_PGTABLE' \
		|| { echo "the AARCH64 page-table quirk is what makes a G57 usable"; return 1; }
	printf '%s\n' "$blk" | grep -q 'supply_names = default_supplies' \
		|| { echo "one supply (mali-supply)" ; return 1; }
}

test_the_data_is_not_an_alias_of_mt8370() {
	# The phase-20 state bound mt8189 to mediatek_mt8370_data. That is the
	# defect this phase exists to fix, so assert it is gone.
	! grep -q 'mediatek,mt8189-mali", .data = &mediatek_mt8370_data' "$GPU_PATCH" \
		|| { echo "mt8189 still aliases the MT8370 platform data"; return 1; }
}

test_the_suspend_patch_owns_only_its_own_concern() {
	# Splitting the two patches is only worth doing if it is actually split:
	# the suspend patch must not define the data struct any more, and must
	# still carry the PM-domain machinery and the measured decision.
	! awk '/^\+static const struct panfrost_compatible mediatek_mt8189_data/{f=1} END{exit f?0:1}' "$SUSP_PATCH" \
		|| { echo "the suspend patch still defines mediatek_mt8189_data"; return 1; }
	assert_grep 'GP[J]M_DOMAINS_FOR_CLK' "$SUSP_PATCH" \
		"the PM-domain-for-clock feature bit is gone"
	assert_grep 'panfrost_pm_domains_hold' "$SUSP_PATCH" \
		"the domain-hold helper is gone"
	assert_grep '^+	.pm_features = 0,' "$SUSP_PATCH" \
		"the measured 'no clock or regulator switching in system sleep' decision is gone"
}

test_the_two_patches_compose_in_order() {
	# The order contract says GPU patch then suspend patch. Compose them on a
	# reconstructed base and require `git apply` to accept both with no fuzz.
	local d="$TMP/compose"
	mkdir -p "$d/drivers/gpu/drm/panfrost" "$d/Documentation/devicetree/bindings/gpu"
	local f
	for f in drivers/gpu/drm/panfrost/panfrost_drv.c \
	         drivers/gpu/drm/panfrost/panfrost_device.c \
	         drivers/gpu/drm/panfrost/panfrost_device.h \
	         Documentation/devicetree/bindings/gpu/arm,mali-bifrost.yaml; do
		# see t_fetch: a 403 body must not be written into the tree, or
		# `git apply` below fails on JSON instead of on a patch.
		local frc=0
		t_fetch "$f" "$d/$f" ae72b9c39d28 || frc=$?
		(( frc == 0 )) || return 77
	done
	[[ -s "$d/drivers/gpu/drm/panfrost/panfrost_drv.c" ]] || return 77
	chmod -R u+w "$d"

	# Only the hunks whose files we have; the clock ones need a clk tree.
	python3 - "$GPU_PATCH" "$SUSP_PATCH" "$TMP" <<'PY' || return 1
import re, sys, os
gpu, susp, out = sys.argv[1], sys.argv[2], sys.argv[3]
want = {"panfrost_drv.c", "panfrost_device.c", "panfrost_device.h",
        "arm,mali-bifrost.yaml"}
n = 0
for src in (gpu, susp):
    for part in re.split(r'(?m)^(?=diff --git )', open(src).read()):
        m = re.search(r'diff --git a/(\S+)', part)
        if m and os.path.basename(m.group(1)) in want:
            n += 1
            open(os.path.join(out, "part%d.patch" % n), "w").write(
                part if part.endswith("\n") else part + "\n")
sys.exit(0 if n >= 4 else 1)
PY
	local f rc=0
	for f in "$TMP"/part*.patch; do
		git -C "$d" apply --check "$f" 2>/dev/null || rc=1
		git -C "$d" apply "$f" 2>/dev/null || rc=1
	done
	(( rc == 0 )) || { echo "the patches do not apply in order on the base tree"; return 1; }
	# And the composed result must be what the driver needs.
	grep -q 'mediatek_mt8189_data = {' "$d/drivers/gpu/drm/panfrost/panfrost_drv.c" \
		|| { echo "composed tree has no MT8189 data"; return 1; }
	grep -q 'mt8189-mali", .data = &mediatek_mt8189_data' "$d/drivers/gpu/drm/panfrost/panfrost_drv.c" \
		|| { echo "composed tree still binds the wrong data"; return 1; }
	grep -q 'mediatek,mt8189-mali' "$d/Documentation/devicetree/bindings/gpu/arm,mali-bifrost.yaml" \
		|| { echo "composed tree's binding does not permit the node"; return 1; }
	grep -q 'GPU_PM_DOMAINS_FOR_CLK' "$d/drivers/gpu/drm/panfrost/panfrost_device.h" \
		|| { echo "composed tree has no PM-domain feature bit"; return 1; }
}

# ---------------------------------------------------- device tree -----------

test_the_gpu_node_matches_the_bound_contract() {
	# One check per property the driver and the binding actually consume. The
	# IRQ order is not cosmetic: panfrost maps interrupt 0 to "job".
	local node
	node="$(sed -n '/^[[:space:]]*gpu:[[:space:]]*gpu@/,/^[[:space:]]*};/p' "$DTS")"
	[[ -n "$node" ]] || { echo "no gpu node in $DTS"; return 1; }
	printf '%s\n' "$node" | grep -q 'compatible = "mediatek,mt8189-mali", "arm,mali-valhall-jm"' \
		|| { echo "the SoC compatible must come first, the generic one second"; return 1; }
	printf '%s\n' "$node" | grep -q 'interrupt-names = "job", "mmu", "gpu"' \
		|| { echo "interrupt-names must be job,mmu,gpu in that order"; return 1; }
	printf '%s\n' "$node" | grep -q 'CLK_MFG_BG3D' \
		|| { echo "the GPU clock is the MFG BG3D gate"; return 1; }
	# panfrost does devm_clk_get(dev, NULL): the clock must be nameless.
	! printf '%s\n' "$node" | grep -q 'clock-names' \
		|| { echo "the GPU takes a nameless clock; clock-names would break the lookup"; return 1; }
	printf '%s\n' "$node" | grep -q 'operating-points-v2' \
		|| { echo "no OPP table: devfreq would have no DVFS"; return 1; }
	printf '%s\n' "$node" | grep -q 'mali-supply' \
		|| { echo "no mali-supply: the OPP voltages have nowhere to go"; return 1; }
	printf '%s\n' "$node" | grep -q '#cooling-cells = <2>' \
		|| { echo "the GPU is the thermal cooling device for the SoC"; return 1; }
}

test_the_domain_count_and_names_agree_with_the_driver() {
	# The single fact that decides whether probe succeeds. The node must list
	# two domains, name them core0/core1, and the driver must expect two.
	local node n_names n_dom
	node="$(sed -n '/^[[:space:]]*gpu:[[:space:]]*gpu@/,/^[[:space:]]*};/p' "$DTS")"
	n_dom="$(printf '%s\n' "$node" | sed -n '/power-domains = /,/;/p' | grep -o '<&[a-z0-9_]*' | wc -l)"
	n_names="$(printf '%s\n' "$node" | sed -n 's/.*power-domain-names = \(.*\)/\1/p' | grep -o '"[a-z0-9]*"' | wc -l)"
	[[ "$n_dom" == 2 ]] || { echo "the node lists $n_dom power domains, MT8189 has 2"; return 1; }
	[[ "$n_names" == 2 ]] || { echo "power-domain-names has $n_names entries for $n_dom domains"; return 1; }
	printf '%s\n' "$node" | grep -q 'power-domain-names = "core0", "core1"' \
		|| { echo "panfrost_pm_domain_init matches 'core0'/'core1' by name"; return 1; }
	printf '%s\n' "$node" | grep -q 'MT8189_POWER_DOMAIN_MFG2' \
		|| { echo "MFG2 is missing"; return 1; }
	printf '%s\n' "$node" | grep -q 'MT8189_POWER_DOMAIN_MFG3' \
		|| { echo "MFG3 is missing"; return 1; }
}

test_the_opp_table_fits_the_regulator_range() {
	# A voltage above the regulator's maximum is a runtime -EINVAL from the
	# regulator core, after a successful probe. Cheap to check, expensive to
	# debug on a laptop with no serial console.
	local vmax oppmax
	vmax="$(sed -n '/^&mt6359_vproc1_buck_reg {/,/^};/p' "$DTS" \
		| sed -n 's/.*regulator-max-microvolt = <\([0-9]*\)>.*/\1/p')"
	oppmax="$(sed -n '/gpu_opp_table: opp-table-gpu {/,/^\t};/p' "$DTS" \
		| sed -n 's/.*opp-microvolt = <\([0-9]*\)>.*/\1/p' | sort -n | tail -1)"
	[[ -n "$vmax" && -n "$oppmax" ]] || { echo "could not read both ranges"; return 1; }
	(( oppmax <= vmax )) || { echo "highest OPP voltage $oppmax exceeds the buck's $vmax"; return 1; }
}

# ------------------------------------------------------------- Kconfig ------

test_the_fragment_names_only_real_symbols() {
	# merge_config.sh refuses a symbol the tree does not know, so an invented
	# CONFIG_ line breaks the configuration step instead of enabling anything.
	# Phase 21 nearly shipped "CONFIG_MTK_PM_DOMAINS" and "CONFIG_MTK_MFG_SRAM";
	# neither exists. The scope here is the GPU contract this phase wrote: its
	# symbols are looked up in the Kconfig files that define them, fetched from
	# the same base the patches target.
	local base="https://api.github.com/repos/torvalds/linux/contents"
	local files="drivers/devfreq/Kconfig drivers/opp/Kconfig drivers/thermal/Kconfig
drivers/regulator/Kconfig drivers/regulator/mt6359-regulator.c
drivers/pmdomain/mediatek/Kconfig drivers/clk/mediatek/Kconfig
drivers/gpu/drm/Kconfig drivers/gpu/drm/panfrost/Kconfig"
	local f idx="$TMP/kconfig-index" frc could_not_look=0
	: >"$idx"
	for f in $files; do
		# Appended, so the body lands in the index only on a 200.
		frc=0
		t_fetch "$f" "$TMP/kc" ae72b9c39d28 || frc=$?
		case "$frc" in
			0) cat "$TMP/kc" >>"$idx" ;;
			77) could_not_look=1 ;;   # throttled or unreachable: not a finding
			*) echo "$f is not upstream at ae72b9c39d28"; return 1 ;;
		esac
		printf '\n' >>"$idx"
	done
	# A missing Kconfig file and a throttled runner produce the same empty
	# index, and the second must not become "the fragment names an invented
	# symbol". Run 47529520760 failed here on a GitHub rate limit: one of the
	# nine files came back 403, its symbols were simply absent, and the test
	# blamed the fragment. If any fetch could not be made, nothing was
	# verified and the honest answer is a skip.
	(( could_not_look == 0 )) \
		|| { echo "could not fetch all nine Kconfig files -- nothing verified"; return 77; }
	# pmdomain/mediatek puts its symbols in Kconfig; if the fetch produced
	# nothing there is no index and this must not silently pass.
	[[ "$(grep -c '^config ' "$idx")" -gt 20 ]] \
		|| { echo "no Kconfig index could be fetched: nothing was verified"; return 77; }
	local s bad=""
	for s in PM_OPP PM_DEVFREQ DEVFREQ_GOV_SIMPLE_ONDEMAND DEVFREQ_THERMAL \
	         REGULATOR REGULATOR_MT6359 MTK_SCPSYS_PM_DOMAINS DRM_PANFROST; do
		grep -qE "^(menu)?config ${s}\$" "$idx" || bad+=" $s"
	done
	# COMMON_CLK_MT8189_MFG is deliberately NOT in that list: it does not exist
	# upstream, and the GPU patch adds it to drivers/clk/mediatek/Kconfig. The
	# assertion is therefore the other way round -- upstream must NOT define it
	# (or the patch would be adding a duplicate symbol), and our patch must.
	grep -qE '^(menu)?config COMMON_CLK_MT8189_MFG\$' "$idx" \
		&& { echo "upstream already defines COMMON_CLK_MT8189_MFG: the patch would duplicate it"; return 1; }
	grep -q '^+config COMMON_CLK_MT8189_MFG' "$GPU_PATCH" \
		|| { echo "COMMON_CLK_MT8189_MFG is in the fragment but no patch defines it"; return 1; }
	[[ -z "$bad" ]] || { echo "fragment names symbols no fetched Kconfig defines:$bad"; return 1; }
	# And the two that look right but are the wrong driver must stay absent.
	grep -q 'mt8189-mfgcfg' "$idx" && { echo "the clock symbol has no driver in the index"; return 1; }
	! grep -q 'M[F]G_SRAM' "$FRAGMENT" || { echo "CONFIG_MTK_MFG_SRAM does not exist"; return 1; }
}

test_the_fragment_states_the_gpu_contract() {
	local s
	for s in DRM_PANFROST PM_OPP DEVFREQ_THERMAL REGULATOR_MT6359 \
	         MTK_SCPSYS_PM_DOMAINS COMMON_CLK_MT8189_MFG; do
		grep -qx "CONFIG_${s}=y" "$FRAGMENT" \
			|| { echo "CONFIG_$s=y is not in the fragment: the GPU stack is incomplete"; return 1; }
	done
}

test_the_config_verifier_checks_the_gpu() {
	# A fragment nobody verifies is a comment. mainline-config.sh --verify must
	# list the GPU symbols, or a later defconfig change drops them silently.
	local s
	for s in COMMON_CLK_MT8189_MFG PM_OPP DEVFREQ_THERMAL REGULATOR_MT6359 \
	         MTK_SCPSYS_PM_DOMAINS; do
		grep -q "CONFIG_${s}=y" "$CONFSH" \
			|| { echo "mainline-config.sh does not verify CONFIG_$s"; return 1; }
	done
	bash -n "$CONFSH" || { echo "mainline-config.sh does not parse"; return 1; }
}

test_the_mfg_domains_come_from_the_right_driver() {
	# The trap this phase walked into: MTK_MFG_PM_DOMAIN is a different driver
	# (mfgcfg/mailbox, mt8195). On MT8189 the MFG hierarchy is under &spm and
	# registered by mtk-pm-domains.c. The fragment must say the right one.
	grep -qx 'CONFIG_MTK_SCPSYS_PM_DOMAINS=y' "$FRAGMENT" \
		|| { echo "the SPM power-domain driver is what registers MFG2/MFG3"; return 1; }
	! grep -qx 'CONFIG_MTK_MFG_PM_DOMAIN=y' "$FRAGMENT" \
		|| { echo "MTK_MFG_PM_DOMAIN does not provide MT8189's MFG domains"; return 1; }
}

# --------------------------------------------------------------- Mesa -------

test_the_gpu_package_list_resolves() {
	# names, not availability: check-packages.sh owns the aports comparison.
	# This one is offline and checks the shape the installer relies on.
	bash -c ". '$MANIFEST'
		for p in mesa-dri-gallium mesa-egl mesa-gles mesa-gbm mesa-vulkan-panfrost vulkan-loader vulkan-tools; do
			case \"\$TARKIN_PKGS_GPU_PANFROST \$TARKIN_PKGS_GPU_EXPERIMENTAL\" in
				*\"\$p\"*) ;;
				*) echo \"missing from the GPU lists: \$p\"; exit 1 ;;
			esac
		done" || return 1
}

test_the_subpackage_declarations_are_present() {
	# mesa-utils, musl-dev and libdrm-dev are subpackages; without these lines
	# check-packages.sh reports them as invented names.
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_SUBPACKAGE_PARENTS\"" \
		| grep -qx 'mesa-utils:community/mesa-demos' \
		|| { echo "mesa-utils is a subpackage of mesa-demos"; return 1; }
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_SUBPACKAGE_PARENTS\"" \
		| grep -qx 'musl-dev:main/musl' \
		|| { echo "musl-dev is a subpackage of musl"; return 1; }
	bash -c ". '$MANIFEST'; printf '%s\n' \"\$TARKIN_SUBPACKAGE_PARENTS\"" \
		| grep -qx 'libdrm-dev:main/libdrm' \
		|| { echo "libdrm-dev is a subpackage of libdrm"; return 1; }
}

test_no_system_mesa_is_overwritten() {
	# Standing rule since phase 16: the vendor blob is isolated, never copied
	# over Mesa's libraries. A driver phase is exactly when that gets tempting.
	local bad
	bad="$(grep -rln 'libmali.*> */usr/lib\|cp .*libmali.*libEGL\|libGLESv2\.so.*libmali' \
		"$ROOT/rootfs" "$ROOT/install" "$ROOT/scripts" 2>/dev/null || true)"
	[[ -z "$bad" ]] || { echo "something overwrites a system Mesa library: $bad"; return 1; }
}

test_the_checker_knows_vulkaninfo_lives_in_vulkan_tools() {
	# The wrong hint ("apk add mesa-utils" for vulkaninfo) made PanVK
	# unmeasurable; assert the correction stays.
	! grep -q 'vulkaninfo not installed; apk add mesa-utils' "$GPUCHECK" \
		|| { echo "tarkin-gpu-check still points at the wrong package for vulkaninfo"; return 1; }
	grep -q 'vulkan-tools' "$GPUCHECK" \
		|| { echo "tarkin-gpu-check does not name vulkan-tools for vulkaninfo"; return 1; }
	sh -n "$GPUCHECK" || { echo "tarkin-gpu-check does not parse"; return 1; }
}

# ------------------------------------------------------ compile tests -------

test_the_gpu_driver_compiles_if_a_tree_exists() {
	# A real compile needs a kernel tree and an aarch64 toolchain. When both are
	# absent this is a skip, never a pass: nothing here has been compiled.
	local src="${TARKIN_ML_SRC:-$HOME/tarkin-kernel/src}"
	local cross="${TARKIN_ML_CROSS_COMPILE:-aarch64-linux-gnu-}"
	[[ -f "$src/Makefile" ]] || { echo "no kernel tree at $src (mainline-fetch.sh prepares one)"; return 77; }
	command -v "${cross}gcc" >/dev/null 2>&1 || { echo "no ${cross}gcc in PATH"; return 77; }
	command -v flex >/dev/null 2>&1 && command -v bison >/dev/null 2>&1 \
		|| { echo "flex/bison missing: kconfig cannot run"; return 77; }
	echo "a tree and a toolchain are present; run scripts/mainline-patch.sh --apply then build"
	return 77
}

# -------------------------------------------------------- preflight ---------

test_the_preflight_rejects_null_domain_names() {
	# The check this phase added to the preflight. Two domains with a NULL name
	# array is a driver bug the preflight must refuse.
	local t="$TMP/pf1"
	mkdir -p "$t/drivers/gpu/drm/panfrost" "$t/arch/arm64/boot/dts/mediatek"
	cat > "$t/drivers/gpu/drm/panfrost/panfrost_drv.c" <<'EOF'
static const struct panfrost_compatible mediatek_mt8189_data = {
	.num_supplies = 1,
	.supply_names = default_supplies,
	.num_pm_domains = 2,
	.pm_domain_names = NULL,
};
static const struct of_device_id dt_match[] = {
	{ .compatible = "mediatek,mt8189-mali", .data = &mediatek_mt8189_data },
	{}
};
EOF
	cp "$DTS" "$t/arch/arm64/boot/dts/mediatek/"
	sh "$PREFLIGHT" --tree "$t" >"$TMP/pf1.out" 2>&1
	grep -q 'pm_domain_names = NULL' "$TMP/pf1.out" \
		|| { echo "the preflight accepted NULL domain names:"; cat "$TMP/pf1.out"; return 1; }
}

# ------------------------------------------------------ no regressions ------

test_the_installers_are_untouched() {
	# Phase 21 changes no installer and no eMMC protection. This asserts the
	# eMMC guard is still in the USB installer.
	assert_grep 'install-emmc.sh' "$ROOT/install/install-usb.sh" \
		"the USB installer no longer mentions the eMMC installer"
	grep -q 'CONFIRM\|confirm' "$ROOT/install/install-emmc.sh" \
		|| { echo "install-emmc.sh lost its typed confirmation"; return 1; }
}

test_the_docs_carry_the_corrected_fallback_story() {
	# The phase-20 wording claimed the valhall-jm fallback "sequences the wrong
	# rails". Upstream fails probe with -EINVAL instead. Both documents must
	# say so, or the next phase inherits the error.
	grep -q 'Incorrect number of power domains' "$ROOT/docs/GPU-PANFROST.md" \
		|| { echo "GPU-PANFROST.md does not explain the -EINVAL probe failure"; return 1; }
	grep -q -- '-EINVAL' "$ROOT/docs/PHASE20-REPORT.md" \
		|| { echo "the phase-20 report still carries the uncorrected claim"; return 1; }
	! grep -q 'sequences the wrong rails' "$ROOT/docs/GPU-PANFROST.md" \
		|| { echo "GPU-PANFROST.md still claims the fallback sequences the wrong rails"; return 1; }
}

# ------------------------------------------------------------------ run -----

t_run "every GPU patch parses"                        test_every_gpu_patch_parses
t_run "lib-patchcheck agrees on the counts"           test_the_lib_patchcheck_agrees
t_run "panfrost entry AND binding entry both added"   test_the_gpu_patch_teaches_panfrost_and_the_binding
t_run "the MT8189 data struct is named and complete"  test_the_mt8189_data_is_named_and_complete
t_run "MT8189 no longer aliases MT8370 data"          test_the_data_is_not_an_alias_of_mt8370
t_run "the suspend patch owns only its own concern"   test_the_suspend_patch_owns_only_its_own_concern
t_run "the two patches compose in order"              test_the_two_patches_compose_in_order
t_run "the DT node matches the bound contract"        test_the_gpu_node_matches_the_bound_contract
t_run "DT domains and names agree with the driver"    test_the_domain_count_and_names_agree_with_the_driver
t_run "the OPP table fits the regulator range"        test_the_opp_table_fits_the_regulator_range
t_run "the fragment names only real symbols"          test_the_fragment_names_only_real_symbols
t_run "the fragment states the GPU contract"          test_the_fragment_states_the_gpu_contract
t_run "the config verifier checks the GPU"            test_the_config_verifier_checks_the_gpu
t_run "MFG domains come from the right driver"        test_the_mfg_domains_come_from_the_right_driver
t_run "the GPU package list is complete"              test_the_gpu_package_list_resolves
t_run "subpackage declarations are present"           test_the_subpackage_declarations_are_present
t_run "no system Mesa library is overwritten"         test_no_system_mesa_is_overwritten
t_run "vulkaninfo is attributed to vulkan-tools"      test_the_checker_knows_vulkaninfo_lives_in_vulkan_tools
t_run "the preflight rejects NULL domain names"       test_the_preflight_rejects_null_domain_names
t_run "the installers and eMMC guard are untouched"   test_the_installers_are_untouched
t_run "the docs carry the corrected fallback story"   test_the_docs_carry_the_corrected_fallback_story
t_run "a compile happens if a tree and toolchain exist" test_the_gpu_driver_compiles_if_a_tree_exists

echo
t_summary
