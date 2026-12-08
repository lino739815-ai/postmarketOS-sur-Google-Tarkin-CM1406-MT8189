#!/bin/bash
# test-mainline-phase4.sh - the phase-4 additions, offline.
#
# What this suite protects, in one sentence per case:
#   the provenance of every third-party file can be re-verified; the tools that
#   verify it fail when they should; the DTS cannot gain an invented value or an
#   eMMC node without this suite turning red; the GPU identity was not forced;
#   and no document claims a build or a boot that did not happen.
#
# Nothing here needs a compiler, a kernel tree, network, root or a CM1406.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

ML="$ROOT/kernel/mainline"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-p4-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

BOARD="$ML/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts"
PORT="$ML/dts/mt8189-tarkin.dts"
QUIGON="$ML/dts/reference/quigon/mt8189-quigon-all.dts"

test_provenance_hashes_hold() {
  # Every verbatim copy is pinned. If someone edits a copied patch or DTS, the
  # analysis in docs/QUIGON-ANALYSIS.md is no longer about this repository.
  #
  # Phase 20 split the two ideas apart: reference/ holds the bytes as the
  # reference project wrote them and THAT is what the hashes prove. A working
  # patch may be rebased -- mainline-mt8189-gpu.patch had two hunk headers that
  # made it unparseable and they were corrected -- so holding the working file
  # to the reference hash would fail the build for a correct fix.
  local prov="$ML/patches/quigon/PROVENANCE.txt" n h f got
  [[ -f "$prov" ]] || { echo "no PROVENANCE.txt"; return 1; }
  while read -r n h _; do
    case "$n" in \#*|'') continue ;; esac
    f="$ML/patches/quigon/reference/$n"
    [[ -f "$f" ]] || { echo "recorded but missing from reference/: $n"; return 1; }
    got="$(sha256sum "$f" | cut -d' ' -f1)"
    [[ "$got" == "$h" ]] || { echo "$n: $got != $h"; return 1; }
  done <"$prov"
  # and every patch in the directory is recorded, so nothing sneaks in unhashed
  for f in "$ML"/patches/quigon/*.patch; do
    # fields are aligned: split on whitespace, compare the first word
    awk -v n="$(basename "$f")" '$1 == n {found=1} END {exit !found}' "$prov" \
      || { echo "unpinned patch: $(basename "$f")"; return 1; }
  done
}

test_patchcheck_chain_detects_a_break() {
  # Build two synthetic patches that touch the same file with unrelated
  # pre-images: the tool must call the second one a break.
  cat >"$TMP/a.patch" <<'P'
diff --git a/f.c b/f.c
index 111111111..222222222 100644
--- a/f.c
+++ b/f.c
@@ -1 +1 @@
-a
+b
P
  cat >"$TMP/b.patch" <<'P'
diff --git a/f.c b/f.c
index 999999999..888888888 100644
--- a/f.c
+++ b/f.c
@@ -1 +1 @@
-c
+d
P
  python3 "$ML/lib-patchcheck.py" --chain --patch "$TMP/a.patch" "$TMP/b.patch" >/dev/null 2>&1 \
    && { echo "a break was not detected"; return 1; }
  # and the same two, now consistent, must be accepted
  sed -i 's/^index 999999999\.\./index 222222222../' "$TMP/b.patch"
  python3 "$ML/lib-patchcheck.py" --chain --patch "$TMP/a.patch" "$TMP/b.patch" >/dev/null 2>&1 \
    || { echo "a consistent chain was rejected"; return 1; }
}

test_chain_cli_word_matches_stale_patch() {
  # The real corpus must stay in the state the documentation describes: if a
  # patch is repaired, this test fails and the doc has to be updated.
  local out
  out="$(python3 "$ML/lib-patchcheck.py" --chain --patch "$ML"/patches/quigon/*.patch 2>&1)"
  grep -q 'BREAK' <<<"$out" || {
    echo "the chain now applies cleanly: update docs/QUIGON-ANALYSIS.md §2 and ORDER.md"
    return 1; }
  grep -q 'mainline-mtk-crtc-route-priv.patch expects' <<<"$out" \
    || { echo "the documented crtc break is gone or moved"; return 1; }
}

test_base_evidence_is_consistent() {
  python3 "$ML/lib-patchcheck.py" --base --dir "$ML/patches/quigon" \
    --evidence "$ML/patches/BASE-EVIDENCE.txt" --quiet \
    || { echo "BASE-EVIDENCE.txt no longer describes the patches"; return 1; }
  # the evidence must name the three files it found identical to master: that
  # is the observation the version decision rests on
  local n
  n="$(grep -c 'match$' "$ML/patches/BASE-EVIDENCE.txt" || true)"
  [[ "$n" -ge 3 ]] || { echo "only $n file(s) recorded as unchanged: the "
    echo "base analysis no longer supports §3 of QUIGON-ANALYSIS.md"; return 1; }
}

test_gpu_identity_was_not_forced() {
  # The rule with teeth: no patch may touch panfrost's *GPU ID* tables, and the
  # only GPU line allowed is a platform configuration entry.
  local hits
  hits="$(grep -l -E 'GPU_MODEL\(|gpu_ids\[\]|panfrost_gpu\.c' "$ML"/patches/quigon/*.patch 2>/dev/null || true)"
  [[ -z "$hits" ]] || { echo "a patch touches the GPU ID table: $hits"; return 1; }
  # the one mapping we do make must be a dt_match entry, and documented as such
  assert_grep 'mediatek,mt8189-mali' "$ML/patches/quigon/mainline-mt8189-gpu.patch" \
    "the GPU compatible is not mapped at all"
  assert_grep 'mediatek_mt8189_data' "$ML/patches/quigon/mainline-panfrost-mt8189-suspend.patch" \
    "the platform data is not defined"
  assert_grep 'ne jamais modifier les tables du driver pour forcer' \
    "$ROOT/docs/GPU-COMPATIBILITY.md" "the rule is not stated in the verdict doc"
}

test_gpu_verdict_is_b_and_justified() {
  local d="$ROOT/docs/GPU-COMPATIBILITY.md"
  assert_grep 'Verdict : \*\*B' "$d" "the verdict is not B"
  # B means missing items, and they must be enumerated
  for item in 'GPU_ID' 'dt-validate' 'test de rendu\|Aucun test de rendu'; do
    assert_grep "$item" "$d" "the verdict does not name the missing item: $item"
  done
  # no promise of Vulkan, no claim of demonstrated acceleration
  grep -qiE 'Vulkan.*(fonctionne|supporté|marche)' "$d" \
    && { echo "the doc promises Vulkan"; return 1; }
  assert_grep 'Pas de Vulkan' "$d" "the doc does not exclude Vulkan"
  assert_grep 'sram' "$d" "the SRAM rail risk is not documented"
}

test_dtcompare_catches_an_invented_value() {
  # Take the real port, change one GPIO, and the comparator must fail. This is
  # the case that proves the check is not a rubber stamp.
  python3 "$ML/lib-dtcompare.py" --board "$BOARD" --port "$PORT" --quigon "$QUIGON" \
    -I "$ML/dts" >/dev/null 2>&1 || { echo "the real port is rejected"; return 1; }
  # Replace by value, not by regex: "&" is the whole-match in sed, and a test
  # that silently edits nothing would pass for the wrong reason.
  # Phase 26 describes two trackpad candidates (0x15 hid-over-i2c and 0x2c
  # Elan), both on IRQ GPIO 125; the same string also appears in the comment
  # above them. Changing any trackpad's IRQ to an invented GPIO must be
  # rejected by the comparator.
  python3 - "$PORT" "$TMP/bad.dts" <<'PYEOF'
import sys
t = open(sys.argv[1]).read()
old, new = "&pio 125 IRQ_TYPE_LEVEL_LOW", "&pio 126 IRQ_TYPE_LEVEL_LOW"
assert t.count(old) >= 1, "expected at least one trackpad IRQ line"
open(sys.argv[2], "w").write(t.replace(old, new))
PYEOF
  grep -q 'pio 126' "$TMP/bad.dts" || { echo "the test did not edit anything"; return 1; }
  if python3 "$ML/lib-dtcompare.py" --board "$BOARD" --port "$TMP/bad.dts" \
       -I "$ML/dts" >/dev/null 2>&1; then
    echo "an invented trackpad IRQ was accepted"; return 1
  fi
}

test_dtcompare_forbids_emmc() {
  # Adding an eMMC node is the one edit that would put the internal disk within
  # reach of the experimental kernel. The comparator must refuse it.
  { cat "$PORT"; printf '\n&mmc0 { status = "okay"; };\n'; } >"$TMP/emmc.dts"
  if python3 "$ML/lib-dtcompare.py" --board "$BOARD" --port "$TMP/emmc.dts" \
       -I "$ML/dts" >/dev/null 2>&1; then
    echo "an enabled eMMC node was accepted"; return 1
  fi
  python3 "$ML/lib-dtcompare.py" --board "$BOARD" --port "$TMP/emmc.dts" -I "$ML/dts" \
    --json >"$TMP/emmc.json" 2>/dev/null
  python3 - "$TMP/emmc.json" <<'PYEOF' || return 1
import json, sys
r = json.load(open(sys.argv[1]))
if r["ok"]:
    print("the comparator reported ok for a port with an eMMC node")
    sys.exit(1)
if not any("eMMC" in f["fact"] for f in r["forbidden"]):
    print("the eMMC node is not named in the refusal")
    sys.exit(1)
PYEOF
}

test_all_device_trees_parse() {
  local f rc=0
  for f in "$PORT" "$BOARD" "$QUIGON" "$ML"/dts/reference/quigon/*.dtsi; do
    python3 "$ML/lib-dts2.py" -I "$ML/dts" -I "$ML/dts/reference/quigon" \
      check "$f" --quiet >/dev/null 2>&1 || { echo "does not parse: $(basename "$f")"; rc=1; }
  done
  return $rc
}

test_dts2_handles_path_references() {
  # &{/soc/node@addr} { } is legal DTS and appears in quigon's tree; the parser
  # must accept it rather than report a broken block.
  cat >"$TMP/path.dts" <<'DTS'
/dts-v1/;
/ { compatible = "mediatek,mt8189"; };
&{/soc/efuse@11f10000} {
	lvts: data@1a4 { reg = <0x1a4 0x5c>; };
};
DTS
  python3 "$ML/lib-dts2.py" check "$TMP/path.dts" --no-refs --quiet >/dev/null 2>&1 \
    || { echo "the &{/path} form is rejected"; return 1; }
}

test_board_facts_are_traceable() {
  # The GPIO map is the board's own; every pin the port names must carry the
  # name the firmware gives it.
  python3 "$ML/lib-dtcompare.py" --board "$BOARD" --port "$PORT" -I "$ML/dts" \
    --json >"$TMP/cmp.json" 2>/dev/null || { echo "the comparator failed"; return 1; }
  python3 - "$TMP/cmp.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
bad = [g for g in r["gpio_map"] if g["status"] != "match"]
if bad:
    print("GPIO map mismatch:", bad)
    sys.exit(1)
if len(r["gpio_map"]) < 8:
    print("fewer than 8 GPIOs checked: the map test is not running")
    sys.exit(1)
if r["forbidden"]:
    print("forbidden nodes present:", r["forbidden"])
    sys.exit(1)
PY
}

# shellcheck disable=SC2016
test_config_gate_passes_and_fails() {
  # The gate must accept the exact set and reject a config missing one symbol:
  # a gate that passes everything is worse than none.
  local good="$TMP/.config"
  cat >"$good" <<'SYMS'
CONFIG_ARM64=y
CONFIG_ARCH_MEDIATEK=y
CONFIG_DRM=y
CONFIG_DRM_PANFROST=y
CONFIG_DRM_MEDIATEK=y
CONFIG_PCI=y
CONFIG_PCIE_MEDIATEK_GEN3=y
CONFIG_PHY_MTK_XSPHY=y
CONFIG_SERIAL_8250_MT6577=y
CONFIG_MEDIATEK_WATCHDOG=y
CONFIG_PSTORE=y
CONFIG_PSTORE_RAM=y
CONFIG_CROS_EC=y
CONFIG_CROS_EC_SPI=y
CONFIG_DEVTMPFS=y
CONFIG_DEVTMPFS_MOUNT=y
CONFIG_EXT4_FS=y
CONFIG_BLK_DEV_INITRD=y
CONFIG_USB_XHCI_HCD=y
CONFIG_USB_MTU3=n
# Phase 21 added the GPU contract to REQUIRED: the driver needs an OPP table,
# a devfreq governor, the thermal hook, a regulator provider and the driver
# that registers MFG2/MFG3. A fixture without them stops being "a complete
# config", which is exactly what this test is about.
CONFIG_COMMON_CLK_MT8189_MFG=y
CONFIG_PM_OPP=y
CONFIG_DEVFREQ_GOV_SIMPLE_ONDEMAND=y
CONFIG_DEVFREQ_THERMAL=y
CONFIG_REGULATOR_MT6359=y
CONFIG_MTK_SCPSYS_PM_DOMAINS=y
# Phase 22 added the video contract: the decoder, the SCP firmware loader and
# transport, the IOMMU/SMI it allocates through, and the vdec clock provider --
# a symbol this project's patch stack creates, not one upstream defines. A
# fixture without them stops being "a complete config" for the same reason as
# the GPU block above.
CONFIG_MEDIA_SUPPORT=y
CONFIG_VIDEO_DEV=y
CONFIG_COMMON_CLK_MT8189_VCODEC=y
CONFIG_VIDEO_MEDIATEK_VCODEC=y
CONFIG_VIDEO_MEDIATEK_VCODEC_SCP=y
CONFIG_MTK_SCP=y
CONFIG_RPMSG_MTK_SCP=y
CONFIG_MTK_IOMMU=y
CONFIG_MTK_SMI=y
SYMS
  TARKIN_ML_OUT="$TMP" TARKIN_ML_BUILD_ROOT="$TMP" \
    bash "$ML/scripts/mainline-config.sh" --verify >/dev/null 2>&1 \
    || { echo "a complete config was rejected"; return 1; }
  grep -v '^CONFIG_DRM_PANFROST=y' "$good" >"$TMP/bad.out" && mv "$TMP/bad.out" "$good"
  if TARKIN_ML_OUT="$TMP" TARKIN_ML_BUILD_ROOT="$TMP" \
       bash "$ML/scripts/mainline-config.sh" --verify >/dev/null 2>&1; then
    echo "a config without DRM_PANFROST was accepted"; return 1
  fi
  # And the same for the GPU's power-domain provider: without it the node's
  # MFG2/MFG3 phandles do not resolve and panfrost probes with zero domains.
  grep -v '^CONFIG_MTK_SCPSYS_PM_DOMAINS=y' "$good" >"$TMP/bad2.out" \
    && mv "$TMP/bad2.out" "$good"
  if TARKIN_ML_OUT="$TMP" TARKIN_ML_BUILD_ROOT="$TMP" \
       bash "$ML/scripts/mainline-config.sh" --verify >/dev/null 2>&1; then
    echo "a config without MTK_SCPSYS_PM_DOMAINS was accepted"; return 1
  fi
}

test_config_script_names_the_real_blocker() {
  # Without flex the script must say flex, and exit non-zero. It must not print
  # a summary that hides the cause.
  if command -v flex >/dev/null 2>&1; then
    return 0   # on a host that can build, this case is not applicable
  fi
  # A real-looking tree (Makefile with VERSION + Kconfig), so the script gets
  # past the tree check and reaches the toolchain check.
  local t="$TMP/ktree"
  mkdir -p "$t"
  printf 'VERSION = 7\nPATCHLEVEL = 3\nSUBLEVEL = 0\n' >"$t/Makefile"
  printf 'mainmenu "test"\n' >"$t/Kconfig"
  local out rc
  out="$(TARKIN_ML_SRC="$t" TARKIN_ML_OUT="$TMP/out" \
         bash "$ML/scripts/mainline-config.sh" --prepare 2>&1)"
  rc=$?
  [[ $rc -ne 0 ]] || { echo "the config script succeeded without flex"; return 1; }
  grep -qE 'flex' <<<"$out" || { echo "flex is not named: $out"; return 1; }
  grep -q 'kconfig prerequisites' <<<"$out" || { echo "the preflight is not reached"; return 1; }
  # and a directory that is not a kernel tree must be named as such
  out="$(TARKIN_ML_SRC="$TMP/absent" TARKIN_ML_OUT="$TMP/out" \
         bash "$ML/scripts/mainline-config.sh" --prepare 2>&1)"
  grep -q 'no kernel tree' <<<"$out" || { echo "a non-tree is not reported"; return 1; }
}

test_check_script_reports_skip_not_pass() {
  # With no tree and no build, --artifacts must skip (78), never pass.
  local rc
  TARKIN_ML_SRC="$TMP/absent" TARKIN_ML_OUT="$TMP/out" TARKIN_ML_BUILD_ROOT="$TMP" \
    bash "$ML/scripts/mainline-check.sh" --artifacts >"$TMP/o" 2>&1
  rc=$?
  [[ $rc -eq 78 ]] || { echo "expected 78 (skip), got $rc"; return 1; }
  # and the chain check must still be able to pass without any artifact
  TARKIN_ML_SRC="$TMP/absent" TARKIN_ML_OUT="$TMP/out" TARKIN_ML_BUILD_ROOT="$TMP" \
    bash "$ML/scripts/mainline-check.sh" --chain >/dev/null 2>&1 \
    || { echo "the provenance check fails without a tree"; return 1; }
}

test_patch_script_plan_and_check() {
  bash "$ML/scripts/mainline-patch.sh" --plan >"$TMP/plan" 2>&1 \
    || { echo "--plan failed"; return 1; }
  local n
  n="$(grep -c '^ *[0-9]*\. \(patch\|series\)' "$TMP/plan" || true)"
  # 24 driver/series steps + the board DTS row that ORDER.md documents but the
  # script does not apply = 25 rows. Phase 16 added 24-scp-clock (the SCP's own
  # clock provider, which neither the vcodec nor the mtk_scp series names);
  # phase 22 added the four imported video patches (ORDER.md rows 11-14), which
  # stand in for the two series that never got URLs. If this number moves again,
  # ORDER.md moves with it -- and this test is here so it cannot move silently.
  [[ "$n" -eq 24 ]] || { echo "the plan lists $n steps, ORDER.md says 25"; return 1; }
  # the stack's local files all exist and are hashed in the plan
  TARKIN_ML_ART="$TMP/art" bash "$ML/scripts/mainline-patch.sh" --check >"$TMP/check" 2>&1 \
    || { echo "--check failed; see below"; cat "$TMP/check"; return 1; }
  grep -q 'stack verified' "$TMP/check" || { echo "the check does not conclude"; return 1; }
  # an apply without a tree must refuse, not half-apply
  if TARKIN_ML_SRC="$TMP/absent" TARKIN_ML_ART="$TMP/art" \
       bash "$ML/scripts/mainline-patch.sh" --apply -y >/dev/null 2>&1; then
    echo "--apply ran without a kernel tree"; return 1
  fi
}

test_dts_install_is_reversible() {
  # Install, check, remove: the tree must come back byte for byte, and a
  # modified file must never be deleted silently.
  local t="$TMP/tree"
  mkdir -p "$t/arch/arm64/boot/dts/mediatek"
  printf 'dtb-$(CONFIG_ARCH_MEDIATEK) += mt8189-evb.dtb\n' \
    >"$t/arch/arm64/boot/dts/mediatek/Makefile"
  local before; before="$(sha256sum "$t/arch/arm64/boot/dts/mediatek/Makefile")"
  TARKIN_ML_SRC="$t" TARKIN_ML_BUILD_ROOT="$TMP" \
    bash "$ML/scripts/mainline-dts-install.sh" --install >/dev/null 2>&1 \
    || { echo "install failed"; return 1; }
  TARKIN_ML_SRC="$t" TARKIN_ML_BUILD_ROOT="$TMP" \
    bash "$ML/scripts/mainline-dts-install.sh" --check >/dev/null 2>&1 \
    || { echo "check after install failed"; return 1; }
  # a modified copy must not be removed
  printf '\n/* local edit */\n' >>"$t/arch/arm64/boot/dts/mediatek/mt8189-tarkin.dts"
  if TARKIN_ML_SRC="$t" TARKIN_ML_BUILD_ROOT="$TMP" \
       bash "$ML/scripts/mainline-dts-install.sh" --remove >/dev/null 2>&1; then
    echo "a modified DTS was deleted"; return 1
  fi
  # put it back and remove cleanly
  TARKIN_ML_SRC="$t" TARKIN_ML_BUILD_ROOT="$TMP" \
    bash "$ML/scripts/mainline-dts-install.sh" --install >/dev/null 2>&1
  TARKIN_ML_SRC="$t" TARKIN_ML_BUILD_ROOT="$TMP" \
    bash "$ML/scripts/mainline-dts-install.sh" --remove >/dev/null 2>&1 \
    || { echo "remove failed"; return 1; }
  [[ "$(sha256sum "$t/arch/arm64/boot/dts/mediatek/Makefile")" == "$before" ]] \
    || { echo "the Makefile did not come back identical"; return 1; }
  [[ ! -e "$t/arch/arm64/boot/dts/mediatek/mt8189-tarkin.dts" ]] \
    || { echo "the DTS is still there"; return 1; }
}

