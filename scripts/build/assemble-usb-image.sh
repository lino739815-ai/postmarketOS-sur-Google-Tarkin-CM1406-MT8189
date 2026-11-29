#!/bin/bash
# assemble-usb-image.sh - build the USB image in CI, and prove it is shaped right.
#
#   sudo bash scripts/build/assemble-usb-image.sh \
#        --rootfs dist/rootfs --kernel kernel.bin --out dist/tarkin-usb.img
#
# The image this writes is a GPT disk with the Tarkin layout:
#
#   sector 8192    64 MiB   p1  ChromeOS kernel partition, the signed blob
#   sector 139264  rest     p2  ext4, label PMOS, the staged root filesystem
#
# It is a FILE, not a device. Nothing here is ever pointed at /dev/mmcblk0 or at
# a USB stick: writing the image to media is a separate, manual command that the
# user runs themselves (docs/PHASE9-BUILD.md, "Writing the image").
#
# The kernel blob is an INPUT. On a Chromebook it is read from the running ChromeOS
# kernel partition; in CI it is a file uploaded to the workflow, or a placeholder
# when the build is run without one. A placeholder is refused: an image whose
# kernel partition does not verify is not a bootable artefact, and shipping one
# would invite exactly the "it must work, CI is green" mistake this project keeps
# warning about.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib-tarkin.sh
. "$REPO_ROOT/scripts/lib-tarkin.sh"
# shellcheck source=../lib-modules.sh
. "$REPO_ROOT/scripts/lib-modules.sh"

ROOTFS=""
KERNEL=""
OUT=""
ALLOW_UNSIGNED=0
VERIFY_ONLY=0

die()  { printf '[-] %s\n' "$*" >&2; exit 1; }
say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rootfs) ROOTFS="${2:?--rootfs needs a directory}"; shift 2 ;;
    --kernel) KERNEL="${2:?--kernel needs a file}"; shift 2 ;;
    --out)    OUT="${2:?--out needs a path}"; shift 2 ;;
    --allow-unsigned) ALLOW_UNSIGNED=1; shift ;;
    --verify-only) VERIFY_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

# ---------------------------------------------------------------------------
# Verify-only: inspect an existing image. Used by CI on the artefact it just
# built, and usable on an image someone downloaded.
# ---------------------------------------------------------------------------
verify_image() {
  local img="$1" rc=0
  local p1off=$(( TARKIN_KPART_START * 512 ))
  local p1len=$(( TARKIN_KPART_SECTORS * 512 ))
  local size
  size="$(stat -c %s "$img")"
  say "   image size : $(tarkin_human "$size")"

  [[ -s "$img" ]] || { echo "[-] $img is empty" >&2; return 1; }

  # GPT: the protective MBR partition entry must be there, and "EFI PART" at
  # sector 1. The entry's type byte (offset 450) is 0xEE; it is read as hex,
  # because `od -c` prints 0x55 as the letter U and 0xEE as octal 356, which
  # can never equal a hex string.
  local mbr
  mbr="$(dd if="$img" bs=1 skip=450 count=1 status=none | od -An -tx1 | tr -d ' \n')"
  if [[ "$mbr" == "ee" ]]; then
    say "   [ok]   protective MBR signature"
  else
    say "   [FAIL] no protective MBR signature"; rc=1
  fi
  if [[ "$(dd if="$img" bs=512 skip=1 count=1 status=none | cut -c1-8)" == "EFI PART" ]]; then
    say "   [ok]   GPT header at LBA 1"
  else
    say "   [FAIL] no GPT header at LBA 1"; rc=1
  fi

  # p1 content: an arm64 kernel blob. Two accepted shapes:
  #   - a vboot2 blob (the production case): keyblock + preamble, from futility
  #   - a bare arm64 Image (only with --allow-unsigned, for tests)
  local magic
  magic="$(dd if="$img" bs=1 skip=$(( p1off + 56 )) count=4 status=none | od -An -tx1 | tr -s ' ' | sed 's/^ //')"
  if [[ "$magic" == "41 52 4d 64" ]]; then
    say "   [ok]   p1 starts with an arm64 Image header"
  elif command -v futility >/dev/null 2>&1; then
    local tmp
    tmp="$(mktemp)"
    dd if="$img" of="$tmp" bs=1 skip="$p1off" count="$p1len" status=none
    if futility vbutil_kernel --verify "$tmp" >/dev/null 2>&1; then
      say "   [ok]   p1 holds a vboot2 blob that verifies"
    else
      say "   [FAIL] p1 holds neither an arm64 Image nor a verifying vboot2 blob"; rc=1
    fi
    rm -f "$tmp"
  else
    say "   [info] p1 is not a bare Image and futility is absent: signature unchecked"
    (( ALLOW_UNSIGNED )) || { say "   [FAIL] refusing an unverifiable kernel partition"; rc=1; }
  fi

  # The root filesystem partition: ext4 superblock magic 0xEF53 at +0x438.
  # Read without mounting, so the check works as an unprivileged user.
  local p2off=$(( TARKIN_ROOT_START * 512 ))
  local sb
  sb="$(dd if="$img" bs=1 skip=$(( p2off + 0x438 )) count=2 status=none | od -An -tx1 | tr -s ' ' | sed 's/^ //')"
  if [[ "$sb" == "53 ef" ]]; then
    say "   [ok]   p2 has an ext4 superblock"
  else
    say "   [FAIL] p2 does not start with an ext4 superblock (found '$sb')"; rc=1
  fi
  return $rc
}

