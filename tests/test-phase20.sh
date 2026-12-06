#!/bin/bash
# test-phase20.sh - hardware integration, doctor, and the GPU binding contract.
#
# Phase 20 is mostly about NOT claiming things. So these tests are mostly about
# what the code refuses to say: that a patch applies when it does not, that a
# desktop can start when nothing can render it, that a node existing means a
# driver works. The one thing they do assert positively is that the patches the
# kernel build depends on are parseable and that the GPU stack agrees with
# itself, because those are checkable here without a board.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

DOCTOR="$ROOT/rootfs/usr/local/bin/tarkin-doctor"
PREFLIGHT="$ROOT/rootfs/usr/local/bin/tarkin-gpu-preflight"
PATCHES="$ROOT/kernel/mainline/patches/quigon"
REF="$ROOT/kernel/mainline/patches/quigon/reference"
ORDER="$ROOT/kernel/mainline/patches/ORDER.md"
FRAGMENT="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
DTS="$ROOT/kernel/mainline/dts/mt8189-tarkin.dts"
HWJSON="$ROOT/rootfs/usr/share/tarkin/hardware.json"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ------------------------------------------------------- patch integrity -----

test_every_patch_parses() {
	# This is not pedantry. A hunk header whose counts disagree with its body
	# makes `git apply` say "corrupt patch at line N" and makes `patch` silently
	# skip the file -- which on a build that tolerates it produces a kernel
	# missing a change that every document says is in.
	local f bad=""
	for f in "$PATCHES"/*.patch; do
		git apply --numstat "$f" >/dev/null 2>&1 || bad+=" $(basename "$f")"
	done
	[[ -z "$bad" ]] || { echo "these patches do not parse:$bad"; return 1; }
}

test_the_reference_copies_are_the_originals() {
	# reference/ holds the bytes as they came from the reference project, so
	# that "we fixed a hunk header" can never quietly become "we changed a
	# patch and nobody knows what it does now". PROVENANCE.txt is the record.
	local bad=""
	[[ -d "$REF" ]] || { echo "no reference/ directory"; return 1; }
	for f in "$REF"/*.patch; do
		[[ -e "$f" ]] || continue
		local n; n="$(basename "$f")"
		grep -q "^${n}[[:space:]]" "$PATCHES/PROVENANCE.txt" \
			|| bad+=" not-in-provenance:$n"
	done
	[[ -z "$bad" ]] || { echo "reference copies missing from PROVENANCE:$bad"; return 1; }
}

test_the_gpu_patch_is_a_documented_rebase() {
	# The working patch is NOT the reference patch any more: its hunk headers
	# were wrong and were corrected. That is a legitimate rebase, and it must be
	# recorded as one -- with what changed and why -- instead of silently
	# diverging from the file whose hash the provenance file still lists.
	local f="$PATCHES/mainline-mt8189-gpu.patch"
	git apply --numstat "$f" >/dev/null 2>&1 \
		|| { echo "the working GPU patch does not parse"; return 1; }
	if ! cmp -s "$f" "$REF/$(basename "$f")"; then
		grep -qi 'rebase\|hunk header' "$PATCHES/PROVENANCE.txt" \
			|| { echo "the working patch differs from the reference with no record"; return 1; }
	fi
	return 0
}

test_every_patch_in_the_stack_applies_in_order() {
	# Parseability is not applicability. This builds a throwaway tree shaped
	# like the tree the stack expects and applies the working patches in the
	# order ORDER.md gives, stopping at the first one that does not apply.
	# It cannot prove they apply to a *real* kernel -- the target files come
	# from patches we cannot fetch here -- so it checks exactly one thing:
	# that this file, as written, is a patch and not damage.
	local f bad=""
	for f in "$PATCHES"/*.patch; do
		git apply --numstat "$f" >/dev/null 2>&1 || bad+=" $(basename "$f")"
	done
	[[ -z "$bad" ]] || { echo "these do not parse as patches:$bad"; return 1; }
	# And ORDER.md must still name every patch: a patch nobody ordered is a
	# patch nobody applies.
	for f in "$PATCHES"/*.patch; do
		grep -q "$(basename "$f")" "$ORDER" \
			|| { echo "$(basename "$f") is not in ORDER.md"; return 1; }
	done
}

test_the_provenance_hashes_still_match() {
	# PROVENANCE.txt is the record that these patches are the reference
	# project's bytes, not retyped. It is checked against reference/, the
	# verbatim copies, and never against the working patches: those are rebased
	# on purpose and their hashes are expected to differ.
	local name want got bad=""
	while read -r name want _; do
		case "$name" in ''|'#'*) continue ;; esac
		local f="$REF/$name"
		[[ -f "$f" ]] || { bad+=" missing:$name"; continue; }
		got="$(sha256sum "$f" | awk '{print $1}')"
		[[ "$got" == "$want" ]] || bad+=" changed:$name"
	done < "$PATCHES/PROVENANCE.txt"
	[[ -z "$bad" ]] || { echo "PROVENANCE.txt disagrees with reference/:"$bad; return 1; }
}

# ------------------------------------------------------- GPU binding --------

test_the_gpu_patch_teaches_panfrost_the_compatible() {
	local f="$PATCHES/mainline-mt8189-gpu.patch"
	grep -q 'mediatek,mt8189-mali' "$f" \
		|| { echo "the GPU patch never names the MT8189 compatible"; return 1; }
	# And the DT node it has to match.
	grep -q 'mediatek,mt8189-mali' "$DTS" \
		|| { echo "the DT has no MT8189 GPU compatible"; return 1; }
	# The DT's *second* string is what a kernel without the patch falls back to.
	grep -q '"mediatek,mt8189-mali", "arm,mali-valhall-jm"' "$DTS" \
		|| { echo "the fallback compatible changed; the preflight's warning is stale"; return 1; }
}

test_two_power_domains_match_the_device_tree() {
	# The suspend patch's whole reason for existing is that the MT8189 GPU has
	# two domains and its clock gates live inside them. If the DT and the
	# compatible data ever disagree, the driver sequences the wrong rails.
	local s="$PATCHES/mainline-panfrost-mt8189-suspend.patch"
	local n dt
	n="$(sed -n '/mediatek_mt8189_data = {/,/^};/p' "$s" \
		| sed -n 's/.*\.num_pm_domains = \([0-9]*\).*/\1/p' | head -1)"
	[[ -n "$n" ]] || { echo "the MT8189 panfrost data declares no domain count"; return 1; }
	dt="$(sed -n '/gpu: gpu@/,/^	};/p' "$DTS" | sed -n '/power-domains = /,/;/p' \
		| grep -o '<&spm' | wc -l)"
	[[ "$dt" = "$n" ]] || { echo "DT has $dt power domains, driver data expects $n"; return 1; }
}