test_gpu_clock_driver_exists() {
  # The GPU clock driver ships three artefacts: the Kconfig entry, the Makefile
  # line and the driver source itself. If one is missing, the clock that
  # panfrost reads (CLK_MFG_BG3D inside MFG1) never appears and the probe
  # either defers forever or hits an SError.
  local gpu="$ML/patches/quigon/mainline-mt8189-gpu.patch"
  assert_grep 'COMMON_CLK_MT8189_MFG' "$gpu" "the MFG clock Kconfig entry is missing"
  assert_grep 'clk-mt8189-mfg.o' "$gpu" "the MFG clock Makefile entry is missing"
  assert_grep 'clk-mt8189-mfg.c' "$gpu" "the MFG clock source is missing"
  # and the gate it exposes is exactly the one panfrost's OPP table assumes
  assert_grep 'CLK_MFG_BG3D' "$gpu" "the BG3D gate is not declared"
  assert_grep 'mediatek,mt8189-mfgcfg' "$gpu" "the MFGCFG compatible is not declared"
}

test_gpu_binding_has_tarkin_compatible() {
  # arm,mali-bifrost.yaml enumerates the compatible strings that dt-validate
  # accepts. The MT8189 entry is the only one this project added; without it,
  # the DT validator rejects the board's GPU node and the whole chain stops.
  local b="$ML/patches/quigon/mainline-mt8189-gpu.patch"
  assert_grep 'mediatek,mt8189-mali' "$b" "the GPU compatible is not in the binding patch"
}

