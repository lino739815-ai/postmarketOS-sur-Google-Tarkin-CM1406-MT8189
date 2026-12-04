#!/bin/bash
# test-phase16.sh - offline tests for the phase 16 unblocking work.
#
# Everything here runs with no Chromebook and no network. The pieces under test
# are the ones that decide whether a claim about *someone else's* code is true:
# which patches the stack carries, what the firmware licence allows, and whether
# the tools report a missing package differently from a missing driver.
#
# What it cannot prove: anything about the MT8189. Firmware presence and driver
# binding are different facts, and every test below keeps them apart on purpose.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

FW_TOOL="$ROOT/rootfs/usr/local/bin/tarkin-firmware"
MFW="$ROOT/kernel/mainline/scripts/mainline-firmware.sh"
VU="$ROOT/scripts/hardware/verify-upstream.sh"
STACK="$ROOT/kernel/mainline/scripts/mainline-patch.sh"
ORDER="$ROOT/kernel/mainline/patches/ORDER.md"
FRAG="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ---------- firmware tool ----------------------------------------------------

# Build a fake root: the tool looks at absolute paths, so rewrite them.
fake_fw_root() { # fake_fw_root <dir> <scp:yes|no> [model]
  local d="$1" scp="$2" model="${3:-Google Tarkin board}"
  mkdir -p "$d/lib/firmware/mediatek/mt8189" "$d/proc/device-tree"
  printf '%s' "$model" > "$d/proc/device-tree/model"
  [ "$scp" = yes ] && printf 'fake firmware' > "$d/lib/firmware/mediatek/mt8189/scp.img"
  sed -e "s|/proc/device-tree|$d/proc/device-tree|g" \
      -e "s|/lib/firmware|$d/lib/firmware|g" \
      -e "s|/usr/lib/firmware|$d/usr/lib/firmware|g" \
      "$FW_TOOL" > "$d/tool.sh"
}

run_fw() { # run_fw <dir> [args...]
  local d="$1"; shift
  sh "$d/tool.sh" "$@"
}

test_firmware_tool_is_posix() {
  [[ -x "$FW_TOOL" ]] || { echo "tarkin-firmware is not executable"; return 1; }
  head -n1 "$FW_TOOL" | grep -qx '#!/bin/sh' \
    || { echo "tarkin-firmware must be #!/bin/sh (it runs in a ChromeOS VT2)"; return 1; }
  sh -n "$FW_TOOL" || { echo "tarkin-firmware is not valid POSIX sh"; return 1; }
  # `set -o pipefail` is a bashism; a /bin/sh that is dash or busybox rejects it
  # at startup, which is how this bug shipped once already.
  grep -q 'set -o pipefail\|set -.*o pipefail' "$FW_TOOL" \
    && { echo "tarkin-firmware uses pipefail, which POSIX sh may not support"; return 1; }
  return 0
}

test_firmware_absent_is_reported_with_a_fix() {
  local d="$TMP/fw-no" out rc
  fake_fw_root "$d" no
  out="$(run_fw "$d")"; rc=$?
  [[ "$rc" -eq 1 ]] || { echo "missing firmware should exit 1, got $rc"; return 1; }
  printf '%s\n' "$out" | grep -q 'MISSING' \
    || { echo "the tool did not report the file as missing"; return 1; }
  printf '%s\n' "$out" | grep -q 'apk add linux-firmware-mediatek' \
    || { echo "the tool did not name the package that fixes it"; return 1; }
}

test_firmware_present_exits_zero() {
  local d="$TMP/fw-yes" out rc
  fake_fw_root "$d" yes
  out="$(run_fw "$d")"; rc=$?
  [[ "$rc" -eq 0 ]] || { echo "present firmware should exit 0, got $rc"; return 1; }
  printf '%s\n' "$out" | grep -q 'present' \
    || { echo "the tool did not confirm presence"; return 1; }
}

test_firmware_off_board_exits_three() {
  local d="$TMP/fw-other" rc
  fake_fw_root "$d" no "Some Other Laptop"
  run_fw "$d" >/dev/null; rc=$?
  [[ "$rc" -eq 3 ]] || { echo "off-board should exit 3, got $rc"; return 1; }
}

