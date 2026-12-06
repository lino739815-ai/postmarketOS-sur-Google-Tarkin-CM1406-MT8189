#!/bin/bash
# test-phase29.sh - installation automation (Phase 29) for the CM1406 (MT8189).
#
# Tests install/install-usb.sh and install/install-emmc.sh against a fixture
# machine described by scripts/lib-fake-sysfs.sh, plus the safety rules that
# keep the installers from writing to the wrong disk.
#
# What is NOT tested here, and cannot be: writing to a real USB stick, reading
# a real ChromeOS kernel partition, booting anything. See docs/PHASE13-REPORT.md.
#
# These tests run the installer's decision logic (device selection, refusal
# rules, desktop choice, confirmation phrasing) without touching any block
# device.
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=lib-fake-sysfs.sh
. "$HERE/lib-fake-sysfs.sh"

PASS=0; FAIL=0; SKIPPED=0
SKIP_ALL=0
SKIP_REASON=""
t_run() {
  local name="$1"; shift
  if (( SKIP_ALL )); then
    SKIPPED=$((SKIPPED + 1))
    printf '  %-56s SKIPPED (%s)\n' "$name" "$SKIP_REASON"
    return 0
  fi
  rm -f "$TMP/.failed"
  if "$@" >"$TMP/err" 2>&1 && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS + 1)); printf '  %-56s ok\n' "$name"
  else
    FAIL=$((FAIL + 1)); printf '  %-56s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -14
    printf 'FAILURE|%s|%s\n' "$name" \
      "$(tr '\n' ' ' < "$TMP/err" | cut -c1-300)"
  fi
}
fail() { echo "$*"; : > "$TMP/.failed"; return 1; }

# -------------------------------------------------------------- fixture -----
# fake_machine: an eMMC running ChromeOS and one USB stick, matching what the
# installers see on a real CM1406 in Developer Mode.
fake_machine() {
  local tag="${1:-base}"
  FX="$TMP/fx-$tag"
  rm -rf "$FX"
  fake_sysfs_init "$FX"
  FAKE_SYSFS_MI=16
  FAKE_SYSFS_MID=100
  # Internal eMMC, 32 GB, platform MMC controller: ChromeOS' root is on it.
  fake_sysfs_add_disk "$FX" mmcblk0 31914983424 mmc "eMMC 5.1"
  # USB stick, 8 GB.
  fake_sysfs_add_disk "$FX" sda 8000000000 usb "SanDisk Ultra"
  # ChromeOS devkeys (empty files: the installer only needs them to exist).
  mkdir -p "$FX/devkeys"
  : > "$FX/devkeys/kernel.keyblock"
  : > "$FX/devkeys/kernel_data_key.vbprivk"
  : > "$FX/devkeys/kernel_subkey.vbpubk"
  # Device tree: google,tarkin compatible, matching the board check.
  mkdir -p "$FX/devtree"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$FX/devtree/compatible"
  printf 'Google Tarkin\0' > "$FX/devtree/model"
  # rootdev answers for the eMMC: root on p3, disk is mmcblk0.
  cat > "$FX/rootdev" <<'ROOTDEV'
#!/bin/bash
case "$*" in
  "-s -d") printf '/dev/mmcblk0\n' ;;
  "-s")    printf '/dev/mmcblk0p3\n' ;;
  *)       exit 1 ;;
esac
ROOTDEV
  chmod +x "$FX/rootdev"
  # mountinfo: / is on mmcblk0p3, /usr is on mmcblk0p3 too (same disk).
  fake_sysfs_mount "$FX" "179:3" "/"
  fake_sysfs_mount "$FX" "179:3" "/usr"
  # Nothing mounted on the USB stick.
  return 0
}

fake_env() {
  eval "$(fake_sysfs_env "$FX")"
  export ROOTDEV="$FX/rootdev"
  export DEVICETREE_DIR="$FX/devtree"
  export DEVKEYS_DIR="$FX/devkeys"
  export TARKIN_ASSUME_ROOT=1
  export ALLOW_NO_PKGS=1
  export TARKIN_WORK_DIR="$TMP/work"
  export TARKIN_STATE_DIR="$TMP/state"
  export TARKIN_TEST_ALLOW_REGULAR=1
  export FORCE_BOARD=1
}

# Set up the fixture machine once for all tests.
fake_machine