test_no_vulkan_promise_anywhere() {
  # Nothing in this repository must claim Vulkan works. PanVK on G57 is
  # community forks talking kbase (/dev/mali0), not DRM, and this project
  # ships neither. Mentioning Vulkan only to say it is absent is fine;
  # what is forbidden is any line that asserts Vulkan works / is supported
  # / is available for this port.
  #
  # A line is a forbidden promise when it mentions vulkan/PanVK *and* a
  # positive verb, without any negative word on the same line. Third-party
  # context (existing forks, distro packages, upstream Mesa) is excluded.
  local f line bad=0
  for f in $(grep -rilE 'vulkan|PanVK' "$ROOT/docs" "$ROOT/kernel/mainline" "$ROOT/scripts" 2>/dev/null); do
    while IFS= read -r line; do
      echo "$line" | grep -qiE 'vulkan|PanVK' || continue
      # must also assert something positive
      echo "$line" | grep -qiE 'fonctionne|works|supporté|supported|marche|available|disponible|opérationnel|functional|prise en charge|supporte|operational' || continue
      # negative words disqualify the line
      echo "$line" | grep -qiE 'non |pas |ne |jamais|indisponible|hors |out of scope|opt.in|experimental|not |sans |ni |absent|vide|empty|unavailable|not available|no Vulkan|Pas de Vulkan|non supporté|jamais testé|existe|fork|communautaire|tiers|upstream|amont|third.party|distro|subpackage|package|ICD|vulkaninfo|loader|mentionne|cite|réfère|décrit|signale|raporte|indique|montre' && continue
      echo "Vulkan promise in $f: $line"
      bad=1
    done < "$f"
  done
  [[ $bad -eq 0 ]]
}

