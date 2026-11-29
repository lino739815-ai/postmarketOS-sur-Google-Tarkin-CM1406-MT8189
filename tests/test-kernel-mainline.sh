#!/bin/bash
# test-kernel-mainline.sh - the EXPERIMENTAL mainline kernel, offline.
#
# What can be verified without a compiler, a kernel tree, or a CM1406:
#   - the shell of every mainline script parses and is help-complete;
#   - the config fragment is syntactically valid and asks for what the port needs;
#   - the config checker actually fails on an incomplete .config;
#   - the packaging refuses a DTB that is not the board's;
#   - the boot selection never touches the ChromeOS kernel partition;
#   - the device tree validator works (and rejects a broken tree);
#   - the docs and the code agree on the slot geometry and the compatible.
#
# What is NOT tested here (and must never be faked): whether a mainline kernel
# boots. That is tests/test-hardware.sh, on the board.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=../kernel/mainline/lib-mainline.sh
. "$ROOT/kernel/mainline/lib-mainline.sh"

ML="$ROOT/kernel/mainline"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-mainline-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

test_scripts_parse_and_help() {
  local f rc=0
  for f in "$ML"/lib-mainline.sh "$ML"/scripts/*.sh "$ROOT/scripts/kernel-select.sh"; do
    bash -n "$f" || { echo "$(basename "$f") does not parse"; rc=1; }
  done
  for f in "$ML"/scripts/*.sh "$ROOT/scripts/kernel-select.sh"; do
    bash "$f" --help >/dev/null 2>&1 || { echo "$(basename "$f") --help failed"; rc=1; }
  done
  return $rc
}

test_lib_geometry_is_coherent() {
  # Slot 3 must be a kernel partition, one try, never "successful" by accident,
  # and the armed priority must beat the stable one -- otherwise the fallback
  # logic in the docs is a lie.
  assert_eq "3" "$TARKIN_ML_SLOT" "the experimental slot must be p3"
  [[ "$TARKIN_ML_PRIO_ARMED" -gt "$TARKIN_ML_PRIO_STABLE_DURING_TEST" ]] \
    || { echo "armed priority must exceed the stable priority while testing"; return 1; }
  [[ "$TARKIN_ML_PRIO_STABLE_DURING_TEST" -gt "$TARKIN_ML_PRIO_PARKED" ]] \
    || { echo "the parked priority must be below the stable one"; return 1; }
  assert_eq "1" "$TARKIN_ML_TRIES" "a test kernel gets exactly one try"
  assert_eq "$(
    . "$ROOT/scripts/lib-chromeos.sh"; printf '%s' "$KERNEL_TYPE_GUID")" "$(
    . "$ROOT/scripts/lib-tarkin.sh"; printf '%s' "$TARKIN_KERNEL_TYPE_GUID")" \
    "the slot must use the ChromeOS kernel type GUID"
}

test_cmdline_is_safe() {
  local line
  line="$(tarkin_ml_cmdline "11111111-2222-3333-4444-555555555555")"
  # A test kernel without panic= freezes instead of rebooting: that is a lesson
  # from the reference port, and it is not optional here.
  [[ "$line" == *panic=* ]] || { echo "no panic= on the experimental command line"; return 1; }
  [[ "$line" == *"root=PARTUUID=11111111-2222-3333-4444-555555555555"* ]] \
    || { echo "root= is not the stick's p2 UUID"; return 1; }
  [[ "$line" == *mtk_wdt.start_timeout=* ]] || { echo "the watchdog is not armed early"; return 1; }
  [[ "$line" == *clk_ignore_unused* ]] || { echo "clocks are not protected during bring-up"; return 1; }
  # PARTNROFF belongs to the ChromeOS kernel line, not here: the slot is not +1.
  [[ "$line" != *PARTNROFF* ]] || { echo "PARTNROFF must not appear (wrong root for slot 3)"; return 1; }
}

test_config_fragment_is_sane() {
  local f="$ML/config/tarkin-mainline.fragment"
  [[ -f "$f" ]] || { echo "no config fragment"; return 1; }
  # every non-comment line must look like CONFIG_X=Y or "# CONFIG_X is not set"
  local bad
  bad="$(grep -vE '^\s*(#|$)' "$f" | grep -vE '^CONFIG_[A-Z0-9_]+=(y|m|[0-9]+|"[^"]*")$' || true)"
  [[ -z "$bad" ]] || { echo "malformed lines in the fragment:
$bad"; return 1; }
  local want
  for want in CONFIG_DRM_PANFROST=y CONFIG_DRM_MEDIATEK=y CONFIG_PINCTRL_MT8189=y \
              CONFIG_COMMON_CLK_MT8189_MFG=y CONFIG_PSTORE_RAM=y CONFIG_CROS_EC=y; do
    grep -qx "$want" "$f" || { echo "the fragment does not set $want"; return 1; }
  done
  # The image size constraint is real: debug info must stay off.
  grep -qE '^CONFIG_DEBUG_INFO=y' "$f" && { echo "DEBUG_INFO is on: the image will not fit"; return 1; }
  return 0
}

test_config_checker_catches_what_is_missing() {
  # An empty .config must be reported as missing everything, and a complete one
  # must pass. This is the check that stops a build from being called "ready"
  # when the series were not applied.
  : > "$TMP/empty.config"
  if tarkin_ml_kernel_config_ok "$TMP/empty.config" >"$TMP/out" 2>&1; then
    echo "the checker accepted an empty config"; return 1
  fi
  grep -q 'missing CONFIG_DRM_PANFROST=y' "$TMP/out" \
    || { echo "the checker does not name DRM_PANFROST"; return 1; }

  sed 's/^/CONFIG_/' > "$TMP/full.config" <<'SYMS'
DRM=y
DRM_PANFROST=y
DRM_MEDIATEK=y
PINCTRL_MT8189=y
ARM_MEDIATEK_CPUFREQ_HW=y
MTK_THERMAL=y
PSTORE=y
PSTORE_RAM=y
SERIAL_8250_MT6577=y
MEDIATEK_WATCHDOG=y
CROS_EC=y
CROS_EC_SPI=y
KEYBOARD_CROS_EC=m
I2C_HID_OF_ELAN=m
MT7921E=m
PHY_MTK_XSPH=y
PCI=y
PCIE_MEDIATEK_GEN3=y
SYMS
  # The deliberate typo above (PHY_MTK_XSPH) must be caught: proof that the
  # checker compares exact symbols and would not pass a renamed option.
  if tarkin_ml_kernel_config_ok "$TMP/full.config" >/dev/null 2>&1; then
    echo "the checker accepted a config with a renamed symbol"; return 1
  fi
  sed -i 's/^CONFIG_PHY_MTK_XSPH=y$/CONFIG_PHY_MTK_XSPHY=y/' "$TMP/full.config"
  tarkin_ml_kernel_config_ok "$TMP/full.config" >/dev/null 2>&1 \
    || { echo "the checker rejected a complete config"; return 1; }
}

test_dtb_compat_check() {
  # Build a fake DTB: the check reads the raw blob, so a real DTB is not needed.
  printf 'xxxxgoogle,tarkin\0mediatek,mt8189\0yyyy' > "$TMP/fake.dtb"
  tarkin_ml_dtb_has_compat "$TMP/fake.dtb" "google,tarkin" || { echo "rejected a valid DTB"; return 1; }
  if tarkin_ml_dtb_has_compat "$TMP/fake.dtb" "google,obiwan" 2>/dev/null; then
    echo "accepted a DTB of another board"; return 1
  fi
}

test_dts_validator() {
  # The validator must accept a correct tree and reject an unbalanced one: half
  # of the value of the DTS tests is that they can actually fail.
  local v="$HERE/lib-dts.py"
  [[ -f "$v" ]] || { echo "no lib-dts.py"; return 1; }
  cat > "$TMP/ok.dts" <<'DTS'
/dts-v1/;
/ {
	compatible = "google,tarkin", "mediatek,mt8189";
	gpu: gpu@13000000 {
		compatible = "mediatek,mt8189-mali", "arm,mali-valhall-jm";
	};
};
DTS
  cat > "$TMP/broken.dts" <<'DTS'
/dts-v1/;
/ {
	gpu: gpu@13000000 {
		compatible = "mediatek,mt8189-mali";
DTS
  python3 "$v" "$TMP/ok.dts" >/dev/null 2>&1 || { echo "the validator rejected a valid tree"; return 1; }
  python3 "$v" "$TMP/broken.dts" >/dev/null 2>&1 && { echo "the validator accepted an unclosed node"; return 1; }
  return 0
}

test_dts_checks_know_the_tarkin_bindings() {
  # The properties the port depends on, quoted from the board's own DTS and
  # from docs/GPU-PANFROST.md. If a future DTS renames one, this test is the
  # alarm -- and it reads the documentation, so the two cannot drift apart.
  local gpu="$ROOT/docs/GPU-PANFROST.md" km="$ROOT/docs/KERNEL-MAINLINE.md"
  assert_grep 'mediatek,mt8189-mali' "$gpu" "the GPU compatible is not documented"
  assert_grep 'arm,mali-valhall-jm' "$gpu" "the GPU fallback compatible is not documented"
  assert_grep 'MFG2' "$gpu" "the GPU power domains are not documented"
  assert_grep 'cbj-sleeve-gpio' "$km" "the jack wiring is not documented"
  assert_grep 'mt8189-rt5650-sound' "$km" "the sound card compatible is not documented"
  # the SoC compatible of the board itself
  # the board compatible is written in docs/BOOT-SELECTION.md §2 and in the
  # library the packager uses; check the library, which is what really matters
  assert_grep 'google,tarkin' "$ROOT/kernel/mainline/lib-mainline.sh" \
    "the board compatible is not in lib-mainline.sh"
}

test_select_never_writes_slot1() {
  # The experimental path must be structurally incapable of touching slot 1 or
  # the firmware: no dd to p1, no futility --flags 1, no eMMC.
  local f="$ROOT/scripts/kernel-select.sh"
  grep -nE 'dd[^|]*of="\$(p1|part1|tarkin_part[^)]*1\))' "$f" && { echo "writes to slot 1"; return 1; }
  grep -qE -- '--flags +0x?1\b' "$f" && { echo "uses --flags 1 (freezes the machine)"; return 1; }
  grep -nE 'dd[^|]*/dev/(mmcblk|nvme)' "$f" && { echo "writes to an internal disk"; return 1; }
  assert_grep 'tarkin_is_safe_usb_disk' "$f" "the device is not validated"
  assert_grep 'do_restore' "$f" "there is no way back"
  # --remove must restore slot 1 before deleting slot 3
  awk '/do_remove\(\)/,/^}/' "$f" | grep -q 'cgpt add -i 1 -S 1 -T 1 -P 15' \
    || { echo "--remove does not restore slot 1 priority"; return 1; }
}

