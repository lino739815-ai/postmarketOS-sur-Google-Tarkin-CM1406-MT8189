# shellcheck shell=bash
# lib-usb-select.sh - which disks are candidates, and why one is refused.
#
# This is the decision layer of the USB installer: it answers "may this disk be
# erased" and "which disks are even candidates", and it never writes anything.

LIB_USB_SELECT_VERSION="1"
# Keeping it separate from install/install-usb.sh means the rules can be tested
# against a fixture tree describing a Chromebook and a stick, with no block
# device involved -- which is how phase 13 tests them.
#
# Every rule below exists because of a specific way an installer can destroy the
# wrong disk. They are listed with their reasoning, because a rule whose reason
# is forgotten gets "simplified" away later.

# shellcheck source=lib-target.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib-target.sh"

# tarkin_usb_aliases <dev>: every symlink that currently points at this disk.
#
# /dev/disk/by-id/... and /dev/disk/by-path/... both exist on ChromeOS, and a
# user may paste either. Resolving first matters: "is this the internal eMMC"
# must be answered about the device, not about the spelling of its path.
tarkin_usb_aliases() {
  local dev="$1" real d
  real="$(readlink -f "$dev" 2>/dev/null || echo "$dev")"
  printf '%s\n' "$real"
  for d in /dev/disk/by-id /dev/disk/by-path /dev/disk/by-uuid /dev/disk/by-partuuid; do
    [[ -d "$d" ]] || continue
    for d in "$d"/*; do
      [[ -L "$d" ]] || continue
      [[ "$(readlink -f "$d" 2>/dev/null)" == "$real" ]] || continue
      printf '%s\n' "$d"
    done
  done | awk '!seen[$0]++'
}

# tarkin_usb_mounts <dev>: the mount points currently held by this disk.
#
# Delegates to tarkin_disk_has_mounts, which the eMMC installer also uses. Two
# installers with two opinions about "is it mounted" is how one of them ends up
# writing to a mounted filesystem.
tarkin_usb_mounts() {
  local dev="$1"
  tarkin_disk_has_mounts "$dev" || return 0
}

# tarkin_usb_refusal <dev>: every reason this disk may NOT be written, one per
# line. Empty output means it may.
#
# Deliberately returns them ALL rather than the first: a user who is told only
# "not a USB disk" when the disk is also the one holding ChromeOS has not been
# told the thing that matters.
# tarkin_root_disk: the whole disk the running system lives on.
#
# rootdev is the ChromeOS answer and is authoritative when it is there. The
# mount table is the fallback, for the case where rootdev is absent or fails:
# the device holding "/" is found from /proc/<pid>/mountinfo, which is also the
# only way to catch a stick someone has booted from.
#
# Prints one path, or nothing. Exit status is always 0: "we could not tell" is
# a state the caller must handle, not an error to die on -- and the caller must
# treat it as "cannot prove this is not the root disk", which the other checks
# (hosts-the-running-system) cover.
tarkin_root_disk() {
  local dev rd="${ROOTDEV:-rootdev}"
  # ROOTDEV is the same override the rest of the scripts use (it is how the
  # tests point at a mock); production never sets it and this is plain rootdev.
  if command -v "$rd" >/dev/null 2>&1; then
    dev="$("$rd" -s -d 2>/dev/null || true)"
    if [[ -n "$dev" ]]; then
      printf '%s\n' "$dev"
      return 0
    fi
  fi
  # Fall back to the mount table: find the device mounted at "/" and name its
  # whole disk. The device appears there as major:minor, so it is looked up in
  # sysfs (same encoding as lib-target's tarkin_disk_has_mounts) rather than
  # guessed from a path.
  shell_root_disk_from_mounts
}

# shell_root_disk_from_mounts: the disk under the device mounted at /, found by
# device number. Prints a path, or nothing.
shell_root_disk_from_mounts() {
  local f mm target name dma dmi p n
  for f in "$TARKIN_PROC"/[0-9]*/mountinfo; do
    [[ -r "$f" ]] || continue
    while read -r _ _ mm _ target _; do
      [[ "$target" == "/" && "$mm" == *:* ]] || continue
      dma="${mm%%:*}"; dmi="${mm##*:}"
      for p in "$TARKIN_SYS"/block/*/dev "$TARKIN_SYS"/block/*/*/dev; do
        [[ -r "$p" ]] || continue
        read -r n _ < "$p" || continue
        [[ "$n" == "$dma" ]] || continue
        read -r _ n < "$p" || continue
        [[ "$n" == "$dmi" ]] || continue
        name="$(basename "$(dirname "$p")")"
        # <disk>/dev is the whole disk; <disk>/<part>/dev is a partition, and
        # its disk is the directory above.
        if [[ -f "${p%/dev}/partition" ]]; then
          name="$(basename "$(dirname "$(dirname "$p")")")"
        fi
        printf '/dev/%s\n' "$name"
        return 0
      done
    done < "$f"
  done
  return 0
}

