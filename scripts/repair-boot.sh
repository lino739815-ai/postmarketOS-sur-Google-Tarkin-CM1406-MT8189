#!/bin/bash
# repair-boot.sh - make a Tarkin stick bootable again, from ChromeOS, without erasing it.
# Usage: sudo bash scripts/repair-boot.sh [/dev/sdX] [--cmdline "..."] [--kernel-only]
#
# --kernel-only: re-sign and write the kernel, then stop. Used by
# scripts/kernel-sync.sh, which has already copied the modules and firmware
# itself (and must not have them copied a second time, or two manifests could
# disagree about what is on the stick).
#
# What it repairs:
#   1. re-signs the RUNNING ChromeOS kernel with the developer keys and writes it
#      back to partition 1 of the stick (after a ChromeOS update the kernel changed
#      and the stick still carries the old modules);
#   2. copies the modules and firmware of the running kernel onto the stick;
#   3. re-marks partition 1 successful with priority 15;
#   4. re-enables developer-mode USB boot.
# The root filesystem is never formatted; installed packages and files are kept.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-chromeos.sh
. "$HERE/lib-chromeos.sh"
# shellcheck source=lib-kernel-recovery.sh
. "$HERE/lib-kernel-recovery.sh"

# The one definition, in scripts/lib-kernel-recovery.sh.
CMDLINE="$TARKIN_DEFAULT_CMDLINE"
KB=/usr/share/vboot/devkeys/kernel.keyblock
SK=/usr/share/vboot/devkeys/kernel_data_key.vbprivk
KVER="$(uname -r)"

die() { echo "[-] $*" >&2; exit 1; }

DEV=""
KERNEL_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --cmdline) CMDLINE="${2:?missing value for --cmdline}"; shift 2 ;;
    --kernel-only) KERNEL_ONLY=1; shift ;;
    -h|--help) sed -n "2,16p" "$0"; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *) DEV="$1"; shift ;;
  esac
done

[[ $EUID -eq 0 ]] || die "Run as root:  sudo bash scripts/repair-boot.sh"

if [[ -z "$DEV" ]]; then
  for d in $(tarkin_usb_disks); do
    if tarkin_is_tarkin_stick "$d"; then DEV="$d"; break; fi
  done
fi
[[ -n "$DEV" ]] || die "No Tarkin stick found. Plug it in, or pass the device (e.g. /dev/sda)."
[[ -b "$DEV" ]] || die "$DEV is not a block device."
why="$(tarkin_is_safe_usb_disk "$DEV" 2>&1)" || die "Refusing $DEV: $why"
[[ -f "$KB" && -f "$SK" ]] || die "ChromeOS developer signing keys are missing."

part1="$(tarkin_part "$DEV" 1)"
part2="$(tarkin_part "$DEV" 2)"
[[ -b "$part1" ]] || die "$part1 does not exist: is this really a Tarkin stick? (cgpt show $DEV)"
[[ -b "$part2" ]] || die "$part2 does not exist."
tarkin_is_tarkin_stick "$DEV" || echo "[i] This stick does not look like a Tarkin stick (kernel GUID / PMOS label); continuing anyway."

blockers="$(tarkin_stick_blockers "$DEV")"
if [[ -n "$blockers" ]]; then
  echo "[-] $DEV is in use:" >&2
  printf '%s\n' "$blockers" | cut -f2- | sed 's/^/      - /' >&2
  die "Close the programs above (or eject it in the Files app), then run this again."
fi

echo "== Repairing $DEV with the running kernel $KVER"
tmp="$(mktemp -d /var/tmp/tarkin-repair.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

echo "-- Reading the running ChromeOS kernel"
running_disk="$(rootdev -s -d)"
running_root="$(rootdev -s)"
root_num="${running_root##*[!0-9]}"
kern_num=$((root_num - 1))
running_kern="$(tarkin_part "$running_disk" "$kern_num")"
[[ -b "$running_kern" ]] || die "Cannot find the running kernel partition ($running_kern)."
dd if="$running_kern" of="$tmp/stock.bin" bs=1M status=none
printf '%s\n' "$CMDLINE" > "$tmp/cmdline"

echo "-- Re-signing it with the developer keys (flags 0)"
# The repack and its verification live in scripts/lib-kernel-recovery.sh, so
# there is one definition of what a bootable kernel partition is (flags 0 there:
# 0x1 freezes this board).
tarkin_repack_kernel "$tmp/stock.bin" "$tmp/kernel.bin" "$CMDLINE" >/dev/null \
  || die "The re-signed kernel does not verify: $(rc_last)"
VBOOT_MIN_SIZE=1 tarkin_verify_kernel "$tmp/kernel.bin" \
  || die "The re-signed kernel does not verify: $(rc_last)"

echo "-- Writing it to $part1"
dd if="$tmp/kernel.bin" of="$part1" bs=1M conv=fsync status=none
sync
dd if="$part1" of="$tmp/readback.bin" bs=1M count=$(( ($(stat -c %s "$tmp/kernel.bin") + 1048575) / 1048576 )) status=none
head -c "$(stat -c %s "$tmp/kernel.bin")" "$tmp/readback.bin" > "$tmp/readback.trim"
cmp -s "$tmp/readback.trim" "$tmp/kernel.bin" || die "Read-back differs: try another USB port or stick."
VBOOT_MIN_SIZE=1 tarkin_verify_kernel "$tmp/readback.trim" \
  || die "The kernel on $part1 does not verify: $RC_MSG"
cgpt add -i 1 -S 1 -T 1 -P 15 "$DEV"
echo "   kernel written, verified and marked successful."

if (( KERNEL_ONLY )); then
  echo "-- --kernel-only: modules and firmware are left to the caller"
  echo
  echo "== Done (kernel only). Unplug, power off, power on, press Ctrl+U."
  exit 0
fi

echo "-- Copying the modules and firmware of $KVER onto the stick"
mnt="$(mktemp -d /var/tmp/tarkin-repair-mnt.XXXXXX)"
mount "$part2" "$mnt"
cleanup_mnt() { umount "$mnt" 2>/dev/null || true; rmdir "$mnt" 2>/dev/null || true; }
trap 'cleanup_mnt; rm -rf "$tmp"' EXIT
if [[ ! -d "/lib/modules/$KVER" ]]; then
  echo "[!] /lib/modules/$KVER is missing on this machine; the kernel modules on the stick were left as they are." >&2
else
  mkdir -p "$mnt/lib/modules" "$mnt/lib/firmware"
  # Keep the previous copy as a fallback, then replace it.
  rm -rf "$mnt/lib/modules/$KVER"
  cp -a "/lib/modules/$KVER" "$mnt/lib/modules/"
  cp -a /lib/firmware/. "$mnt/lib/firmware/" 2>/dev/null || true
  printf '%s\n' "$KVER" > "$mnt/etc/tarkin/kernel-release"
fi
sync
cleanup_mnt
trap 'rm -rf "$tmp"' EXIT

echo "-- Enabling developer-mode USB boot"
tarkin_enable_usb_boot || echo "[!] crossystem did not confirm the USB boot flags (see above)." >&2

echo
echo "== Done. Unplug the stick, power off, power on, press Ctrl+U at the boot screen."
echo "   If it still does not boot:  sudo bash scripts/check-usb.sh $DEV --full"
