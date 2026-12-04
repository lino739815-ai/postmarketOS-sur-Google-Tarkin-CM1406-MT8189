#!/bin/bash
# test-video.sh - offline tests for tarkin-video and the hardware-decode claims.
#
# No Chromebook, no /dev/video*, no root. Every test builds a fixture tree (a
# fake /sys/class/video4linux, a fake /sys/class/remoteproc, fake gst-inspect-1.0
# and v4l2-ctl) and runs the real on-device tool against it.
#
# What these tests can prove: the tool never reports acceleration from a module,
# a package or a device node alone. What they cannot prove: anything about the
# hardware. The hardware states in hardware.json stay null, and suite 13 of
# test-hardware-matrix.sh enforces that.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

TOOL="$ROOT/rootfs/usr/local/bin/tarkin-video"
JSON="$ROOT/rootfs/usr/share/tarkin/hardware.json"
MANIFEST="$ROOT/packages/manifest.sh"
INSTALLER="$ROOT/install/install-usb.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# The tool reads absolute /sys and /proc paths, so it is run inside a chroot-less
# fake root by rewriting those prefixes into a fixture directory. Doing it with
# sed keeps the test honest: it runs the shipped script, not a copy with logic
# removed.
fake_root() {
  sed -e "s|/sys/class/video4linux|$1/sys/class/video4linux|g" \
      -e "s|/sys/class/remoteproc|$1/sys/class/remoteproc|g" \
      -e "s|/proc/device-tree|$1/proc/device-tree|g" \
      "$TOOL"
}

# mkfixture <dir> <decoder:yes|no> <scp:yes|no> [gst:yes|no]
mkfixture() {
  local d="$1" dec="$2" scp="$3" gst="${4:-no}"
  mkdir -p "$d/sys/class/video4linux" "$d/sys/class/remoteproc" \
           "$d/proc/device-tree" "$d/bin"
  printf 'Google Tarkin board' > "$d/proc/device-tree/model"
  if [ "$dec" = yes ]; then
    mkdir -p "$d/sys/class/video4linux/video3"
    printf 'mtk-vcodec-dec\n' > "$d/sys/class/video4linux/video3/name"
    mkdir -p "$d/sys/class/video4linux/video2"
    printf 'mtk-vcodec-enc\n' > "$d/sys/class/video4linux/video2/name"
  fi
  if [ "$scp" = yes ]; then
    mkdir -p "$d/sys/class/remoteproc/remoteproc0"
    printf 'scp\n' > "$d/sys/class/remoteproc/remoteproc0/name"
  fi
  mkdir -p "$d/proc/device-tree/scp@1c400000"
  # a fake v4l2-ctl so the "tools present" line is exercised
  printf '#!/bin/sh\nexit 0\n' > "$d/bin/v4l2-ctl"
  chmod +x "$d/bin/v4l2-ctl"
  # gst-inspect-1.0 answers for v4l2codecs only when the fixture says so
  {
    printf '#!/bin/sh\n'
    if [ "$gst" = yes ]; then
      printf 'case "$1" in v4l2codecs) echo "v4l2codecs: v4l2slh264dec"; exit 0;; esac\n'
    fi
    printf 'exit 1\n'
  } > "$d/bin/gst-inspect-1.0"
  chmod +x "$d/bin/gst-inspect-1.0"
  printf '#!/bin/sh\nexit 0\n' > "$d/bin/gst-launch-1.0"
  chmod +x "$d/bin/gst-launch-1.0"
  printf '#!/bin/sh\nexit 0\n' > "$d/bin/ffmpeg"
  chmod +x "$d/bin/ffmpeg"
}

run_tool() { # run_tool <fixture> [args...]
  local d="$1"; shift
  fake_root "$d" > "$d/tool.sh"
  PATH="$d/bin:"' /usr/bin:/bin' sh "$d/tool.sh" "$@"
}

# --- tests -------------------------------------------------------------------

test_tool_is_posix_and_executable() {
  [[ -x "$TOOL" ]] || { echo "tarkin-video is not executable"; return 1; }
  head -n1 "$TOOL" | grep -qx '#!/bin/sh' \
    || { echo "tarkin-video must be #!/bin/sh: it runs in the ChromeOS VT2 fallback"; return 1; }
  sh -n "$TOOL" || { echo "tarkin-video does not parse as POSIX sh"; return 1; }
}