test_gpu_standalone_patch_is_documented_orphan() {
  # The reference patch in patches/gpu-mt8189-compatible.patch is a proposal
  # kept for review: it is NOT applied by the stack, NOT hashed, NOT in any
  # series. If someone makes it part of the build without saying so, the stack
  # silently drifts from what --check verified.
  local f="$ML/patches/gpu-mt8189-compatible.patch"
  [[ -f "$f" ]] || { echo "the standalone GPU patch is missing"; return 1; }
  assert_grep 'PROPOSAL' "$f" "the standalone patch is not marked as a proposal"
  assert_grep 'build.sh does not apply it' "$f" "the standalone patch does not state it is unapplied"
  # confirm it is NOT referenced in ORDER.md (it is an orphan, deliberately)
  if grep -q 'gpu-mt8189-compatible' "$ML/patches/ORDER.md" 2>/dev/null; then
    echo "the standalone patch is referenced in ORDER.md: it must not be"; return 1
  fi
}

test_series_are_honest_about_being_empty() {
  # An empty series is not an applied series. The fetch check must say so, and
  # the patch --check must not pretend the stack is complete.
  local out
  out="$(TARKIN_ML_BUILD_ROOT="$TMP" bash "$ML/scripts/mainline-fetch.sh" --check 2>&1)"
  grep -q 'EMPTY' <<<"$out" || { echo "empty series are not reported as empty"; return 1; }
  # and the declared base must be stated, not implied
  grep -q '7\.3\.0-rc6' <<<"$out" || { echo "the base version is not printed"; return 1; }
  # the doc must explain why the version was chosen
  assert_grep 'Décision : B' "$ROOT/docs/QUIGON-ANALYSIS.md" \
    "the base version decision is not documented"
}

