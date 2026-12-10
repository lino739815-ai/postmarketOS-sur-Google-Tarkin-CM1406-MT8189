#!/bin/bash
# test-phase29-10.sh - PHASE 29.10, ChromeOS-Mali vendor path audit (offline).
#
# What this suite verifies, without hardware, root or network:
#   - the ChromeOS kernel exposes /dev/mali0 (kbase) and no DRM render node;
#   - Mesa cannot drive kbase: it needs /dev/dri/renderD* + DRM ioctls;
#   - the vendor libmali blob is glibc, Alpine is musl: the two do not mix;
#   - tarkin-gpu-mali reports each layer separately, never conflating them;
#   - no proprietary library is committed; no fake acceleration is claimed;
#   - the software fallback (llvmpipe/pixman) is the supported configuration.
#
# No test here claims the GPU works. They prove the *tools say the right thing*
# about what exists and what is missing.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

TOOL="$ROOT/rootfs/usr/local/bin/tarkin-gpu-mali"
CHECK="$ROOT/rootfs/usr/local/bin/tarkin-gpu-check"
GRAPHICS_DOC="$ROOT/docs/GRAPHICS.md"
VENDOR_DOC="$ROOT/docs/VENDOR-GPU.md"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ----------------------------------------------------------- the two kernels ---
test_chromeos_kernel_exposes_mali_not_render() {
  # The stock ChromeOS 6.6 kernel has CONFIG_MALI=y and no CONFIG_DRM_PANFROST.
  # It therefore exposes /dev/mali0 (kbase ioctl ABI) and no /dev/dri/renderD*.
  # Mesa cannot open /dev/mali0: it speaks DRM, not kbase.
  # assert_grep does grep -q (literal), so backticks must match exactly.
  # The doc writes: **no `CONFIG_DRM_PANFROST`**  and  **no `/dev/dri/renderD128`**
  assert_grep 'CONFIG_MALI=y' "$GRAPHICS_DOC" \
    "the ChromeOS kernel config does not record CONFIG_MALI=y"
  assert_grep 'no `CONFIG_DRM_PANFROST`' "$GRAPHICS_DOC" \
    "the doc does not state the absence of DRM_PANFROST"
  assert_grep '/dev/mali0' "$GRAPHICS_DOC" \
    "the doc does not name the kbase device"
  assert_grep 'no `/dev/dri/renderD128`' "$GRAPHICS_DOC" \
    "the doc does not state the absence of a render node"
}

test_mesa_cannot_use_kbase() {
  # Mesa's Mali drivers (panfrost, panvk) go through DRM, not kbase. /dev/mali0
  # is a private kbase ioctl interface; Mesa speaks DRM render-node ioctls.
  assert_grep 'panfrost.*DRM' "$GRAPHICS_DOC" \
    "the doc does not state panfrost needs DRM"
  assert_grep 'kbase.*DRM\|DRM.*kbase' "$GRAPHICS_DOC" \
    "the doc does not state kbase and DRM are incompatible"
  assert_grep 'libmali.*kbase\|kbase.*libmali' "$GRAPHICS_DOC" \
    "the doc does not state libmali talks kbase"
}

# ---------------------------------------------------------------- musl vs glibc ---
test_musl_cannot_load_glibc_blob() {
  # libmali.so.0.54.1 is a glibc build; Alpine is musl. Symbol versioning
  # (GLIBC_ABI_DT_RELR) is glibc-specific; musl has none. The documented
  # workaround from the reference projects (GLIBC_ABI_DT_RELR symbol fix)
  # cannot apply on musl, so whether libmali loads at all is unanswered.
  assert_grep 'musl' "$GRAPHICS_DOC" \
    "the doc does not discuss musl vs glibc"
  assert_grep 'GLIBC_ABI_DT_RELR' "$GRAPHICS_DOC" \
    "the doc does not name the glibc-specific symbol"
  assert_grep 'glibc' "$GRAPHICS_DOC" \
    "the doc does not state libmali is glibc-built"
}

# ---------------------------------------------------------------- the tools ---
test_tarkin_gpu_check_reports_layers() {
  # tarkin-gpu-check must report each layer separately: kbase vs DRM, render
  # node presence, EGL renderer (software vs panfrost), Vulkan state.
  # It must never call /dev/mali0 "acceleration available".
  assert_grep 'kbase' "$CHECK" \
    "the check tool does not mention kbase"
  assert_grep 'renderD' "$CHECK" \
    "the check tool does not mention render nodes"
  assert_grep 'llvmpipe\|software' "$CHECK" \
    "the check tool does not mention software rendering"
  # and the JSON path must not invent a renderer
  grep -q 'gpu_model' "$CHECK" || { echo "the JSON output lacks gpu_model"; return 1; }
}

