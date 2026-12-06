#!/bin/bash
# scripts/build/assemble-usb-image.sh - assemble a Tarkin USB boot image from a
# staged rootfs and a kernel FIT payload.
#
#   sudo bash scripts/build/assemble-usb-image.sh \
#       --rootfs dist/rootfs \
#       --fit dist/tarkin.itb \
#       --out dist/tarkin-usb.img
#
# CI-only tooling: this is never invoked on a Chromebook. It builds a disk
# image that can be written to a USB stick with dd.
#
# Needs root (for mkfs, losetup). No physical device is touched in CI.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

ROOTFS=""
FIT=""
OUT=""
STICK_SIZE=$((8 * 1024 * 1024 * 1024))  # 8 GiB default

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rootfs) ROOTFS="${2:?missing value for $1}"; shift 2 ;;
    --fit)    FIT="${2:?missing value for $1}"; shift 2 ;;
    --out)    OUT="${2:?missing value for $1}"; shift 2 ;;
    --size)   STICK_SIZE="${2:?missing value for $1}"; shift 2 ;;
    -h|--help)
      sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ -n "$ROOTFS" && -d "$ROOTFS" ]] || { echo "assemble-usb-image: --rootfs must be an existing directory" >&2; exit 1; }
[[ -n "$FIT" && -f "$FIT" ]] || { echo "assemble-usb-image: --fit must be an existing file" >&2; exit 1; }
[[ -n "$OUT" ]] || { echo "assemble-usb-image: --out is required" >&2; exit 1; }
[[ "$EUID" -eq 0 ]] || { echo "assemble-usb-image: needs root (mkfs, losetup)" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

IMG="$WORK/disk.img"
truncate -s "$STICK_SIZE" "$IMG"

echo "== Partitioning $IMG"
if command -v sgdisk >/dev/null 2>&1; then
  sgdisk --zap-all "$IMG" 2>/dev/null || true
  sgdisk --new=1:8192:+64M --change-name=1:KERN-A --typecode=1:FE3A2A5D-4F32-41A7-B725-ACCC3285A309 \
         --new=2:139264:0     --change-name=2:PMOS   --typecode=2:EBD0A0A2-B9E5-4433-87C0-68B6B72699C7 \
         --attributes=1:set:2 --attributes=1:set:56 \
         "$IMG" 2>/dev/null || true
else
  echo "assemble-usb-image: neither sgdisk nor cgpt available" >&2
  exit 1
fi

# Map the image
LOOP="$(losetup -fP --show "$IMG")"
trap 'losetup -d "$LOOP" 2>/dev/null || true; rm -rf "$WORK"' EXIT

PART1="${LOOP}p1"
PART2="${LOOP}p2"

# Wait for device nodes
for _ in 1 2 3 4 5; do
  [[ -b "$PART1" && -b "$PART2" ]] && break
  udevadm settle --timeout=2 2>/dev/null || sleep 1
done

echo "== Writing FIT kernel to $PART1"
dd if="$FIT" of="$PART1" bs=1M conv=fsync status=none

echo "== Formatting $PART2 as ext4 (label PMOS)"
mkfs.ext4 -F -L PMOS "$PART2" >/dev/null 2>&1

MNT="$WORK/mnt"
mkdir -p "$MNT"
mount "$PART2" "$MNT"

echo "== Copying rootfs"
cp -a "$ROOTFS/." "$MNT/"

# fstab
PARTUUID="$(blkid -s PARTUUID -o value "$PART2")"
printf 'PARTUUID=%s / ext4 defaults,noatime 0 1\n' "$PARTUUID" > "$MNT/etc/fstab"

sync
umount "$MNT"
losetup -d "$LOOP"

echo "== Copying image to $OUT"
cp "$IMG" "$OUT"
echo "== USB image assembled at $OUT"