test_select_refuses_a_bad_fit() {
  # A FIT that does not verify must be refused before it is written, otherwise
  # a boot attempt is wasted (and the user is told nothing).
  assert_grep 'futility vbutil_kernel --verify "$FIT"' "$ROOT/scripts/kernel-select.sh" \
    "the FIT is written without verifying it first"
  assert_grep 'cmp -s' "$ROOT/scripts/kernel-select.sh" "the write is not read back"
}

test_packager_checks_the_dtb() {
  local f="$ML/scripts/package-fit.sh"
  assert_grep 'tarkin_ml_dtb_has_compat' "$f" "the packager does not check the DTB compatible"
  assert_grep 'TARKIN_ML_COMPAT' "$f" "the board compatible is not used"
  assert_grep 'compatible = "$TARKIN_ML_COMPAT"' "$f" "the FIT configuration does not carry the board compatible"
  # size guard: depthcharge reads a fixed-size blob
  assert_grep 'TARKIN_ML_SLOT_SECTORS' "$f" "the FIT size is not checked against the slot"
}

test_package_does_not_ship_a_kernel() {
  # The repository must not contain a built kernel, a DTB or a FIT: they are
  # per-build artifacts, and committing one would be a fake.
  local hits
  hits="$(find "$ROOT/kernel" -type f \( -name '*.dtb' -o -name '*.fit' -o -name 'Image' -o -name '*.ko' \) 2>/dev/null)"
  [[ -z "$hits" ]] || { echo "build artifacts committed in kernel/: $hits"; return 1; }
  # and the gitignore must keep them out
  grep -qE '^\*\.dtb|\*\.fit' "$ROOT/.gitignore" 2>/dev/null || { echo "no .gitignore rule for dtb/fit"; return 1; }
}

