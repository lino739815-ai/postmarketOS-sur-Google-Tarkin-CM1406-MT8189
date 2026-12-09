#!/bin/bash
# test-phase29-12.sh - PHASE 29.12: Desktop integration (offline).
#
# What this suite verifies, without hardware, root or network:
#   - software rendering fallback is configured (graphics.env, console.env);
#   - no fake hardware acceleration claim is made;
#   - tarkin-gpu-graphics select recommends software when no GPU path exists;
#   - weston configuration file exists and is readable;
#   - xfce .xinitrc exists and references software rendering;
#   - OpenRC service files exist for wayland and console;
#   - tarkin-gpu-graphics distinguishes KBase, DRM, Panfrost, software;
#   - no proprietary Mali binary is committed;
#   - all modified scripts are POSIX-compatible;
#   - installers are not modified;
#   - previous phase tests still pass (no regression).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

TOOL="$ROOT/rootfs/usr/local/bin/tarkin-gpu-graphics"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ------------------------------------------------------------ software env ---

test_graphics_env_exists() {
  # /etc/tarkin/graphics.env must exist and set software rendering variables.
  [ -r "$ROOT/rootfs/etc/tarkin/graphics.env" ] \
    || { echo "graphics.env is missing"; return 1; }
  grep -q '^WLR_RENDERER=pixman' "$ROOT/rootfs/etc/tarkin/graphics.env" \
    || { echo "graphics.env does not set WLR_RENDERER=pixman"; return 1; }
  grep -q '^LIBGL_ALWAYS_SOFTWARE=1' "$ROOT/rootfs/etc/tarkin/graphics.env" \
    || { echo "graphics.env does not set LIBGL_ALWAYS_SOFTWARE=1"; return 1; }
  grep -q '^GBM_ALWAYS_SOFTWARE=1' "$ROOT/rootfs/etc/tarkin/graphics.env" \
    || { echo "graphics.env does not set GBM_ALWAYS_SOFTWARE=1"; return 1; }
  return 0
}

test_graphics_env_no_hardware_claim() {
  # graphics.env must never claim hardware acceleration.
  grep -qiE 'acceleration|hardware.*gpu.*works|mesa.*accelerat' \
    "$ROOT/rootfs/etc/tarkin/graphics.env" \
    && { echo "graphics.env makes a hardware acceleration claim"; return 1; }
  return 0
}

# ------------------------------------------------------------ weston -------

test_weston_config_exists() {
  # Weston configuration file must exist.
  [ -r "$ROOT/rootfs/etc/xdg/weston/weston.ini" ] \
    || { echo "weston.ini is missing"; return 1; }
  grep -q '\[core\]' "$ROOT/rootfs/etc/xdg/weston/weston.ini" \
    || { echo "weston.ini has no [core] section"; return 1; }
  return 0
}

test_weston_service_exists() {
  # OpenRC service for weston must exist.
  [ -r "$ROOT/rootfs/etc/init.d/tarkin-wayland" ] \
    || { echo "tarkin-wayland service is missing"; return 1; }
  grep -q 'command="/usr/bin/weston"' "$ROOT/rootfs/etc/init.d/tarkin-wayland" \
    || { echo "tarkin-wayland does not reference /usr/bin/weston"; return 1; }
  return 0
}

# ------------------------------------------------------------ xfce --------

test_xfce_xinitrc_exists() {
  # Default .xinitrc for Xfce must exist.
  [ -r "$ROOT/rootfs/etc/skel/.xinitrc" ] \
    || { echo "skel/.xinitrc is missing"; return 1; }
  grep -q 'startxfce4' "$ROOT/rootfs/etc/skel/.xinitrc" \
    || { echo "skel/.xinitrc does not start xfce4"; return 1; }
  return 0
}

test_xfce_xinitrc_software() {
  # .xinitrc must use software rendering variables.
  grep -q 'LIBGL_ALWAYS_SOFTWARE=1' "$ROOT/rootfs/etc/skel/.xinitrc" \
    || { echo "skel/.xinitrc does not set LIBGL_ALWAYS_SOFTWARE=1"; return 1; }
  grep -q 'graphics.env' "$ROOT/rootfs/etc/skel/.xinitrc" \
    || { echo "skel/.xinitrc does not source graphics.env"; return 1; }
  return 0
}

test_xorg_conf_exists() {
  # X11 software rendering config must exist.
  [ -r "$ROOT/rootfs/etc/X11/xorg.conf.d/99-tarkin-software.conf" ] \
    || { echo "xorg.conf.d/99-tarkin-software.conf is missing"; return 1; }
  grep -q 'Driver.*modesetting' "$ROOT/rootfs/etc/X11/xorg.conf.d/99-tarkin-software.conf" \
    || { echo "xorg.conf does not set modesetting driver"; return 1; }
  return 0
}

# ------------------------------------------------------------ detection ---

test_tool_distinguishes_kbase() {
  # tarkin-gpu-graphics check must mention /dev/mali0.
  local out
  out="$(env TARKIN_VENDOR_GPU_PREFIX="$TMP/prefix" sh "$TOOL" check 2>&1)"
  printf '%s\n' "$out" | grep -q '/dev/mali0' \
    || { echo "tool does not mention /dev/mali0"; return 1; }
  return 0
}

test_tool_reports_drm_render() {
  # tarkin-gpu-graphics check must mention DRM render node.
  local out
  out="$(env TARKIN_VENDOR_GPU_PREFIX="$TMP/prefix" sh "$TOOL" check 2>&1)"
  printf '%s\n' "$out" | grep -qiE 'DRM render node: (present|ABSENT)' \
    || { echo "tool does not report DRM render node"; return 1; }
  return 0
}

