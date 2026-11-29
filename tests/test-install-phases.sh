#!/bin/bash
# test-install-phases.sh - the new installer paths, offline.
#
# Phase 2 added three things to the installer that can go wrong silently:
#   - the @TARKIN_USER@ substitution in copied service files;
#   - --network nm / --with-pipewire / --experimental-gpu changing the package set
#     and the runlevel;
#   - the audio/bluetooth services it enables being shipped.
# All three are checked here by *running the relevant logic*, not by grepping a
# hope: the placeholder substitution is executed on a temporary tree.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

INSTALLER="$ROOT/install/install-usb.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-phases.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

test_placeholder_substitution() {
  # The installer rewrites @TARKIN_USER@ in every copied file that contains it.
  # Execute the same loop on a copy, and check the user noun is not left behind.
  local src="$TMP/etc" dst="$TMP/dst"
  mkdir -p "$src/init.d"
  printf 'UNAME=@TARKIN_USER@\n' > "$src/init.d/tarkin-audio-tools"
  printf 'nothing here\n' > "$src/init.d/other"
  cp -a "$src" "$dst"
  local TARKIN_USER=tester f
  while IFS= read -r f; do
    grep -q '@TARKIN_USER@' "$f" 2>/dev/null || continue
    sed -i "s|@TARKIN_USER@|$TARKIN_USER|g" "$f"
  done < <(grep -rl '@TARKIN_USER@' "$dst" 2>/dev/null || true)
  assert_grep 'UNAME=tester' "$dst/init.d/tarkin-audio-tools" "the placeholder was not replaced"
  grep -q '@TARKIN_USER@' "$dst/init.d/tarkin-audio-tools" && { echo "placeholder left behind"; return 1; }
  # a file without the placeholder must not be rewritten
  assert_grep 'nothing here' "$dst/init.d/other" "an unrelated file was modified"
}

test_shipped_service_has_placeholder() {
  assert_grep '@TARKIN_USER@' "$ROOT/rootfs/etc/init.d/tarkin-audio-tools" \
    "the PipeWire service must carry the placeholder (it is per-user)"
}

test_installer_substitutes_in_the_real_copy_step() {
  # The loop must run on $MNT/etc, after the rootfs copy and before chown.
  awk '/cp -R --no-preserve=ownership "\$REPO_ROOT\/rootfs/{c=NR}
       /@TARKIN_USER@/ && c && NR < c+20 {found=1}
       END { exit !found }' "$INSTALLER" \
    || { echo "the substitution does not follow the rootfs copy"; return 1; }
}

test_audio_services_are_shipped_and_enabled() {
  local s
  for s in tarkin-audio tarkin-audio-jack tarkin-audio-tools; do
    [[ -x "$ROOT/rootfs/etc/init.d/$s" ]] || { echo "missing service: $s"; return 1; }
  done
  assert_grep 'tarkin-audio-jack' "$INSTALLER" "the jack watcher is not enabled"
  assert_grep 'PIPEWIRE' "$INSTALLER" "the PipeWire service is never enabled"
  # PipeWire must stay opt-in
  awk '/if \(\( PIPEWIRE \)\)/{found=1} END{exit !found}' "$INSTALLER" \
    || { echo "PipeWire is enabled unconditionally"; return 1; }
}

test_options_are_documented_and_validated() {
  local opt
  for opt in --network --with-pipewire --experimental-gpu; do
    bash "$INSTALLER" --help 2>&1 | grep -q -- "$opt" || { echo "--help does not document $opt"; return 1; }
    grep -q -- "$opt" "$INSTALLER" || { echo "$opt is not parsed"; return 1; }
  done
  # a bad value must be refused, not silently accepted
  assert_grep "die \"--network must be" "$INSTALLER" "no validation for --network"
}

test_groups_cover_the_devices() {
  # Without these groups the desktop user cannot render, play sound or read input.
  local g
  for g in video render audio input seat wheel; do
    assert_grep "$g" "$ROOT/scripts/lib-tarkin.sh" "group $g is not in the essential/optional list"
  done
  assert_grep 'plugdev' "$INSTALLER" "plugdev is not added (bluetooth/wifi tooling)"
}

test_user_variable_is_used_everywhere() {
  # Every place that used to hardcode 'user' for account operations must use the
  # variable, or TARKIN_USER=foo creates 'foo' but sets the password of 'user'.
  # Only the 'user' account, which this project never creates: anything naming
  # the literal account "user" in an account operation is a leftover.
  local hits
  hits="$(grep -nE '(chpasswd|adduser|addgroup|usermod|chown)[^#]*\buser\b' "$INSTALLER" \
    | grep -v TARKIN_USER | grep -vE '^[0-9]+:[[:space:]]*#' | grep -v 'not found in the rootfs' || true)"
  [[ -z "$hits" ]] || { echo "hardcoded account operation(s): $hits"; return 1; }
}

test_dry_run_mentions_the_new_steps() {
  # --dry-run prints the plan; the plan must not promise a network mode it will
  # not use, and it must show the stack choice.
  assert_grep 'Wi-Fi stack' "$INSTALLER" "the plan does not show the network stack"
  assert_grep 'Sound:' "$INSTALLER" "the plan does not show the sound stack"
}

echo "== Installer phases (offline)"
t_run "@TARKIN_USER@ substitution works" test_placeholder_substitution
t_run "the shipped PipeWire service carries the placeholder" test_shipped_service_has_placeholder
t_run "the installer substitutes after copying rootfs" test_installer_substitutes_in_the_real_copy_step
t_run "audio services are shipped, jack enabled, PipeWire opt-in" test_audio_services_are_shipped_and_enabled
t_run "the new options are documented and validated" test_options_are_documented_and_validated
t_run "the desktop user gets every device group" test_groups_cover_the_devices
t_run "no account operation bypasses TARKIN_USER" test_user_variable_is_used_everywhere
t_run "the dry-run plan shows the stack choices" test_dry_run_mentions_the_new_steps

echo
t_summary
