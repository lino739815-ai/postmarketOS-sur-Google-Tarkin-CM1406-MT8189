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
# guid_to_gpt_bytes <guid>: the on-disk byte order of a GPT type GUID.
# The first three fields are little-endian, the last two big-endian.
guid_to_gpt_bytes() {
  local g="${1//-/}"
  # One argument, one %s: the old form had sixteen %s and five arguments, which
  # happens to work (bash fills the rest with empty strings) but reads as a bug.
  printf '%s\n' \
    "${g:6:2}${g:4:2}${g:2:2}${g:0:2}${g:10:2}${g:8:2}${g:14:2}${g:12:2}${g:16:2}${g:18:2}${g:20:12}"
}

# hex_byte_at <hexstring> <index>: byte <index> of a hex string, 0-based.
hex_byte_at() {
  local h="$1" i="$2"
  printf '%s\n' "${h:$(( i * 2 )):2}"
}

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

  # p1 content: a ChromeOS kernel partition -- a vboot2 vblock followed by a
  # kernel blob (kernel | config | params | bootloader). This is what
  # depthcharge verifies before it runs anything, and a bare arm64 Image is NOT
  # it: the firmware looks for the keyblock, not for the Image magic. A raw
  # Image is therefore refused unless --allow-unsigned says this is a test
  # image, and even then it is reported as what it is.
  #
  # The check runs scripts/vboot/vboot_kernel.py, which verifies the signatures
  # for real (RSA PKCS#1 v1.5 over the keyblock, the preamble and the body),
  # rather than trusting a magic number.
  local tmpblob
  tmpblob="$(mktemp)"
  # bs=512, not bs=1: p1off and p1len are sector-aligned by construction
  # (TARKIN_KPART_START/SECTORS * 512), so this extracts the identical bytes,
  # but bs=1 would issue one read() and one write() per byte -- 67 million
  # syscall pairs for a 64 MiB kernel partition, which took this verification
  # step minutes instead of milliseconds. Every other dd in this file that
  # copies a whole structure already uses a matching block size; the ones that
  # still use bs=1 copy a few bytes at a fixed offset and are correct as they
  # are.
  dd if="$img" of="$tmpblob" bs=512 skip="$TARKIN_KPART_START" \
    count="$TARKIN_KPART_SECTORS" status=none
  local vboot_rc=0 vboot_out
  vboot_out="$(python3 "$REPO_ROOT/scripts/vboot/vboot_kernel.py" verify "$tmpblob" \
      --min-size $(( 1024 * 1024 )) 2>&1)" || vboot_rc=$?
  if (( vboot_rc == 0 )); then
    say "   [ok]   p1 is a vboot2 kernel partition and its signatures verify"
    printf '%s\n' "$vboot_out" | sed 's/^\[ok\]   /          /' | head -6
  else
    # Distinguish the shapes, because the fix differs: a bare Image means "the
    # blob was never repacked"; a truncated or unverifiable vboot blob means
    # "the repack went wrong".
    local magic
    magic="$(dd if="$img" bs=1 skip=$(( p1off + 56 )) count=4 status=none \
      | od -An -v -tx1 | tr -s ' ' | sed 's/^ //')"
    if [[ "$magic" == "41 52 4d 64" ]] && (( ALLOW_UNSIGNED )); then
      say "   [warn] p1 holds a bare arm64 Image, not a vboot kernel partition"
      say "          (--allow-unsigned: test image only; this will NOT boot)"
    elif [[ "$magic" == "41 52 4d 64" ]]; then
      say "   [FAIL] p1 holds a bare arm64 Image with no vboot signature:"
      say "          depthcharge would refuse it before it looks for a root filesystem."
      say "          Repack the stock kernel partition with scripts/set-cmdline.sh"
      say "          (futility vbutil_kernel --repack ... --flags 0) and use that as --kernel."
      rc=1
    else
      say "   [FAIL] p1 is not a valid vboot2 kernel partition:"
      printf '%s\n' "$vboot_out" | sed 's/^/          /' | head -4
      rc=1
    fi
  fi
  rm -f "$tmpblob"

  # The kernel partition's GPT entry: type GUID and attribute word, read from
  # the primary partition array (LBA 2 onwards, 128 bytes per entry). This is
  # the check that the partition is actually bootable as far as depthcharge is
  # concerned, and it is backend-independent: cgpt and sgdisk must both produce
  # these bytes.
  local entry
  # -v is essential: od collapses repeated lines into "*", so a partition entry
  # full of zero bytes would come back shorter than 256 hex digits and every
  # offset after the first run of zeros would be wrong.
  entry="$(dd if="$img" bs=1 skip=1024 count=128 status=none | od -An -v -tx1 | tr -d ' \n')"
  # type GUID is stored little-endian in its first three fields
  local want_guid got_guid
  want_guid="$(guid_to_gpt_bytes "$TARKIN_KERNEL_TYPE_GUID")"
  got_guid="${entry:0:32}"
  if [[ "$got_guid" == "$want_guid" ]]; then
    say "   [ok]   p1 type is the ChromeOS kernel GUID"
  else
    say "   [FAIL] p1 type is $got_guid, expected $want_guid (ChromeOS kernel)"; rc=1
  fi
  # attributes: bytes 48..55 of the entry, little-endian
  local attrs
  attrs="${entry:96:16}"
  # byte 6 = bits 48-55: priority (low nibble) and tries (high nibble)
  # byte 7 = bits 56-63: bit 56 is "successful"
  local b6 b7
  b6="$(hex_byte_at "$attrs" 6)"
  b7="$(hex_byte_at "$attrs" 7)"
  if (( (0x$b7 & 0x01) == 1 )); then
    say "   [ok]   p1 is marked successful"
  else
    say "   [FAIL] p1 attribute byte 7 is 0x$b7: the successful bit (56) is not set"; rc=1
  fi
  if (( (0x$b6 >> 4) > 0 )); then
    say "   [ok]   p1 has $(( 0x$b6 >> 4 )) boot attempt(s) left"
  else
    say "   [FAIL] p1 tries field is 0: the firmware would not try it"; rc=1
  fi
  if (( (0x$b6 & 0x0f) == 15 )); then
    say "   [ok]   p1 priority is 15"
  else
    say "   [FAIL] p1 priority is $(( 0x$b6 & 0x0f )), expected 15"; rc=1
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