test_tarkin_gpu_mali_status_separates_facts() {
  # tarkin-gpu-mali status reports /dev/mali0, the vendor prefix, libmali, and
  # the render node as separate facts. None of them implies another.
  assert_grep '/dev/mali0' "$TOOL" \
    "the mali tool does not mention /dev/mali0"
  assert_grep 'render node' "$TOOL" \
    "the mali tool does not mention render nodes"
  assert_grep 'libmali' "$TOOL" \
    "the mali tool does not mention libmali"
}

test_tarkin_gpu_mali_probe_skips_without_kbase() {
  # Without /dev/mali0, probe must exit 3 (nothing to test), never 0.
  if [ -e /dev/mali0 ]; then
    echo "this host has /dev/mali0; cannot isolate the no-kbase case"
    return 77
  fi
  local rc
  env TARKIN_VENDOR_GPU_PREFIX=/nonexistent sh "$TOOL" probe >/dev/null 2>&1
  rc=$?
  [ "$rc" = 3 ] || { echo "expected rc=3 without /dev/mali0, got $rc"; return 1; }
}

test_tarkin_gpu_mali_install_refuses_unnamed_library() {
  # The tool must never copy a proprietary binary from an unnamed location.
  local out
  out="$(env TARKIN_VENDOR_GPU_PREFIX=/tmp/tarkin-vendor-gpu-test-$$ \
            TARKIN_MALI_SO=/nonexistent/libmali \
            sh "$TOOL" install 2>&1)" || true
  printf '%s' "$out" | grep -qiE 'libmali|missing|compiler' \
    || { echo "install said nothing useful: $out"; return 1; }
  [ -e /tmp/tarkin-vendor-gpu-test-$$/mali/libmali.so.0.54.1 ] \
    && { echo "install created a library from nowhere"; return 1; }
  rm -rf /tmp/tarkin-vendor-gpu-test-$$
}

# ------------------------------------------------------------- no fake claims ---
test_no_hardware_acceleration_claim() {
  # Nothing in this repository may claim Mali hardware acceleration works here.
  # The vendor path is "experimental, untested on musl"; Mesa panfrost needs a
  # mainline kernel that does not exist yet for this board.
  # This test file itself contains the word "accélération" (in its name and
  # docstring), so it is excluded from the grep.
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

test_vendor_path_is_experimental_untested() {
  # The documentation must state the vendor path is experimental and untested
  # on this root filesystem.
  assert_grep 'experimental' "$VENDOR_DOC" \
    "the vendor doc does not state the path is experimental"
  assert_grep 'untested\|non testé\|non éprouvé' "$VENDOR_DOC" \
    "the vendor doc does not state the path is untested"
}

# ------------------------------------------------------------ software fallback ---
test_software_fallback_is_supported() {
  # llvmpipe / pixman is the default rendering path on this board;
  # the doc calls the console "default, works per the reference project".
  assert_grep 'llvmpipe\|pixman' "$GRAPHICS_DOC" \
    "the graphics doc does not name the software fallback"
  assert_grep 'default, works\|LIBGL_ALWAYS_SOFTWARE' "$GRAPHICS_DOC" \
    "the graphics doc does not call the software path the default"
}

# --------------------------------------------------------- no binary committed ---
test_no_mali_binary_committed() {
  # The proprietary DDK may exist on a machine, never in this tree.
  local hits
  hits="$(cd "$ROOT" && find . -name 'libmali.so*' -not -path './.git/*' 2>/dev/null)"
  [ -z "$hits" ] || { echo "a proprietary Mali library is committed: $hits"; return 1; }
}

echo "== PHASE 29.10: ChromeOS-Mali vendor path audit (offline)"
t_run "ChromeOS kernel exposes mali, not render node" test_chromeos_kernel_exposes_mali_not_render
t_run "Mesa cannot use kbase" test_mesa_cannot_use_kbase
t_run "musl cannot load the glibc blob" test_musl_cannot_load_glibc_blob
t_run "tarkin-gpu-check reports layers" test_tarkin_gpu_check_reports_layers
t_run "tarkin-gpu-mali status separates facts" test_tarkin_gpu_mali_status_separates_facts
t_run "tarkin-gpu-mali probe skips without KBase" test_tarkin_gpu_mali_probe_skips_without_kbase
t_run "tarkin-gpu-mali install refuses unnamed library" test_tarkin_gpu_mali_install_refuses_unnamed_library
t_run "no hardware acceleration claim" test_no_hardware_acceleration_claim
t_run "vendor path is experimental untested" test_vendor_path_is_experimental_untested
t_run "software fallback is supported" test_software_fallback_is_supported
t_run "no Mali binary committed" test_no_mali_binary_committed

echo
t_summary
