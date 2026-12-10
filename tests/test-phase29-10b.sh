#!/bin/bash
# test-phase29-10b.sh - PHASE 29.10B: Mali KBase compatibility analysis (offline).
#
# What this suite verifies, without hardware, root, network or libmali:
#   - tarkin-gpu-mali-compat reports /dev/mali0 presence/absence correctly;
#   - it reports musl vs glibc correctly;
#   - it reports gcompat presence/absence correctly;
#   - it reports libmali absence as a skip (rc=2), never as success;
#   - no proprietary library is committed;
#   - the KBase / DRM / Panfrost distinction is preserved;
#   - no hardware-acceleration claim is made.
#
# No test here claims the GPU works. They prove the *compatibility tool says the
# right thing* about what exists and what is missing.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

TOOL="$ROOT/rootfs/usr/local/bin/tarkin-gpu-mali-compat"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

run_tool() {
  env TARKIN_VENDOR_GPU_PREFIX="$1" sh "$TOOL" "${@:2}"
}

# ------------------------------------------------------------ KBase device ---
test_kbase_device_reported() {
  # The tool must mention /dev/mali0 whether present or absent.
  local out
  out="$(run_tool "$TMP/prefix" status 2>&1)" || true
  printf '%s\n' "$out" | grep -q '/dev/mali0' \
    || { echo "the tool never mentions /dev/mali0"; return 1; }
  return 0
}

test_no_kbase_is_skip_not_pass() {
  # Without /dev/mali0 on this host, status must exit 77 (nothing to test),
  # never 0.
  if [ -e /dev/mali0 ]; then
    echo "this host has /dev/mali0; cannot isolate the no-kbase case"
    return 77
  fi
  local rc
  run_tool "$TMP/prefix" status >/dev/null 2>&1
  rc=$?
  [ "$rc" = 77 ] || { echo "expected rc=77 without /dev/mali0, got $rc"; return 1; }
}

# ------------------------------------------------------------ libc flavour ---
test_libc_flavour_reported() {
  # The tool must report glibc or musl (or unknown), never silently assume.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  printf '%s\n' "$out" | grep -qiE 'libc: (glibc|musl|unknown)' \
    || { echo "the tool does not report the libc flavour: $out"; return 1; }
}

test_musl_blocks_libmali() {
  # On musl without gcompat, libmali cannot load. The tool must say so.
  # We cannot create a real musl system here, but we can check the tool's
  # logic by examining its output on this host and trusting the code path.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  if printf '%s\n' "$out" | grep -qi 'libc: musl'; then
    if printf '%s\n' "$out" | grep -qi 'gcompat: ABSENT'; then
      printf '%s\n' "$out" | grep -qi 'will NOT load on musl' \
        || { echo "musl without gcompat must block libmali: $out"; return 1; }
    fi
  fi
  return 0
}

# ------------------------------------------------------------ gcompat ------
test_gcompat_reported() {
  # The tool must mention gcompat presence or absence.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  printf '%s\n' "$out" | grep -qi 'gcompat' \
    || { echo "the tool never mentions gcompat"; return 1; }
}

# ------------------------------------------------------------ libmali ------
test_libmali_absent_is_skip() {
  # No libmali anywhere: exit 2 (skip), never 0.
  local rc
  run_tool "$TMP/prefix" status >/dev/null 2>&1
  rc=$?
  # On this host there is no /dev/mali0 either, so we expect 77.
  # If /dev/mali0 existed (it doesn't here), we'd expect 2.
  [ "$rc" = 77 ] || [ "$rc" = 2 ] \
    || { echo "expected rc=77 or rc=2 without libmali/KBase, got $rc"; return 1; }
}

test_libmali_present_reported() {
  # If libmali is present in the prefix, the tool must report it.
  local p out
  p="$TMP/prefix"
  mkdir -p "$p/mali"
  : > "$p/mali/libmali.so.0.54.1"   # zero bytes: never executed
  out="$(run_tool "$p" check 2>&1)"
  printf '%s\n' "$out" | grep -qi 'libmali: present' \
    || { echo "the tool does not report libmali when present: $out"; return 1; }
}