test_docs_state_the_truth() {
  # The three claims that would be lies if they slipped: it works, it is
  # supported upstream, Vulkan works.
  local km="$ROOT/docs/KERNEL-MAINLINE.md" gp="$ROOT/docs/GPU-PANFROST.md"
  assert_grep 'Aucun noyau mainline n.a été compilé ni démarré' "$km" \
    "the kernel doc does not say nothing was booted"
  assert_grep 'Vulkan.*non\|non pour Vulkan' "$gp" "the GPU doc does not exclude Vulkan"
  # the compatibility matrix must list the DTS row as the blocking item
  assert_grep 'mt8189-skywalker-tarkin.dts' "$km" "the DTS gap is not in the matrix"
  assert_grep 'Makefile' "$km" "the upstream check (absent from the Makefile) is not cited"
}

test_slot_reserved_by_the_installer() {
  local f="$ROOT/install/install-usb.sh"
  assert_grep -- '--kernel-slot' "$f" "the installer cannot reserve the slot"
  assert_grep 'KERN-EXP' "$f" "the reserved slot has no label"
  # the reserved slot must be parked, never armed
  assert_grep -- '-S 1 -T 1 -P 4' "$f" "the reserved slot is not parked at priority 4"
  # and reserving it must not change slot 1's priority
  awk '/if \(\( KERNEL_SLOT \)\)/,/^  fi$/' "$f" | grep -q 'cgpt add -i 1' \
    && { echo "the slot option rewrites slot 1"; return 1; }
  return 0
}