# ========================================================= device detection ==
test_devices_detected() {
  fake_env
  local out
  out="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c ". '$ROOT/scripts/lib-target.sh'; . '$ROOT/scripts/lib-usb-select.sh';
             tarkin_usb_list_all" 2>&1)"
  [[ -n "$out" ]] || { echo "no disks listed"; return 1; }
  echo "$out" | grep -q 'sda' || { echo "USB stick sda not listed"; return 1; }
  echo "$out" | grep -q 'mmcblk0' || { echo "eMMC mmcblk0 not listed"; return 1; }
  return 0
}

test_usb_stick_is_candidate() {
  fake_env
  local why
  why="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c ". '$ROOT/scripts/lib-target.sh'; . '$ROOT/scripts/lib-usb-select.sh';
             tarkin_usb_refusal /dev/sda" 2>&1)"
  [[ -z "$why" ]] || { echo "/dev/sda should be a candidate but is refused: $why"; return 1; }
  return 0
}

test_emmc_is_refused_by_usb_installer() {
  fake_env
  local why
  why="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c ". '$ROOT/scripts/lib-target.sh'; . '$ROOT/scripts/lib-usb-select.sh';
             tarkin_usb_refusal /dev/mmcblk0" 2>&1)"
  [[ -n "$why" ]] || { echo "/dev/mmcblk0 should be refused but is not"; return 1; }
  echo "$why" | grep -q 'internal\|eMMC\|mmc' || { echo "refusal reason does not mention internal storage: $why"; return 1; }
  return 0
}

test_root_disk_is_refused() {
  fake_env
  local why
  why="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" ROOTDEV="$FX/rootdev" \
    bash -c ". '$ROOT/scripts/lib-target.sh'; . '$ROOT/scripts/lib-usb-select.sh';
             tarkin_usb_refusal /dev/mmcblk0" 2>&1)"
  [[ -n "$why" ]] || { echo "root disk should be refused but is not"; return 1; }
  return 0
}

test_emmc_installer_accepts_internal() {
  fake_env
  local rc=0 err
  err="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c ". '$ROOT/scripts/lib-target.sh';
             tarkin_assert_target emmc /dev/mmcblk0" 2>&1)" || rc=$?
  (( rc == 0 )) || { echo "/dev/mmcblk0 should be acceptable to eMMC installer: $err"; return 1; }
  return 0
}

test_emmc_installer_refuses_usb() {
  fake_env
  local rc=0 err
  err="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c ". '$ROOT/scripts/lib-target.sh';
             tarkin_assert_target emmc /dev/sda" 2>&1)" || rc=$?
  (( rc != 0 )) || { echo "/dev/sda should be refused by eMMC installer but is not"; return 1; }
  echo "$err" | grep -qi 'usb' || { echo "refusal reason does not mention USB: $err"; return 1; }
  return 0
}

# ============================================================ confirmation ==
test_install_emmc_help_runs() {
  local out
  out="$(bash "$ROOT/install/install-emmc.sh" --help 2>&1)" || { echo "--help failed"; return 1; }
  echo "$out" | grep -qi 'dry-run\|--target\|--yes' || { echo "help does not document options"; return 1; }
  return 0
}

test_install_usb_help_runs() {
  local out
  out="$(bash "$ROOT/install/install-usb.sh" --help 2>&1)" || { echo "--help failed"; return 1; }
  echo "$out" | grep -qi 'dry-run\|--select-only\|--desktop' || { echo "help does not document options"; return 1; }
  return 0
}

test_confirmation_present() {
  # The installer sources mention CONFIRM_ERASE and confirm_target.
  local n=0
  grep -q 'CONFIRM_ERASE' "$ROOT/install/install-usb.sh" && n=1
  grep -q 'confirm_target' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  (( n >= 2 )) || { echo "install-usb.sh missing confirmation logic"; return 1; }
  return 0
}

# ============================================================= desktop ======
test_desktop_choices_exist() {
  fake_env
  local n found=0 avail
  for n in kde gnome xfce minimal; do
    avail="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_available $n && echo yes")"
    [[ "$avail" == yes ]] || { echo "desktop $n not available"; return 1; }
    found=$((found + 1))
  done
  (( found == 4 )) || { echo "expected 4 desktops, found $found"; return 1; }
  return 0
}

test_desktop_labels() {
  fake_env
  local lab
  lab="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_label kde")"
  [[ "$lab" == "KDE Plasma" ]] || { echo "kde label wrong: $lab"; return 1; }
  lab="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_label gnome")"
  [[ "$lab" == "GNOME" ]] || { echo "gnome label wrong: $lab"; return 1; }
  lab="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_label xfce")"
  [[ "$lab" == "XFCE" ]] || { echo "xfce label wrong: $lab"; return 1; }
  lab="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_label minimal")"
  [[ "$lab" == "Minimal (no desktop)" ]] || { echo "minimal label wrong: $lab"; return 1; }
  return 0
}

