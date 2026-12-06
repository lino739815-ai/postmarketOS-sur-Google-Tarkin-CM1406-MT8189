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
# shellcheck source=lib-kernel-recovery.sh
. "$HERE/lib-kernel-recovery.sh"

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
# Three separate questions, answered separately, because they fail differently:
#   1. does the partition have the ChromeOS kernel type GUID?  (the firmware
#      skips it otherwise, and says "no valid image")
#   2. are the GPT attributes right?                           (S=1 T=1 P>=1)
#   3. is the blob a well-formed, correctly flagged vboot partition, and does
#      its body still carry the Tarkin DTB and the overlays?
if [[ -b "$part1" ]]; then
  echo "  size : $(blockdev --getsize64 "$part1" 2>/dev/null | awk '{printf "%.1f MiB", $1/1048576}')"
  echo "  type : $(cgpt show -i 1 -t "$DEV" 2>/dev/null)"
  echo "  label: $(cgpt show -i 1 -l "$DEV" 2>/dev/null)"
  p_s="$(cgpt show -i 1 -S "$DEV" 2>/dev/null)"
  p_t="$(cgpt show -i 1 -T "$DEV" 2>/dev/null)"
  p_p="$(cgpt show -i 1 -P "$DEV" 2>/dev/null)"
  echo "  attrs: S=$p_s T=$p_t P=$p_p"
  [[ "$p_s" == 1 ]] || echo "         [PROBLEM] successful=0: the firmware may stop trying this kernel"
  [[ "$p_t" == 1 ]] || echo "         [PROBLEM] tries=0: the firmware will not attempt this kernel"
  [[ "${p_p:-0}" -ge 1 ]] 2>/dev/null || echo "         [PROBLEM] priority=0: the firmware skips this partition"

  tmp="$(mktemp /tmp/tarkin-kern.XXXXXX)"
  dd if="$part1" of="$tmp" bs=1M status=none
  echo
  echo "  vboot verification (the same verifier the installer uses):"
  # The blob is the partition's leading bytes, not the whole partition: no
  # 1 MiB floor here, for the same reason the installer does not apply one.
  VBOOT_MIN_SIZE=1
  if tarkin_verify_kernel "$tmp"; then
    printf '%s\n' "$RC_MSG" | sed 's/^/    /'
    echo "    [ok] this is a valid vboot kernel partition"
  else
    printf '%s\n' "$RC_MSG" | sed 's/^/    /'
    echo "    [PROBLEM] the firmware will refuse this kernel before it loads it"
  fi

  echo
  echo "  command line as read back from the blob:"
  cl="$(tarkin_kernel_cmdline "$tmp" 2>/dev/null || true)"
  echo "    ${cl:-(unreadable)}"
  why="$(tarkin_cmdline_problem "$cl")"
  [[ -z "$why" ]] && echo "    [ok] it names an init and a root" \
                  || echo "    [PROBLEM] $why"

  echo
  echo "  body (what the repack preserved):"
  bash "$HERE/chromeos/inspect-fit.sh" "$tmp" 2>&1 \
    | grep -E 'kind|images |board DTB|\[ok\]|\[absent\]|No FIT' | sed 's/^/    /'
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
    # The identity check that matters most: the blob on p1 IS the running
    # ChromeOS kernel, so its vermagic is fixed. Modules built for any other
    # version will not load, and the system boots to a terminal with no Wi-Fi,
    # no sound and no keyboard backlight -- which looks like a driver bug and is
    # actually a version mismatch.
    running="$(tarkin_running_kernel_version)"
    echo "  ChromeOS kernel now: $running"
    if [[ -n "$kver" && "$kver" != "$running" ]]; then
      echo "     [PROBLEM] the stick carries modules for $kver, but this machine now"
      echo "               runs $running. The blob written to p1 is the kernel it was"
      echo "               built from, so its modules must match THAT version."
      echo "               Rebuild the stick (sudo bash install/install-usb.sh ...)."
    elif [[ -n "$kver" ]]; then
      echo "     [ok] the modules match the kernel that is running here"
    fi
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
echo "-- Why the last attempt may have failed (pstore)"
# The only evidence a rejected boot leaves behind. The reference project's whole
# debugging method was this file: boot, let it panic, warm-reset, read this.
if ls /sys/fs/pstore/* >/dev/null 2>&1; then
  ls -l /sys/fs/pstore/ 2>/dev/null | sed 's/^/  /'
  for f in /sys/fs/pstore/console-ramoops*; do
    [[ -f "$f" ]] || continue
    echo "  --- last 40 lines of $(basename "$f")"
    tail -n 40 "$f" 2>/dev/null | sed 's/^/    /'
  done
else
  echo "  none. Either the kernel did not crash, or the firmware refused the"
  echo "  stick before it ever started one -- in that case there is nothing to"
  echo "  read, and the kernel signature section above is the place to look."
fi

echo
echo "== End of report. Nothing was modified. =="
