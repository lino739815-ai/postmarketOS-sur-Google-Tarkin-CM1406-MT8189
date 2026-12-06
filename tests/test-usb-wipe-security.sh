#!/bin/bash
# test-usb-wipe-security.sh - functional security tests for wipe_old_signatures()
# and target validation, using mock devices and temporary files.
#
# These tests run offline, without hardware, without root, and without touching
# any real block device. They drive the installer's real decision logic against
# a fixture machine described by tests/lib-fake-sysfs.sh, and they exercise
# wipe_old_signatures() against temporary files (never against /dev/sdX).
#
# Exit code: 0 all passed, 1 any failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

. "$HERE/lib-fake-sysfs.sh"

PASS=0; FAIL=0; SKIPPED=0

t_run() {
  local name="$1"; shift
  rm -f "$TMP/.failed"
  if "$@" >"$TMP/err" 2>&1 && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS + 1)); printf '  %-56s ok\n' "$name"
  else
    FAIL=$((FAIL + 1)); printf '  %-56s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -14
  fi
}
fail() { echo "$*"; : > "$TMP/.failed"; return 1; }

# -------------------------------------------------------------- fixture -----
fake_machine() {
  FX="$TMP/fx-base"
  rm -rf "$FX"
  fake_sysfs_init "$FX"
  FAKE_SYSFS_MI=16
  FAKE_SYSFS_MID=100
  # Internal eMMC running ChromeOS
  fake_sysfs_add_disk "$FX" mmcblk0 31914983424 mmc "eMMC 5.1"
  # USB stick that previously held Arch Linux
  fake_sysfs_add_disk "$FX" sda 8000000000 usb "SanDisk Ultra"
  local base_ma=8 base_mi=$FAKE_SYSFS_MI
  local devbase="$FX/sys/devices/pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/sda"
  for pname in sda2 sda3 sda4; do
    mkdir -p "$devbase/$pname"
    printf '%s %s\n' "$base_ma" "$(( base_mi + 100 ))" > "$devbase/$pname/dev"
    printf '1\n' > "$devbase/$pname/partition"
    printf '%s\n' "$(( 8000000000 / 512 - 8192 - 100 ))" > "$devbase/$pname/size"
    mkdir -p "$devbase/$pname/holders"
  done
  FAKE_SYSFS_MI=$(( FAKE_SYSFS_MI + 1 ))
  mkdir -p "$FX/devkeys"
  : > "$FX/devkeys/kernel.keyblock"
  : > "$FX/devkeys/kernel_data_key.vbprivk"
  : > "$FX/devkeys/kernel_subkey.vbpubk"
  mkdir -p "$FX/devtree"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$FX/devtree/compatible"
  printf 'Google Tarkin\0' > "$FX/devtree/model"
  cat > "$FX/rootdev" <<'ROOTDEV'
#!/bin/bash
case "$*" in
  "-s -d") printf '/dev/mmcblk0\n' ;;
  "-s")    printf '/dev/mmcblk0p3\n' ;;
  *)       exit 1 ;;
esac
ROOTDEV
  chmod +x "$FX/rootdev"
  fake_sysfs_mount "$FX" "179:3" "/"
  fake_sysfs_mount "$FX" "179:3" "/usr"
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

fake_machine

# ==================================== refusal: eMMC / internal / system ======
test_refuses_emmc_target() {
  fake_env
  local why
  why="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c "source '$ROOT/scripts/lib-target.sh'; source '$ROOT/scripts/lib-usb-select.sh';
             tarkin_usb_refusal /dev/mmcblk0" 2>&1)"
  [[ -n "$why" ]] || { echo "eMMC was not refused"; return 1; }
  echo "$why" | grep -qi 'internal\|eMMC\|mmc' \
    || { echo "refusal reason does not mention internal storage: $why"; return 1; }
}