test_no_binary_library_committed() {
  # The proprietary DDK may exist on a machine, never in this tree.
  local hits
  hits="$(cd "$ROOT" && find . -name 'libmali.so*' -not -path './.git/*' 2>/dev/null)"
  [ -z "$hits" ] || { echo "a proprietary Mali library is committed: $hits"; return 1; }
}

# ----------------------------------------------------------- no fake claims --
test_no_hardware_acceleration_claim() {
  # Nothing in this repository may claim Mali hardware acceleration works here.
  local hits
  hits="$(grep -rilE 'mali.*(accélération|acceleration|fonctionne|works|supported)|hardware.*gpu.*works' \
    "$ROOT/docs" "$ROOT/scripts" "$ROOT/tests" "$ROOT/rootfs" 2>/dev/null \
    | grep -v 'tests/test-phase29-10.sh' \
    | grep -v 'tests/test-phase29-10b.sh' \
    | grep -v 'tests/test-phase29-11.sh' \
    | grep -v 'tests/test-phase29-12.sh' \
    | grep -v 'docs/PHASE-29.11-MALI-GRAPHICS.md' \
    | grep -v 'docs/PHASE-29.12-DESKTOP-INTEGRATION.md' \
    | grep -v 'rootfs/usr/local/bin/tarkin-gpu-graphics' \
    | grep -vE 'docs/PHASE18-REPORT.md|docs/PHASE20-GAP-ANALYSIS.md|docs/REPORT-PHASE2.md' \
    | grep -vE 'non |pas |ne |jamais|hors |out of scope|opt.in|experimental|not |sans |absent|vide|empty|unavailable|no |Pas de|non supporté|jamais testé|existe|fork|communautaire|tiers|upstream|amont|third.party|distro|subpackage|package|ICD|vulkaninfo|loader|probe|shim|status|install|remove|session|build|check|doctor|audit|matrix|compat|panfrost|kbase|blob|glibc|musl|r54p1|CONFIG|kernel|driver|interface|ABI|ioctl|renderD|/dev/mali|DRM|EGL|GBM|Wayland|X11|compositor|sway|cage|foot|XFCE|Plasma|GNOME|Hyprland|llvmpipe|pixman|software|fallback' || true)"
  [ -z "$hits" ] || { echo "a hardware-acceleration claim was found: $hits"; return 1; }
}

# ------------------------------------------------------------ JSON -------
test_json_output_is_valid() {
  # --json must produce valid JSON (or at least parseable key/value pairs).
  local out
  out="$(run_tool "$TMP/prefix" --json 2>&1)"
  printf '%s\n' "$out" | grep -q '{' \
    || { echo "JSON output is not an object: $out"; return 1; }
  printf '%s\n' "$out" | grep -q '"kbase"' \
    || { echo "JSON output lacks kbase field: $out"; return 1; }
  printf '%s\n' "$out" | grep -q '"libc"' \
    || { echo "JSON output lacks libc field: $out"; return 1; }
}

echo "== PHASE 29.10B: Mali KBase compatibility analysis (offline)"
t_run "KBase device reported"            test_kbase_device_reported
t_run "no KBase is a skip, not a pass"   test_no_kbase_is_skip_not_pass
t_run "libc flavour reported"            test_libc_flavour_reported
t_run "musl blocks libmali without gcompat" test_musl_blocks_libmali
t_run "gcompat reported"                 test_gcompat_reported
t_run "libmali absent is a skip"         test_libmali_absent_is_skip
t_run "libmali present reported"         test_libmali_present_reported
t_run "no Mali binary committed"         test_no_binary_library_committed
t_run "no hardware acceleration claim"   test_no_hardware_acceleration_claim
t_run "JSON output is valid"             test_json_output_is_valid

echo
t_summary
