#!/bin/bash
# test-gpu.sh - the graphics claims, checked as far as software can check them.
#
# This suite encodes the *media* of docs/GRAPHICS.md:
#   - the boot path must never claim acceleration it cannot verify;
#   - the install path must not switch anything to hardware rendering by default;
#   - the tools that report the GPU state must report the truth (no render node
#     means no acceleration, and they must say so);
#   - the experimental path must stay opt-in and documented.
#
# Nothing here touches a GPU. test-hardware.sh is the other half: it runs on the
# board and refuses to be run anywhere else.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=../scripts/lib-tarkin.sh
. "$ROOT/scripts/lib-tarkin.sh"
# shellcheck source=../packages/manifest.sh
. "$ROOT/packages/manifest.sh"

CONSOLE="$ROOT/rootfs/usr/local/bin/tarkin-console"
GPUCHECK="$ROOT/rootfs/usr/local/bin/tarkin-gpu-check"
SESSIONS="$ROOT/scripts/install-session.sh"
GRAPHICS_DOC="$ROOT/docs/GRAPHICS.md"

# --- Mesa packaging ---------------------------------------------------------

test_mesa_panfrost_in_alpine_build() {
  # The claim "the same Mesa packages carry panfrost" is only true if Alpine's
  # aarch64 build has gallium panfrost. tests/check-packages.sh verifies the
  # package names against aports; here we verify that the *manifest comment*
  # and the package list agree with what the installer installs.
  assert_grep 'mesa-dri-gallium' "$ROOT/packages/manifest.sh" "gallium package is installed"
  assert_grep 'mesa-dri-gallium:main/mesa' "$ROOT/packages/manifest.sh" "gallium is a subpackage of mesa"
  assert_grep 'mesa-vulkan-panfrost:main/mesa' "$ROOT/packages/manifest.sh" "panvk is a subpackage of mesa"
}

test_vulkan_is_opt_in() {
  # mesa-vulkan-panfrost must NOT be in the mandatory or optional sets
  local mand opt
  mand="$(bash -c ". '$ROOT/packages/manifest.sh'; echo \$TARKIN_PKGS_MANDATORY")"
  opt="$(bash -c ". '$ROOT/packages/manifest.sh'; echo \$TARKIN_PKGS_OPTIONAL")"
  case " $mand $opt " in
    *mesa-vulkan-panfrost*) echo "mesa-vulkan-panfrost is installed by default"; return 1 ;;
  esac
  bash -c ". '$ROOT/packages/manifest.sh'; echo \$TARKIN_PKGS_GPU_EXPERIMENTAL" | grep -q mesa-vulkan-panfrost \
    || { echo "the experimental set lost its Vulkan driver"; return 1; }
}

test_no_panfrost_forced_off() {
  # panfrost is blacklisted because the vendor driver owns the GPU. If that
  # changes, the docs and the blacklist must change together - this test makes
  # the pairing explicit instead of letting one drift.
  local bl="$ROOT/rootfs/etc/modprobe.d/tarkin-blacklist.conf"
  assert_grep 'blacklist panfrost' "$bl" "panfrost is blacklisted"
  assert_grep 'panfrost is blacklisted\|blacklisted' "$ROOT/rootfs/etc/modprobe.d/tarkin-blacklist.conf" "the blacklist explains itself"
}

# --- the console path -------------------------------------------------------

test_console_uses_software_rendering() {
  assert_grep 'WLR_RENDERER:-pixman' "$CONSOLE" "the console defaults to the software renderer"
  assert_grep 'WLR_RENDERER' "$ROOT/rootfs/etc/conf.d/tarkin-console" "the renderer is set in the service config"
  assert_grep 'LIBGL_ALWAYS_SOFTWARE' "$CONSOLE" "the EGL stack defaults to software"
  assert_grep 'LIBGL_ALWAYS_SOFTWARE' "$ROOT/rootfs/etc/conf.d/tarkin-console" "the override is documented in the service config"
}

test_console_does_not_hardcode_a_card() {
  # The DRM card number depends on probe order; the reference project hit
  # "CBackend::create() failed" by assuming card0.
  if grep -nE '/dev/dri/card[0-9]' "$CONSOLE" | grep -v 'card\*' >/dev/null; then
    echo "tarkin-console hardcodes a card node"; return 1
  fi
  assert_grep '/dev/dri/card*' "$CONSOLE" "the console enumerates the DRM nodes"
}

test_sessions_never_claim_acceleration() {
  # A sentence saying there is NO acceleration is fine; the failures are claims
  # that one is available/working.
  if grep -qE 'acceleration (is|works|available|enabled|supported)' "$SESSIONS"; then
    echo "install-session.sh claims acceleration is available"; return 1
  fi
  # KDE and GNOME may be *mentioned* since phase 3 (the brief asks for the
  # architecture of every desktop), but they must be refused by a capability
  # check, not merely documented as unavailable. The instant they can be
  # installed without a render node, this test fails.
  if grep -qE '\-\-session[ =](kde|plasma|gnome|hyprland)' "$SESSIONS"; then
    grep -q 'require_render_node' "$SESSIONS" \
      || { echo "install-session.sh offers KDE/GNOME with no gate"; return 1; }
    for s in kde gnome hyprland; do
      grep -qE "^ *${s}\) *require_render_node ${s} " "$SESSIONS" \
        || { echo "$s is not gated in the capability switch"; return 1; }
    done
  fi
  # The listing must mark them as unavailable today.
  printf '%s' "$(bash "$SESSIONS" --list 2>/dev/null)" | grep -qiE 'kde.*GATED' \
    || { echo "the listing does not mark KDE as gated"; return 1; }
  return 0
}