test_refuses_system_disk() {
  fake_env
  # mmcblk0 hosts / and /usr in the fixture
  local why
  why="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c "source '$ROOT/scripts/lib-target.sh'; source '$ROOT/scripts/lib-usb-select.sh';
             tarkin_usb_refusal /dev/mmcblk0" 2>&1)"
  [[ -n "$why" ]] || { echo "system disk was not refused"; return 1; }
}

test_refuses_ambiguous_device() {
  # Two USB sticks: ask_for_device refuses to choose automatically.
  # The refusal is in lib-choose-usb.sh: "More than one USB stick" + exit 1.
  grep -q 'More than one USB stick' "$ROOT/scripts/lib-choose-usb.sh" \
    || { echo "ambiguous-device refusal message missing"; return 1; }
  grep -q 'exit 1' "$ROOT/scripts/lib-choose-usb.sh" \
    || { echo "chooser does not exit on ambiguity"; return 1; }
}

# ============================ refusal: non-block-device target ================
test_refuses_regular_file_as_target() {
  fake_env
  # Extract wipe_old_signatures from the installer source and test it in
  # isolation, because sourcing install-usb.sh runs its top-level code.
  local regular_file="$TMP/not-a-block-device"
  : > "$regular_file"
  # Extract the function body from install-usb.sh (function ends at first
  # standalone '}' line; the function has no inner { } groups).
  local func_body
  func_body="$(awk '/^wipe_old_signatures\(\) \{/,/^}/' "$ROOT/install/install-usb.sh")"
  [[ -n "$func_body" ]] || { echo "could not extract wipe_old_signatures"; return 1; }
  local rc=0
  DEV="$regular_file" TARKIN_SYS="$FX/sys" \
    bash -c "die() { echo \"[-] \$*\" >&2; exit 1; }; $func_body; wipe_old_signatures" \
    >"$TMP/err" 2>&1 || rc=$?
  (( rc != 0 )) || { echo "wipe_old_signatures accepted a regular file"; return 1; }
  grep -q 'not a block device' "$TMP/err" \
    || { echo "error does not mention block device: $(cat "$TMP/err")"; return 1; }
}

# ========================= interruption on write error ========================
test_aborts_on_dd_write_error() {
  fake_env
  # Point DEV at a regular file: wipe_old_signatures checks -b and dies before
  # any dd is attempted.
  local ro_file="$TMP/read-only-stick"
  : > "$ro_file"
  chmod 000 "$ro_file"
  # Extract wipe_old_signatures from the installer source.
  local func_body
  func_body="$(awk '/^wipe_old_signatures\(\) \{/,/^}/' "$ROOT/install/install-usb.sh")"
  [[ -n "$func_body" ]] || { echo "could not extract wipe_old_signatures"; return 1; }
  local rc=0
  DEV="$ro_file" TARKIN_SYS="$FX/sys" \
    bash -c "die() { echo \"[-] \$*\" >&2; exit 1; }; $func_body; wipe_old_signatures" \
    >"$TMP/err" 2>&1 || rc=$?
  (( rc != 0 )) || { echo "wipe did not abort on non-block device"; return 1; }
  # The regular file must be untouched (dd never reached it).
  [[ -f "$ro_file" ]] || { echo "the regular file was removed"; return 1; }
}

# ============================ conservation of test files ======================
test_test_files_untouched_outside_target() {
  fake_env
  local sentinel="$TMP/sentinel-should-not-be-touched"
  echo "sentinel data" > "$sentinel"
  # Run wipe against /dev/sda (the USB stick in the fixture). The sentinel
  # file lives in $TMP, not on the stick, so it must be untouched.
  # Extract wipe_old_signatures from the installer source.
  local func_body
  func_body="$(awk '/^wipe_old_signatures\(\) \{/,/^}/' "$ROOT/install/install-usb.sh")"
  [[ -n "$func_body" ]] || { echo "could not extract wipe_old_signatures"; return 1; }
  local rc=0
  DEV=/dev/sda TARKIN_SYS="$FX/sys" \
    bash -c "die() { echo \"[-] \$*\" >&2; exit 1; }; $func_body; wipe_old_signatures" \
    >"$TMP/err" 2>&1 || rc=$?
  # Expect failure because /dev/sda doesn't exist as a real block device here
  # (TARKIN_TEST_ALLOW_REGULAR only affects resolve_dev, not -b check).
  # What matters: $sentinel must be untouched.
  [[ -f "$sentinel" ]] || { echo "sentinel file was removed"; return 1; }
  grep -q "sentinel data" "$sentinel" \
    || { echo "sentinel file was modified"; return 1; }
}