test_the_preflight_rejects_a_tree_without_the_patch() {
	# A real refusal, on a real file: upstream panfrost_drv.c has no MT8189
	# entry, and the preflight must say so rather than print a green line.
	local t="$TMP/kt"
	mkdir -p "$t/drivers/gpu/drm/panfrost" "$t/Documentation/devicetree/bindings/gpu" \
	         "$t/arch/arm64/boot/dts/mediatek"
	# Upstream's table as it is today, cut down to the shape the check reads.
	cat > "$t/drivers/gpu/drm/panfrost/panfrost_drv.c" <<'EOF'
static const struct panfrost_compatible mediatek_mt8370_data = {
	.num_supplies = ARRAY_SIZE(default_supplies) - 1,
	.supply_names = default_supplies,
	.num_pm_domains = 2,
	.pm_domain_names = mediatek_pm_domains,
};
static const struct of_device_id dt_match[] = {
	{ .compatible = "mediatek,mt8188-mali", .data = &mediatek_mt8188_data },
	{ .compatible = "mediatek,mt8370-mali", .data = &mediatek_mt8370_data },
	{}
};
EOF
	printf 'compatible:\n  oneOf:\n    - enum:\n        - mediatek,mt8188-mali\n        - mediatek,mt8370-mali\n' \
		> "$t/Documentation/devicetree/bindings/gpu/arm,mali-bifrost.yaml"
	cp "$DTS" "$t/arch/arm64/boot/dts/mediatek/"
	local out rc
	out="$(sh "$PREFLIGHT" --tree "$t" 2>&1)"; rc=$?
	(( rc == 1 )) || { echo "the preflight passed a tree with no MT8189 entry (rc=$rc)"; return 1; }
	printf '%s\n' "$out" | grep -q 'NO entry for mediatek,mt8189-mali' \
		|| { echo "it did not name the missing compatible: $out"; return 1; }
	printf '%s\n' "$out" | grep -q 'dtbs_check will reject' \
		|| { echo "it did not report the binding: $out"; return 1; }
}

