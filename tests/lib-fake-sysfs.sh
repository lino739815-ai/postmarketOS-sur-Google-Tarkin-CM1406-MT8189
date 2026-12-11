# shellcheck shell=bash
# lib-fake-sysfs.sh - describe a machine, in a directory, for the target checks.
#
# scripts/lib-target.sh reads $TARKIN_SYS (default /sys) and $TARKIN_PROC
# (default /proc). Pointing those at a fixture is how the safety rules of
# install/install-emmc.sh are tested without a single real block device:
# the decision "is this the internal eMMC or a USB stick" becomes a directory
# layout the test writes, not a property of the machine the test runs on.
#
# Layout produced (the parts lib-target.sh reads):
#   $root/sys/class/block/<name>            -> symlink into devices/...
#   $root/sys/block/<name>/dev, size, ...   (via the symlink)
#   $root/sys/devices/.../block/<name>/      the "real" device directory
#   $root/proc/1/mountinfo                   what is mounted, and where
#   $root/proc/swaps
#
# The symlink targets deliberately include or exclude "/usb" and "/mmc_host",
# because those substrings are exactly what the transport detection keys on.

# fake_sysfs_init <root>
fake_sysfs_init() {
  local r="$1"
  mkdir -p "$r/sys/block" "$r/sys/class/block" "$r/sys/devices" "$r/proc/1"
  : > "$r/proc/1/mountinfo"
  printf 'Filename\tType\tSize\tUsed\tPriority\n' > "$r/proc/swaps"
}

# fake_sysfs_add_disk <root> <name> <bytes> <iface> [model]
#   iface: usb | mmc | nvme | sata | loop | zram
# Also creates <name>p1 or <name>1 depending on the naming, because a real
# ChromeOS disk always has partitions and the installers look at them.
fake_sysfs_add_disk() {
  local r="$1" name="$2" bytes="$3" iface="$4" model="${5-FakeDisk}"
  local devdir size_sectors pname

  case "$iface" in
    usb)  devdir="$r/sys/devices/pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/$name" ;;
    mmc)  devdir="$r/sys/devices/platform/soc/11230000.mmc/mmc_host/mmc0/mmc0:0001/block/$name" ;;
    nvme) devdir="$r/sys/devices/pci0000:00/0000:00:1d.0/nvme/nvme0/$name" ;;
    sata) devdir="$r/sys/devices/pci0000:00/0000:00:17.0/ata1/host1/target1:0:0/1:0:0:0/block/$name" ;;
    loop|zram|virtual) devdir="$r/sys/devices/virtual/block/$name" ;;
    *)    devdir="$r/sys/devices/$name" ;;
  esac

  mkdir -p "$devdir"
  size_sectors=$(( bytes / 512 ))
  printf '%s\n' "$size_sectors" > "$devdir/size"
  if [[ "$iface" != loop && "$iface" != zram && "$iface" != virtual ]]; then
    mkdir -p "$devdir/device"
    [[ -z "$model" ]] || printf '%s\n' "$model" > "$devdir/device/model"
  fi
  ln -sfn "../../${devdir#"$r/sys/"}" "$r/sys/class/block/$name"
  ln -sfn "../devices/${devdir#"$r/sys/devices/"}" "$r/sys/block/$name"

  # Use Linux's real sysfs representation, not a test-only whitespace pair.
  local base_ma base_mi
  case "$iface" in
    mmc)  base_ma=179 ;;
    usb|sata) base_ma=8 ;;
    nvme) base_ma=259 ;;
    loop) base_ma=7 ;;
    zram) base_ma=254 ;;
    *)    base_ma=7 ;;
  esac
  base_mi="$FAKE_SYSFS_MI"
  FAKE_SYSFS_MI=$(( FAKE_SYSFS_MI + 1 ))
  printf '%s:%s\n' "$base_ma" "$base_mi" > "$devdir/dev"

  # loop and zram expose whole virtual disks, not partition fixtures.
  if [[ "$iface" != loop && "$iface" != zram && "$iface" != virtual ]]; then
    case "$name" in
      mmcblk*|nvme*) pname="${name}p1" ;;
      *)             pname="${name}1" ;;
    esac
    mkdir -p "$devdir/$pname/holders"
    printf '%s:%s\n' "$base_ma" "$(( base_mi + 100 ))" > "$devdir/$pname/dev"
    printf '1\n' > "$devdir/$pname/partition"
    printf '%s\n' "$(( size_sectors - 8192 ))" > "$devdir/$pname/size"
  fi
  mkdir -p "$devdir/holders"
  return 0
}
# fake_sysfs_mount <root> "<maj:min>" <target>
fake_sysfs_mount() {
  local r="$1" mm="$2" target="$3"
  # mountinfo fields: id parent maj:min root target opts - fstype src superopts.
  # Require the kernel's actual MAJOR:MINOR representation. A whitespace pair
  # is not what sysfs or mountinfo supplies and must not hide parser regressions.
  [[ "$mm" =~ ^[0-9]+:[0-9]+$ ]] || return 2
  printf '%s %s %s / %s rw - ext4 /dev/fake rw\n' "$((++FAKE_SYSFS_MID))" 1 "$mm" "$target" \
    >> "$r/proc/1/mountinfo"
}

# fake_sysfs_swap <root> <path>
fake_sysfs_swap() {
  local r="$1" path="$2"
  printf '%s\tpartition\t1048576\t0\t-2\n' "$path" >> "$r/proc/swaps"
}

# fake_sysfs_env <root>: the environment line a test uses to activate it.
# Usage:  eval "$(fake_sysfs_env "$TMP/fake")"
fake_sysfs_env() {
  printf 'TARKIN_SYS=%q TARKIN_PROC=%q\n' "$1/sys" "$1/proc"
}

FAKE_SYSFS_MI=${FAKE_SYSFS_MI:-16}
FAKE_SYSFS_MID=${FAKE_SYSFS_MID:-100}

# fake_loop_disk <path> <MiB>: a real sparse file usable as a loop device when
# the test environment can allocate one. Returns 1 if loop devices are not
# available, so the caller can skip instead of fail.
fake_loop_disk() {
  local path="$1" mib="${2:-64}"
  truncate -s "${mib}M" "$path" 2>/dev/null || return 1
  return 0
}

# loop_available: can this environment attach a loop device?
loop_available() {
  command -v losetup >/dev/null 2>&1 || return 1
  [[ -w /dev/loop-control ]] 2>/dev/null || return 1
  return 0
}
