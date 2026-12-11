# shellcheck shell=bash
# shellcheck disable=SC2034  # every TARKIN_* constant is read by the scripts that source this file
# lib-target.sh - which disk we are allowed to touch, and why not.
#
# This file exists because the project is gaining a second, destructive
# installer (install/install-emmc.sh) and the first one (install/install-usb.sh)
# must keep refusing the internal disk. Two installers with two opinions about
# what "the internal disk" is would be a brick waiting to happen, so the answer
# lives here, once, and is testable without a board.
#
# The classification functions read paths under $TARKIN_SYS (default /sys) so a
# test can point them at a fake sysfs describing whatever it needs to prove.
#
# Vocabulary used throughout:
#   internal  reached through the platform MMC controller: mmcblk*, and it is
#             NOT behind USB. On this board that is the eMMC (mmcblk0).
#   usb       reached through a USB port (the stick we booted from, or another).
#   running   hosts / or /usr, i.e. the system we are executing on.
#
# The two installers want OPPOSITE answers, and neither may guess:
#   install-usb.sh   requires usb and NOT internal, refuses if running
#   install-emmc.sh  requires internal and NOT usb, refuses if running

TARKIN_SYS="${TARKIN_SYS:-/sys}"
TARKIN_PROC="${TARKIN_PROC:-/proc}"

# This file owns disk identity; scripts/lib-tarkin.sh owns the small formatting
# helpers (tarkin_human) and the role-independent assertions. Each includes the
# other, guarded, so a caller may source either one first.
if [[ -z "${TARKIN_LIB_TARGET_LOADED:-}" ]]; then
  TARKIN_LIB_TARGET_LOADED=1
  if ! declare -F tarkin_human >/dev/null 2>&1; then
    # shellcheck source=lib-tarkin.sh
    . "$(dirname "${BASH_SOURCE[0]}")/lib-tarkin.sh"
  fi
fi

# tarkin_target_base <dev>: /dev/mmcblk0p1 -> mmcblk0 ; /dev/sda1 -> sda
# The partitions of a disk whose own name ends in a digit are written with a
# 'p' (mmcblk0p1, nvme0n1p2, loop3p1); the others are not (sda1, vda2). Getting
# this backwards turns /dev/mmcblk0p1 into /dev/mmcblk0 -- a disk name that
# does not exist, so the mistake shows up as a bogus transport rather than as a
# write to the wrong place. It is still wrong, and it is why this is one
# function used by everything.
tarkin_part_name() {
  local disk n
  disk="$(tarkin_target_base "${1%/}")"    # accept a partition or a disk
  disk="/dev/$disk"
  n="$2"
  if [[ "$disk" =~ [0-9]$ ]]; then
    printf '%sp%s\n' "$disk" "$n"
  else
    printf '%s%s\n' "$disk" "$n"
  fi
}