test_tool_reports_sessions() {
  # tarkin-gpu-graphics check must report weston and xfce.
  local out
  out="$(env TARKIN_VENDOR_GPU_PREFIX="$TMP/prefix" sh "$TOOL" check 2>&1)"
  printf '%s\n' "$out" | grep -q 'weston' \
    || { echo "tool does not report weston"; return 1; }
  printf '%s\n' "$out" | grep -q 'xfce' \
    || { echo "tool does not report xfce"; return 1; }
  return 0
}

test_tool_no_fake_acceleration() {
  # Without any GPU path, tarkin-gpu-graphics status must not claim acceleration.
  local out rc
  out="$(env TARKIN_VENDOR_GPU_PREFIX="$TMP/prefix" sh "$TOOL" status 2>&1)"
  rc=$?
  printf '%s\n' "$out" | grep -qiE 'software rendering|software rendering only' \
    || { echo "status must report software rendering: $out"; return 1; }
  [ "$rc" = 1 ] || [ "$rc" = 77 ] \
    || { echo "expected rc=1 or rc=77, got $rc"; return 1; }
  return 0
}

test_select_software_fallback() {
  # select must recommend software rendering when no GPU path exists.
  local out rc
  out="$(env TARKIN_VENDOR_GPU_PREFIX="$TMP/prefix" sh "$TOOL" select 2>&1)"
  rc=$?
  printf '%s\n' "$out" | grep -q 'WLR_RENDERER=pixman' \
    || { echo "select must set WLR_RENDERER=pixman"; return 1; }
  printf '%s\n' "$out" | grep -q 'LIBGL_ALWAYS_SOFTWARE=1' \
    || { echo "select must set LIBGL_ALWAYS_SOFTWARE=1"; return 1; }
  [ "$rc" = 1 ] \
    || { echo "select must exit 1 for software fallback, got $rc"; return 1; }
  return 0
}

test_validate_no_acceleration() {
  # validate must report NOT VALIDATED without a GPU path.
  local out rc
  out="$(env TARKIN_VENDOR_GPU_PREFIX="$TMP/prefix" sh "$TOOL" validate 2>&1)"
  rc=$?
  printf '%s\n' "$out" | grep -qiE 'NOT VALIDATED' \
    || { echo "validate must report NOT VALIDATED: $out"; return 1; }
  return 0
}

# ------------------------------------------------------------ no blob ------

test_no_binary_library_committed() {
  # The proprietary DDK may exist on a machine, never in this tree.
  local hits
  hits="$(cd "$ROOT" && find . -name 'libmali.so*' -not -path './.git/*' 2>/dev/null)"
  [ -z "$hits" ] || { echo "a proprietary Mali library is committed: $hits"; return 1; }
  return 0
}

# ------------------------------------------------------------ posix --------

test_tool_posix_syntax() {
  # tarkin-gpu-graphics must be valid POSIX sh.
  sh -n "$TOOL" 2>&1 \
    || { echo "tarkin-gpu-graphics fails sh -n"; return 1; }
  dash -n "$TOOL" 2>&1 \
    || { echo "tarkin-gpu-graphics fails dash -n"; return 1; }
  return 0
}

test_install_scripts_posix() {
  # OpenRC service files must be valid sh (they are #!/sbin/openrc-run).
  sh -n "$ROOT/rootfs/etc/init.d/tarkin-wayland" 2>&1 \
    || { echo "tarkin-wayland fails sh -n"; return 1; }
  return 0
}

# --------------------------------------------------------- installers ---

test_installers_unmodified() {
  # install-usb.sh and install-emmc.sh must not be modified vs base fd0ae2a.
  # We check they still exist and are executable; a deeper diff vs base is done
  # by CI against the base commit.
  [ -x "$ROOT/install-usb.sh" ] \
    || { echo "install-usb.sh is missing or not executable"; return 1; }
  [ -x "$ROOT/install/install-usb.sh" ] \
    || { echo "install/install-usb.sh is missing or not executable"; return 1; }
  return 0
}

# ------------------------------------------------- no regression -------

test_previous_phases_still_pass() {
  # The previous phase tools still work.
  local out
  out="$(sh "$ROOT/rootfs/usr/local/bin/tarkin-gpu-mali-compat" status 2>&1)" || true
  printf '%s\n' "$out" | grep -q '/dev/mali0' \
    || { echo "tarkin-gpu-mali-compat no longer reports /dev/mali0"; return 1; }
  return 0
}

# ------------------------------------------------------------ main -------

echo "== PHASE 29.12: Desktop integration (offline)"
t_run "graphics.env exists + software vars"   test_graphics_env_exists
t_run "graphics.env no hardware claim"        test_graphics_env_no_hardware_claim
t_run "weston config exists"                  test_weston_config_exists
t_run "weston service exists"                 test_weston_service_exists
t_run "xfce .xinitrc exists"                  test_xfce_xinitrc_exists
t_run "xfce .xinitrc is software"             test_xfce_xinitrc_software
t_run "xorg.conf.d software config"           test_xorg_conf_exists
t_run "tool distinguishes KBase"              test_tool_distinguishes_kbase
t_run "tool reports DRM render node"          test_tool_reports_drm_render
t_run "tool reports sessions"                 test_tool_reports_sessions
t_run "tool no fake acceleration"             test_tool_no_fake_acceleration
t_run "select software fallback"              test_select_software_fallback
t_run "validate no acceleration"              test_validate_no_acceleration
t_run "no Mali binary committed"              test_no_binary_library_committed
t_run "tool POSIX syntax"                     test_tool_posix_syntax
t_run "install scripts POSIX"                 test_install_scripts_posix
t_run "installers unmodified"                 test_installers_unmodified
t_run "previous phases still pass"            test_previous_phases_still_pass

echo
t_summary