# Two ways to write the same partition table. cgpt is the ChromeOS tool and is
# preferred, because its attribute handling is the one the firmware expects. It
# is not packaged on Ubuntu 24.04, so sgdisk (gdisk) is accepted as a backend:
# it writes the same type GUID and the same raw attribute word, which is what
# depthcharge actually reads. The attribute encoding is spelled out below rather
# than left to a flag name, so it can be checked against cgpt's.
command -v mke2fs >/dev/null 2>&1 || die "missing tool: mke2fs (e2fsprogs)"
if command -v cgpt >/dev/null 2>&1; then
  GPT_BACKEND=cgpt
elif command -v sgdisk >/dev/null 2>&1; then
  GPT_BACKEND=sgdisk
else
  die "neither cgpt (vboot-kernel-utils) nor sgdisk (gdisk) is available: one is required to write the GPT"
fi
say "   GPT backend: $GPT_BACKEND"

step "Building the kernel partition content"
KERNEL_BYTES="$(stat -c %s "$KERNEL")"
(( KERNEL_BYTES <= TARKIN_KPART_SECTORS * 512 )) \
  || die "the kernel blob is $(tarkin_human "$KERNEL_BYTES"), larger than the $(tarkin_human $(( TARKIN_KPART_SECTORS * 512 ))) partition"
say "   kernel blob: $(tarkin_human "$KERNEL_BYTES")"

# The input blob is checked here, before the image exists, with the same
# verifier the finished image is checked with. futility is used when present
# (it is the reference implementation), and the Python verifier otherwise, so
# the check does not silently disappear on a machine without vboot-utils.
BLOB_OK=0
if command -v futility >/dev/null 2>&1; then
  if futility vbutil_kernel --verify "$KERNEL" >/dev/null 2>&1; then
    BLOB_OK=1
    say "   [ok]   the blob verifies with futility"
  fi
fi
if (( ! BLOB_OK )); then
  # Not `local`: this is top-level script code, not a function. shellcheck's
  # SC2168 was an error in a script that CI only reports as informational, so
  # it had been sitting there unchecked.
  vboot_input_log="$(mktemp)"
  if python3 "$REPO_ROOT/scripts/vboot/vboot_kernel.py" verify "$KERNEL" \
       --min-size $(( 1024 * 1024 )) >"$vboot_input_log" 2>&1; then
    BLOB_OK=1
    say "   [ok]   the blob is a valid vboot2 kernel partition"
    sed 's/^\[ok\]   /          /' "$vboot_input_log" | head -4
  else
    (( ALLOW_UNSIGNED )) || {
      say "   [FAIL] this is not a vboot kernel partition depthcharge will accept:"
      sed 's/^/          /' "$vboot_input_log" | grep -E 'FAIL|\[-\]' | head -4
      die "refusing to build an image around an unverifiable kernel. Use the repacked stock partition (docs/PHASE9-BUILD.md); --allow-unsigned exists only for test images."
    }
    say "   [warn] the blob is not a vboot kernel partition (--allow-unsigned: test image only)"
  fi
  rm -f "$vboot_input_log"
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