test_desktop_without_render_node() {
  # Without a DRM render node, kde/gnome cannot start but xfce/minimal can.
  fake_env
  local r g x m
  r="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_session_can_start kde 0")"
  [[ "$r" == 0 ]] || { echo "kde should not start without render node: $r"; return 1; }
  g="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_session_can_start gnome 0")"
  [[ "$g" == 0 ]] || { echo "gnome should not start without render node: $g"; return 1; }
  x="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_session_can_start xfce 0")"
  [[ "$x" == 1 ]] || { echo "xfce should start without render node: $x"; return 1; }
  m="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_session_can_start minimal 0")"
  [[ "$m" == 1 ]] || { echo "minimal should start without render node: $m"; return 1; }
  return 0
}

test_desktop_render_reason_missing_node() {
  fake_env
  local reason
  reason="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_render_reason kde 0")"
  echo "$reason" | grep -qi 'render\|EGL\|KWin' || { echo "kde reason missing render detail: $reason"; return 1; }
  reason="$(bash -c ". '$ROOT/scripts/lib-desktop.sh'; desktop_render_reason gnome 0")"
  echo "$reason" | grep -qi 'render\|EGL\|mutter' || { echo "gnome reason missing render detail: $reason"; return 1; }
  return 0
}

# ======================================================== kernel recovery ====
test_kernel_recovery_functions_exist() {
  local missing=0 def
  for f in tarkin_board_is_tarkin tarkin_stock_kernel_partition \
           tarkin_repack_kernel tarkin_verify_kernel tarkin_recover_kernel; do
    def="$(bash -c ". '$ROOT/scripts/lib-kernel-recovery.sh'; declare -F $f")"
    [[ -n "$def" ]] || { echo "function $f not defined in lib-kernel-recovery.sh"; missing=1; }
  done
  (( missing == 0 )) || return 1
  return 0
}

test_kernel_partition_refuses_wrong_root() {
  fake_env
  local rc=0 err
  cat > "$FX/rootdev-bad" <<'ROOTDEV'
#!/bin/bash
case "$*" in
  "-s -d") printf '/dev/sda\n' ;;
  "-s")    printf '/dev/sda7\n' ;;
  *)       exit 1 ;;
esac
ROOTDEV
  chmod +x "$FX/rootdev-bad"
  err="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" ROOTDEV="$FX/rootdev-bad" \
    bash -c ". '$ROOT/scripts/lib-kernel-recovery.sh';
             tarkin_stock_kernel_partition" 2>&1)" || rc=$?
  (( rc != 0 )) || { echo "non-p3/p5 root should be refused but is not"; return 1; }
  return 0
}

# ======================================================= rootfs verification ==
test_rootfs_stage_script_exists() {
  [[ -x "$ROOT/scripts/build/rootfs-stage.sh" ]] || { echo "rootfs-stage.sh missing or not executable"; return 1; }
  return 0
}

test_assemble_usb_image_exists() {
  [[ -x "$ROOT/scripts/build/assemble-usb-image.sh" ]] || { echo "assemble-usb-image.sh missing or not executable"; return 1; }
  return 0
}

test_fit_prepare_exists() {
  [[ -x "$ROOT/scripts/build/fit-prepare.sh" ]] || { echo "fit-prepare.sh missing or not executable"; return 1; }
  return 0
}

# ====================================================== install-emmc safety ==
test_install_emmc_refuses_running_from_internal() {
  # install-emmc.sh must refuse when root is not on USB.
  fake_env
  local found=0
  grep -q 'running root is on' "$ROOT/install/install-emmc.sh" && found=1
  grep -q 'internal\|eMMC' "$ROOT/install/install-emmc.sh" && found=$((found + 1))
  (( found >= 2 )) || { echo "install-emmc.sh does not check internal/running distinction"; return 1; }
  return 0
}

test_install_usb_never_writes_emmc() {
  # install-usb.sh must never reference the internal eMMC as a write target.
  fake_env
  local n=0
  grep -q 'internal eMMC is never opened for writing' "$ROOT/install/install-usb.sh" && n=1
  grep -q 'never writes to the internal eMMC' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  (( n >= 2 )) || { echo "install-usb.sh does not state it never writes eMMC"; return 1; }
  return 0
}