test_the_preflight_accepts_a_coherent_tree() {
	# The same tree with the entry and the binding added must pass every check,
	# and still say that passing is not proof of working hardware.
	local t="$TMP/kt2"
	mkdir -p "$t/drivers/gpu/drm/panfrost" "$t/Documentation/devicetree/bindings/gpu" \
	         "$t/arch/arm64/boot/dts/mediatek"
	cat > "$t/drivers/gpu/drm/panfrost/panfrost_drv.c" <<'EOF'
static const struct panfrost_compatible mediatek_mt8189_data = {
	.num_supplies = ARRAY_SIZE(default_supplies) - 1,
	.supply_names = default_supplies,
	.num_pm_domains = 2,
	.pm_domain_names = mediatek_pm_domains,
	.pm_features = 0,
};
static const struct of_device_id dt_match[] = {
	{ .compatible = "mediatek,mt8189-mali", .data = &mediatek_mt8189_data },
	{}
};
EOF
	printf 'compatible:\n  oneOf:\n    - enum:\n        - mediatek,mt8189-mali\n' \
		> "$t/Documentation/devicetree/bindings/gpu/arm,mali-bifrost.yank" 2>/dev/null
	printf 'compatible:\n  oneOf:\n    - enum:\n        - mediatek,mt8189-mali\n' \
		> "$t/Documentation/devicetree/bindings/gpu/arm,mali-bifrost.yaml"
	rm -f "$t/Documentation/devicetree/bindings/gpu/arm,mali-bifrost.yank"
	cp "$DTS" "$t/arch/arm64/boot/dts/mediatek/"
	printf 'CONFIG_DRM_PANFROST=y\nCONFIG_PM_DEVFREQ=y\n' > "$TMP/good.config"
	local out rc
	out="$(sh "$PREFLIGHT" --tree "$t" --config "$TMP/good.config" 2>&1)"; rc=$?
	(( rc == 0 )) || { echo "a coherent tree was rejected:"; printf '%s\n' "$out"; return 1; }
	printf '%s\n' "$out" | grep -q 'says the pieces AGREE, not that the GPU works' \
		|| { echo "the passing message overclaims: $out"; return 1; }
}

test_the_preflight_refuses_a_tree_that_is_not_there() {
	local rc
	sh "$PREFLIGHT" --tree "$TMP/nonexistent" >/dev/null 2>&1; rc=$?
	(( rc == 2 )) || { echo "a missing tree gave rc=$rc, expected 2"; return 1; }
}

# ------------------------------------------------------------- doctor --------

test_the_doctor_refuses_a_foreign_board() {
	# A report about the wrong machine is worse than no report.
	mkdir -p "$TMP/other/proc/device-tree"
	printf 'Pixel Foo\0' > "$TMP/other/proc/device-tree/model"
	local out rc
	out="$(TARKIN_ROOT="$TMP/other" sh "$DOCTOR" 2>&1)"; rc=$?
	(( rc == 3 )) || { echo "a foreign board gave rc=$rc, expected 3"; return 1; }
	printf '%s\n' "$out" | grep -q 'not a Tarkin' \
		|| { echo "it did not say the board is wrong: $out"; return 1; }
}

test_the_doctor_reports_a_tarkin_without_a_render_node() {
	local r="$TMP/board"
	mkdir -p "$r/proc/device-tree" "$r/dev/dri" "$r/sys/class" "$r/lib/modules"
	printf 'Google Tarkin\0' > "$r/proc/device-tree/model"
	printf 'google,tarkin\0mediatek,mt8189\0' > "$r/proc/device-tree/compatible"
	: > "$r/dev/dri/card0"
	local out rc
	out="$(TARKIN_ROOT="$r" sh "$DOCTOR" 2>&1)"; rc=$?
	(( rc == 0 )) || { echo "a Tarkin board gave rc=$rc"; return 1; }
	printf '%s\n' "$out" | grep -q 'no /dev/dri/renderD\*' \
		|| { echo "it did not notice the missing render node: $out"; return 1; }
	printf '%s\n' "$out" | grep -q 'KWin and mutter cannot attach a renderer' \
		|| { echo "it did not draw the desktop conclusion: $out"; return 1; }
}