test_absent_decoder_is_reported_as_absent() {
  # The stock-kernel case. The tool must say no, plainly, and must not soften it
  # into "probably works" because ffmpeg or a module happens to be present.
  local d="$TMP/absent" out rc
  mkfixture "$d" no no yes
  out="$(run_tool "$d")"; rc=$?
  [[ "$rc" -eq 1 ]] || { echo "expected exit 1 with no decoder node, got $rc"; return 1; }
  printf '%s\n' "$out" | grep -q 'no V4L2 video node reports itself as a MediaTek decoder' \
    || { echo "the tool did not state the absence"; return 1; }
  printf '%s\n' "$out" | grep -q 'Hardware decoding is NOT available' \
    || { echo "the tool did not state the conclusion"; return 1; }
  # It may say software decoding works -- that is true and useful. What it must
  # never do is claim the HARDWARE path works, in any of the usual phrasings.
  printf '%s\n' "$out" \
    | grep -inE '(hardware|gpu|accelerat)[^.]*\\b(works|working|functional|enabled|supported)\\b' \
    && { echo "the tool claims the hardware path works while nothing is available"; return 1; }
  return 0
}

test_present_decoder_is_not_called_working() {
  # A node existing is layer 2. The tool must still refuse to call it working.
  local d="$TMP/present" out rc
  mkfixture "$d" yes no yes
  out="$(run_tool "$d")"; rc=$?
  printf '%s\n' "$out" | grep -q 'mtk-vcodec device' \
    || { echo "the tool did not report the decoder node"; return 1; }
  printf '%s\n' "$out" | grep -q 'They have NOT been shown to decode' \
    || { echo "a bare node was not qualified as unproven"; return 1; }
  [[ "$rc" -eq 0 ]] || { echo "with node + client the tool should exit 0 (possible), got $rc"; return 1; }
  # and it must not claim AV1 anywhere
  printf '%s\n' "$out" | grep -qi 'av1' && { echo "the tool mentions AV1, which this decoder does not have"; return 1; }
  return 0
}

test_node_without_client_is_refused() {
  # Layer 3 is missing: this is the state a tester creates by enabling the SCP
  # without installing the userspace. It must NOT be reported as usable.
  local d="$TMP/noclient" out rc
  mkfixture "$d" yes yes no
  out="$(run_tool "$d")"; rc=$?
  [[ "$rc" -eq 1 ]] || { echo "expected exit 1 when the stateless client is absent, got $rc"; return 1; }
  printf '%s\n' "$out" | grep -q 'v4l2codecs plugin is not installed' \
    || { echo "the tool did not name the missing client"; return 1; }
  printf '%s\n' "$out" | grep -q 'Hardware decoding is NOT available' \
    || { echo "the tool concluded availability without a client"; return 1; }
  return 0
}

test_scp_absence_is_reported_as_the_blocker() {
  local d="$TMP/noscp" out
  mkfixture "$d" no no yes
  out="$(run_tool "$d")"
  printf '%s\n' "$out" | grep -q 'NO SCP is bound' \
    || { echo "the tool did not report the missing SCP"; return 1; }
  printf '%s\n' "$out" | grep -q 'cannot decode' \
    || { echo "the tool did not connect the SCP to the decoder"; return 1; }
}

test_off_board_exits_three() {
  # Same contract as scripts/hardware/inventory.sh: 3 means "not a Tarkin".
  local d="$TMP/other" rc
  mkfixture "$d" yes yes yes
  printf 'Some Other Laptop' > "$d/proc/device-tree/model"
  run_tool "$d" >/dev/null; rc=$?
  [[ "$rc" -eq 3 ]] || { echo "off-board should exit 3, got $rc"; return 1; }
}

test_json_is_valid_and_boolean() {
  local d="$TMP/json" out
  mkfixture "$d" no no yes
  out="$(run_tool "$d" --json)" || true
  python3 - "$out" <<'PY' || return 1
import json, sys
d = json.loads(sys.argv[1])
for k in ("board","on_tarkin","decoder_nodes","scp_bound","gst_v4l2codecs","hardware_decode_possible"):
    assert k in d, "missing key " + k
assert d["hardware_decode_possible"] is False, "claimed hardware decode without a node"
assert d["on_tarkin"] is True
PY
}

test_usage_errors_are_two() {
  local d="$TMP/usage" rc
  mkfixture "$d" no no no
  run_tool "$d" --nonsense >/dev/null 2>&1; rc=$?
  [[ "$rc" -eq 2 ]] || { echo "unknown option should exit 2, got $rc"; return 1; }
  run_tool "$d" --probe >/dev/null 2>&1; rc=$?
  [[ "$rc" -eq 2 ]] || { echo "--probe with no file should exit 2, got $rc"; return 1; }
}

