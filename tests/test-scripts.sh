#!/bin/bash
# test-scripts.sh - behaviour of the scripts that do not need the hardware.
#
# Runs the installer and the helpers in situations that must fail safely:
# refusing a non-USB disk, refusing to run without root, bad options, a stick
# mounted on a fake sysfs, etc. Nothing here touches a real device: the disk
# operations are exercised through the library functions against /tmp.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=../scripts/lib-tarkin.sh
. "$ROOT/scripts/lib-tarkin.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# --- partition naming -------------------------------------------------------

test_partition_names() {
  assert_eq "/dev/sda1" "$(tarkin_part_name /dev/sda 1)" "SATA/USB naming"
  assert_eq "/dev/sdb2" "$(tarkin_part_name /dev/sdb 2)" "second USB disk"
  assert_eq "/dev/mmcblk0p1" "$(tarkin_part_name /dev/mmcblk0 1)" "eMMC naming"
  assert_eq "/dev/nvme0n1p3" "$(tarkin_part_name /dev/nvme0n1 3)" "NVMe naming"
}

test_human_sizes() {
  assert_eq "0 B"   "$(tarkin_human 0)" "zero"
  assert_eq "512 B" "$(tarkin_human 512)" "bytes"
  assert_eq "1.0 KiB" "$(tarkin_human 1024)" "KiB"
  assert_eq "8.0 GiB" "$(tarkin_human 8589934592)" "GiB"
}

# --- disk guards ------------------------------------------------------------

test_whole_disk_detection() {
  # a regular file is not a block device: must be refused
  : > "$TMP/notadisk"
  if tarkin_is_whole_disk "$TMP/notadisk"; then echo "a regular file must not be a disk"; return 1; fi
  # /dev/null is a char device, not a disk
  if tarkin_is_whole_disk /dev/null; then echo "/dev/null must not be a disk"; return 1; fi
}

test_usb_detection_refuses_internal() {
  # the internal eMMC never has /usb in its sysfs path
  if tarkin_is_usb_disk /dev/mmcblk0; then
    echo "the eMMC must never be considered a USB disk"; return 1
  fi
}

test_mode_000_iface_refused() {
  # an installer run on a non-USB disk must stop: exercise the guard directly
  if tarkin_assert_safe_usb_disk /dev/mmcblk0 >/dev/null 2>&1; then
    echo "tarkin_assert_safe_usb_disk accepted the eMMC"; return 1
  fi
  if tarkin_assert_safe_usb_disk /dev/null >/dev/null 2>&1; then
    echo "tarkin_assert_safe_usb_disk accepted /dev/null"; return 1
  fi
}

# --- installer argument handling --------------------------------------------

test_installer_help() {
  local out
  out="$(bash "$ROOT/install/install-usb.sh" --help 2>&1)" || { echo "--help failed"; return 1; }
  printf '%s' "$out" | grep -q -- '--dry-run' || { echo "--help does not document --dry-run"; return 1; }
  printf '%s' "$out" | grep -q -- 'CONFIRM_ERASE' || { echo "--help does not document CONFIRM_ERASE"; return 1; }
}

test_installer_rejects_unknown_option() {
  local out
  if out="$(bash "$ROOT/install/install-usb.sh" --not-an-option 2>&1)"; then
    echo "an unknown option was accepted"; return 1
  fi
  printf '%s' "$out" | grep -qi 'unknown option' || { echo "no clear error message: $out"; return 1; }
}

test_installer_refuses_non_block_device() {
  local out rc=0 bindir
  # The installer runs as root. Without passwordless sudo the message under test
  # is never produced, and the silence would be read as "unclear refusal" -- a
  # verdict about the installer, from a machine that could not run it. 77 is
  # "this machine cannot host the test": lib-test.sh reports it as a skip.
  sudo -n true 2>/dev/null || { echo "needs passwordless sudo to run the installer"; return 77; }
  # The installer refuses to run at all off a Chromebook, before it looks at any
  # device. This test is about the DEVICE message, so it provides a rootdev to
  # get past that gate -- otherwise it always passes (or fails) on the
  # Chromebook check and never reaches the code it is named for.
  bindir="$(mktemp -d)"
  printf '#!/bin/bash\nprintf "/dev/mmcblk0p3\\n"\n' > "$bindir/rootdev"
  chmod 755 "$bindir"
  chmod 755 "$bindir/rootdev"
  out="$(sudo -n env PATH="$bindir:$PATH" bash "$ROOT/install/install-usb.sh" --dry-run /dev/doesnotexist 2>&1)" || rc=$?
  rm -rf "$bindir"
  if [[ "$rc" -eq 0 ]]; then echo "a missing device was accepted"; return 1; fi
  # Phase 13 moved the existence test earlier: a device that is not there is now
  # named as such before the preflight runs, instead of after it. Either message
  # is a clear refusal; what matters is that the user is told which device and
  # that nothing was written.
  printf '%s' "$out" | grep -qiE 'no such device|not a block device|not a whole disk' \
    || { echo "unclear refusal: $out"; return 1; }
  printf '%s' "$out" | grep -q 'NOT been written' \
    || { echo "the refusal does not say the stick is untouched: $out"; return 1; }
}

test_installer_refuses_eMMC() {
  local out rc=0
  [[ -b /dev/mmcblk0 ]] || return 0   # nothing to test on this machine
  out="$(sudo -n bash "$ROOT/install/install-usb.sh" --dry-run /dev/mmcblk0 2>&1)" || rc=$?
  if [[ "$rc" -eq 0 ]]; then echo "the eMMC was accepted"; return 1; fi
  printf '%s' "$out" | grep -qiE 'eMMC|internal|not.*USB' || { echo "unclear refusal: $out"; return 1; }
}