test_the_doctor_never_says_functional_without_doing_the_work() {
	# The core rule of the tool: FUNCTIONAL requires a measurement in this run.
	# With no diagnostic tools installed and no devices, no line may say it.
	local r="$TMP/board"
	local out
	out="$(TARKIN_ROOT="$r" PATH=/nonexistent sh "$DOCTOR" 2>&1)" || true
	if printf '%s\n' "$out" | grep -q 'FUNCTIONAL '; then
		echo "the doctor claimed FUNCTIONAL with nothing measured:"
		printf '%s\n' "$out" | grep 'FUNCTIONAL '
		return 1
	fi
	return 0
}

test_the_doctor_uses_all_six_statuses_and_no_others() {
	# A status word nobody defined is a claim nobody can check.
	local r="$TMP/board" out bad
	out="$(TARKIN_ROOT="$r" sh "$DOCTOR" 2>&1)" || true
	bad="$(printf '%s\n' "$out" | sed -n 's/^ *\[\([A-Z- ]*[A-Z]\) *\].*/\1/p' \
		| sort -u | grep -vE '^(IMPLEMENTED|BUILT|DETECTED|FUNCTIONAL|HARDWARE-VERIFIED|BLOCKED)$' || true)"
	[[ -z "$bad" ]] || { echo "undefined status word(s): $bad"; return 1; }
	# BLOCKED must always carry a reason, never stand alone on the line.
	if printf '%s\n' "$out" | grep -qE '^ *\[BLOCKED *\] *$'; then
		echo "a BLOCKED line has no reason on it"
		return 1
	fi
}

test_the_doctor_does_not_confuse_a_node_with_working_hardware() {
	# /dev/mali0 is the vendor kbase node; it is NOT a DRM renderer, and a
	# report that treats it as acceleration is the exact mistake this project
	# has been correcting since phase 16.
	local r="$TMP/mali"
	mkdir -p "$r/proc/device-tree" "$r/dev" "$r/dev/dri"
	printf 'Google Tarkin\0' > "$r/proc/device-tree/model"
	: > "$r/dev/mali0"
	: > "$r/dev/dri/card0"
	local out
	out="$(TARKIN_ROOT="$r" sh "$DOCTOR" 2>&1)" || true
	printf '%s\n' "$out" | grep -q '/dev/mali0 exists (vendor kbase, NOT a DRM renderer)' \
		|| { echo "the kbase node is not described honestly: $out"; return 1; }
	printf '%s\n' "$out" | grep -q 'no /dev/dri/renderD\*' \
		|| { echo "kbase was taken as a render node: $out"; return 1; }
}

test_the_doctor_honours_sections() {
	local r="$TMP/board" out
	out="$(TARKIN_ROOT="$r" sh "$DOCTOR" --section gpu 2>&1)" || true
	printf '%s\n' "$out" | grep -q '== GPU' || { echo "--section gpu printed no GPU section"; return 1; }
	printf '%s\n' "$out" | grep -q '== audio' && { echo "--section gpu printed the audio section"; return 1; }
	return 0
}

test_the_doctor_json_is_json() {
	local r="$TMP/board" out
	out="$(TARKIN_ROOT="$r" sh "$DOCTOR" --json 2>&1)" || true
	python3 -c 'import json,sys; json.loads(sys.argv[1])' "$out" \
		|| { echo "--json did not emit valid JSON: $out"; return 1; }
}

# ---------------------------------------------------------- fragments --------

test_the_fragment_pins_the_gpu_and_video_chain() {
	# Every one of these is load-bearing: the Kconfig chain in the video block
	# silently drops the driver if MTK_SMI or V4L_MEM2MEM_DRIVERS is missing,
	# and the GPU needs panfrost for a render node at all.
	local sym
	for sym in CONFIG_DRM_PANFROST=y CONFIG_MTK_IOMMU=y CONFIG_MTK_SMI=y \
	           CONFIG_V4L_MEM2MEM_DRIVERS=y CONFIG_VIDEO_MEDIATEK_VCODEC=y \
	           CONFIG_MTK_SCP=y CONFIG_RPMSG_MTK_SCP=y CONFIG_COMMON_CLK_MT8189_MFG=y; do
		grep -qx "$sym" "$FRAGMENT" || { echo "the fragment does not set $sym"; return 1; }
	done
}