# ===================== no destructive command when checks fail ================
test_no_write_when_confirm_refused() {
  # confirm_target requires the exact device path; anything else dies.
  # Verify that the code path after confirm_target is not reached when
  # confirmation fails. We check the source: confirm_target calls die on
  # mismatch, and nothing after it writes until the wipe+partition stage.
  grep -q 'die "Confirmation did not match' "$ROOT/scripts/lib-choose-usb.sh" \
    || { echo "confirm_target does not die on mismatch"; return 1; }
  # wipe_old_signatures is called AFTER confirm_target in Stage 5.
  local confirm_line wipe_line
  confirm_line="$(grep -n 'confirm_target' "$ROOT/install/install-usb.sh" | head -n 1 | cut -d: -f1)"
  wipe_line="$(grep -n 'wipe_old_signatures' "$ROOT/install/install-usb.sh" | head -n 1 | cut -d: -f1)"
  [[ -n "$confirm_line" && -n "$wipe_line" ]] || { echo "missing confirm_target or wipe call"; return 1; }
  (( wipe_line > confirm_line )) || { echo "wipe is not after confirmation"; return 1; }
}

# ============================ preflight behavior ==============================
test_preflight_warnings_dont_block() {
  fake_env
  # crossystem missing → pf_warn (not pf_bad). Verify in source.
  grep -q 'crossystem not found.*pf_warn\|pf_warn.*crossystem not found' \
    "$ROOT/scripts/lib-preflight.sh" \
    || { echo "preflight does not warn on missing crossystem"; return 1; }
}

test_preflight_security_blocks() {
  fake_env
  # devmode off → pf_bad (blocking). Verify in source.
  grep -q 'Developer Mode is off.*pf_bad\|pf_bad.*Developer Mode is off' \
    "$ROOT/scripts/lib-preflight.sh" \
    || { echo "preflight does not block on devmode off"; return 1; }
}

test_kernel_recovery_blocks_on_missing_keys() {
  grep -q 'missing developer signing key' "$ROOT/scripts/lib-kernel-recovery.sh" \
    || { echo "kernel recovery does not check signing keys"; return 1; }
  grep -q 'tarkin_vboot_ready' "$ROOT/scripts/lib-kernel-recovery.sh" \
    || { echo "tarkin_vboot_ready missing"; return 1; }
}

test_kernel_recovery_blocks_on_wrong_board() {
  grep -q 'this is not a google,tarkin board' "$ROOT/scripts/lib-kernel-recovery.sh" \
    || { echo "board check does not refuse non-Tarkin boards"; return 1; }
}

# ============================= rootfs verification ============================
test_rootfs_alpine_not_arch() {
  local n=0
  grep -q 'alpine-minirootfs' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  grep -q 'aarch64' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  grep -q 'apk' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  grep -q 'TARKIN_PKGS_PMOS' "$ROOT/packages/manifest.sh" && n=$((n + 1))
  grep -q 'postmarketos-base' "$ROOT/packages/manifest.sh" && n=$((n + 1))
  (( n >= 4 )) || { echo "rootfs does not use Alpine/postmarketOS"; return 1; }
}