test_installer_is_not_world_writable() {
  local f
  for f in "$ROOT/install.sh" "$ROOT/install/go.sh" "$ROOT/install/install-usb.sh" \
           "$ROOT"/scripts/*.sh; do
    [[ -f "$f" ]] || continue
    local mode
    mode="$(stat -c %a "$f")"
    [[ "${mode: -1}" == "0" || "${mode: -1}" == "4" || "${mode: -1}" == "5" ]] \
      || { echo "${f##*/} is writable by others (mode $mode)"; return 1; }
  done
}

test_scripts_refuse_without_root() {
  local f rc=0 out
  for f in "$ROOT/scripts/repair-boot.sh" "$ROOT/scripts/set-cmdline.sh" \
           "$ROOT/scripts/install-session.sh"; do
    out="$(bash "$f" 2>&1)" || rc=0
    printf '%s' "$out" | grep -qiE 'root|sudo' \
      || { echo "${f##*/} does not explain that it needs root"; rc=1; }
  done
  return $rc
}

# --- helper scripts ---------------------------------------------------------

test_check_usb_help_path() {
  # no stick + no argument must give a clear message, not a traceback
  local out
  out="$(bash "$ROOT/scripts/check-usb.sh" 2>&1)"
  printf '%s' "$out" | grep -qiE 'no tarkin stick|not a block device' \
    || { echo "unclear message: $out"; return 1; }
}

test_preflight_is_readonly() {
  # the preflight script must not contain a writing command
  if grep -nE '^\s*(mkfs|dd|cp|mv|rm|mount|umount|chroot|tee)\b' "$ROOT/scripts/preflight-tarkin.sh" \
     | grep -v '^\s*#' >/dev/null; then
    echo "preflight-tarkin.sh contains a writing command"; return 1
  fi
}

test_repair_keeps_rootfs() {
  local f="$ROOT/scripts/repair-boot.sh"
  if grep -qE 'mkfs|wipefs|cgpt create' "$f"; then
    echo "repair-boot.sh must never reformat the stick"; return 1
  fi
  grep -q 'cgpt add -i 1 -S 1 -T 1 -P 15' "$f" || { echo "repair must restore the GPT attributes"; return 1; }
}

test_set_cmdline_show_only() {
  local f="$ROOT/scripts/set-cmdline.sh"
  # --show must exit before any write; the write path is behind the SET/ADD checks
  grep -q -- '--show' "$f" || { echo "--show is not implemented"; return 1; }
  grep -q 'Current command line' "$f" || { echo "--show does not print the command line"; return 1; }
}

test_no_write_to_internal_in_any_script() {
  local f rc=0
  while IFS= read -r f; do
    # A literal write to the internal disk would be a catastrophic bug. The
    # direction matters: `dd if=/dev/mmcblk0p2 of=stock.bin` READS the kernel
    # (which phase 12's recovery does, and must be able to do), while
    # `dd of=/dev/mmcblk0` writes. So the match is on of=, not on the device
    # appearing anywhere in the line.
    if grep -nE '(dd[^|;]*of=|mkfs[^ ]*|wipefs[^|;]*)[[:space:]]*(/dev/)?(mmcblk[0-9]|nvme)' "$f" >/dev/null 2>&1; then
      echo "${f#"$ROOT"/} writes to an internal disk path"; rc=1
    fi
    # `->` in a comment is an arrow, not a redirect; comments are not code.
    if grep -nE '(^|[^-])>[[:space:]]*/dev/(mmcblk|nvme)' "$f" 2>/dev/null \
         | grep -vE ':[0-9]+:[[:space:]]*#' >/dev/null; then
      echo "${f#"$ROOT"/} redirects into an internal disk path"; rc=1
    fi
  done < <(find "$ROOT" -name '*.sh' -not -path '*/.git/*' -not -path "$ROOT/tests/*")
  return $rc
}

test_state_file_roundtrip() {
  # the installer's state helpers are inside install-usb.sh; emulate the format
  local state="$TMP/state"
  printf 'STEP_partition=done\nSTICK_PARTUUID=abc\n' > "$state"
  state_get() { awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { if (v != "") print v }' "$state"; }
  assert_eq "done" "$(state_get STEP_partition)" "state read"
  assert_eq "abc"  "$(state_get STICK_PARTUUID)" "state read 2"
  assert_eq ""     "$(state_get STEP_extract)" "missing key is empty"
}

echo "== Script behaviour"
t_run "partition names for sdX, mmcblkX and nvmeX" test_partition_names
t_run "human readable sizes" test_human_sizes
t_run "only block devices are accepted as disks" test_whole_disk_detection
t_run "the internal eMMC is never a USB disk" test_usb_detection_refuses_internal
t_run "the safe-disk guard refuses eMMC and /dev/null" test_mode_000_iface_refused
t_run "installer --help documents the options" test_installer_help
t_run "installer rejects an unknown option" test_installer_rejects_unknown_option
t_run "installer refuses a missing block device" test_installer_refuses_non_block_device
t_run "installer refuses the internal eMMC" test_installer_refuses_eMMC
t_run "shipped scripts are not world-writable" test_installer_is_not_world_writable
t_run "root-only scripts say so" test_scripts_refuse_without_root
t_run "check-usb gives a clear message without a stick" test_check_usb_help_path
t_run "preflight-tarkin.sh stays read-only" test_preflight_is_readonly
t_run "repair-boot.sh never reformats the stick" test_repair_keeps_rootfs
t_run "set-cmdline.sh has a --show path" test_set_cmdline_show_only
t_run "no script writes to an internal disk" test_no_write_to_internal_in_any_script
t_run "the state file format round-trips" test_state_file_roundtrip

echo
t_summary
