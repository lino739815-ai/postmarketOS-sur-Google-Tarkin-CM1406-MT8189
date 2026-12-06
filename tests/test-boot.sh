#!/bin/bash
# test-boot.sh - the boot chain invariants, without hardware.
#
# Checks the GPT layout maths, the kernel partition GUID, the command line, the
# re-signing flags, and that the installer uses all of them consistently. A
# mistake here is a stick that does not boot, so these are the tests that matter
# most; they run offline against the source.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=../scripts/lib-tarkin.sh
. "$ROOT/scripts/lib-tarkin.sh"

INSTALLER="$ROOT/install/install-usb.sh"

test_kernel_guid() {
  assert_eq "fe3a2a5d-4f32-41a7-b725-accc3285a309" "$TARKIN_KERNEL_TYPE_GUID" \
    "ChromeOS kernel partition type GUID"
}

test_kernel_guid_used() {
  # the installer must take the GUID from the library, not hardcode another one
  assert_grep 'cgpt add -i 1 -t kernel' "$INSTALLER" \
    "the kernel partition must be created with -t kernel"
  assert_grep 'cgpt add -i 1 -S 1 -T 1 -P 15' "$INSTALLER" \
    "the kernel partition must be marked successful, 1 try, priority 15"
}

test_layout_maths() {
  # 8192 (start) + 131072 (64 MiB) = 139264
  assert_eq "139264" "$TARKIN_ROOT_START" "root partition start sector"
  # the kernel partition must hold the ~14 MB FIT with room to spare
  assert_eq "64" "$((TARKIN_KPART_SECTORS * 512 / 1024 / 1024))" \
    "kernel partition size in MiB"
}

test_layout_fits_small_stick() {
  # the installer requires 4 GiB; the root partition must be at least 3 GiB there
  local total=$((4 * 1024 * 1024 * 1024 / 512))
  local root_sectors=$((total - TARKIN_ROOT_START - TARKIN_GP_TAIL))
  local root_gib=$((root_sectors / 2 / 1024 / 1024))
  [[ "$root_gib" -ge 3 ]] || { echo "root partition would be ${root_gib} GiB on a 4 GiB stick"; return 1; }
}

test_root_label() {
  assert_eq "PMOS" "$TARKIN_ROOT_LABEL" "root filesystem label"
  assert_grep 'mkfs.ext4 -F -L PMOS' "$INSTALLER" "mkfs must use the PMOS label"
  # detection of a Tarkin stick relies on this label (scripts/lib-chromeos.sh)
  assert_grep '== PMOS' "$ROOT/scripts/lib-chromeos.sh" \
    "stick detection must look for the PMOS label"
}

test_cmdline_content() {
  local opt
  for opt in rootwait noinitrd init=/sbin/init net.ifnames=0; do
    case " $TARKIN_CMDLINE " in
      *" $opt "*) ;;
      *) echo "kernel command line is missing $opt"; return 1 ;;
    esac
  done
  # %U is substituted by vboot; PARTNROFF=1 must follow it
  case "$TARKIN_CMDLINE" in
    *'root=PARTUUID=%U/PARTNROFF=1'*) ;;
    *) echo "root= must use PARTUUID=%U/PARTNROFF=1"; return 1 ;;
  esac
  # the LSM list must not include the ChromeOS-only modules a musl rootfs has no policy for
  case "$TARKIN_CMDLINE" in
    *'lsm=capability,landlock,yama,bpf'*) ;;
    *) echo "unexpected LSM list"; return 1 ;;
  esac
}

test_resign_flags_zero() {
  # --flags 0 boots; --flags 0x1 freezes the board after "jumping to kernel".
  #
  # Phase 12 collapsed four copies of the repack into one function, so the flag
  # is asserted where it is now written, and every caller is asserted to go
  # through that function rather than reimplementing it.
  local lib="$ROOT/scripts/lib-kernel-recovery.sh"
  assert_grep '\-\-flags 0' "$lib" "lib-kernel-recovery.sh must repack with --flags 0"
  local f
  for f in "$INSTALLER" "$ROOT/scripts/repair-boot.sh" "$ROOT/scripts/set-cmdline.sh" \
           "$ROOT/scripts/chromeos/repack-kernel.sh"; do
    grep -qE 'tarkin_repack_kernel|tarkin_recover_kernel' "$f" \
      || { echo "${f#"$ROOT"/} does not repack through the shared function"; return 1; }
    if grep -qE 'vbutil_kernel +--repack' "$f"; then
      echo "${f#"$ROOT"/} still calls futility --repack directly"; return 1
    fi
  done
  # A comment explaining that 0x1 freezes the board is fine; a *call* with it
  # is not. Strip comments, then look.
  local hit
  hit="$(cat "$lib" "$INSTALLER" "$ROOT/scripts"/*.sh "$ROOT/scripts/chromeos"/*.sh 2>/dev/null \
         | sed 's/[[:space:]]*#.*$//' | grep -- '--flags 0x1' || true)"
  if [[ -n "$hit" ]]; then
    echo "--flags 0x1 found: it freezes this board"; return 1
  fi
}

