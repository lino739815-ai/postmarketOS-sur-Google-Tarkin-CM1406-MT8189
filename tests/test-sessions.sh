#!/bin/bash
# test-sessions.sh - the graphical ladder: what may be offered, when, and why.
#
# The rule this suite defends is the user's: a graphical stack is never declared
# available before its drivers are validated, and a session that cannot work is
# refused instead of installed. Everything here is checked by reading the code
# and by running the parts that need no X server, no GPU and no root.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

IS="$ROOT/scripts/install-session.sh"
# shellcheck source=../packages/manifest.sh
. "$ROOT/packages/manifest.sh"

test_sessions_are_listed_and_honest() {
  local out
  out="$(bash "$IS" --list 2>&1)" || { echo "--list failed: $out"; return 1; }
  local s
  for s in console sway xfce desk-min kde gnome hyprland; do
    [[ "$out" == *"  $s "* ]] || { echo "$s is not listed"; return 1; }
  done
  # the list must say, in the same place, that nothing is claimed accelerated
  [[ "$out" == *pixman* ]] || { echo "the list does not mention the software renderer"; return 1; }
  # the gated ones must be marked as such in the listing itself
  for s in kde gnome hyprland; do
    awk -v n="$s" '$1==n && /GATED/ {f=1} END{exit !f}' <<<"$out" \
      || { echo "$s is not marked GATED in --list"; return 1; }
  done
}

test_gate_refuses_without_a_render_node() {
  # No /dev/dri/renderD* in the test environment: every GL-only session must be
  # refused, with a reason, and the exit code must be non-zero.
  local s out rc
  for s in kde gnome hyprland; do
    out="$(bash "$IS" --session "$s" 2>&1)"; rc=$?
    # the script refuses earlier for "not a Tarkin stick" when run outside one;
    # that refusal is also correct, and this test only requires a refusal.
    (( rc != 0 )) || { echo "$s was accepted with no render node"; return 1; }
    [[ "$out" == *render* || "$out" == *tarkin* ]] \
      || { echo "$s was refused without an explanation: $out"; return 1; }
  done
}

test_gate_is_in_the_code_not_in_the_docs() {
  assert_grep 'has_render_node' "$IS" "the render-node gate is missing"
  assert_grep 'gate kde' "$IS" "kde is not gated"
  assert_grep 'gate gnome' "$IS" "gnome is not gated"
  assert_grep 'gate hyprland' "$IS" "hyprland is not gated"
  # the gate must test the node itself, not a doc or a config file
  assert_grep '/dev/dri/renderD' "$IS" "the gate does not look at /dev/dri"
}

test_minimal_desktop_is_not_gated() {
  # The cheapest session must stay available on the stock kernel: it is the
  # "start from a minimal graphical session" step of the brief.
  awk '/^  desk-min\)/,/^    ;;/' "$IS" | grep -q 'gate ' \
    && { echo "desk-min is gated but needs no GPU"; return 1; }
  awk '/^  desk-min\)/,/^    ;;/' "$IS" | grep -q 'TARKIN_PKGS_DESKTOP_MINIMAL' \
    || { echo "desk-min does not install the minimal package set"; return 1; }
  # and it must not pull a compositor
  printf '%s' "$TARKIN_PKGS_DESKTOP_MINIMAL" | grep -qE 'mutter|kwin|picom|compton' \
    && { echo "the minimal desktop pulls a compositor"; return 1; }
  return 0
}

test_no_session_is_called_accelerated() {
  # Promises are the failure mode. The script may describe, never assert.
  if grep -nE 'GPU[- ]accelerat|hardware accelerated' "$IS" | grep -vE 'nothing|never|not |no |claims|according|before' >/dev/null; then
    echo "install-session.sh claims acceleration"; return 1
  fi
  local d="$ROOT/docs/SESSIONS.md"
  # A blanket negative rule would be both brittle and meaningless; what matters
  # is that the disclaimer is present and that no session is sold as usable
  # without the GPU gate.
  assert_grep 'aucune session ne peut être accélérée' "$d" \
    "the doc does not state that no session can be accelerated today"
  assert_grep 'verrouillé' "$d" "the doc does not mark the GL-only sessions as locked"
  return 0
}

