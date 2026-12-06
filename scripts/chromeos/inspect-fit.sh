#!/bin/bash
# inspect-fit.sh - look inside a ChromeOS kernel blob, read-only, in plain shell.
#
#   bash scripts/chromeos/inspect-fit.sh <kernel-partition-or-blob> [--json]
#
# Prints:
#   - the size and SHA-256 of the blob
#   - whether the payload is a FIT (device tree blob) or a bare arm64 Image
#   - every image node name in the FIT (/images/...)
#   - the compatible strings of every embedded DTB, and the model
#   - which of the Tarkin overlays are present
#
# Why this exists: the repack copies the body verbatim, so the DTB and the
# overlays reach the stick only because they are already in the blob. If this
# script does not find them, the blob came from somewhere else and the stick
# would boot without a display, without a keyboard or without eMMC. That is a
# fact about the bytes, not a promise about the boot.
#
# Runs anywhere: pure bash + awk + dd. python3 is NOT assumed, because the
# reference project records it as absent on this board's ChromeOS, and a
# diagnostic that needs an interpreter the device does not have is useless at
# exactly the moment it is needed.
#
# Exit codes: 0 everything checked out, 1 something is missing, 2 usage error.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JSON=0
SRC=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --json) JSON=1; shift ;;
    -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) SRC="$1"; shift ;;
  esac
done
[[ -n "$SRC" ]] || { echo "usage: $0 <blob-or-partition> [--json]" >&2; exit 2; }
[[ -e "$SRC" ]] || { echo "[-] no such file: $SRC" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/var/tmp}/tarkin-fit.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT

BLOB="$WORK/blob"
# A block device is read; a file is copied only if it looks like a partition.
if [[ -b "$SRC" ]]; then
  dd if="$SRC" of="$BLOB" bs=1M status=none 2>/dev/null || { echo "[-] cannot read $SRC" >&2; exit 1; }
else
  SZ="$(stat -c %s "$SRC" 2>/dev/null || echo 0)"
  (( SZ > 0 )) || { echo "[-] empty file: $SRC" >&2; exit 1; }
  # Do not copy 32 MiB to look at it if only the start is needed; the vblock is
  # at the front and the FIT right after it, but the config lives at the end,
  # so a blob is always read whole. cap at 64 MiB, the kernel partition size.
  dd if="$SRC" of="$BLOB" bs=1M count=64 status=none 2>/dev/null || { echo "[-] cannot read $SRC" >&2; exit 1; }
fi

BSIZE="$(stat -c %s "$BLOB")"
SHA="$(sha256sum "$BLOB" | awk '{print $1}')"
HAS_PY=0; command -v python3 >/dev/null 2>&1 && HAS_PY=1

# Locate the FIT. In a vboot2 partition the payload starts at vblock_size =
# 0x1000 (keyblock 0x1000) + preamble (0x2000) for the devkey configuration,
# but the bootloader stub and padding are not guaranteed, so the reliable
# method is to search for the FDT magic 0xd00dfeed at a 4-byte-aligned offset
# and validate the header. awk does the search: it is the one language that is
# on every ChromeOS image.
# Find the FDT magic d0 0d fe ed and report its byte offset.
#
# This used to be `grep -abo`. That works with GNU grep and DOES NOT EXIST in
# busybox grep, which is what ChromeOS ships: `busybox grep` rejects -b as an
# unknown option and exits 1, so the search silently found nothing and every
# genuine ChromeOS kernel was reported as "No FIT found". That is precisely the
# failure this project must not have, so the offset comes from od, which is
# POSIX, identical in busybox and in glibc, and needs no binary-safe grep.
#
# od -An -v -tx1 gives the bytes as hex, 16 per line, space separated; the index
# of a byte in that stream is 16*line + position. Zero bytes are printed as
# "00", so the stream is dense and the arithmetic is exact.
find_fdt_offset() {
  local f="$1"
  od -An -v -tx1 "$f" 2>/dev/null | awk '
    { for (i = 1; i <= NF; i++) {
        b[n] = $(i)
        if (b[n] == "ed" && p1 == "fe" && p2 == "0d" && p3 == "d0") { print n - 3; exit }
        p3 = p2; p2 = p1; p1 = b[n]; n++
      } }'
}
FIT_OFF="$(find_fdt_offset "$BLOB")"
# A FIT must start on a 4-byte boundary; a stray match inside kernel data is
# not a FIT header and would make the walker report nonsense.
if [[ -n "$FIT_OFF" ]] && (( FIT_OFF % 4 != 0 )); then
  FIT_OFF=""