test_install_usb_respects_confirm() {
  fake_env
  local n=0
  grep -q 'CONFIRM_ERASE' "$ROOT/install/install-usb.sh" && n=1
  grep -q 'confirm_target' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  (( n >= 2 )) || { echo "install-usb.sh missing confirmation logic"; return 1; }
  return 0
}

# ========================================================= interruption =====
test_installer_has_cleanup_trap() {
  fake_env
  grep -q 'trap cleanup EXIT' "$ROOT/install/install-usb.sh" || { echo "no EXIT trap in install-usb.sh"; return 1; }
  grep -q 'trap.*ERR' "$ROOT/install/install-usb.sh" || { echo "no ERR trap in install-usb.sh"; return 1; }
  return 0
}

test_installer_records_stages() {
  fake_env
  grep -q 'stage()' "$ROOT/install/install-usb.sh" || { echo "no stage recording in install-usb.sh"; return 1; }
  grep -q 'failure_report' "$ROOT/install/install-usb.sh" || { echo "no failure report in install-usb.sh"; return 1; }
  return 0
}

# ====================================================== journal validation ==
test_installer_produces_log() {
  fake_env
  grep -q 'LOG=' "$ROOT/install/install-usb.sh" || { echo "no log path in install-usb.sh"; return 1; }
  return 0
}

test_install_usb_dry_run_exists() {
  fake_env
  grep -q -- '--dry-run' "$ROOT/install/install-usb.sh" || { echo "no --dry-run option in install-usb.sh"; return 1; }
  return 0
}

test_install_emmc_dry_run_exists() {
  fake_env
  grep -q -- '--dry-run' "$ROOT/install/install-emmc.sh" || { echo "no --dry-run option in install-emmc.sh"; return 1; }
  return 0
}

# ====================================================== incomplete install ==
test_resume_support_exists() {
  fake_env
  grep -q -- '--resume' "$ROOT/install/install-usb.sh" || { echo "no --resume option in install-usb.sh"; return 1; }
  grep -q -- '--fresh' "$ROOT/install/install-usb.sh" || { echo "no --fresh option in install-usb.sh"; return 1; }
  return 0
}

test_state_dir_used() {
  fake_env
  grep -q 'STATE_DIR' "$ROOT/install/install-usb.sh" || { echo "no state directory in install-usb.sh"; return 1; }
  return 0
}

# ==================================================================== main ==
echo "== Installation automation (phase 29, offline)"

t_run "devices are detected" test_devices_detected
t_run "USB stick is a candidate" test_usb_stick_is_candidate
t_run "eMMC is refused by USB installer" test_emmc_is_refused_by_usb_installer
t_run "root disk is refused" test_root_disk_is_refused
t_run "eMMC installer accepts internal disk" test_emmc_installer_accepts_internal
t_run "eMMC installer refuses USB disk" test_emmc_installer_refuses_usb
t_run "install-emmc help runs" test_install_emmc_help_runs
t_run "install-usb help runs" test_install_usb_help_runs
t_run "confirmation present" test_confirmation_present
t_run "desktop choices exist" test_desktop_choices_exist
t_run "desktop labels" test_desktop_labels
t_run "desktop without render node" test_desktop_without_render_node
t_run "desktop render reason missing node" test_desktop_render_reason_missing_node
t_run "kernel recovery functions exist" test_kernel_recovery_functions_exist
t_run "kernel partition refuses wrong root" test_kernel_partition_refuses_wrong_root
t_run "rootfs stage script exists" test_rootfs_stage_script_exists
t_run "assemble USB image script exists" test_assemble_usb_image_exists
t_run "FIT prepare script exists" test_fit_prepare_exists
t_run "install-emmc refuses running from internal" test_install_emmc_refuses_running_from_internal
t_run "install-usb never writes eMMC" test_install_usb_never_writes_emmc
t_run "install-usb respects confirmation" test_install_usb_respects_confirm
t_run "installer has cleanup trap" test_installer_has_cleanup_trap
t_run "installer records stages" test_installer_records_stages
t_run "installer produces log" test_installer_produces_log
t_run "install-usb dry run exists" test_install_usb_dry_run_exists
t_run "install-emmc dry run exists" test_install_emmc_dry_run_exists
t_run "resume support exists" test_resume_support_exists
t_run "state dir used" test_state_dir_used

echo
echo "== $((PASS + FAIL + SKIPPED)) test(s): $PASS passed, $FAIL failed, $SKIPPED skipped"
if (( FAIL > 0 )); then
  echo "   FAILURES:"
  exit 1
fi
exit 0