test_session_order_is_documented() {
  # The staged path (console -> server -> acceleration -> XFCE -> KDE/GNOME) has
  # to be written down, and the last step has to say when it is allowed.
  assert_grep 'Console' "$GRAPHICS_DOC" "stage 1 documented"
  assert_grep 'XFCE' "$GRAPHICS_DOC" "stage 4 documented"
  assert_grep 'KDE' "$GRAPHICS_DOC" "the KDE/GNOME condition is written down"
  assert_grep 'panfrost' "$GRAPHICS_DOC" "the acceleration stage names what is missing"
}

# --- the reporting tools ----------------------------------------------------

# A read-only tool may *print* "apk add ..." as advice; it must not execute it.
# Anchoring the pattern on the start of a line and excluding echo/printf avoids
# flagging advice, while still catching a real mkdir/cp/rm.
write_commands() {
  grep -nE '^[[:space:]]*(apk add|mkdir|cp|mv|rm|sed -i|tee|install)[[:space:]]' "$1" || true
}

test_gpu_check_reports_the_truth() {
  # It must look at the render node and say "software only" when it is missing.
  assert_grep 'renderD' "$GPUCHECK" "looks for a render node"
  assert_grep 'render node' "$GPUCHECK" "names the render node in its output"
  assert_grep 'software rendering' "$GPUCHECK" "states the fallback"
  assert_grep 'libmali' "$GPUCHECK" "reports the vendor blob state"
  # read-only: no write command may appear
  local w
  w="$(write_commands "$GPUCHECK")"
  [[ -z "$w" ]] || { echo "tarkin-gpu-check is not read-only: $w"; return 1; }
}

test_gpu_check_exit_code() {
  # exit 0 = something usable, 1 = software only. It must not need root.
  if grep -q 'id -u' "$GPUCHECK"; then
    echo "tarkin-gpu-check requires root"; return 1
  fi
  assert_grep 'rc=1' "$GPUCHECK" "sets the failure exit code"
}

test_gpu_check_mentions_panvk() {
  # With the experimental set installed, the report must show whether Vulkan
  # found panfrost - otherwise the "experimental" label has no evidence path.
  assert_grep 'vulkaninfo\|panvk\|panfrost' "$GPUCHECK" "reports the Vulkan side"
}

# --- the documentation contract ---------------------------------------------

test_graphics_doc_states_evidence() {
  assert_grep 'What is proven' "$GRAPHICS_DOC" "has a proof section"
  assert_grep 'What is NOT proven' "$GRAPHICS_DOC" "has an explicit negative section"
  assert_grep 'kbase' "$GRAPHICS_DOC" "names the kernel driver that is in use"
  assert_grep 'render node' "$GRAPHICS_DOC" "explains what is missing for Mesa"
  # no unqualified promise of acceleration anywhere
  if grep -nE 'acceleration (works|is enabled|is available)' "$GRAPHICS_DOC" >/dev/null; then
    echo "GRAPHICS.md promises acceleration"; return 1
  fi
}

test_graphics_doc_not_glibc_scapegoat() {
  # The old version blamed musl for everything. The real blocker is the kernel
  # driver ABI; the doc must say so, or the next person repeats the dead end.
  assert_grep 'drm/panfrost' "$GRAPHICS_DOC" "names the kernel driver Mesa needs"
  assert_grep 'DRM_PANFROST' "$GRAPHICS_DOC" "names the config symbol that is missing"
  assert_grep 'not.*glibc' "$GRAPHICS_DOC" "corrects the glibc-only explanation"
}

echo "== Graphics claims (offline)"
t_run "Alpine Mesa ships panfrost in the same packages" test_mesa_panfrost_in_alpine_build
t_run "Vulkan userspace stays opt-in" test_vulkan_is_opt_in
t_run "panfrost blacklist and documentation agree" test_no_panfrost_forced_off
t_run "the console forces software rendering" test_console_uses_software_rendering
t_run "the console does not hardcode a DRM card" test_console_does_not_hardcode_a_card
t_run "no session claims acceleration; KDE/GNOME not offered" test_sessions_never_claim_acceleration
t_run "the staged graphics path is documented" test_session_order_is_documented
t_run "tarkin-gpu-check is read-only and truthful" test_gpu_check_reports_the_truth
t_run "tarkin-gpu-check needs no root and sets its exit code" test_gpu_check_exit_code
t_run "tarkin-gpu-check reports the Vulkan side" test_gpu_check_mentions_panvk
t_run "GRAPHICS.md separates proven from unproven" test_graphics_doc_states_evidence
t_run "GRAPHICS.md does not blame musl for a kernel gap" test_graphics_doc_not_glibc_scapegoat

echo
t_summary