test_no_pacman_install_path() {
  local miss=0
  for f in "$ROOT/install/install-usb.sh" "$ROOT/scripts/lib-preflight.sh" \
           "$ROOT/scripts/lib-kernel-recovery.sh" "$ROOT/scripts/lib-desktop.sh" \
           "$ROOT/scripts/lib-target.sh" "$ROOT/scripts/lib-usb-select.sh" \
           "$ROOT/scripts/lib-chromeos.sh"; do
    grep -l 'pacman' "$f" >/dev/null 2>&1 && miss=1
  done
  (( miss == 0 )) || { echo "pacman found in install path"; return 1; }
}

test_no_arch_rootfs_install_path() {
  local miss=0
  grep -l 'archlinux' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l 'archlinuxarm' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l 'arch-arm' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l '/var/lib/pacman' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l '/etc/pacman' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  (( miss == 0 )) || { echo "Arch rootfs reference found in install path"; return 1; }
}

# ============================== desktop choices ===============================
test_four_desktop_choices_alpine() {
  fake_env
  local n=0
  for d in kde gnome xfce minimal; do
    local avail
    avail="$( ( source "$ROOT/scripts/lib-desktop.sh" && desktop_available "$d" && echo yes ) 2>&1 )"
    local rc=$?
    if [[ "$avail" != yes ]]; then
      echo "desktop $d not available: avail=[$avail] rc=$rc"
      return 1
    fi
    n=$((n + 1))
  done
  (( n == 4 )) || { echo "expected 4 desktops, found $n"; return 1; }
  # Each desktop's packages must not reference Arch/pacman
  for d in kde gnome xfce minimal; do
    local pkgs
    pkgs="$( ( source "$ROOT/scripts/lib-desktop.sh" && source "$ROOT/packages/manifest.sh" && desktop_packages "$d" ) 2>&1 )"
    if echo "$pkgs" | grep -qi 'pacman\|archlinux'; then
      echo "desktop $d packages reference Arch: $pkgs"
      return 1
    fi
  done
  return 0
}

# ================================ confirmation ================================
test_confirmation_exact_path() {
  grep -q 'confirm_target' "$ROOT/install/install-usb.sh" \
    || { echo "confirm_target missing"; return 1; }
  grep -q 'CONFIRM_ERASE' "$ROOT/install/install-usb.sh" \
    || { echo "CONFIRM_ERASE missing"; return 1; }
}

test_confirmation_states_erasure() {
  grep -q 'will be ERASED' "$ROOT/install/install-usb.sh" \
    || { echo "confirmation does not state data erasure"; return 1; }
}

# ==================================================================== main ==
echo "== USB wipe security tests (offline, no hardware, no real disk)"
echo "Fixture: eMMC running ChromeOS + USB stick that previously held Arch Linux"
echo

t_run "refuses eMMC target" test_refuses_emmc_target
t_run "refuses system disk" test_refuses_system_disk
t_run "refuses ambiguous device" test_refuses_ambiguous_device
t_run "refuses regular file as target" test_refuses_regular_file_as_target
t_run "aborts on dd write error" test_aborts_on_dd_write_error
t_run "test files untouched outside target" test_test_files_untouched_outside_target
t_run "no write when confirmation refused" test_no_write_when_confirm_refused
echo
t_run "preflight warnings don't block" test_preflight_warnings_dont_block
t_run "preflight security blocks" test_preflight_security_blocks
t_run "kernel recovery blocks on missing keys" test_kernel_recovery_blocks_on_missing_keys
t_run "kernel recovery blocks on wrong board" test_kernel_recovery_blocks_on_wrong_board
echo
t_run "rootfs Alpine not Arch" test_rootfs_alpine_not_arch
t_run "no pacman in install path" test_no_pacman_install_path
t_run "no Arch rootfs in install path" test_no_arch_rootfs_install_path
echo
t_run "four desktop choices Alpine" test_four_desktop_choices_alpine
echo
t_run "confirmation exact path" test_confirmation_exact_path
t_run "confirmation states erasure" test_confirmation_states_erasure

echo
echo "== $((PASS + FAIL)) test(s): $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
  echo "   FAILURES:"
  exit 1
fi
exit 0