tarkin_usb_refusal() {
  local dev="$1" name real iface why
  local reasons=()
  name="$(basename "$dev")"

  # 1. It has to be a whole disk. Writing to sda1 instead of sda is a
  #    partition-level mkfs, which leaves the rest of the stick in whatever
  #    state it was; the layout below assumes the whole disk.
  if ! tarkin_is_whole_disk "$dev"; then
    reasons+=("$dev is not a whole disk (pass /dev/sda, not /dev/sda1)")
  fi

  # 2. The internal eMMC, by three independent signals. Any one is enough:
  #    the name (mmcblk*), the transport (mmc_host), or being the running disk.
  #    Three because each can be fooled alone -- a USB card reader also has an
  #    mmc_host in its path, and a stick can be renamed by udev rules.
  case "$name" in
    mmcblk*|nvme*) reasons+=("$name has the naming of internal storage; the USB installer only writes USB disks") ;;
  esac
  iface="$(tarkin_disk_iface "$dev")"
  if [[ "$iface" != usb ]]; then
    reasons+=("$dev is on the '$iface' bus, not USB")
  fi
  if tarkin_is_internal_disk "$dev"; then
    reasons+=("$dev looks like the internal eMMC")
  fi

  # 3. The disk ChromeOS is running from. This is the catastrophic one: the
  #    kernel partition we are about to read is on it, and erasing it destroys
  #    the machine's own system.
  #
  #    TARKIN_ROOTDISK is not something the installer is given -- it has to be
  #    derived. The first version of this file only compared against the
  #    variable, nothing ever set it, and the check was therefore dead code
  #    that could never refuse anything. An end-to-end test caught it: the
  #    installer accepted /dev/sda as a target on a machine whose root was
  #    /dev/sda3 and went on to the confirmation. tarkin_root_disk now asks
  #    rootdev, and falls back to the mount table.
  local rootdisk
  rootdisk="$(tarkin_root_disk)"
  if [[ -n "$rootdisk" && "$(readlink -f "$dev")" == "$(readlink -f "$rootdisk")" ]]; then
    reasons+=("$dev is the disk ChromeOS is running from (root is on $rootdisk)")
  fi

  # 4. The disk holding the running system. Same idea, but from the mount
  #    table, so it also catches a stick someone has booted from.
  if tarkin_disk_hosts_system "$dev"; then
    reasons+=("$dev hosts the running system (/)")
  fi

  # 5. Something is using it. Reported here so the caller can list it; the
  #    installer unmounts what it can and stops on the rest.
  if why="$(tarkin_disk_holders "$dev")"; then
    reasons+=("$dev is used by device-mapper or RAID ($(tr '\n' ' ' <<<"$why"))")
  fi
  if why="$(tarkin_disk_swaps "$dev")"; then
    reasons+=("$dev carries active swap ($why)")
  fi

  local r
  for r in "${reasons[@]:-}"; do
    [[ -n "$r" ]] && printf '%s\n' "$r"
  done
  return 0
}

# tarkin_usb_is_candidate <dev>: 0 when the disk may be offered to the user.
tarkin_usb_is_candidate() {
  local dev="$1" why
  why="$(tarkin_usb_refusal "$dev")"
  [[ -z "$why" ]]
}

# tarkin_usb_row <dev>: one tab-separated line describing a disk.
#   device  bytes  iface  model  candidate(1/0)  first-refusal
tarkin_usb_row() {
  local dev="$1" name bytes why
  name="$(basename "$dev")"
  bytes="$(awk '{ printf "%.0f\n", $1 * 512 }' <<<"$(cat "$TARKIN_SYS/block/$name/size" 2>/dev/null || echo 0)")"
  why="$(tarkin_usb_refusal "$dev" | head -n 1)"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$dev" "$bytes" "$(tarkin_disk_iface "$dev")" "$(tarkin_disk_model "$dev")" \
    "$( [[ -z "$why" ]] && echo 1 || echo 0 )" "$why"
}

# tarkin_usb_size_h <bytes>: human size, in GiB with one decimal.
tarkin_usb_size_h() {
  awk -v b="${1:-0}" 'BEGIN {
    if (b >= 1000000000) printf "%.1f GiB", b / 1073741824;
    else if (b >= 1000000) printf "%.0f MiB", b / 1048576;
    else printf "%d B", b
  }'
}

# tarkin_usb_list_all: every whole disk on the machine, one row each.
tarkin_usb_list_all() {
  tarkin_list_disks | while IFS=$'\t' read -r dev _bytes _iface _model; do
    [[ -n "$dev" ]] || continue
    tarkin_usb_row "$dev"
  done
}

# tarkin_usb_candidates: only the disks that pass every rule.
tarkin_usb_candidates() {
  tarkin_usb_list_all | awk -F '\t' '$5 == 1 { print $1 }'
}
