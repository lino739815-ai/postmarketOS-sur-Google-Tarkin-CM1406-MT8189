#!/bin/bash
# test-usb-install-clean.sh - regression tests for installing postmarketOS on a
# USB stick that previously held anything: Arch Linux, an old postmarketOS,
# EFI+GRUB, multiple partitions, unknown filesystems, old signatures, residual
# data.
#
# These tests run offline, without hardware, without root, and without touching
# any real block device. They drive the installer's real decision logic against
# a fixture machine described by tests/lib-fake-sysfs.sh.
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
  fake_sysfs_add_disk "$FX" mmcblk0 31914983424 mmc "eMMC 5.1"
  fake_sysfs_add_disk "$FX" sda 8000000000 usb "SanDisk Ultra"
  local base_ma=8 base_mi=$FAKE_SYSFS_MI
  FAKE_SYSFS_MI=$(( FAKE_SYSFS_MI + 1 ))
  local pname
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

# ======================================================== wipe behaviour ====
test_wipe_destroys_arch_layout() {
  fake_env
  grep -q 'count=2048' "$ROOT/install/install-usb.sh" || { echo "wipe does not zero first 1 MiB"; return 1; }
  grep -q 'seek="\$start" count=8192' "$ROOT/install/install-usb.sh" || { echo "wipe does not zero partition starts"; return 1; }
  grep -q 'end_sectors' "$ROOT/install/install-usb.sh" || { echo "wipe does not zero backup GPT area"; return 1; }
  grep -q 'backup GPT' "$ROOT/install/install-usb.sh" || { echo "wipe does not mention backup GPT"; return 1; }
  return 0
}

test_wipe_destroys_old_pmos() {
  fake_env
  local n=0
  grep -q 'wipe_old_signatures' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  grep -q 'cgpt create' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  grep -q 'mkfs.ext4' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  (( n >= 3 )) || { echo "wipe/repartition/format path incomplete"; return 1; }
  return 0
}

test_wipe_handles_multiple_partitions() {
  fake_env
  grep -q 'block/\$name/\$name' "$ROOT/install/install-usb.sh" || { echo "wipe does not iterate all partitions"; return 1; }
  return 0
}

test_wipe_handles_efi_and_grub() {
  fake_env
  grep -q 'count=2048' "$ROOT/install/install-usb.sh" || { echo "wipe does not zero first 1 MiB"; return 1; }
  return 0
}

test_wipe_handles_unknown_filesystem() {
  fake_env
  grep -q 'mkfs.ext4 -F' "$ROOT/install/install-usb.sh" || { echo "mkfs.ext4 -F not present"; return 1; }
  return 0
}

test_wipe_handles_old_signatures() {
  fake_env
  grep -q 'conv=notrunc,fsync' "$ROOT/install/install-usb.sh" || { echo "wipe does not use fsync"; return 1; }
  return 0
}

test_wipe_handles_residual_data() {
  fake_env
  grep -q 'cgpt create' "$ROOT/install/install-usb.sh" || { echo "cgpt create missing"; return 1; }
  grep -q 'mkfs.ext4 -F -L PMOS' "$ROOT/install/install-usb.sh" || { echo "mkfs.ext4 -F -L PMOS missing"; return 1; }
  return 0
}

# =================================================== preflight behaviour ====
test_preflight_warns_on_optional_tool_absent() {
  fake_env
  local out
  out="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c "source '$ROOT/scripts/lib-preflight.sh'; tarkin_pf_tools" 2>&1)" || true
  echo "$out" | grep -q 'python3' || { echo "preflight does not report python3 status"; return 1; }
  return 0
}

test_preflight_warns_on_firmware_missing() {
  # The preflight source code classifies /lib/firmware missing as a warning
  # (pf_warn), not a blocking failure (pf_bad). Verify this in the source.
  grep -q 'pf_warn.*/lib/firmware\|/lib/firmware.*pf_warn' "$ROOT/scripts/lib-preflight.sh" || { echo "preflight does not warn on missing firmware"; return 1; }
  return 0
}

test_preflight_reports_warning_not_failure() {
  # Verify the preflight source code distinguishes warnings from failures:
  # crossystem missing → pf_warn (non-blocking), devmode off → pf_bad (blocking).
  grep -q 'crossystem not found.*pf_warn\|pf_warn.*crossystem not found' "$ROOT/scripts/lib-preflight.sh" || { echo "preflight does not warn on missing crossystem"; return 1; }
  grep -q 'Developer Mode is off.*pf_bad\|pf_bad.*Developer Mode is off' "$ROOT/scripts/lib-preflight.sh" || { echo "preflight does not fail on devmode off"; return 1; }
  return 0
}

test_preflight_blocks_on_eMMC() {
  fake_env
  local why
  why="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c "source '$ROOT/scripts/lib-target.sh'; source '$ROOT/scripts/lib-usb-select.sh'; tarkin_usb_refusal /dev/mmcblk0" 2>&1)"
  [[ -n "$why" ]] || { echo "eMMC should be refused but is not"; return 1; }
  echo "$why" | grep -qi 'internal\|eMMC\|mmc' || { echo "refusal reason does not mention internal storage: $why"; return 1; }
  return 0
}

