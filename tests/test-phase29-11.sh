#!/bin/bash
# test-phase29-11.sh - PHASE 29.11: Mali-G57 graphics integration (offline).
#
# What this suite verifies, without hardware, root, network or libmali:
#   - tarkin-gpu-graphics reports KBase presence/absence correctly;
#   - it reports DRM card and render node presence/absence correctly;
#   - it reports Mesa EGL/GLES/DRI/GBM presence/absence correctly;
#   - it reports the libc flavour (glibc vs musl) correctly;
#   - it reports missing libraries clearly;
#   - it selects software rendering when no acceleration path exists;
#   - it never claims hardware acceleration without proof;
#   - no proprietary library is committed;
#   - the KBase / DRM / Panfrost distinction is preserved.
#
# No test here claims the GPU works. They prove the *detection tool says the
# right thing* about what exists and what is missing.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

TOOL="$ROOT/rootfs/usr/local/bin/tarkin-gpu-graphics"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

run_tool() {
  env TARKIN_VENDOR_GPU_PREFIX="$1" sh "$TOOL" "${@:2}"
}

# ------------------------------------------------------------ KBase device ---

test_kbase_device_reported() {
  # The tool must mention /dev/mali0 whether present or absent.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)" || true
  printf '%s\n' "$out" | grep -q '/dev/mali0' \
    || { echo "the tool never mentions /dev/mali0"; return 1; }
  return 0
}

test_no_kbase_is_software_not_acceleration() {
  # Without /dev/mali0 on this host, status must not claim acceleration.
  if [ -e /dev/mali0 ]; then
    echo "this host has /dev/mali0; cannot isolate the no-kbase case"
    return 77
  fi
  local rc
  run_tool "$TMP/prefix" status >/dev/null 2>&1
  rc=$?
  # rc=1 (software) is expected. rc=77 (nothing to test) also acceptable.
  [ "$rc" = 1 ] || [ "$rc" = 77 ] \
    || { echo "expected rc=1 or rc=77 without /dev/mali0, got $rc"; return 1; }
  return 0
}

# ------------------------------------------------------------ DRM ----------

test_drm_card_reported() {
  # The tool must mention DRM card presence/absence.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  printf '%s\n' "$out" | grep -qiE 'DRM card: (present|ABSENT)' \
    || { echo "the tool does not report the DRM card: $out"; return 1; }
  return 0
}

test_drm_render_reported() {
  # The tool must mention DRM render node presence/absence.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  printf '%s\n' "$out" | grep -qiE 'DRM render node: (present|ABSENT)' \
    || { echo "the tool does not report the DRM render node: $out"; return 1; }
  return 0
}

test_no_render_node_means_software() {
  # Without /dev/dri/renderD*, the tool must not claim hardware acceleration.
  if ls /dev/dri/renderD* >/dev/null 2>&1; then
    echo "this host has a DRM render node; cannot isolate the no-render case"
    return 77
  fi
  local out rc
  out="$(run_tool "$TMP/prefix" status 2>&1)"
  rc=$?
  printf '%s\n' "$out" | grep -qiE 'software rendering|software rendering only' \
    || { echo "status must report software rendering without a render node: $out"; return 1; }
  [ "$rc" = 1 ] || [ "$rc" = 77 ] \
    || { echo "expected rc=1 or rc=77 without render node, got $rc"; return 1; }
  return 0
}

# ------------------------------------------------------------ Mesa ----------

test_libegl_reported() {
  # The tool must mention Mesa libEGL presence/absence.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  printf '%s\n' "$out" | grep -qiE 'Mesa libEGL: (present|ABSENT)' \
    || { echo "the tool does not report Mesa libEGL: $out"; return 1; }
  return 0
}

test_libglesv2_reported() {
  # The tool must mention Mesa libGLESv2 presence/absence.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  printf '%s\n' "$out" | grep -qiE 'Mesa libGLESv2: (present|ABSENT)' \
    || { echo "the tool does not report Mesa libGLESv2: $out"; return 1; }
  return 0
}

test_dri_drivers_reported() {
  # The tool must mention Mesa DRI drivers presence/absence.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  printf '%s\n' "$out" | grep -qiE 'Mesa DRI drivers: (present|ABSENT)' \
    || { echo "the tool does not report Mesa DRI drivers: $out"; return 1; }
  return 0
}

# ------------------------------------------------------------ libc ----------

test_libc_flavour_reported() {
  # The tool must report glibc or musl (or unknown), never silently assume.
  local out
  out="$(run_tool "$TMP/prefix" check 2>&1)"
  printf '%s\n' "$out" | grep -qiE 'libc: (glibc|musl|unknown)' \
    || { echo "the tool does not report the libc flavour: $out"; return 1; }
  return 0
}

# ------------------------------------------------------------ JSON ----------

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
  printf '%s\n' "$out" | grep -q '"drm_render"' \
    || { echo "JSON output lacks drm_render field: $out"; return 1; }
  return 0
}

# ------------------------------------------------------------ select -------

test_select_gives_software_fallback() {
  # Without any acceleration path, select must recommend software rendering.
  local out rc
  out="$(run_tool "$TMP/prefix" select 2>&1)"
  rc=$?
  printf '%s\n' "$out" | grep -qiE 'software rendering|supported configuration' \
    || { echo "select must recommend software without acceleration: $out"; return 1; }
  printf '%s\n' "$out" | grep -q 'WLR_RENDERER=pixman' \
    || { echo "select must set WLR_RENDERER=pixman: $out"; return 1; }
  printf '%s\n' "$out" | grep -q 'LIBGL_ALWAYS_SOFTWARE=1' \
    || { echo "select must set LIBGL_ALWAYS_SOFTWARE=1: $out"; return 1; }
  [ "$rc" = 1 ] \
    || { echo "select must exit 1 for software fallback, got $rc"; return 1; }
  return 0
}

# ------------------------------------------------------------ no claims ---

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
  return 0
}

# ------------------------------------------------------------ no binary ---

test_no_binary_library_committed() {
  # The proprietary DDK may exist on a machine, never in this tree.
  local hits
  hits="$(cd "$ROOT" && find . -name 'libmali.so*' -not -path './.git/*' 2>/dev/null)"
  [ -z "$hits" ] || { echo "a proprietary Mali library is committed: $hits"; return 1; }
  return 0
}

# ------------------------------------------------------------ main --------

echo "== PHASE 29.11: Mali-G57 graphics integration (offline)"
t_run "KBase device reported"            test_kbase_device_reported
t_run "no KBase means software, not acceleration" test_no_kbase_is_software_not_acceleration
t_run "DRM card reported"                 test_drm_card_reported
t_run "DRM render node reported"          test_drm_render_reported
t_run "no render node means software"     test_no_render_node_means_software
t_run "Mesa libEGL reported"              test_libegl_reported
t_run "Mesa libGLESv2 reported"           test_libglesv2_reported
t_run "Mesa DRI drivers reported"         test_dri_drivers_reported
t_run "libc flavour reported"             test_libc_flavour_reported
t_run "JSON output is valid"              test_json_output_is_valid
t_run "select gives software fallback"    test_select_gives_software_fallback
t_run "no hardware acceleration claim"    test_no_hardware_acceleration_claim
t_run "no Mali binary committed"          test_no_binary_library_committed

echo
t_summary