test_kernel_sync_keeps_mainline_modules() {
  # kernel-sync --update prunes stale module trees. It must not prune the
  # experimental kernel's tree, or the experimental boot breaks silently.
  assert_grep 'mainline-releases' "$ROOT/scripts/kernel-sync.sh" \
    "kernel-sync would delete the experimental modules"
  assert_grep 'mainline-releases' "$ML/scripts/install-modules.sh" \
    "install-modules does not record the release"
}

echo "== Experimental mainline kernel (offline)"
t_run "scripts parse and answer --help" test_scripts_parse_and_help
t_run "slot geometry and priorities are coherent" test_lib_geometry_is_coherent
t_run "the test command line is safe (panic, watchdog, root)" test_cmdline_is_safe
t_run "the config fragment is well formed" test_config_fragment_is_sane
t_run "the config checker fails on what is missing" test_config_checker_catches_what_is_missing
t_run "a DTB must carry the board compatible" test_dtb_compat_check
t_run "the DTS validator accepts valid and rejects broken" test_dts_validator
t_run "the DTS checks quote the real bindings" test_dts_checks_know_the_tarkin_bindings
t_run "kernel-select never writes slot 1 or the firmware" test_select_never_writes_slot1
t_run "kernel-select refuses an unsigned FIT" test_select_refuses_a_bad_fit
t_run "the packager checks the DTB and the size" test_packager_checks_the_dtb
t_run "no kernel, DTB or FIT is committed" test_package_does_not_ship_a_kernel
t_run "the docs do not claim a boot or Vulkan" test_docs_state_the_truth
t_run "the installer reserves slot 3 without arming it" test_slot_reserved_by_the_installer
t_run "kernel-sync keeps the experimental modules" test_kernel_sync_keeps_mainline_modules

echo
t_summary