tarkin_target_base() {
  local name
  name="$(basename "$1")"
  if [[ "$name" =~ ^(mmcblk[0-9]+|nvme[0-9]+n[0-9]+|loop[0-9]+)p[0-9]+$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  elif [[ "$name" =~ ^(mmcblk[0-9]+|nvme[0-9]+n[0-9]+|loop[0-9]+)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  elif [[ "$name" =~ ^([a-z]+)[0-9]+$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    printf '%s\n' "$name"
  fi
}

# tarkin_is_whole_disk <dev>: a whole disk, judged from sysfs alone.
#
# Deliberately does NOT test `-b $dev`. Whether a device node exists is the
# kernel's business; whether a disk may be written is decided by what sysfs says
# it is. Keeping the two apart is what lets every rule below be tested against a
# fixture describing an eMMC and a stick, with no block device in sight.
tarkin_normalize_devnum() {
  # Linux sysfs and mountinfo encode device numbers strictly as MAJOR:MINOR.
  # Keep them as strings; feeding the colon form to shell arithmetic is invalid.
  local raw="$1" major minor
  [[ "$raw" =~ ^([0-9]+):([0-9]+)$ ]] || return 1
  major="${BASH_REMATCH[1]}"; minor="${BASH_REMATCH[2]}"
  while [[ ${#major} -gt 1 && "$major" == 0* ]]; do major="${major#0}"; done
  while [[ ${#minor} -gt 1 && "$minor" == 0* ]]; do minor="${minor#0}"; done
  printf '%s:%s\n' "$major" "$minor"
}

# tarkin_sysfs_devnum <path-to-dev>: validate one sysfs block dev attribute.
tarkin_sysfs_devnum() {
  local raw
  [[ -r "$1" ]] || return 1
  IFS= read -r raw < "$1" || return 1
  tarkin_normalize_devnum "$raw"
}

tarkin_is_whole_disk() {
  local dev="$1" name
  name="$(basename "$dev")"
  tarkin_sysfs_devnum "$TARKIN_SYS/block/$name/dev" >/dev/null || return 1
  [[ -f "$TARKIN_SYS/block/$name/partition" ]] && return 1
  return 0
}

# tarkin_disk_iface <dev>: the transport, from the sysfs path.
# Prints one of: usb, mmc, nvme, virtual, other. Exit 0 always: "other" is a
# valid answer and callers must decide what to do with it.
tarkin_disk_iface() {
  local dev="$1" name link
  name="$(basename "$dev")"
  case "$name" in
    loop[0-9]*) printf 'virtual\n'; return 0 ;;
    zram[0-9]*) printf 'virtual\n'; return 0 ;;
  esac
  link="$(readlink -f "$TARKIN_SYS/class/block/$name" 2>/dev/null)" || { printf 'other\n'; return 0; }
  case "$link" in
    *"/usb"*)      printf 'usb\n' ;;
    *"/mmc_host"*) printf 'mmc\n' ;;
    *"/nvme"*)     printf 'nvme\n' ;;
    *"/virtual/"*) printf 'virtual\n' ;;
    *)             printf 'other\n' ;;
  esac
}

# tarkin_is_internal_disk <dev>: mmc-host storage that is not behind USB.
# The USB check comes first on purpose: a USB card reader also has an
# mmc_host in its sysfs path, and it must never be called internal.
tarkin_is_internal_disk() {
  local dev="$1"
  [[ "$(tarkin_disk_iface "$dev")" == mmc ]] || return 1
  [[ "$(readlink -f "$TARKIN_SYS/class/block/$(basename "$dev")" 2>/dev/null)" == *"/usb"* ]] && return 1
  return 0
}

# tarkin_is_usb_disk <dev>: kept for compatibility with the existing scripts.
tarkin_is_usb_disk() {
  [[ "$(tarkin_disk_iface "$1")" == usb ]]
}

# tarkin_disk_hosts_system <dev>: does this disk carry / or /usr right now?
# Uses /proc/1/mountinfo, i.e. the real root, not the caller's namespace view
# of "/" alone: a stick mounted as /run/media/x is not "the system", but the
# disk holding / is.
tarkin_disk_hosts_system() {
  local dev="$1" name target mm_id whole_id p part_id
  name="$(basename "$dev")"
  whole_id="$(tarkin_sysfs_devnum "$TARKIN_SYS/block/$name/dev")" || return 1
  local found=1
  [[ -r "$TARKIN_PROC/1/mountinfo" ]] || return 1
  while read -r _ _ mm _ target _; do
    case "$target" in /|/usr) ;; *) continue ;; esac
    # mountinfo's third field and sysfs's dev attribute are both MAJOR:MINOR.
    # Compare validated canonical strings; never pass the colon to arithmetic.
    mm_id="$(tarkin_normalize_devnum "$mm")" || continue
    [[ "$mm_id" == "$whole_id" ]] && { found=0; break; }
    # The mounted filesystem may be on a partition of this disk.
    for p in "$TARKIN_SYS/block/$name/$name"*; do
      part_id="$(tarkin_sysfs_devnum "$p/dev" 2>/dev/null)" || continue
      if [[ "$part_id" == "$mm_id" ]]; then found=0; break 2; fi
    done
  done < "$TARKIN_PROC/1/mountinfo"
  return "$found"
}

# tarkin_disk_has_mounts <dev>: any partition of this disk mounted anywhere,
# in any namespace. Used by both installers before writing.
tarkin_disk_has_mounts() {
  local dev="$1" name id p f mm target mount_id
  name="$(basename "$dev")"
  local ids=()
  id="$(tarkin_sysfs_devnum "$TARKIN_SYS/block/$name/dev" 2>/dev/null)" || id=""
  [[ -z "$id" ]] || ids+=("$id")
  # Partitions live in sysfs under <disk>/<partition>/, reached through the
  # sys/block symlink. Collect validated MAJOR:MINOR strings exactly as Linux
  # represents them in mountinfo; no arithmetic encoding is needed.
  for p in "$TARKIN_SYS/block/$name"/*/dev; do
    [[ -r "$p" && "$p" != "$TARKIN_SYS/block/$name/dev" ]] || continue
    id="$(tarkin_sysfs_devnum "$p" 2>/dev/null)" || continue
    ids+=("$id")
  done
  ((${#ids[@]})) || return 1
  for f in "$TARKIN_PROC"/[0-9]*/mountinfo; do
    [[ -r "$f" ]] || continue
    while read -r _ _ mm _ target _; do
      mount_id="$(tarkin_normalize_devnum "$mm")" || continue
      for id in "${ids[@]}"; do
        if [[ "$mount_id" == "$id" ]]; then
          printf '%s\n' "$target"
          return 0
        fi
      done
    done < "$f"
  done
  return 1
}

# tarkin_disk_holders <dev>: device-mapper / LVM / RAID users of this disk.
tarkin_disk_holders() {
  local dev="$1" name h
  name="$(basename "$dev")"
  local any=1
  for h in "$TARKIN_SYS/block/$name/holders"/* "$TARKIN_SYS/block/$name/$name"*/holders/*; do
    [[ -e "$h" || -L "$h" ]] || continue
    printf '%s\n' "$(basename "$h")"
    any=0
  done
  return $any
}

# tarkin_disk_swaps <dev>: is any partition of this disk in use as swap?
tarkin_disk_swaps() {
  local dev="$1" name
  name="$(basename "$dev")"
  [[ -r "$TARKIN_PROC/swaps" ]] || return 1
  local path base
  while read -r path _; do
    [[ "$path" == /dev/* ]] || continue
    base="$(tarkin_target_base "$path")"
    if [[ "$base" == "$name" ]]; then printf '%s\n' "$path"; return 0; fi
  done < "$TARKIN_PROC/swaps"
  return 1
}

# tarkin_disk_model <dev>: a human label for the report; "unknown" is fine.
tarkin_disk_model() {
  local dev="$1" name v="" attr
  name="$(basename "$dev")"
  # USB/SCSI disks commonly expose model; platform MMC and virtual devices do
  # not. Treat both attributes as optional and check readability before opening.
  for attr in "$TARKIN_SYS/block/$name/device/model" "$TARKIN_SYS/block/$name/device/name"; do
    [[ -r "$attr" ]] || continue
    IFS= read -r v < "$attr" || v=""
    [[ -n "$v" ]] && break
  done
  printf '%s\n' "${v:-unknown}"
}
# tarkin_list_disks: every whole disk with its size, model and transport.
# Format: "<dev>\t<bytes>\t<iface>\t<model>". No filtering: callers filter.
tarkin_list_disks() {
  local d name bytes
  for d in "$TARKIN_SYS"/block/*; do
    [[ -e "$d/dev" ]] || continue
    [[ -f "$d/partition" ]] && continue
    name="$(basename "$d")"
    bytes="$(awk '{ printf "%.0f\n", $1 * 512 }' <<<"$(cat "$d/size" 2>/dev/null || echo 0)")"
    printf '/dev/%s\t%s\t%s\t%s\n' "$name" "$bytes" "$(tarkin_disk_iface "/dev/$name")" "$(tarkin_disk_model "/dev/$name")"
  done
}

# ---------------------------------------------------------------------------
# Policy: the two roles, each with every refusal listed.
# ---------------------------------------------------------------------------

# tarkin_assert_target <role> <dev>
#   role = usb   : the stick installer. USB yes, internal no, never running.
#   role = emmc  : the eMMC installer.  Internal yes, USB no, never running.
# Prints one line per problem and returns 1 if any check fails. Never guesses,
# never "picks the other one".
tarkin_assert_target() {
  local role="$1" dev="$2" rc=0 iface

  if [[ -z "$dev" ]]; then
    echo "no target device given (this tool never guesses a disk)"; return 1
  fi
  if ! tarkin_is_whole_disk "$dev"; then
    echo "$dev is not a whole block device"
    return 1
  fi
  iface="$(tarkin_disk_iface "$dev")"

  case "$role" in
    usb)
      if [[ "$iface" != usb ]]; then
        echo "$dev is on the '$iface' bus, not USB: refusing to treat it as a stick"; rc=1
      fi
      if tarkin_is_internal_disk "$dev"; then
        echo "$dev looks like the internal eMMC: the USB installer never touches it"; rc=1
      fi
      case "$(basename "$dev")" in
        mmcblk*) echo "$dev has an mmcblk name: refusing in the USB installer"; rc=1 ;;
      esac
      ;;
    emmc)
      if ! tarkin_is_internal_disk "$dev"; then
        if [[ "$iface" == usb ]]; then
          echo "$dev is a USB disk: the eMMC installer only writes internal storage"; rc=1
        else
          echo "$dev is not on the platform MMC controller ('$iface'): not the internal eMMC"; rc=1
        fi
      fi
      case "$(basename "$dev")" in
        mmcblk*) : ;;
        *) echo "$dev does not have the mmcblk naming of the internal eMMC"; rc=1 ;;
      esac
      ;;
    *)
      echo "unknown role '$role'"; return 1 ;;
  esac

  if tarkin_disk_hosts_system "$dev"; then
    echo "$dev hosts the running system (/ or /usr): refusing to write to the disk we are running from"; rc=1
  fi

  local m
  if m="$(tarkin_disk_has_mounts "$dev")"; then
    echo "$dev has mounted partitions (e.g. $m): unmount them first"; rc=1
  fi
  local h
  if h="$(tarkin_disk_holders "$dev")"; then
    echo "$dev is used by device-mapper/RAID ($h): refusing"; rc=1
  fi
  local s
  if s="$(tarkin_disk_swaps "$dev")"; then
    echo "$dev carries active swap ($s): swapoff it first"; rc=1
  fi

  return $rc
}

# tarkin_find_internal_disks: the internal candidates, one per line.
# Empty output means "the eMMC is not visible", which is a valid, reportable
# state (a kernel without the mtk-sd driver would produce exactly that).
tarkin_find_internal_disks() {
  local dev
  while IFS=$'\t' read -r dev _bytes _iface _model; do
    if tarkin_is_internal_disk "$dev"; then printf '%s\n' "$dev"; fi
  done < <(tarkin_list_disks)
}

# tarkin_resolve_single_internal <hint>: the one internal disk, or a failure.
# Without a hint: exactly one internal disk must exist. With a hint: it must be
# that disk, and it must be internal. Ambiguity is always an error.
tarkin_resolve_single_internal() {
  local hint="${1:-}" found=()
  mapfile -t found < <(tarkin_find_internal_disks)
  if [[ -n "$hint" ]]; then
    local real
    real="/dev/$(tarkin_target_base "$hint")"
    if ! tarkin_is_internal_disk "$real"; then
      printf '%s is not the internal eMMC (transport: %s)\n' "$real" "$(tarkin_disk_iface "$real")" >&2
      return 1
    fi
    printf '%s\n' "$real"
    return 0
  fi
  case "${#found[@]}" in
    1) printf '%s\n' "${found[0]}" ;;
    0) printf 'no internal eMMC is visible: the kernel may not drive it (mtk-sd), or it is not this board\n' >&2; return 1 ;;
    *) printf 'several internal disks are visible (%s): name one explicitly instead of guessing\n' "${found[*]}" >&2; return 1 ;;
  esac
}
