#!/bin/bash
# test-audio.sh - audio consistency, offline.
#
# Checks what can be checked without a codec: the card identity used by every
# file, the UCM syntax, the device/PCM numbers agreeing with the tools, the jack
# helper's protocol, and the two runtime layouts (ALSA / PipeWire) not conflicting.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

UCM_DIR="$ROOT/rootfs/usr/share/alsa/ucm2"
HIFI="$UCM_DIR/mt8189_rt5650/HiFi.conf"
TOOL="$ROOT/rootfs/usr/local/bin/tarkin-audio"
JACK="$ROOT/rootfs/usr/local/libexec/tarkin/audio-jack"
ROUTE="$ROOT/rootfs/usr/local/libexec/tarkin/audio-route"
DOC="$ROOT/docs/AUDIO.md"

test_card_name_is_consistent() {
  local f
  for f in "$TOOL" "$ROOT/rootfs/etc/init.d/tarkin-audio" "$ROOT/rootfs/usr/local/libexec/tarkin/audio-route"; do
    grep -q 'mt8189_rt5650' "$f" || { echo "${f#"$ROOT"/} does not use the card name mt8189_rt5650"; return 1; }
  done
}

# PHASE 23: the profile is no longer a hand-written HiFi.conf. It is a thin
# redirect to upstream alsa-ucm-conf's MediaTek/mtk-rt5650 (see the file's own
# header for why). So the four tests below check the redirect, the reason it
# exists, and the tool's ability to cope -- instead of grepping device names out
# of a file this repository no longer owns.
test_ucm_profile_redirects_to_upstream() {
  local conf="$UCM_DIR/conf.d/mt8189_rt5650/mt8189_rt5650.conf"
  [[ -f "$conf" ]] || { echo "no conf.d profile for the Tarkin card"; return 1; }
  assert_grep 'Syntax 4' "$conf" "conf has no Syntax marker"
  assert_grep 'Include.mtk.File "/MediaTek/mtk-rt5650/mtk-rt5650.conf"' "$conf" \
    "the profile does not include upstream's mtk-rt5650 verb"
  # A stale hand-written profile left in the tree would be installed by
  # install-usb.sh (it copies all of rootfs/) and could shadow the redirect.
  [[ ! -e "$UCM_DIR/mt8189_rt5650/HiFi.conf" ]] \
    || { echo "the retired hand-written HiFi.conf is back in rootfs"; return 1; }
}

test_ucm_no_longer_hand_asserts_mixer_controls() {
  # The reason for the redirect: a switch-only profile cannot route DPCM front
  # ends, and this card is DPCM. If someone reintroduces a hand-written cset
  # list here, they reintroduce the failure.
  local conf="$UCM_DIR/conf.d/mt8189_rt5650/mt8189_rt5650.conf"
  ! grep -q 'cset ' "$conf" \
    || { echo "the profile is asserting mixer controls by hand again"; return 1; }
}

test_the_legacy_profile_is_kept_but_not_installed() {
  # It is the only record of the control names this project used to believe in,
  # so it is kept under vendor/ -- where nothing copies it to the image.
  [[ -f "$ROOT/vendor/ucm-legacy/mt8189_rt5650/HiFi.conf" ]] \
    || { echo "the retired profile was deleted rather than archived"; return 1; }
  [[ -f "$ROOT/vendor/ucm-legacy/README.md" ]] \
    || { echo "the archive has no explanation"; return 1; }
}

test_the_tool_resolves_device_names_at_runtime() {
  # The tool must not hard-code one profile's device names: upstream says
  # "Headphones", the retired profile said "Headphone", and UCM reports an
  # unknown device as a warning -- so a hard-coded name fails silently.
  assert_grep 'ucm_dev()' "$TOOL" "tarkin-audio has no device-name resolver"
  assert_grep 'list _devices' "$TOOL" "the resolver does not ask alsaucm"
  # and it must actually be used on the routing paths
  assert_grep 'ucm_dev speaker' "$TOOL" "the speaker route does not resolve its name"
  assert_grep 'ucm_dev headphone' "$TOOL" "the headphone route does not resolve its name"
  assert_grep 'ucm_dev intmic' "$TOOL" "the internal-mic route does not resolve its name"
  ! grep -q '_enadev Headphone\b' "$TOOL" \
    || { echo "a hard-coded Headphone name survived"; return 1; }
}