test_phase4_docs_exist_and_do_not_overclaim() {
  local d
  for d in QUIGON-ANALYSIS GPU-COMPATIBILITY TARKIN-DT-VALIDATION; do
    [[ -s "$ROOT/docs/$d.md" ]] || { echo "missing docs/$d.md"; return 1; }
  done
  # the three sentences that would be lies if they disappeared
  assert_grep 'structurelle et de provenance' "$ROOT/docs/TARKIN-DT-VALIDATION.md" \
    "the DT doc does not bound what its validation proves"
  assert_grep 'pas une compilation' "$ROOT/docs/TARKIN-DT-VALIDATION.md" \
    "the DT doc does not say nothing was compiled"
  assert_grep 'n.est pas une promesse d.accélération' "$ROOT/docs/GPU-COMPATIBILITY.md" \
    "the GPU doc does not bound its verdict"
  # and the analysis must be dated against the commit it studied
  assert_grep '27ba99f' "$ROOT/docs/QUIGON-ANALYSIS.md" \
    "the quigon commit is not cited"
}

test_no_artifact_sneaked_into_the_repo() {
  local hits
  hits="$(find "$ROOT/kernel" -type f \( -name '*.dtb' -o -name '*.fit' \
            -o -name '*.o' -o -name 'Image' -o -name '*.ko' -o -name '*.tar.*' \) 2>/dev/null)"
  [[ -z "$hits" ]] || { echo "build artifacts in the repository: $hits"; return 1; }
  # and the kernel tree itself is never in the repo
  [[ ! -d "$ROOT/kernel/mainline/src" ]] || { echo "a kernel tree is committed"; return 1; }
}