test_firmware_json_is_valid() {
  local d="$TMP/fw-json" out
  fake_fw_root "$d" yes
  out="$(run_fw "$d" --json)" || true
  python3 - "$out" <<'PY' || return 1
import json, sys
d = json.loads(sys.argv[1])
assert d["on_tarkin"] is True
assert d["scp"]["state"] == "present", d["scp"]
assert d["scp"]["package"] == "linux-firmware-mediatek"
PY
}

test_firmware_install_needs_apk_and_says_so() {
  # --install on a system without apk must fail loudly, not pretend. This is the
  # difference between "we tried" and "it is installed".
  local d="$TMP/fw-inst" out rc
  fake_fw_root "$d" no
  # An empty PATH would also hide `sh`, so the harness would fail before the tool
  # ran and the test would "pass" for the wrong reason. Use a temp PATH that has
  # the shell but deliberately not apk.
  mkdir -p "$TMP/noapk"
  out="$(PATH="$TMP/noapk:/bin:/usr/bin" sh "$d/tool.sh" --install 2>&1)"; rc=$?
  [[ "$rc" -ne 0 ]] || { echo "--install without apk should not report success"; return 1; }
  printf '%s\n' "$out" | grep -qi 'no apk' \
    || { echo "the tool did not explain why it could not install"; return 1; }
}

# ---------- mainline firmware staging ---------------------------------------

test_staging_copies_into_a_dest_and_never_into_git() {
  local d="$TMP/stage" out
  mkdir -p "$d/fw/lib/firmware/mediatek/mt8189" "$d/dest"
  printf 'x' > "$d/fw/lib/firmware/mediatek/mt8189/scp.img"
  # point the script's search roots at the fixture by running it in a chroot-ish
  # way: it uses absolute /lib/firmware, so rewrite a copy.
  sed -e "s|FW_ROOTS=(/lib/firmware /usr/lib/firmware)|FW_ROOTS=($d/fw/lib/firmware)|" \
      "$MFW" > "$d/mfw.sh"
  out="$(bash "$d/mfw.sh" --stage --dest "$d/dest" 2>&1)"; local rc=$?
  [[ "$rc" -eq 0 ]] || { echo "staging failed (rc=$rc): $out"; return 1; }
  [[ -f "$d/dest/mediatek/mt8189/scp.img" ]] \
    || { echo "the staged tree does not contain the firmware"; return 1; }
  # and the repository itself must not have gained a blob
  find "$ROOT" -name 'scp.img' -not -path '*/.git/*' | grep -q . \
    && { echo "a firmware blob leaked into the repository"; return 1; }
  return 0
}

test_missing_required_firmware_fails_loudly() {
  local d="$TMP/stage-miss" out rc
  mkdir -p "$d/fw/lib/firmware" "$d/dest"
  sed -e "s|FW_ROOTS=(/lib/firmware /usr/lib/firmware)|FW_ROOTS=($d/fw/lib/firmware)|" \
      "$MFW" > "$d/mfw.sh"
  out="$(bash "$d/mfw.sh" --check 2>&1)"; rc=$?
  [[ "$rc" -eq 1 ]] || { echo "a missing required firmware should exit 1, got $rc"; return 1; }
  printf '%s\n' "$out" | grep -q 'apk add linux-firmware-mediatek' \
    || { echo "the check did not name the package"; return 1; }
}

# ---------- the patch stack --------------------------------------------------

test_stack_carries_three_series_in_dependency_order() {
  # The order is the whole content of this test: the SCP's clock provider must be
  # applied before mtk_scp, and mtk_scp before the decoder, or each stage fails
  # with an error that points at the wrong thing.
  local plan
  plan="$(TARKIN_ML_ART="$TMP/art" bash "$STACK" --plan 2>&1)" \
    || { echo "--plan failed"; return 1; }
  printf '%s\n' "$plan" | grep -q '24-scp-clock' \
    || { echo "the stack does not carry 24-scp-clock"; return 1; }
  printf '%s\n' "$plan" | grep -q '75-scp' \
    || { echo "the stack does not carry 75-scp"; return 1; }
  printf '%s\n' "$plan" | grep -q '50-vcodec' \
    || { echo "the stack does not carry 50-vcodec"; return 1; }
  local a b c
  a="$(printf '%s\n' "$plan" | grep -n '24-scp-clock' | cut -d: -f1)"
  b="$(printf '%s\n' "$plan" | grep -n '75-scp' | cut -d: -f1)"
  c="$(printf '%s\n' "$plan" | grep -n '50-vcodec' | cut -d: -f1)"
  [[ "$a" -lt "$b" && "$b" -lt "$c" ]] \
    || { echo "series are out of order: clock=$a scp=$b vcodec=$c"; return 1; }
}