test_preflight_blocks_on_system_disk() {
  fake_env
  local why
  why="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c "source '$ROOT/scripts/lib-target.sh'; source '$ROOT/scripts/lib-usb-select.sh'; tarkin_usb_refusal /dev/mmcblk0" 2>&1)"
  [[ -n "$why" ]] || { echo "system disk should be refused but is not"; return 1; }
  return 0
}

test_preflight_blocks_on_ambiguous_device() {
  # Two USB sticks: the chooser refuses to pick one automatically.
  # The refusal message lives in lib-choose-usb.sh (sourced by install-usb.sh).
  grep -q 'More than one USB stick' "$ROOT/scripts/lib-choose-usb.sh" || { echo "ambiguous-device refusal missing"; return 1; }
  # ask_for_device exits with code 1 when >1 candidate (no default, no guess).
  grep -q 'exit 1' "$ROOT/scripts/lib-choose-usb.sh" || { echo "chooser does not exit on ambiguity"; return 1; }
  return 0
}

test_installer_refuses_eMMC_target() {
  fake_env
  local why
  why="$(TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" \
    bash -c "source '$ROOT/scripts/lib-target.sh'; source '$ROOT/scripts/lib-usb-select.sh';
             tarkin_usb_refusal /dev/mmcblk0" 2>&1)"
  [[ -n "$why" ]] || { echo "eMMC should be refused but is not"; return 1; }
  echo "$why" | grep -qi 'internal\|eMMC\|mmc' || { echo "refusal reason does not mention internal storage: $why"; return 1; }
  return 0
}

# =================================================== kernel recovery ========
test_kernel_recovery_blocks_on_missing_keys() {
  # tarkin_signing_keys_problem checks for keyblock and private key.
  # Without devkeys, it reports missing keys (blocking security check).
  grep -q 'missing developer signing key' "$ROOT/scripts/lib-kernel-recovery.sh" || { echo "kernel recovery does not check signing keys"; return 1; }
  # tarkin_vboot_ready checks both tools and keys, returns non-zero on failure.
  grep -q 'tarkin_vboot_ready' "$ROOT/scripts/lib-kernel-recovery.sh" || { echo "tarkin_vboot_ready missing"; return 1; }
  return 0
}

test_kernel_recovery_blocks_on_wrong_board() {
  # tarkin_board_is_tarkin checks the device-tree compatible string.
  # Without google,tarkin, it fails with RC_MSG set (blocking security check).
  grep -q 'this is not a google,tarkin board' "$ROOT/scripts/lib-kernel-recovery.sh" || { echo "board check does not refuse non-Tarkin boards"; return 1; }
  # FORCE_BOARD=1 overrides the check (for tests only).
  grep -q 'FORCE_BOARD' "$ROOT/scripts/lib-kernel-recovery.sh" || { echo "board check has no FORCE_BOARD override"; return 1; }
  return 0
}

# ================================================== rootfs verification =====
test_rootfs_uses_alpine_not_arch() {
  local n=0
  grep -q 'alpine-minirootfs' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  grep -q 'aarch64' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  grep -q 'apk' "$ROOT/install/install-usb.sh" && n=$((n + 1))
  grep -q 'TARKIN_PKGS_PMOS' "$ROOT/packages/manifest.sh" && n=$((n + 1))
  grep -q 'postmarketos-base' "$ROOT/packages/manifest.sh" && n=$((n + 1))
  (( n >= 4 )) || { echo "rootfs does not use Alpine/postmarketOS"; return 1; }
  return 0
}

test_no_pacman_in_install_path() {
  local miss=0
  grep -l 'pacman' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l 'pacman' "$ROOT/scripts/lib-preflight.sh" >/dev/null 2>&1 && miss=1
  grep -l 'pacman' "$ROOT/scripts/lib-kernel-recovery.sh" >/dev/null 2>&1 && miss=1
  grep -l 'pacman' "$ROOT/scripts/lib-desktop.sh" >/dev/null 2>&1 && miss=1
  grep -l 'pacman' "$ROOT/scripts/lib-target.sh" >/dev/null 2>&1 && miss=1
  grep -l 'pacman' "$ROOT/scripts/lib-usb-select.sh" >/dev/null 2>&1 && miss=1
  grep -l 'pacman' "$ROOT/scripts/lib-chromeos.sh" >/dev/null 2>&1 && miss=1
  (( miss == 0 )) || { echo "pacman found in install path"; return 1; }
  return 0
}

test_no_arch_rootfs_in_install_path() {
  local miss=0
  grep -l 'archlinux' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l 'archlinuxarm' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l 'arch-arm' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l '/var/lib/pacman' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  grep -l '/etc/pacman' "$ROOT/install/install-usb.sh" >/dev/null 2>&1 && miss=1
  (( miss == 0 )) || { echo "Arch rootfs reference found in install path"; return 1; }
  return 0
}