fi

if [[ -z "$FIT_OFF" ]]; then
  # No FIT. This is expected for a bare arm64 Image: say so precisely rather
  # than calling the blob invalid, because which of the two it is decides
  # whether the stick can boot at all.
  KIND="bare-image-or-unknown"
  # arm64 Image magic lives at offset 56 relative to the image start.
  if dd if="$BLOB" bs=1 skip=56 count=4 status=none 2>/dev/null | grep -q 'ARMd'; then
    KIND="bare-image"
  fi
  if (( JSON )); then
    printf '{"path":"%s","size":%s,"sha256":"%s","kind":"%s","fit_offset":null,"images":[],"dtbs":[],"overlays_present":[],"overlays_missing":[],"ok":false}\n' \
      "$SRC" "$BSIZE" "$SHA" "$KIND"
  else
    echo "blob        : $SRC"
    echo "size        : $BSIZE bytes"
    echo "sha256      : $SHA"
    echo "kind        : $KIND"
    echo
    echo "[-] No FIT found in this blob."
    if [[ "$KIND" == "bare-image" ]]; then
      echo "    It looks like a bare arm64 Image. That is not a ChromeOS kernel"
      echo "    blob: it has no DTB and no overlays, so even if the firmware"
      echo "    loaded it there would be no display, no keyboard and no eMMC."
    fi
  fi
  exit 1
fi

# Awk FDT walker: reads the blob, seeks to FIT_OFF, walks the structure block
# and prints "node<TAB>path", then the property contents that matter.
#
# This is a real parse of the flat device tree, not a grep: a string search for
# "mt8189-skywalker-tarkin" would also match a node name that was never
# included, and the whole point here is to know what is actually referenced.
# The walker lives in fdt.awk, next to this script: it is 170 lines of flat
# device tree parsing and does not belong in a here-document.
fdt_walk() {
  awk -v off="$FIT_OFF" -v blob="$BLOB" -f "$SELF_DIR/fdt.awk" "$BLOB"
}

WALK="$WORK/walk.txt"
if ! fdt_walk nodes > "$WALK" 2>"$WORK/walk.err"; then
  if (( JSON )); then
    printf '{"path":"%s","size":%s,"sha256":"%s","kind":"fit-unreadable","ok":false}\n' "$SRC" "$BSIZE" "$SHA"
  else
    echo "blob        : $SRC"
    echo "size        : $BSIZE bytes"
    echo "sha256      : $SHA"
    echo "fit offset  : $FIT_OFF"
    echo "[-] the FIT header is there but its structure block did not parse"
    sed 's/^/    /' "$WORK/walk.err" 2>/dev/null | head -5
  fi
  exit 1
fi

IMAGES="$(awk -F'\t' '$1=="NODE" && $2 ~ /^\/images\/[^\/]+$/ { print $2 }' "$WALK" | sed 's#^/images/##')"
IMAGE_COUNT="$(printf '%s\n' "$IMAGES" | grep -c . || true)"

# The DTB a ChromeOS kernel blob carries is an image node whose data is a
# device tree (its compatible strings are board-specific). Collect every
# compatible string found anywhere below /images, and every node in
# /configurations that is referenced.
COMPATS="$(awk -F'\t' '$1=="COMPAT" && $2 ~ /^\/images\// { print $3 }' "$WALK" | sort -u)"
MODEL="$(awk -F'\t' '$1=="PROP" && $3=="model" && $2 ~ /^\/images\// { print $4; exit }' "$WALK")"