test_order_md_numbers_every_row_once() {
  # A renumbering pass once produced two rows numbered 11 and skipped 10. Cheap
  # to check, and the kind of thing a reader trusts without checking.
  local nums dupes
  nums="$(awk -F'|' '/^\| [0-9]+ \|/ {gsub(/ /,"",$2); print $2}' "$ORDER")"
  dupes="$(printf '%s\n' "$nums" | sort -n | uniq -d)"
  [[ -z "$dupes" ]] || { echo "duplicate row numbers in ORDER.md: $dupes"; return 1; }
  local first last n
  first="$(printf '%s\n' "$nums" | head -1)"
  last="$(printf '%s\n' "$nums" | tail -1)"
  n="$(printf '%s\n' "$nums" | wc -l)"
  [[ "$first" -eq 1 && "$last" -eq "$n" ]] \
    || { echo "ORDER.md rows are not 1..$n (got $first..$last, $n rows)"; return 1; }
}

test_every_series_file_is_named_somewhere() {
  # An orphan .series file is a patch nobody applies and nobody notices. There is
  # exactly one allowed exception, and it has to be named here so that adding a
  # second orphan is a deliberate act rather than an accident.
  #   80-suspend: SPM/s2idle for MT8189. Not in the stack because suspend is not
  #   claimed by this project (docs/GRAPHICS-MATRIX.md, the suspend row), so
  #   applying it would add risk to the boot path for a feature nobody promises.
  local f base allowed=" 80-suspend "
  for f in "$ROOT"/kernel/mainline/series/*.series; do
    base="$(basename "$f" .series)"
    case "$allowed" in
      *" $base "*) continue ;;
    esac
    grep -q "series:$base" "$STACK" \
      || { echo "series/$base.series is not in the patch stack (and is not a known placeholder)"; return 1; }
  done
}

test_series_files_carry_attribution_and_licence() {
  for s in 24-scp-clock 50-vcodec 75-scp; do
    local f="$ROOT/kernel/mainline/series/$s.series"
    [[ -f "$f" ]] || { echo "series/$s.series is missing"; return 1; }
    grep -qi 'Author:' "$f" || { echo "series/$s does not name its author"; return 1; }
    grep -qi 'License:' "$f" || { echo "series/$s does not record a licence"; return 1; }
    # A URL in a comment-only placeholder is how a half-filled file pretends to
    # be a pinned revision. Refuse the ambiguity.
    if grep -qE '^https?://' "$f"; then
      echo "series/$s is filled; this test expects the comment-only placeholder."
      echo "If it was filled on purpose, update this test and record the revision."
      return 1
    fi
  done
}

test_gpu_compatible_is_applied_once_not_twice() {
  # quigon/mainline-mt8189-gpu.patch carries the panfrost compatible, and
  # patches/gpu-mt8189-compatible.patch is a one-hunk reference of the same
  # change. fetch-series.sh used to apply both, which duplicates the hunk. The
  # fix is a guard; this pins it.
  grep -q 'mediatek,mt8189-mali' "$ROOT/kernel/mainline/patches/quigon/mainline-mt8189-gpu.patch" \
    || { echo "the stack patch no longer carries the compatible"; return 1; }
  grep -q 'mediatek,mt8189-mali' "$ROOT/kernel/mainline/patches/gpu-mt8189-compatible.patch" \
    || { echo "the reference patch lost its compatible"; return 1; }
  grep -q 'already applied' "$ROOT/kernel/mainline/scripts/fetch-series.sh" \
    || { echo "fetch-series.sh has no guard against applying the compatible twice"; return 1; }
}

test_fragment_covers_every_series_dependency() {
  # Each series brings a driver whose CONFIG must be set, or the code is present
  # and never built -- the failure mode that looks like "the patch did nothing".
  for opt in CONFIG_COMMON_CLK_MT8189_SCP=y CONFIG_MTK_SCP=y \
             CONFIG_RPMSG_MTK_SCP=y CONFIG_VIDEO_MEDIATEK_VCODEC=y \
             CONFIG_VIDEO_MEDIATEK_VCODEC_SCP=y; do
    grep -qx "$opt" "$FRAG" || { echo "the fragment does not set $opt"; return 1; }
  done
}

# ---------- verify-upstream --------------------------------------------------

test_verify_upstream_offline_passes_and_is_read_only() {
  local out rc before after
  before="$(git -C "$ROOT" status --porcelain 2>/dev/null | wc -l)"
  out="$(sh "$VU" --offline 2>&1)"; rc=$?
  after="$(git -C "$ROOT" status --porcelain 2>/dev/null | wc -l)"
  [[ "$rc" -eq 0 ]] || { echo "--offline disagreed with the docs (rc=$rc):"; printf '%s\n' "$out"; return 1; }
  [[ "$before" -eq "$after" ]] || { echo "verify-upstream modified the working tree"; return 1; }
}

test_verify_upstream_detects_a_wrong_claim() {
  # A verifier that always says ok is worse than none. Flip a claim it checks and
  # confirm it objects.
  local d="$TMP/vu"
  mkdir -p "$d/root/kernel/mainline/config" "$d/root/kernel/mainline/series" \
           "$d/root/docs" "$d/root/scripts/hardware"
  cp "$FRAG" "$d/root/kernel/mainline/config/"
  for s in 50-vcodec 75-scp; do cp "$ROOT/kernel/mainline/series/$s.series" \
      "$d/root/kernel/mainline/series/"; done
  cp "$ROOT/docs/HARDWARE-VIDEO-DECODING.md" "$d/root/docs/"
  cp "$VU" "$d/root/scripts/hardware/"
  # break one claim: a series loses its attribution
  sed -i '/Author:/d' "$d/root/kernel/mainline/series/50-vcodec.series" 2>/dev/null
  local out rc
  out="$(sh "$d/root/scripts/hardware/verify-upstream.sh" --offline 2>&1)"; rc=$?
  [[ "$rc" -eq 1 ]] || { echo "the verifier did not object to a missing author (rc=$rc)"; return 1; }
  printf '%s\n' "$out" | grep -q 'DISAGREES' \
    || { echo "the verifier failed without saying so"; return 1; }
}

test_verify_upstream_keeps_firmware_and_driver_apart() {
  # The whole point of splitting tarkin-firmware from tarkin-video: present
  # firmware must not be reported as a working decoder, and a missing decoder
  # node must not be reported as missing firmware.
  local doc="$ROOT/docs/SCP-FIRMWARE.md"
  [[ -f "$doc" ]] || { echo "docs/SCP-FIRMWARE.md is missing"; return 1; }
  local flat
  flat="$(tr -s '[:space:]' ' ' < "$doc")"
  printf '%s' "$flat" | grep -qi 'Licence: Redistributable' \
    || { echo "the page does not quote the licence marking it relies on"; return 1; }
  printf '%s' "$flat" | grep -qi 'not as part of the Linux kernel' \
    || { echo "the page does not quote the restriction that keeps it a package"; return 1; }
  printf '%s' "$flat" | grep -qi 'Not resolved' \
    || { echo "the page does not say the kernel side is still blocked"; return 1; }
}

test_kernel_strategy_page_names_all_three() {
  local doc="$ROOT/docs/KERNEL-STRATEGY.md"
  [[ -f "$doc" ]] || { echo "docs/KERNEL-STRATEGY.md is missing"; return 1; }
  local flat
  flat="$(tr -s '[:space:]' ' ' < "$doc")"
  printf '%s' "$flat" | grep -q 'Strategy A' || { echo "no strategy A"; return 1; }
  printf '%s' "$flat" | grep -q 'Strategy B' || { echo "no strategy B"; return 1; }
  printf '%s' "$flat" | grep -q 'Strategy C' || { echo "no strategy C"; return 1; }
  printf '%s' "$flat" | grep -qi 'rejected' \
    || { echo "the page does not reject any strategy, which would be evasive"; return 1; }
  # and it must not claim the GPU works
  printf '%s' "$flat" | grep -inE 'acceleration (is|will be) (available|working)' \
    && { echo "the page promises GPU acceleration"; return 1; }
  return 0
}


test_no_document_still_says_the_firmware_blocks_us() {
  # Phase 15 stated in six places that the SCP firmware could not be
  # redistributed. That was wrong, and a wrong claim left in a second document
  # is how the next reader re-derives the wrong conclusion. Every one of those
  # places is checked here, because each was found by hand.
  #
  # Allowed to say it: docs/SCP-FIRMWARE.md (which quotes it to correct it),
  # ORDER.md and KERNEL-STRATEGY.md (which record the correction), and this file.
  local bad="" f
  for f in "$ROOT"/docs/*.md "$ROOT"/README.md; do
    case "$(basename "$f")" in
      SCP-FIRMWARE.md|KERNEL-STRATEGY.md) continue ;;
    esac
    # A bare claim is only acceptable if the same line also records that it was
    # corrected.
    #
    # Scoped to the SCP firmware ON PURPOSE. The phrase alone is a true
    # statement about other artifacts: libmali, in the reference-project audit,
    # is proprietary and must never be redistributed. A test that forbade the
    # words outright would force a document to lie in the other direction. What
    # phase 15 got wrong was specifically that the *firmware* was not
    # redistributable.
    if grep -in 'not redistributable\|cannot be redistributed\|redistribution terms are not established' "$f" \
       | grep -i 'scp\|firmware' \
       | grep -vi 'phase 15\|was wrong\|no longer\|not a blocker' >/dev/null; then
      bad="$bad $f"
    fi
  done
  [[ -z "$bad" ]] || { echo "stale firmware-licence claims in:$bad"; return 1; }

  # The inventory is a document too, and it is the one users read via --json.
  python3 - "$ROOT/rootfs/usr/share/tarkin/hardware.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
blob = json.dumps(d)
for phrase in ("cannot be redistributed", "not redistributable"):
    assert phrase not in blob, "hardware.json still says: " + phrase
PY
}

test_firmware_is_in_the_install_path() {
  # A policy that says "the firmware is resolvable" while the installer never
  # installs it is the phase 15 gap in a new coat.
  local m="$ROOT/packages/manifest.sh" i="$ROOT/install/install-usb.sh"
  awk '/^TARKIN_PKGS_HWVIDEO=/,/^"/' "$m" | grep -qx 'linux-firmware-mediatek' \
    || { echo "linux-firmware-mediatek is not in TARKIN_PKGS_HWVIDEO"; return 1; }
  grep -q 'linux-firmware-mediatek' "$i" \
    || { echo "install-usb.sh never mentions the firmware package"; return 1; }
  grep -q 'HWVIDEO="${TARKIN_HWVIDEO:-0}"' "$i" \
    || { echo "--hwvideo must still default to 0"; return 1; }
}

echo "== phase 16: unblocking work (offline, fixtures only)"
t_run "tarkin-firmware is POSIX and apk-based"      test_firmware_tool_is_posix
t_run "absent firmware names its package"           test_firmware_absent_is_reported_with_a_fix
t_run "present firmware exits 0"                    test_firmware_present_exits_zero
t_run "off-board firmware check exits 3"            test_firmware_off_board_exits_three
t_run "tarkin-firmware --json is valid"             test_firmware_json_is_valid
t_run "--install without apk fails loudly"          test_firmware_install_needs_apk_and_says_so
t_run "staging copies out of the package tree"      test_staging_copies_into_a_dest_and_never_into_git
t_run "missing required firmware fails loudly"      test_missing_required_firmware_fails_loudly
t_run "the stack carries three series in order"     test_stack_carries_three_series_in_dependency_order
t_run "ORDER.md numbers every row once"             test_order_md_numbers_every_row_once
t_run "no orphan .series file"                      test_every_series_file_is_named_somewhere
t_run "series files carry attribution + licence"    test_series_files_carry_attribution_and_licence
t_run "the GPU compatible is applied once"          test_gpu_compatible_is_applied_once_not_twice
t_run "the fragment covers every series' CONFIG"    test_fragment_covers_every_series_dependency
t_run "verify-upstream --offline agrees, read-only" test_verify_upstream_offline_passes_and_is_read_only
t_run "verify-upstream objects to a wrong claim"    test_verify_upstream_detects_a_wrong_claim
t_run "no doc still says the firmware blocks us"     test_no_document_still_says_the_firmware_blocks_us
t_run "the firmware is in the install path"          test_firmware_is_in_the_install_path
t_run "firmware and driver stay separate claims"    test_verify_upstream_keeps_firmware_and_driver_apart
t_run "KERNEL-STRATEGY covers all three options"    test_kernel_strategy_page_names_all_three

echo
t_summary