test_probe_never_fakes_a_result() {
  # With no decoder node, --probe must refuse. This is the guard against a
  # pipeline that silently fell back to software and looked like success.
  local d="$TMP/probe" out rc
  mkfixture "$d" no no yes
  printf 'not really h264' > "$d/clip.h264"
  out="$(run_tool "$d" --probe "$d/clip.h264")"; rc=$?
  [[ "$rc" -eq 1 ]] || { echo "--probe without a node should exit 1, got $rc"; return 1; }
  printf '%s\n' "$out" | grep -q 'nothing to probe' \
    || { echo "the tool did not refuse the probe"; return 1; }
}

test_packages_and_installer_agree() {
  # The userspace set must exist as a named list, and the installer must have a
  # switch that activates it; otherwise the packages are dead weight in a file.
  grep -q 'TARKIN_PKGS_HWVIDEO=' "$MANIFEST" \
    || { echo "the manifest has no TARKIN_PKGS_HWVIDEO set"; return 1; }
  # the stateless client must be in it, and an ffmpeg-only set must not pass
  awk '/^TARKIN_PKGS_HWVIDEO=/,/^"/' "$MANIFEST" | grep -qx 'gst-plugins-bad' \
    || { echo "TARKIN_PKGS_HWVIDEO does not install gst-plugins-bad (the stateless client)"; return 1; }
  grep -q -- '--hwvideo' "$INSTALLER" \
    || { echo "install-usb.sh has no --hwvideo switch"; return 1; }
  grep -q 'TARKIN_PKGS_HWVIDEO' "$INSTALLER" \
    || { echo "install-usb.sh never installs TARKIN_PKGS_HWVIDEO"; return 1; }
  # opt-in, not default: the same rule as the experimental GPU set
  grep -q 'HWVIDEO="${TARKIN_HWVIDEO:-0}"' "$INSTALLER" \
    || { echo "--hwvideo must default to 0"; return 1; }
}

test_inventory_states_no_hardware_result() {
  # The inventory may claim compiled and integrated. Everything from detected on
  # must stay null until somebody runs it on the board.
  python3 - "$JSON" <<'PY' || return 1
import json, sys
d = json.load(open(sys.argv[1]))
f = [x for x in d["features"] if x["id"] == "video-decode"]
assert f, "no video-decode feature in the inventory"
s = f[0]["states"]
assert s["compiled"], "the decoder is compiled into the booted kernel: say so"
assert s["integrated"], "this repo does ship the integration: say so"
for k in ("detected", "initialised", "on_hardware", "functional"):
    assert s[k] is None, "video-decode claims %s, which nobody measured on a CM1406" % k
PY
}

test_docs_do_not_overclaim_decode() {
  # The page must not contain an unqualified claim that decoding works. It may
  # discuss the hardware's capability, so the check looks for the assertive
  # forms, and requires the page to open with the status it actually has.
  local doc="$ROOT/docs/HARDWARE-VIDEO-DECODING.md" bad
  [[ -f "$doc" ]] || { echo "docs/HARDWARE-VIDEO-DECODING.md is missing"; return 1; }
  head -n 12 "$doc" | grep -q 'Status: not available' \
    || { echo "the page does not open with its real status"; return 1; }
  bad="$(grep -inE 'hardware (video )?decod(e|ing) (is |now )?(available|working|functional|supported)' "$doc" \
        | grep -viE 'not (available|working|functional|supported)|is (not|never) ' || true)"
  [[ -z "$bad" ]] || { echo "the page claims working hardware decoding:"; printf '%s\n' "$bad"; return 1; }
  printf '%s' "$(tr -s '[:space:]' ' ' < "$doc")" | grep -qi 'no AV1\|not supported' \
    || { echo "the page discusses codecs without stating that AV1 is not supported"; return 1; }
  # The HEVC claim was wrong once already: the driver declares Main Still Picture,
  # which cannot decode video. If a summary ever widens it back to a video
  # profile, this fails.
  grep -qi 'MAIN_STILL_PICTURE' "$doc" \
    || { echo "the page no longer distinguishes HEVC still picture from HEVC video"; return 1; }
  # note: an `A && B` tail returns 1 when A does not match, i.e. on the GOOD
  # path, so this function must end with an explicit success.
  if grep -qi 'HEVC Main L5\.1\|HEVC Main, L5\.1' "$doc"; then
    echo "the page has regressed to claiming HEVC video decoding"
    return 1
  fi
  return 0
}