# From here on the file exists, and any failure -- a backend that cannot write
# the table, mke2fs dying half way, a verification that finds the result wrong
# -- must not leave it behind. A half-written image is worse than no image: it
# is gigabytes of plausible-looking file that a user can `dd` to a stick.
BUILD_OK=0
cleanup_partial_image() {
  (( BUILD_OK == 1 )) && return 0
  [[ -n "$OUT" && -e "$OUT" ]] || return 0
  rm -f "$OUT"
  printf '[-] build failed: removed the partial image %s\n' "$OUT" >&2
}
trap cleanup_partial_image EXIT

# GPT. The kernel partition carries the ChromeOS attribute bits, because that is
# what depthcharge reads to decide whether a partition is bootable. The 64-bit
# attribute word is laid out by the ChromeOS disk format as:
#
#   bits 48-51  priority         (0-15)   cgpt -P
#   bits 52-55  tries            (0-15)   cgpt -T
#   bit  56     successful                cgpt -S
#   bit  59     no auto priority          cgpt -N
#
# With P=15, T=1, S=1 the bytes are:
#   byte 6 (bits 48-55) = 0x1f   (priority f, tries 1)
#   byte 7 (bits 56-63) = 0x01   (successful)
#
# This is the encoding the phase-7 installer relies on (`cgpt add -S 1 -T 1
# -P 15`), written out here because gdisk has no notion of "tries".
# KERNEL_ATTR_* come from scripts/lib-tarkin.sh: one definition, shared with
# the eMMC installer.
say "   kernel attributes: priority bits ${KERNEL_ATTR_PRIORITY_BITS[*]}, tries bit $KERNEL_ATTR_TRIES_BIT, successful bit $KERNEL_ATTR_SUCCESSFUL_BIT"

if [[ "$GPT_BACKEND" == cgpt ]]; then
  cgpt create -z "$OUT" || die "cgpt create failed"
  cgpt boot -p "$OUT" || die "cgpt boot failed"
  cgpt add -i 1 -t kernel -b "$TARKIN_KPART_START" -s "$TARKIN_KPART_SECTORS" \
           -l KERN-A -S 1 -T 1 -P 15 "$OUT" || die "cannot create p1"
  cgpt add -i 2 -t data -b "$TARKIN_ROOT_START" -s $(( ROOT_BYTES / 512 )) \
           -l "$TARKIN_ROOT_LABEL" "$OUT" || die "cannot create p2"
  cgpt show "$OUT"
else
  sgdisk --zap-all "$OUT" >/dev/null || die "sgdisk --zap-all failed"
  # -Z clears the in-memory table, -o creates a fresh GPT (protective MBR too).
  sgdisk -o "$OUT" >/dev/null || die "sgdisk could not create the GPT"
  sgdisk -n "1:${TARKIN_KPART_START}:$(( TARKIN_KPART_START + TARKIN_KPART_SECTORS - 1 ))" \
         -t "1:${TARKIN_KERNEL_TYPE_GUID}" -c "1:KERN-A" \
         "$OUT" >/dev/null || die "sgdisk could not create p1"
  # One bit per call: sgdisk's -A takes a bit number, and a space-separated
  # list in one argument is not a list it understands (only the first is set,
  # which is exactly how the first attempt produced 0x01 instead of 0x1f01).
  for bit in "${KERNEL_ATTR_PRIORITY_BITS[@]}" "$KERNEL_ATTR_TRIES_BIT" "$KERNEL_ATTR_SUCCESSFUL_BIT"; do
    sgdisk -A "1:set:$bit" "$OUT" >/dev/null || die "could not set attribute bit $bit on p1"
  done
  sgdisk -n "2:${TARKIN_ROOT_START}:$(( TARKIN_ROOT_START + ROOT_BYTES / 512 - 1 ))" \
         -t "2:${TARKIN_ROOT_TYPE_GUID}" -c "2:${TARKIN_ROOT_LABEL}" \
         "$OUT" >/dev/null || die "sgdisk could not create p2"
  sgdisk -p "$OUT" || die "sgdisk could not read back the table"
fi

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
BUILD_OK=1
say "   $OUT"
say "   size   : $(tarkin_human "$(stat -c %s "$OUT")")"
say "   sha256 : $(sha256sum "$OUT" | awk '{print $1}')"