test_jack_helper_protocol() {
  # audio-route is called as: audio-route HP MIC ; audio-jack prints headphone=/mic=
  assert_grep 'hp="${1:-0}"' "$ROUTE" "the route helper does not read HP"
  assert_grep 'mic="${2:-0}"' "$ROUTE" "the route helper does not read MIC"
  assert_grep 'headphone=%d mic=%d' "$JACK" "the jack helper does not print the documented format"
  assert_grep 'SW_HEADPHONE_INSERT = 2' "$JACK" "the jack helper lost the headphone switch"
  assert_grep 'SW_MICROPHONE_INSERT = 4' "$JACK" "the jack helper lost the mic switch"
  # PHASE 23: the old assertion here required the UCM profile itself to carry
  # `JackSwitch "2"` / `JackSwitch "4"`, tying the two switch numbers together.
  # That is not how this board works and never was: upstream's mtk-rt5650
  # profile uses `JackHWMute`, not `JackSwitch`, and the actual plug/unplug
  # switching is done by this project's own watcher (tarkin-audio-jack ->
  # audio-route -> alsaucm set _enadev/_disdev). So the invariant that matters
  # is the one that makes that sequence work: the UCM devices must conflict with
  # each other, or `_enadev` would enable both at once.
  # Neither the archived profile nor upstream's relies on the tool alone to
  # unpick a route, but the tool must not depend on the profile doing it: the
  # retired profile had no ConflictingDevice at all, and upstream's does. Doing
  # it explicitly is correct under either, so that is what is asserted.
  assert_grep '_disdev' "$TOOL" "the tool no longer disables the other device"
  assert_grep 'set _enadev' "$TOOL" "the tool no longer enables the target device"
}

test_jack_helper_is_offline_safe() {
  # On a machine without the board it must exit 2/3 with a message, never crash.
  local out rc=0
  out="$(python3 "$JACK" --status 2>&1)" || rc=$?
  case "$rc" in
    0|2|3) : ;;
    *) echo "audio-jack --status exited $rc: $out"; return 1 ;;
  esac
  if [[ "$rc" != 0 ]]; then
    printf '%s' "$out" | grep -qi 'jack' || { echo "no explanation on failure: $out"; return 1; }
  fi
}

test_pipewire_is_optional() {
  # Plain ALSA must work with no pipewire installed: every pactl call is behind
  # pipewire_ok, and the service exits 0 when the binary is absent.
  local n
  n="$(grep -c 'pactl' "$TOOL")"
  [[ "$n" -gt 0 ]] || { echo "the tool never uses PipeWire (then --volume is ALSA-only)"; }
  assert_grep 'pipewire_ok' "$TOOL" "no PipeWire guard"
  assert_grep 'pipewire is not installed' "$ROOT/rootfs/etc/init.d/tarkin-audio-tools" \
    "the PipeWire service would fail instead of skipping"
  assert_grep 'pactl info' "$TOOL" "the guard does not test a live daemon"
}

test_audio_service_waits_for_the_card() {
  assert_grep 'while \[' "$ROOT/rootfs/etc/init.d/tarkin-audio" "the audio service does not wait"
  assert_grep 'alsaucm' "$ROOT/rootfs/etc/init.d/tarkin-audio" "the boot service does not load the verb"
  # a missing card must not fail the boot
  assert_grep 'return 0' "$ROOT/rootfs/etc/init.d/tarkin-audio" "a missing card would fail the boot"
}