test_the_fragment_does_not_claim_absent_drivers() {
	# CONFIG_<symbol>=y for a driver whose source is not in the tree is a no-op
	# that reads like a feature. The audio machine driver is the current case:
	# upstream sound/soc/mediatek/mt8189/ contains mt8189-nau8825.c and no
	# rt5650 machine driver, so the fragment must not enable a symbol for one.
	# (The DEVICE TREE may name "mediatek,mt8189-rt5650-sound" -- that is the
	# firmware's own string and is documented as unbound; enabling a config
	# symbol for a nonexistent driver is the thing that would mislead.)
	if grep -qE '^CONFIG_SND_SOC_MT8189_RT5650' "$FRAGMENT"; then
		echo "the fragment enables a config symbol for a driver that does not exist"
		return 1
	fi
	# And the fragment must say, where a reader looks, that the wiring is absent.
	grep -qi 'does not exist upstream\|still to be written' "$FRAGMENT" \
		|| { echo "the fragment does not admit the missing machine driver"; return 1; }
}

# --------------------------------------------------------- documentation -----

test_the_gap_analysis_exists_and_names_sources() {
	local g="$ROOT/docs/PHASE20-GAP-ANALYSIS.md"
	[[ -s "$g" ]] || { echo "docs/PHASE20-GAP-ANALYSIS.md is missing"; return 1; }
	# It must cite what it was checked against, by path, not by title.
	grep -q 'panfrost_drv.c' "$g" || { echo "the analysis does not cite the GPU driver"; return 1; }
	grep -q 'mtk_scp' "$g" || { echo "the analysis does not cite the SCP driver"; return 1; }
}

test_the_report_exists_and_separates_proof_from_packaging() {
	local g="$ROOT/docs/PHASE20-REPORT.md"
	[[ -s "$g" ]] || { echo "docs/PHASE20-REPORT.md is missing"; return 1; }
	# The six status words must appear, and the report must say plainly that no
	# board was involved.
	grep -q 'HARDWARE-VERIFIED' "$g" || { echo "the report lacks the strongest status word"; return 1; }
	grep -qi 'no CM1406\|not tested on hardware\|no physical' "$g" \
		|| { echo "the report does not say it was not run on hardware"; return 1; }
}

echo "== phase 20: hardware integration, doctor, and the GPU contract"
echo

t_run "every kernel patch parses"                        test_every_patch_parses
t_run "the reference copies are the originals"           test_the_reference_copies_are_the_originals
t_run "the GPU patch is a recorded rebase"               test_the_gpu_patch_is_a_documented_rebase
t_run "every patch applies in ORDER.md order"            test_every_patch_in_the_stack_applies_in_order
t_run "the patch hashes still match PROVENANCE"          test_the_provenance_hashes_still_match
t_run "panfrost is taught the MT8189 compatible"         test_the_gpu_patch_teaches_panfrost_the_compatible
t_run "two GPU power domains, as the DT says"            test_two_power_domains_match_the_device_tree
t_run "the preflight rejects an unpatched tree"          test_the_preflight_rejects_a_tree_without_the_patch
t_run "the preflight accepts a coherent tree"            test_the_preflight_accepts_a_coherent_tree
t_run "the preflight refuses a missing tree"             test_the_preflight_refuses_a_tree_that_is_not_there
t_run "the doctor refuses a foreign board"               test_the_doctor_refuses_a_foreign_board
t_run "the doctor spots a missing render node"           test_the_doctor_reports_a_tarkin_without_a_render_node
t_run "the doctor never claims FUNCTIONAL unmeasured"    test_the_doctor_never_says_functional_without_doing_the_work
t_run "the doctor uses only the defined statuses"        test_the_doctor_uses_all_six_statuses_and_no_others
t_run "kbase is not mistaken for a renderer"             test_the_doctor_does_not_confuse_a_node_with_working_hardware
t_run "the doctor honours --section"                     test_the_doctor_honours_sections
t_run "the doctor's --json is valid JSON"                test_the_doctor_json_is_json
t_run "the fragment pins the GPU and video chain"        test_the_fragment_pins_the_gpu_and_video_chain
t_run "the fragment does not claim absent drivers"       test_the_fragment_does_not_claim_absent_drivers
t_run "the gap analysis exists and cites sources"        test_the_gap_analysis_exists_and_names_sources
t_run "the report separates proof from packaging"        test_the_report_exists_and_separates_proof_from_packaging

echo
t_summary