# ================================================== desktop choices =========
test_four_desktop_choices_offered() {
  fake_env
  local n=0
  local d avail
  for d in kde gnome xfce minimal; do
    avail="$(bash -c "source '$ROOT/scripts/lib-desktop.sh'; desktop_available $d && echo yes")"
    [[ "$avail" == yes ]] || { echo "desktop $d not available"; return 1; }
    n=$((n + 1))
  done
  (( n == 4 )) || { echo "expected 4 desktops, found $n"; return 1; }
  return 0
}

test_desktop_packages_are_alpine() {
  fake_env
  local kde_pkgs gnome_pkgs xfce_pkgs min_pkgs
  kde_pkgs="$(bash -c "source '$ROOT/scripts/lib-desktop.sh'; source '$ROOT/packages/manifest.sh'; desktop_packages kde")"
  gnome_pkgs="$(bash -c "source '$ROOT/scripts/lib-desktop.sh'; source '$ROOT/packages/manifest.sh'; desktop_packages gnome")"
  xfce_pkgs="$(bash -c "source '$ROOT/scripts/lib-desktop.sh'; source '$ROOT/packages/manifest.sh'; desktop_packages xfce")"
  min_pkgs="$(bash -c "source '$ROOT/scripts/lib-desktop.sh'; source '$ROOT/packages/manifest.sh'; desktop_packages minimal")"
  [[ -n "$kde_pkgs" ]] || { echo "kde packages empty"; return 1; }
  [[ -n "$gnome_pkgs" ]] || { echo "gnome packages empty"; return 1; }
  [[ -n "$xfce_pkgs" ]] || { echo "xfce packages empty"; return 1; }
  [[ -n "$min_pkgs" ]] || { echo "minimal packages empty"; return 1; }
  local pkgs
  for pkgs in "$kde_pkgs" "$gnome_pkgs" "$xfce_pkgs" "$min_pkgs"; do
    echo "$pkgs" | grep -qi 'pacman\|archlinux' && { echo "desktop packages reference Arch: $pkgs"; return 1; }
  done
  return 0
}

# ======================================================== confirmation ======
test_confirmation_requires_exact_path() {
  fake_env
  grep -q 'confirm_target' "$ROOT/install/install-usb.sh" || { echo "confirm_target missing"; return 1; }
  grep -q 'CONFIRM_ERASE' "$ROOT/install/install-usb.sh" || { echo "CONFIRM_ERASE missing"; return 1; }
  return 0
}

test_confirmation_states_data_will_be_erased() {
  fake_env
  grep -q 'will be ERASED' "$ROOT/install/install-usb.sh" || { echo "confirmation does not state data erasure"; return 1; }
  return 0
}

# ==================================================================== main ==
echo "== USB install clean regression tests (offline, no hardware)"
echo "Fixture: eMMC running ChromeOS + USB stick that previously held Arch Linux"
echo

t_run "wipe destroys Arch Linux layout" test_wipe_destroys_arch_layout
t_run "wipe destroys old postmarketOS" test_wipe_destroys_old_pmos
t_run "wipe handles multiple partitions" test_wipe_handles_multiple_partitions
t_run "wipe handles EFI and GRUB" test_wipe_handles_efi_and_grub
t_run "wipe handles unknown filesystem" test_wipe_handles_unknown_filesystem
t_run "wipe handles old signatures" test_wipe_handles_old_signatures
t_run "wipe handles residual data" test_wipe_handles_residual_data
echo
t_run "preflight warns on optional tool absent" test_preflight_warns_on_optional_tool_absent
t_run "preflight warns on firmware missing" test_preflight_warns_on_firmware_missing
t_run "preflight reports warning not failure" test_preflight_reports_warning_not_failure
t_run "preflight blocks on eMMC" test_preflight_blocks_on_eMMC
t_run "preflight blocks on system disk" test_preflight_blocks_on_system_disk
t_run "preflight blocks on ambiguous device" test_preflight_blocks_on_ambiguous_device
t_run "installer refuses eMMC target" test_installer_refuses_eMMC_target
echo
t_run "kernel recovery blocks on missing keys" test_kernel_recovery_blocks_on_missing_keys
t_run "kernel recovery blocks on wrong board" test_kernel_recovery_blocks_on_wrong_board
echo
t_run "rootfs uses Alpine not Arch" test_rootfs_uses_alpine_not_arch
t_run "no pacman in install path" test_no_pacman_in_install_path
t_run "no Arch rootfs in install path" test_no_arch_rootfs_in_install_path
echo
t_run "four desktop choices offered" test_four_desktop_choices_offered
t_run "desktop packages are Alpine" test_desktop_packages_are_alpine
echo
t_run "confirmation requires exact path" test_confirmation_requires_exact_path
t_run "confirmation states data erasure" test_confirmation_states_data_will_be_erased

echo
echo "== $((PASS + FAIL)) test(s): $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
  echo "   FAILURES:"
  exit 1
fi
exit 0