test_render_stack_packages() {
  # The Mesa packages must be the ones that exist in Alpine, and panfrost must
  # come from mesa-dri-gallium (there is no separate panfrost package).
  printf '%s' "$TARKIN_PKGS_GPU_PANFROST" | grep -qw mesa-dri-gallium \
    || { echo "mesa-dri-gallium is not installed: no panfrost"; return 1; }
  printf '%s' "$TARKIN_PKGS_GPU_PANFROST" | grep -qw mesa-utils \
    || { echo "mesa-utils (eglinfo/glxinfo) is missing: nothing can be measured"; return 1; }
  # the known Alpine traps
  printf '%s' "$TARKIN_PKGS_GPU_PANFROST" | grep -qE '\bmesa-demos\b|\beglinfo\b' \
    && { echo "a package that does not exist in Alpine is listed"; return 1; }
  return 0
}

test_session_info_tool() {
  local t="$ROOT/rootfs/usr/local/bin/tarkin-session-info"
  [[ -x "$t" ]] || { echo "tarkin-session-info is missing or not executable"; return 1; }
  sh -n "$t" || { echo "tarkin-session-info does not parse"; return 1; }
  # --json must be valid JSON even with nothing installed, because callers parse it
  local js
  js="$("$t" --json)" || { echo "--json failed"; return 1; }
  python3 -c 'import json,sys; json.loads(sys.argv[1])' "$js" \
    || { echo "--json did not produce valid JSON: $js"; return 1; }
  for k in render_node card_node kbase panfrost_dri verdict; do
    [[ "$js" == *"\"$k\""* ]] || { echo "the JSON has no $k"; return 1; }
  done
  # here, with no GPU, the verdict must be "software": the tool must not flatter
  [[ "$js" == *'"verdict":"software"'* ]] \
    || { echo "the verdict is not software on a machine with no render node: $js"; return 1; }
  # --check must fail when there is no usable renderer
  "$t" --check && { echo "--check succeeded with no render node"; return 1; }
  return 0
}

test_session_info_does_not_trust_the_dt() {
  # The whole point of the GPU chapter: a DT node is not proof. The tool must
  # read /dev and Mesa, never a device tree file.
  local t="$ROOT/rootfs/usr/local/bin/tarkin-session-info"
  grep -qE 'device-tree|/proc/device-tree' "$t" \
    && { echo "tarkin-session-info reads the device tree instead of the driver"; return 1; }
  assert_grep '/dev/dri' "$t" "the tool does not look at the render node"
  assert_grep 'eglinfo' "$t" "the tool does not ask a real client"
}

test_session_docs_exist_and_are_ordered() {
  local d="$ROOT/docs/SESSIONS.md"
  [[ -s "$d" ]] || { echo "docs/SESSIONS.md is missing"; return 1; }
  # the ladder must be stated in order, and the first rung must be the console
  # rung 0 of the table must be the console: the way back exists before any
  # way forward does.
  local first
  first="$(awk -F'|' '/^\| *[0-9]+ *\|/ {gsub(/ /,"",$2); gsub(/ /,"",$3); print $2":"$3; exit}' "$d")"
  [[ "$first" == 0:*console* ]] || { echo "the ladder does not start with the console: $first"; return 1; }
  assert_grep 'renderD128' "$d" "no measurable criterion in the sessions doc"
  assert_grep 'Panfrost' "$d" "panfrost is not mentioned as the enabler"
}

echo "== Graphical sessions (offline)"
t_run "--list shows every session and its status" test_sessions_are_listed_and_honest
t_run "GL-only sessions are refused without a render node" test_gate_refuses_without_a_render_node
t_run "the gate is enforced in code" test_gate_is_in_the_code_not_in_the_docs
t_run "the minimal desktop needs no GPU" test_minimal_desktop_is_not_gated
t_run "no session is called accelerated" test_no_session_is_called_accelerated
t_run "the Mesa package set is real" test_render_stack_packages
t_run "tarkin-session-info reports the truth" test_session_info_tool
t_run "the renderer is measured, not declared" test_session_info_does_not_trust_the_dt
t_run "the session ladder is documented in order" test_session_docs_exist_and_are_ordered

echo
t_summary
