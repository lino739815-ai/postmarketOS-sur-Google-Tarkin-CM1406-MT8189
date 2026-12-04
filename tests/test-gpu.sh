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

test_gpu_check_distinguishes_egl_renderers() {
  # The tool used to stop at "mesa libEGL: installed", which says a package is
  # present and nothing about whether a renderer initialises. Phase 15 added the
  # EGL layer; this test pins its two verdicts so they cannot silently merge.
  local t tgt rc=0
  t="$(mktemp -d)"
  tgt="$ROOT/rootfs/usr/local/bin/tarkin-gpu-check"
  printf '#!/bin/sh\necho "  Renderer: llvmpipe (LLVM 19.1.0, 128 bits)"\necho "  Vendor: Mesa"\n' > "$t/eglinfo"
  chmod +x "$t/eglinfo"
  out="$(PATH="$t:$PATH" sh "$tgt" 2>&1)"
  printf '%s\n' "$out" | grep -q 'a SOFTWARE renderer' \
    || { echo "llvmpipe was not identified as software"; rc=1; }
  printf '#!/bin/sh\necho "  Renderer: Mali-G57 (Panfrost)"\n' > "$t/eglinfo"
  out="$(PATH="$t:$PATH" sh "$tgt" 2>&1)"
  printf '%s\n' "$out" | grep -q 'PANFROST renderer initialised' \
    || { echo "media a panfrost renderer was not recognised"; rc=1; }
  # and a panfrost renderer must still be qualified: a renderer is not a render
  printf '%s\n' "$out" | grep -q 'confirm with a render' \
    || { echo "a panfrost renderer was reported without asking for proof of rendering"; rc=1; }
  rm -rf "$t"
  return $rc
}

test_gpu_acceleration_page_keeps_the_layers_apart() {
  # The page's whole value is that it refuses to merge seven conditions into
  # one verdict. These assertions are the parts that would quietly rot.
  local doc="$ROOT/docs/GPU-ACCELERATION.md" flat
  [[ -f "$doc" ]] || { echo "docs/GPU-ACCELERATION.md is missing"; return 1; }
  # Prose wraps, so match against one flat line. Asserting on line-wrapped text
  # is how a test starts passing or failing on a re-flow rather than on content.
  flat="$(tr -s '[:space:]' ' ' < "$doc")"
  printf '%s' "$flat" | grep -q 'Status: not available' \
    || { echo "the page does not open with its real status"; return 1; }
  # a G57 is Valhall JM: panfrost only, never panthor
  printf '%s' "$flat" | grep -qi 'cannot be driven by panthor' \
    || { echo "the page does not rule out panthor for a G57"; return 1; }
  # the musl claim must stay settled in the same direction as GRAPHICS.md
  printf '%s' "$flat" | grep -qi 'not the cause\|not the blocker' \
    || { echo "the page lost the 'musl is not the blocker' statement"; return 1; }
  # no unqualified promise of acceleration
  printf '%s' "$flat" | grep -inE 'acceleration (is|will be) (available|working|enabled)' \
    && { echo "the page promises acceleration"; return 1; }
  return 0
}

test_gpu_node_satisfies_the_panfrost_contract() {
  # This is the DTS half of "can a render node exist". panfrost's
  # mediatek_mt8370_data asks for exactly: one supply called "mali", two power
  # domains called "core0"/"core1", and AArch64-only page tables. If our node
  # does not match those names the driver either fails to probe or silently
  # binds the wrong domains -- and the symptom is "no render node", which is
  # indistinguishable from "panfrost is not in the kernel".
  #
  # No dtc here, so this checks the contract by text. That is weaker than
  # compiling, and the comment says so rather than pretending.
  local dts="$ROOT/kernel/mainline/dts/mt8189-tarkin.dts"
  [[ -f "$dts" ]] || { echo "the board DTS is missing"; return 1; }
  local node
  node="$(awk '/gpu: gpu@13000000/,/^\t};/' "$dts")"
  [[ -n "$node" ]] || { echo "no gpu@13000000 node in the board DTS"; return 1; }
  printf '%s\n' "$node" | grep -q 'mediatek,mt8189-mali' \
    || { echo "the node does not carry our compatible"; return 1; }
  printf '%s\n' "$node" | grep -q 'arm,mali-valhall-jm' \
    || { echo "the node does not fall back to the generic valhall-jm compatible"; return 1; }
  # supply name must be "mali": mt8370_data uses default_supplies = {"mali"}
  printf '%s\n' "$node" | grep -q 'mali-supply' \
    || { echo "no mali-supply: panfrost asks for a supply called \"mali\""; return 1; }
  # two power domains, named core0/core1: mt8370_data has num_pm_domains = 2
  printf '%s\n' "$node" | grep -q 'power-domain-names = "core0", "core1"' \
    || { echo "the power domains are not named core0/core1, which panfrost matches by name"; return 1; }
  # interrupt-names order is the firmware's, and a swap makes the GPU hang
  printf '%s\n' "$node" | grep -q 'interrupt-names = "job", "mmu", "gpu"' \
    || { echo "interrupt-names are not job,mmu,gpu"; return 1; }
  # and the clock must come from mfgcfg, whose driver needs runtime PM
  printf '%s\n' "$node" | grep -q 'CLK_MFG_BG3D' \
    || { echo "the GPU clock is not the BG3D gate"; return 1; }
  return 0
}

test_render_node_and_egl_are_separate_layers() {
  # The tool must not let "EGL initialised" stand in for "a render node exists".
  # Fixture: a system with no /dev/dri at all but a working software EGL.
  local t tgt out
  t="$(mktemp -d)"
  tgt="$ROOT/rootfs/usr/local/bin/tarkin-gpu-check"
  printf '#!/bin/sh\necho "  Renderer: llvmpipe"\n' > "$t/eglinfo"
  chmod +x "$t/eglinfo"
  out="$(PATH="$t:$PATH" sh "$tgt" 2>&1 || true)"
  printf '%s\n' "$out" | grep -q 'no DRM render node' \
    || { echo "the tool did not state that there is no render node"; rm -rf "$t"; return 1; }
  printf '%s\n' "$out" | grep -q 'a SOFTWARE renderer' \
    || { echo "the tool did not identify the software renderer"; rm -rf "$t"; return 1; }
  # the verdict must not be "acceleration may be possible" on this fixture
  printf '%s\n' "$out" | grep -qi 'accelerated compositor may work' \
    && { echo "the tool claimed acceleration is possible without a render node"; rm -rf "$t"; return 1; }
  rm -rf "$t"
  return 0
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
t_run "the GPU node satisfies panfrost's contract"   test_gpu_node_satisfies_the_panfrost_contract
t_run "render node and EGL are separate layers"       test_render_node_and_egl_are_separate_layers
t_run "GPU-ACCELERATION keeps the seven layers apart" test_gpu_acceleration_page_keeps_the_layers_apart
t_run "EGL software and hardware renderers differ" test_gpu_check_distinguishes_egl_renderers
t_run "GRAPHICS.md does not blame musl for a kernel gap" test_graphics_doc_not_glibc_scapegoat

echo
t_summary