test_mainline_fragment_enables_the_chain() {
  # Enabling the decoder without MTK_SCP and the Kconfig parents produces a
  # kernel with no /dev/video* and no error. All of them must be set.
  local f="$ROOT/kernel/mainline/config/tarkin-mainline.fragment" want
  for want in CONFIG_VIDEO_MEDIATEK_VCODEC=y CONFIG_MTK_SCP=y CONFIG_RPMSG_MTK_SCP=y \
              CONFIG_V4L_MEM2MEM_DRIVERS=y CONFIG_MTK_SMI=y CONFIG_V4L2_H264=y CONFIG_V4L2_VP9=y; do
    grep -qx "$want" "$f" || { echo "the mainline fragment does not set $want"; return 1; }
  done
  # and the two posted series must be in the stack, with files behind them
  for s in 50-vcodec 75-scp; do
    [[ -f "$ROOT/kernel/mainline/series/$s.series" ]] \
      || { echo "series/$s.series is missing"; return 1; }
    grep -q "series:$s" "$ROOT/kernel/mainline/scripts/mainline-patch.sh" \
      || { echo "series:$s is not in the patch stack"; return 1; }
  done
}

test_no_vendor_firmware_is_committed() {
  # scp.img is mediaTek's; it must not be in the tree, and nothing may fetch it.
  local hits
  hits="$(find "$ROOT" -name 'scp.img' -not -path '*/.git/*' 2>/dev/null)"
  [[ -z "$hits" ]] || { echo "a MediaTek SCP firmware image is committed: $hits"; return 1; }
  # It may NAME the file (the installer warns when its package is absent), but it
  # may never download or carry one: the blob is a distribution package, and this
  # project does not re-host MediaTek's binary. Look for fetching, not mentioning.
  if grep -rnE '(curl|wget|http[s]?://)[^\n]*scp\.img' "$ROOT/install" "$ROOT/scripts" 2>/dev/null; then
    echo "something tries to download scp.img; it must come from linux-firmware-mediatek"
    return 1
  fi
  # and no script may copy a blob out of a device or another system's firmware dir
  if grep -rnE 'cp .*/scp\.img' "$ROOT/install" "$ROOT/scripts" 2>/dev/null; then
    echo "something copies scp.img from outside the package manager"
    return 1
  fi
  return 0
}

test_the_scp_claim_matches_the_board_file() {
  # This suite exists because the first draft of the page asserted that the board
  # leaves the SCP disabled. It does not: mt8189-skywalker.dtsi enables &scp and
  # reserves 41 MiB for it. Neither dtsi is in this repository (they belong to
  # the ChromeOS tree), so this reads the recorded quotes and fails if the
  # documents ever drift back to the "board disables it" story.
  local doc="$ROOT/docs/HARDWARE-VIDEO-DECODING.md"
  grep -q '&scp {' "$doc" \
    || { echo "the page no longer quotes the board's &scp override"; return 1; }
  grep -q 'firmware-name = "mediatek/mt8189/scp.img"' "$doc" \
    || { echo "the page no longer quotes the SCP firmware-name"; return 1; }
  grep -qi 'board never\|never overrides\|board disables the SCP' "$doc" \
    && { echo "the page has regressed to claiming the board disables the SCP"; return 1; }
  grep -q 'stock ChromeOS kernel' "$doc" \
    || { echo "the page does not distinguish the ChromeOS kernel from mainline"; return 1; }
  # the inventory must agree with the page
  python3 - "$JSON" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
f = [x for x in d["features"] if x["id"] == "video-decode"][0]
blob = json.dumps(f)
assert "DOES enable" in blob, "the inventory does not record that the board enables the SCP"
assert "never binds" not in blob, "the inventory still says the node never binds"
PY
}

echo "== hardware video decoding (offline, fixtures only)"
t_run "the tool is POSIX sh and executable"          test_tool_is_posix_and_executable
t_run "an absent decoder is reported as absent"      test_absent_decoder_is_reported_as_absent
t_run "a present decoder is not called working"      test_present_decoder_is_not_called_working
t_run "a node without a stateless client is refused" test_node_without_client_is_refused
t_run "the missing SCP is named as the blocker"      test_scp_absence_is_reported_as_the_blocker
t_run "off-board exits 3, never 0"                   test_off_board_exits_three
t_run "--json is valid and never optimistic"         test_json_is_valid_and_boolean
t_run "usage errors exit 2"                          test_usage_errors_are_two
t_run "--probe refuses without a decoder node"       test_probe_never_fakes_a_result
t_run "packages, installer and tool agree"           test_packages_and_installer_agree
t_run "the inventory claims no hardware result"      test_inventory_states_no_hardware_result
t_run "the SCP claim matches the board file"      test_the_scp_claim_matches_the_board_file
t_run "the documentation does not overclaim"         test_docs_do_not_overclaim_decode
t_run "the mainline fragment enables the chain"      test_mainline_fragment_enables_the_chain
t_run "no vendor SCP firmware is committed"          test_no_vendor_firmware_is_committed

echo
t_summary