test_cmdline_single_source() {
  # The command line used to be copied into three scripts and compared. Since
  # phase 12 there is one definition, in lib-kernel-recovery.sh, and the test
  # asserts that none of the callers has grown its own copy again.
  local lib="$ROOT/scripts/lib-kernel-recovery.sh" canon
  canon="$(grep -m1 -o "console= loglevel=7.*pseudo_nmi=1" "$lib")"
  [[ -n "$canon" ]] || { echo "no command line in $lib"; return 1; }
  [[ "$canon" == "$TARKIN_CMDLINE" ]] \
    || { echo "the library's line differs from scripts/lib-tarkin.sh"; return 1; }
  local f
  for f in "$INSTALLER" "$ROOT/scripts/repair-boot.sh" "$ROOT/scripts/set-cmdline.sh"; do
    if grep -q 'console= loglevel=7' "$f"; then
      echo "${f#"$ROOT"/} carries its own copy of the command line"; return 1
    fi
  done
  grep -q 'TARKIN_DEFAULT_CMDLINE' "$ROOT/scripts/set-cmdline.sh" \
    || { echo "set-cmdline.sh does not use the shared default line"; return 1; }
}

test_devkeys_present_check() {
  # signing needs the ChromeOS developer keys; the scripts must check them
  local f
  for f in "$INSTALLER" "$ROOT/scripts/repair-boot.sh" "$ROOT/scripts/set-cmdline.sh"; do
    assert_grep 'devkeys/kernel.keyblock' "$f" "${f##*/} must use the developer keys"
    assert_grep 'devkeys/kernel_data_key.vbprivk' "$f" "${f##*/} must use the developer private key"
  done
}

test_no_ssh_dependency() {
  # the whole point is installing without SSH
  if grep -rqn 'ssh \|scp \|sshpass' "$INSTALLER" "$ROOT/install/go.sh" 2>/dev/null; then
    echo "the install path must not use ssh/scp"; return 1
  fi
}

test_internal_disk_guard() {
  assert_grep 'mmcblk' "$INSTALLER" "the installer must refuse the internal eMMC explicitly"
  assert_grep 'tarkin_is_safe_usb_disk' "$INSTALLER" "the installer must use the shared USB disk guard"
  assert_grep 'rootdev -s -d' "$INSTALLER" "the installer must refuse the disk ChromeOS runs from"
  if grep -qE 'dd .*of=/dev/(mmcblk|nvme)' "$INSTALLER"; then
    echo "the installer writes with dd to an internal-looking path"; return 1
  fi
}

test_kernel_verified_after_write() {
  assert_grep 'vbutil_kernel --verify' "$INSTALLER" "the kernel must be verified after writing"
  assert_grep 'readback' "$INSTALLER" "the kernel must be read back and compared"
}

test_no_initramfs() {
  # the ChromeOS kernel mounts the root filesystem itself
  if grep -qn 'mkinitfs\|initramfs\|boot.img' "$INSTALLER" 2>/dev/null; then
    echo "the install path must not build an initramfs (noinitrd)"; return 1
  fi
}

test_usb_boot_flags() {
  assert_grep 'dev_boot_signed_only=0' "$ROOT/scripts/lib-chromeos.sh" \
    "USB boot requires dev_boot_signed_only=0"
  assert_grep 'dev_boot_external' "$ROOT/scripts/lib-chromeos.sh" \
    "dev_boot_external is the modern flag"
  assert_grep 'dev_boot_usb' "$ROOT/scripts/lib-chromeos.sh" \
    "dev_boot_usb is the older flag and must also be handled"
}

echo "== Boot chain"
t_run "kernel partition type GUID is the ChromeOS one" test_kernel_guid
t_run "installer creates p1 as a ChromeOS kernel partition" test_kernel_guid_used
t_run "partition layout maths are consistent" test_layout_maths
t_run "a 4 GiB stick still leaves 3 GiB of root" test_layout_fits_small_stick
t_run "root filesystem is labelled PMOS everywhere" test_root_label
t_run "kernel command line has the required options" test_cmdline_content
t_run "the kernel is re-signed with --flags 0 only" test_resign_flags_zero
t_run "the command line is identical in the three scripts" test_cmdline_single_source
t_run "developer signing keys are used and checked" test_devkeys_present_check
t_run "the install path does not depend on SSH" test_no_ssh_dependency
t_run "the internal disk is refused" test_internal_disk_guard
t_run "the written kernel is verified and read back" test_kernel_verified_after_write
t_run "no initramfs is built (noinitrd)" test_no_initramfs
t_run "USB boot flags are set and read back" test_usb_boot_flags

echo
t_summary