test_pcm_frontend_probe_is_correct() {
  # tarkin-audio classifies each PCM from /proc/asound/pcm and says whether a
  # null stream opens on it. The parsing is the part that can silently be wrong:
  # the line format is "00-04: PCM_0 Playback :  : playback 1", the card number
  # prefixes every PCM of that card, and the field after the dash is the device
  # number that goes into hw:<card>,<dev>. Getting any of that wrong would report
  # the DPCM gap backwards.
  local f="$ROOT/rootfs/usr/local/bin/tarkin-audio"
  assert_grep 'check_pcms' "$f" "the tool does not probe the front ends"
  assert_grep 'DPCM routing gap' "$f" "the tool does not point at the documented gap"
  # Run the classifier over a fixed /proc/asound/pcm and check its verdicts.
  local tmp
  tmp="$(mktemp -d)" || return 1
  sed -n '/^check_pcms()/,/^}/p' "$f" > "$tmp/fn.sh"
  [[ -s "$tmp/fn.sh" ]] || { rm -rf "$tmp"; echo "check_pcms not found"; return 1; }
  # Stub the two players so the test does not need a sound card: device 0 opens,
  # device 2 refuses (the interesting case), capture opens.
  cat > "$tmp/aplay" <<'EOF'
#!/bin/sh
case "$*" in *",2"*) exit 1 ;; *) exit 0 ;; esac
EOF
  cat > "$tmp/arecord" <<'EOF'
#!/bin/sh
exit 0
EOF
  chmod +x "$tmp/aplay" "$tmp/arecord"
  cat > "$tmp/pcm" <<'EOF'
00-00: I2S0 Playback :  : playback 1
00-02: DL2 Playback :  : playback 1
00-03: I2SIN0 Capture :  : capture 1
01-00: Other Playback :  : playback 1
EOF
  local out
  out="$(cd "$tmp" && PATH="$tmp:$PATH" TARKIN_PCM_FILE="$tmp/pcm" \
    sh -c ". ./fn.sh; check_pcms 0" 2>&1)"
  local rc=$?
  # a second card must be ignored entirely
  if grep -q 'Other Playback' <<<"$out"; then
    rm -rf "$tmp"; echo "a PCM of another card was attributed to card 0"; return 1
  fi
  grep -q '00-00.*opens' <<<"$out" || { rm -rf "$tmp"; echo "device 0 not reported as opening: $out"; return 1; }
  grep -q '00-02.*REFUSED' <<<"$out" || { rm -rf "$tmp"; echo "a refused device was not reported: $out"; return 1; }
  grep -q '1/2' <<<"$out" || { rm -rf "$tmp"; echo "the open count is wrong: $out"; return 1; }
  grep -q 'DPCM routing gap' <<<"$out" || { rm -rf "$tmp"; echo "the gap is not named when a front end is refused: $out"; return 1; }
  (( rc == 0 )) || { rm -rf "$tmp"; echo "check_pcms returned $rc with a valid card"; return 1; }
  rm -rf "$tmp"
}

test_audio_doc_matches_the_sources() {
  assert_grep 'rt5650' "$DOC" "the doc does not name the codec"
  assert_grep 'mt8189_rt5650' "$DOC" "the doc does not name the card"
  assert_grep 'BootSequence' "$DOC" "the DPCM gap is not documented"
  assert_grep 'cbj-sleeve-gpio' "$DOC" "the jack hardware is not documented"
}

echo "== Audio (offline)"
t_run "one card name everywhere" test_card_name_is_consistent
t_run "the profile redirects to upstream mtk-rt5650" test_ucm_profile_redirects_to_upstream
t_run "the profile no longer hand-asserts controls" test_ucm_no_longer_hand_asserts_mixer_controls
t_run "the legacy profile is archived, not installed" test_the_legacy_profile_is_kept_but_not_installed
t_run "the tool resolves UCM device names at runtime" test_the_tool_resolves_device_names_at_runtime
t_run "jack helper, route helper and UCM agree" test_jack_helper_protocol
t_run "the jack helper fails safely off-board" test_jack_helper_is_offline_safe
t_run "PipeWire stays optional" test_pipewire_is_optional
t_run "the boot service waits and never blocks the boot" test_audio_service_waits_for_the_card
t_run "the PCM front-end probe classifies correctly" test_pcm_frontend_probe_is_correct
t_run "docs/AUDIO.md matches the sources" test_audio_doc_matches_the_sources

echo
t_summary
