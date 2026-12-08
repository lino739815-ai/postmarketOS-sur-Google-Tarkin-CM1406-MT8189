# shellcheck shell=bash
# shellcheck disable=SC2034  # every TARKIN_* constant is read by the scripts that source this file
# Shared constants and helpers for the Tarkin (ASUS CM1406, MT8189) project.
# Sourced by install/install-usb.sh, scripts/*.sh, tests/*.sh and build.sh.

LIB_TARKIN_VERSION="1"

# --- Board -------------------------------------------------------------------

TARKIN_COMPAT="google,tarkin"
TARKIN_SOC="mediatek,mt8189"
TARKIN_MODEL="Google Tarkin board"

# --- Boot layout -------------------------------------------------------------

# ChromeOS kernel partition type GUID: the firmware looks for nothing else.
TARKIN_KERNEL_TYPE_GUID="fe3a2a5d-4f32-41a7-b725-accc3285a309"
# ChromeOS "data" type (used for the root partition on the stick).
TARKIN_ROOT_TYPE_GUID="ebd0a0a2-b9e5-4433-87c0-68b6b72699c7"
# Sector 8192 = 4 MiB after the end of the primary GPT (same as the stock layout).
TARKIN_KPART_START=8192
TARKIN_KPART_SECTORS=131072          # 64 MiB
TARKIN_ROOT_START=$((TARKIN_KPART_START + TARKIN_KPART_SECTORS))
TARKIN_GP_TAIL=2048                  # sectors kept free at the end for the backup GPT
TARKIN_ROOT_LABEL="PMOS"

# --- ChromeOS kernel partition attribute word -------------------------------
# One definition, used by everything that writes a kernel partition (the image
# builder and the eMMC installer). The bit positions are not interchangeable:
#   bits 48-51  priority   (15 = the highest, so the firmware prefers this slot)
#   bits 52-55  tries      (a 4-bit counter, not a bit; 1 = one boot attempt)
#   bit  56     successful (set now: a kernel that boots clears nothing, but a
#                           kernel that fails does; leaving it set means the
#                           firmware does not fall back to an empty slot)
# An earlier version of the builder set tries at bit 57, which produced a table
# that looked right and gave the firmware zero attempts.
KERNEL_ATTR_PRIORITY_BITS=(48 49 50 51)
KERNEL_ATTR_TRIES_BIT=52
KERNEL_ATTR_SUCCESSFUL_BIT=56

# Kernel command line. %U is replaced by vboot with the kernel partition PARTUUID;
# PARTNROFF=1 then selects the root filesystem. See docs/BOOT.md.
TARKIN_CMDLINE='console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo irqchip.gicv3_pseudo_nmi=1'

# Default keyboard layout of the on-screen terminal (AZERTY by request).
TARKIN_DEFAULT_KEYMAP="fr"

# --- Userspace ---------------------------------------------------------------

# Minimums: the base system needs about 2.2 GiB, the graph is 3.2 GiB.
TARKIN_MIN_STICK_BYTES=$((4 * 1024 * 1024 * 1024))
TARKIN_RECOMMENDED_STICK_BYTES=$((8 * 1024 * 1024 * 1024))
TARKIN_MIN_ROOT_KIB=$((3 * 1024 * 1024))          # KiB free needed on p2
TARKIN_MIN_TMP_KIB=$((600 * 1024))                # KiB free needed in /var/tmp

TARKIN_USER="user"
TARKIN_GROUPS_ESSENTIAL="video input render audio"
TARKIN_GROUPS_OPTIONAL="seat wheel plugdev"

# Repository mirrors, tried in order.
TARKIN_ALPINE_BRANCH_DEFAULT="latest-stable"
TARKIN_ALPINE_MIRRORS=(
  "https://dl-cdn.alpinelinux.org/alpine"
  "https://mirror.math.princeton.edu/pub/alpinelinux/alpine"
  "https://ftp.halifax.rwth-aachen.de/alpine"
)
TARKIN_PMOS_MIRRORS=(
  "https://mirror.postmarketos.org/postmarketos"
)

# --- Helpers -----------------------------------------------------------------

tarkin_is_tarkin_board() {
  local compat="${1:-}"
  [[ -z "$compat" && -r /proc/device-tree/compatible ]] && compat="$(tr '\0' ' ' < /proc/device-tree/compatible)"
  [[ "$compat" == *google,tarkin* ]]
}

# tarkin_part <disk> <n> : /dev/sda + 2 -> /dev/sda2 ; /dev/mmcblk0 + 2 -> /dev/mmcblk0p2

# Size of a disk in bytes, empty if unknown.
tarkin_disk_bytes() {
  blockdev --getsize64 "$1" 2>/dev/null || echo 0
}

# Human readable size.
tarkin_human() {
  awk -v b="${1:-0}" 'BEGIN {
    split("B KiB MiB GiB TiB", u, " "); i = 1
    while (b >= 1024 && i < 5) { b /= 1024; i++ }
    printf (i == 1 ? "%d %s\n" : "%.1f %s\n"), b, u[i]
  }'
}

# Is the device node a whole disk (not a partition)?
# Disk identity (whole disk? which transport? partition naming?) is defined once,
# in scripts/lib-target.sh. Both installers and every script that touches a disk
# use that definition, so the USB installer and the eMMC installer cannot drift
# into disagreeing about what "internal" means.
# lib-target.sh includes this file in turn, so the include is guarded in both
# directions. Without the guard, sourcing one from the other recurses until bash
# gives up ("too many open files" or a stack overflow), which is a hard failure
# that only shows up on the machine that has the disks.
if [[ -z "${TARKIN_LIB_TARKIN_LOADED:-}" ]]; then
  TARKIN_LIB_TARKIN_LOADED=1
  if ! declare -F tarkin_is_whole_disk >/dev/null 2>&1; then
    # shellcheck source=lib-target.sh
    . "$(dirname "${BASH_SOURCE[0]}")/lib-target.sh"
  fi
fi

# Refuses anything that is not a safe, whole, USB disk.
tarkin_assert_safe_usb_disk() {
  local dev="$1" why
  if declare -F tarkin_is_safe_usb_disk >/dev/null 2>&1; then
    why="$(tarkin_is_safe_usb_disk "$dev" 2>&1)" || { printf '%s\n' "$why"; return 1; }
    return 0
  fi
  tarkin_is_whole_disk "$dev" || { echo "$dev is not a whole disk."; return 1; }
  tarkin_is_usb_disk "$dev" || { echo "$dev is not on a USB port (internal disks are refused)."; return 1; }
  return 0
}

# Checksum helpers used everywhere (Alpine publishes .sha256 for every tarball).
tarkin_sha256_file() { sha256sum "$1" 2>/dev/null | awk '{ print $1 }'; }
tarkin_sha256_expect() { awk 'NR == 1 { print tolower($1) }' "$1" 2>/dev/null; }