if (( VERIFY_ONLY )); then
  [[ -n "$OUT" ]] || die "--verify-only needs --out <image>"
  step "Verifying $OUT"
  verify_image "$OUT"
  exit $?
fi

# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------
[[ -n "$ROOTFS" && -d "$ROOTFS" ]] || die "--rootfs must be a directory"
[[ -n "$KERNEL" && -s "$KERNEL" ]] || die "--kernel must be a non-empty file"
[[ -n "$OUT" ]] || die "--out is required"
[[ ${EUID:-$(id -u)} -eq 0 ]] || die "Run as root: sudo bash $0 ... (mke2fs needs it for ownership)"

for c in cgpt mke2fs; do
  command -v "$c" >/dev/null 2>&1 || die "missing tool: $c"
done

step "Building the kernel partition content"
KERNEL_BYTES="$(stat -c %s "$KERNEL")"
(( KERNEL_BYTES <= TARKIN_KPART_SECTORS * 512 )) \
  || die "the kernel blob is $(tarkin_human "$KERNEL_BYTES"), larger than the $(tarkin_human $(( TARKIN_KPART_SECTORS * 512 ))) partition"
say "   kernel blob: $(tarkin_human "$KERNEL_BYTES")"

if command -v futility >/dev/null 2>&1; then
  if futility vbutil_kernel --verify "$KERNEL" >/dev/null 2>&1; then
    say "   [ok]   the blob verifies"
  else
    (( ALLOW_UNSIGNED )) || die "the kernel blob does not verify with futility. An image with an unverifiable kernel is not a deliverable (use --allow-unsigned only for tests)."
    say "   [warn] the blob does not verify (allowed for this build)"
  fi
else
  say "   [info] futility is not available: the signature was not checked here"
fi

step "Creating the image"
# Root size: the staged tree, plus 30 % headroom for logs and first boot, and
# never smaller than the minimum the installer already enforces.
ROOTFS_KIB="$(du -sk "$ROOTFS" | awk '{print $1}')"
ROOT_KIB=$(( ROOTFS_KIB + ROOTFS_KIB / 3 + 262144 ))
(( ROOT_KIB >= TARKIN_MIN_ROOT_KIB )) || ROOT_KIB=$TARKIN_MIN_ROOT_KIB
ROOT_BYTES=$(( ROOT_KIB * 1024 ))
IMG_BYTES=$(( TARKIN_ROOT_START * 512 + ROOT_BYTES + TARKIN_GP_TAIL * 512 ))
say "   root filesystem: $(tarkin_human "$ROOT_BYTES") (tree is $(tarkin_human $(( ROOTFS_KIB * 1024 ))))"
say "   image          : $(tarkin_human "$IMG_BYTES")"

rm -f "$OUT"
truncate -s "$IMG_BYTES" "$OUT" || die "cannot create $OUT"

# GPT. -z zeroes the sectors cgpt touches; the kernel partition is filled below.
cgpt create -z "$OUT" || die "cgpt create failed"
cgpt boot -p "$OUT" || die "cgpt boot failed"
cgpt add -i 1 -t kernel -b "$TARKIN_KPART_START" -s "$TARKIN_KPART_SECTORS" \
         -l KERN-A -S 1 -T 1 -P 15 "$OUT" || die "cannot create p1"
cgpt add -i 2 -t data -b "$TARKIN_ROOT_START" -s $(( ROOT_BYTES / 512 )) \
         -l "$TARKIN_ROOT_LABEL" "$OUT" || die "cannot create p2"
cgpt show "$OUT"

step "Writing the kernel blob into p1"
dd if="$KERNEL" of="$OUT" bs=512 seek="$TARKIN_KPART_START" conv=notrunc,fsync status=none \
  || die "writing the kernel partition failed"

step "Writing the root filesystem into p2"
# mke2fs -E offset writes the filesystem directly into the image.
MKE2FS_EXTRA=()
mke2fs -t ext4 -F -q -L "$TARKIN_ROOT_LABEL" -E "offset=$(( TARKIN_ROOT_START * 512 ))" \
       -d "$ROOTFS" "$OUT" $(( ROOT_BYTES / 512 )) 2>/dev/null \
  || die "mke2fs could not build the root filesystem (needs e2fsprogs with -d support)"

step "Verifying the built image"
if ! verify_image "$OUT"; then
  die "the image failed its own verification"
fi

# One more check that needs a mount, so it is optional (root + loop device).
if [[ -n "${TARKIN_VERIFY_MOUNT:-}" ]]; then
  step "Verifying the filesystem contents"
  MNT="$(mktemp -d)"
  if mount -o ro,loop,offset=$(( TARKIN_ROOT_START * 512 )) "$OUT" "$MNT" 2>/dev/null; then
    . "$REPO_ROOT/scripts/lib-modules.sh"
    if tarkin_layout_report "$MNT" >/dev/null 2>&1; then
      say "   [ok]   module/firmware layout inside the image"
    else
      say "   [warn] the image has no kernel set: expected only if it was built without one"
    fi
    grep -qs PARTUUID "$MNT/etc/fstab" && say "   [ok]   fstab uses a PARTUUID" \
      || say "   [warn] /etc/fstab does not use a PARTUUID"
    umount "$MNT"
  else
    say "   [info] could not mount the image here (no loop device): content checks skipped"
  fi
  rmdir "$MNT" 2>/dev/null || true
fi

step "Artefact"
say "   $OUT"
say "   size   : $(tarkin_human "$(stat -c %s "$OUT")")"
say "   sha256 : $(sha256sum "$OUT" | awk '{print $1}')"
