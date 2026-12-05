#!/bin/bash
# mainline-firmware.sh - stage the firmware a mainline boot needs, without
#                       downloading anything or shipping any blob in Git.
#
#   mainline-firmware.sh --check             what is present, what is missing
#   mainline-firmware.sh --stage             copy the firmware into a staging
#                                            initramfs/rootfs under --dest
#   mainline-firmware.sh --check --json      machine-readable
#
# WHY THIS EXISTS
#   Two mainline features need firmware that this repository does not carry and
#   must not carry:
#
#     mediatek/mt8189/scp.img     the SCP the video decoder is driven through
#     arm/mali/arch10.8/mali_csffw.bin   panfrost's firmware for the Mali-G57
#
#   The SCP image is redistributable but must not be part of a kernel; the Mali
#   one has its own terms. Both are already on a system that has the
#   distribution's firmware packages, so the correct behaviour is to *find* them
#   and say where, not to fetch them. docs/SCP-FIRMWARE.md has the reasoning.
#
#   This script therefore never downloads. --stage copies from the host's
#   firmware tree into a destination directory the caller controls, preserving
#   the path layout the kernel's request_firmware() expects.
#
# EXIT CODES: 0 all required firmware found, 1 something missing, 2 usage.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "$(dirname "$HERE")/lib-mainline.sh" 2>/dev/null || true

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }

MODE=""
DEST=""
JSON=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) MODE=check; shift ;;
    --stage) MODE=stage; shift ;;
    --dest)  DEST="${2:?--dest needs a directory}"; shift 2 ;;
    --json)  JSON=1; shift ;;
    -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) warn "unknown option: $1"; exit 2 ;;
  esac
done
[[ -n "$MODE" ]] || { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[[ "$MODE" == stage && -z "$DEST" ]] && { warn "--stage needs --dest DIR"; exit 2; }

# Where a distribution puts firmware. Both are real: Alpine and postmarketOS use
# /lib/firmware, while some images symlink /lib -> /usr/lib.
FW_ROOTS=(/lib/firmware /usr/lib/firmware)

find_fw() { # find_fw <relative path> -> prints the path, or nothing
  local rel="$1" r
  for r in "${FW_ROOTS[@]}"; do
    [[ -f "$r/$rel" ]] && { printf '%s' "$r/$rel"; return 0; }
  done
  return 1
}

# name:required:package:why
#   "required" is yes for the SCP (the decoder cannot bind without it) and no for
#   the Mali firmware (only needed once panfrost probes, which is a later step).
# The three MT7925 blobs are optional-on-disk but required-in-practice: the
# driver loads, and then has no radio. Each name is taken from the macro the
# driver itself uses, not from a guess --
#   MT7925_ROM_PATCH   drivers/net/wireless/mediatek/mt76/mt792x.h
#   MT7925_FIRMWARE_WM drivers/net/wireless/mediatek/mt76/mt792x.h
#   FIRMWARE_MT7925    drivers/bluetooth/btmtk.h
# and all three live under mediatek/, which is the linux-firmware-mediatek
# subpackage in Alpine (main/linux-firmware APKBUILD: _folders contains
# "mediatek").
FW_ENTRIES=(
  "mediatek/mt8189/scp.img|yes|linux-firmware-mediatek|the co-processor the video decoder is driven through; without it mtk_scp fails and the decoder defers forever"
  "arm/mali/arch10.8/mali_csffw.bin|no|linux-firmware|panfrost's firmware for the Mali-G57; only read once a mainline kernel with panfrost probes the GPU"
  "mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin|no|linux-firmware-mediatek|Wi-Fi ROM patch for the MT7925; without it mt7925e fails probe with -ENOENT and there is no wlan0"
  "mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin|no|linux-firmware-mediatek|Wi-Fi RAM code for the MT7925; without it the PCIe driver cannot bring the firmware up"
  "mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin|no|linux-firmware-mediatek|Bluetooth RAM code for the MT7925; without it hci0 exists and cannot scan -- the exact false positive phase 24 has to avoid"
)

missing_required=0
declare -a FOUND=()

say "Firmware this mainline configuration needs"
for e in "${FW_ENTRIES[@]}"; do
  IFS='|' read -r rel req pkg why <<<"$e"
  if path="$(find_fw "$rel")"; then
    info "found    $rel"
    info "         at $path"
    FOUND+=("$rel|$path")
  else
    if [[ "$req" == yes ]]; then
      warn "MISSING  $rel  (required)"
      missing_required=1
    else
      info "missing  $rel  (optional for now)"
    fi
    info "         $why"
    info "         install with: apk add $pkg   -- see docs/SCP-FIRMWARE.md"
  fi
done

if [[ -n "$JSON" ]]; then
  printf '{"missing_required":%d}\n' "$missing_required"
fi

if [[ "$MODE" == stage ]]; then
  say "Staging into $DEST"
  mkdir -p "$DEST" || { warn "cannot create $DEST"; exit 1; }
  n=0
  for f in "${FOUND[@]:-}"; do
    [[ -n "$f" ]] || continue
    rel="${f%%|*}"; src="${f#*|}"
    mkdir -p "$DEST/$(dirname "$rel")" || exit 1
    if cp "$src" "$DEST/$rel"; then
      info "staged $rel"
      n=$((n + 1))
    else
      warn "could not copy $src"
      exit 1
    fi
  done
  info "$n file(s) staged"
  if (( missing_required )); then
    warn "a required firmware is still missing; the staged tree is incomplete"
    exit 1
  fi
  exit 0
fi

if (( missing_required )); then
  say "At least one required firmware is missing."
  info "That is a package problem, not a kernel problem. See docs/SCP-FIRMWARE.md."
  exit 1
fi
say "All required firmware is present."
exit 0