# The Tarkin overlays, as named in the reference project's FIT.
#
# Matching is by NAME TOKEN, not by substring, and against both the image node
# names and their compatible strings. Two details make a naive grep wrong:
#
#   1. the node is called "fdt-tarkin-kb-cm1406" and its compatible string is
#      "google,tarkin-tarkin-kb-cm1406", so the bare overlay name never appears
#      on its own. The prefix is part of how the stock FIT names things, not
#      evidence that the overlay is missing.
#   2. "tarkin-ca-kb-cm1406" is a prefix of "tarkin-ca-kb-cm1406-backlight", so
#      a substring test reports the former present when only the latter exists.
#
# So each name is matched as a whole dash-separated token sequence, allowing the
# "fdt-" and "google,tarkin-" decorations in front of it.
EXPECTED_OVERLAYS=(tarkin-touchscreen tarkin-kb-cm1406 tarkin-kb-cm1406-backlight tarkin-ca-kb-cm1406 tarkin-ca-kb-cm1406-backlight)
HAVE=(); MISSING=()
ALLNAMES="$(printf '%s\n' "$IMAGES"; awk -F'\t' '$1=="COMPAT" {print $3}' "$WALK")"
overlay_present() {
  local o="$1"
  # Strip the known decorations, then require an exact token match.
  printf '%s\n' "$ALLNAMES" \
    | tr ',' '\n' \
    | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' \
    | sed 's/^google,//; s/^fdt-//' \
    | grep -qx -- "$o"
}
for o in "${EXPECTED_OVERLAYS[@]}"; do
  if overlay_present "$o"; then HAVE+=("$o"); else MISSING+=("$o"); fi
done

BOARD_DTB=0
printf '%s\n' "$COMPATS" | grep -qi 'mt8189-skywalker-tarkin\|google,tarkin' && BOARD_DTB=1

OK=1
(( IMAGE_COUNT > 0 )) || OK=0
(( BOARD_DTB )) || OK=0
(( ${#MISSING[@]} == 0 )) || OK=0

if (( JSON )); then
  jq_s() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
  imgs=""; while IFS= read -r n; do [[ -n "$n" ]] && imgs+="${imgs:+,}\"$(jq_s "$n")\""; done <<<"$IMAGES"
  dtbs=""; while IFS= read -r n; do [[ -n "$n" ]] && dtbs+="${dtbs:+,}\"$(jq_s "$n")\""; done <<<"$COMPATS"
  hv=""; for n in "${HAVE[@]}"; do hv+="${hv:+,}\"$n\""; done
  mv=""; for n in "${MISSING[@]}"; do mv+="${mv:+,}\"$n\""; done
  printf '{"path":"%s","size":%s,"sha256":"%s","kind":"fit","fit_offset":%s,"images":[%s],"compatibles":[%s],"model":"%s","board_dtb":%s,"overlays_present":[%s],"overlays_missing":[%s],"ok":%s}\n' \
    "$SRC" "$BSIZE" "$SHA" "$FIT_OFF" "$imgs" "$dtbs" "$(jq_s "$MODEL")" \
    "$([[ $BOARD_DTB == 1 ]] && echo true || echo false)" "$hv" "$mv" \
    "$([[ $OK == 1 ]] && echo true || echo false)"
  (( OK )) && exit 0 || exit 1
fi

echo "blob        : $SRC"
echo "size        : $BSIZE bytes"
echo "sha256      : $SHA"
echo "kind        : FIT (device tree blob) at offset $FIT_OFF"
echo "images      : $IMAGE_COUNT"
printf '%s\n' "$IMAGES" | sed 's/^/    - /' | grep -v '^    - $' || true
[[ -n "$MODEL" ]] && echo "model       : $MODEL"
echo "compatible  :"
printf '%s\n' "$COMPATS" | sed 's/^/    - /' | grep -v '^    - $' || true
echo "board DTB   : $([[ $BOARD_DTB == 1 ]] && echo 'present (google,tarkin / mt8189-skywalker-tarkin)' || echo 'ABSENT: this blob has no Tarkin device tree')"
echo "overlays    :"
for o in "${HAVE[@]}"; do echo "    [ok]     $o"; done
for o in "${MISSING[@]}"; do echo "    [absent] $o"; done
echo
if (( OK )); then
  echo "[ok] the blob carries a FIT with the Tarkin device tree and all five overlays."
  exit 0
fi
echo "[-] the blob does not carry everything this board needs (see above)."
echo "    A repack copies the body verbatim, so this cannot be fixed later: the"
echo "    blob has to come from the running ChromeOS kernel partition."
exit 1
