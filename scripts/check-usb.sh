#!/bin/bash
# check-usb.sh - read-only report on a Tarkin stick, runnable from ChromeOS.
# Usage: sudo bash scripts/check-usb.sh [/dev/sdX] [--full]
# Without a device it picks the first stick that carries a PMOS partition.
# It mounts the stick read-only, prints what is on it, and unmounts it again.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-chromeos.sh
. "$HERE/lib-chromeos.sh"
# shellcheck source=lib-modules.sh
. "$HERE/lib-modules.sh"

DEV=""
FULL=0
for a in "$@"; do
  case "$a" in
    --full) FULL=1 ;;
    -h|--help) sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Unknown option: $a" >&2; exit 2 ;;
    *) DEV="$a" ;;
  esac
done

if [[ -z "$DEV" ]]; then
  for d in $(tarkin_usb_disks); do
    if tarkin_is_tarkin_stick "$d"; then DEV="$d"; break; fi
  done
fi
[[ -n "$DEV" ]] || { echo "No Tarkin stick found. Plug it in and pass the device, e.g. /dev/sda." >&2; exit 1; }
[[ -b "$DEV" ]] || { echo "$DEV is not a block device." >&2; exit 1; }

part1="$(tarkin_part "$DEV" 1)"
part2="$(tarkin_part "$DEV" 2)"
MNT="$(mktemp -d /tmp/tarkin-check.XXXXXX)"
mounted=0
cleanup() {
  (( mounted )) && umount "$MNT" 2>/dev/null
  rmdir "$MNT" 2>/dev/null
}
trap cleanup EXIT

echo "== Tarkin stick report for $DEV =="
echo
echo "-- GPT"
cgpt show "$DEV" 2>/dev/null || echo "(cgpt could not read the table)"

echo
echo "-- Partition 1 (ChromeOS kernel)"
if [[ -b "$part1" ]]; then
  echo "  size : $(blockdev --getsize64 "$part1" 2>/dev/null | awk '{printf "%.1f MiB", $1/1048576}')"
  echo "  type : $(cgpt show -i 1 -t "$DEV" 2>/dev/null)"
  echo "  label: $(cgpt show -i 1 -l "$DEV" 2>/dev/null)"
  echo "  attrs: S=$(cgpt show -i 1 -S "$DEV" 2>/dev/null) T=$(cgpt show -i 1 -T "$DEV" 2>/dev/null) P=$(cgpt show -i 1 -P "$DEV" 2>/dev/null)"
  tmp="$(mktemp /tmp/tarkin-kern.XXXXXX)"
  dd if="$part1" of="$tmp" bs=1M status=none
  if futility vbutil_kernel --verify "$tmp" >/dev/null 2>&1; then
    echo "  signature: valid (developer-signed)"
  else
    echo "  signature: INVALID or missing -> the firmware will refuse this kernel"
  fi
  echo "  cmdline  : $(futility vbutil_kernel --verify "$tmp" --verbose 2>/dev/null | grep -A1 'Kernel command line' | tail -1 || true)"
  rm -f "$tmp"
else
  echo "  missing: $part1 does not exist"
fi

echo
echo "-- Partition 2 (root filesystem)"
if [[ -b "$part2" ]]; then
  echo "  label: $(blkid -s LABEL -o value "$part2" 2>/dev/null || echo '?')"
  echo "  uuid : $(blkid -s PARTUUID -o value "$part2" 2>/dev/null || echo '?')"
  if mount -o ro "$part2" "$MNT" 2>/dev/null; then
    mounted=1
    echo "  usage: $(df -h "$MNT" | awk 'NR==2 {print $3 " of " $2 " (" $5 ")"}')"
    [[ -f "$MNT/etc/tarkin/version" ]] && echo "  built by: v$(cat "$MNT/etc/tarkin/version")"
    [[ -f "$MNT/etc/tarkin/console.env" ]] && echo "  console: $(tr '\n' ' ' < "$MNT/etc/tarkin/console.env")"
    kver="$(tr -d ' \n' < "$MNT/etc/tarkin/kernel-release" 2>/dev/null || true)"
    [[ -n "$kver" ]] && echo "  kernel modules: $kver"
    echo "  modules dirs  : $(ls "$MNT$TARKIN_MODULES_DIR" 2>/dev/null | tr '\n' ' ')"
    echo "  firmware      : $([[ -d "$MNT$TARKIN_FIRMWARE_DISTRO_DIR/mediatek" ]] && echo present || echo MISSING)"
    echo "  mt7925 fw     : $([[ -d "$MNT$TARKIN_FIRMWARE_DIR/mediatek/mt7925" || -d "$MNT$TARKIN_FIRMWARE_DISTRO_DIR/mediatek/mt7925" ]] && echo present || echo missing)"
    # The kernel set, checked the way the booted system will use it: layout
    # (are the files where the loaders look?) then identity (is it the right
    # build?) then firmware references. Read-only throughout.
    if [[ -n "$kver" ]]; then
      echo
      echo "-- Kernel set (layout, identity, firmware references)"
      TARKIN_VERIFY_RC=0
      tarkin_verify_kernel_set "$MNT" "$kver" | sed 's/^/    /' || TARKIN_VERIFY_RC=1
      if (( TARKIN_VERIFY_RC )); then
        echo "    [PROBLEM] the kernel set is not usable as installed; see the lines above."
      fi
    fi
    echo
    if [[ -x "$MNT/usr/bin/cage" && -x "$MNT/usr/bin/foot" ]]; then
      echo "  terminal      : present"
    else
      echo "  terminal      : MISSING (the packages step did not finish)"
    fi
    echo "  seatd         : $([[ -x "$MNT/usr/bin/seatd" || -x "$MNT/usr/sbin/seatd" ]] && echo present || echo missing)"
    echo "  Wi-Fi config  : $([[ -f "$MNT/etc/wpa_supplicant/wpa_supplicant-wlan0.conf" ]] && echo present || echo 'not configured')"
    echo "  users         : $(awk -F: '$3 >= 1000 && $3 < 65000 {printf "%s(%s) ", $1, $3}' "$MNT/etc/passwd" 2>/dev/null)"
    if awk -F: '$1 == "root" { found = 1; if ($2 == "" || $2 ~ /^!/) locked = 1 } END { exit !(found && locked) }' "$MNT/etc/shadow" 2>/dev/null; then
      echo "  root locked   : yes"
    else
      echo "  root locked   : no (or /etc/shadow unreadable)"
    fi
    if (( FULL )); then
      echo
      echo "-- console log (last 40 lines)"
      tail -n 40 "$MNT/var/log/tarkin-console.log" 2>/dev/null || echo "  (no console log)"
      echo
      echo "-- bootcheck log"
      tail -n 20 "$MNT/var/log/tarkin-bootcheck.log" 2>/dev/null || echo "  (no bootcheck log)"
    fi
  else
    echo "  could not mount it read-only; the filesystem may be damaged (run: e2fsck -n $part2)"
  fi
else
  echo "  missing: $part2 does not exist"
fi

echo
echo "-- ChromeOS side"
if command -v crossystem >/dev/null 2>&1; then
  for f in devsw_boot dev_boot_signed_only dev_boot_external dev_boot_usb; do
    v="$(crossystem "$f" 2>/dev/null || true)"
    [[ -n "$v" ]] && echo "  $f = $v"
  done
  echo "  running kernel: $(uname -r) (the stick must carry the modules of THIS version)"
fi

echo
echo "== End of report. Nothing was modified. =="