echo "== Phase 4: mainline sources, device tree, GPU verdict (offline)"
t_run "third-party patches match their SHA-256" test_provenance_hashes_hold
t_run "chain checker detects a break and accepts a chain" test_patchcheck_chain_detects_a_break
t_run "the real corpus still has the documented breaks" test_chain_cli_word_matches_stale_patch
t_run "base evidence still describes the patches" test_base_evidence_is_consistent
t_run "the GPU ID tables were not modified" test_gpu_identity_was_not_forced
t_run "the GPU verdict is B, with its missing items" test_gpu_verdict_is_b_and_justified
t_run "an invented GPIO value is rejected" test_dtcompare_catches_an_invented_value
t_run "an eMMC node is refused" test_dtcompare_forbids_emmc
t_run "every device tree in the repo parses" test_all_device_trees_parse
t_run "the &{/path} syntax is accepted" test_dts2_handles_path_references
t_run "every GPIO name matches the board's map" test_board_facts_are_traceable
t_run "the config gate accepts and rejects" test_config_gate_passes_and_fails
t_run "the config script names flex as the blocker" test_config_script_names_the_real_blocker
t_run "the artifact check skips instead of passing" test_check_script_reports_skip_not_pass
t_run "the patch stack plans, checks and refuses" test_patch_script_plan_and_check
t_run "the GPU clock driver ships all three artefacts" test_gpu_clock_driver_exists
t_run "the GPU binding lists the Tarkin compatible" test_gpu_binding_has_tarkin_compatible
t_run "no Vulkan promise anywhere" test_no_vulkan_promise_anywhere
t_run "the standalone GPU patch is a documented orphan" test_gpu_standalone_patch_is_documented_orphan
t_run "DTS install is reversible and guarded" test_dts_install_is_reversible
t_run "empty series are reported as empty" test_series_are_honest_about_being_empty
t_run "phase-4 docs exist and do not overclaim" test_phase4_docs_exist_and_do_not_overclaim
t_run "no build artifact is committed" test_no_artifact_sneaked_into_the_repo

echo
t_summary
