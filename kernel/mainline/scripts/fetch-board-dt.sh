#!/bin/bash
# fetch-board-dt.sh - capture THIS machine's device tree, read-only.
#
#   sudo bash kernel/mainline/scripts/fetch-board-dt.sh            save to ./tarkin-fdt/
#   sudo bash kernel/mainline/scripts/fetch-board-dt.sh --dir DIR   somewhere else
#   bash kernel/mainline/scripts/fetch-board-dt.sh --check FILE     inspect an existing dump
#
# Why this exists: the Tarkin device tree in the mainline tree does not exist.
# Writing it from memory would produce a DT that boots and then hangs, which is
# worse than one that does not boot. The only trustworthy source is the device
# itself: the firmware hands the running kernel a flattened device tree, and the
# DTS of the board can be recovered from it.
#
# What it reads, and nothing else:
#   /sys/firmware/fdt          the flattened DT the firmware booted us with
#   /sys/firmware/devicetree/  the same tree as a directory (fallback)
# It writes only inside --dir. No block device is opened, no firmware is touched.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

DIR="tarkin-fdt"
CHECK=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dir) DIR="${2:?--dir needs a path}"; shift 2 ;;
    --check) CHECK="${2:?--check needs a file}"; shift 2 ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

# --- inspect an existing dump ------------------------------------------------
if [[ -n "$CHECK" ]]; then
  [[ -s "$CHECK" ]] || die "$CHECK is empty or missing"
  say "Inspecting $CHECK"
  # compatible / model are plain NUL-terminated strings in the blob.
  info "size: $(stat -c %s "$CHECK") bytes"
  local_ok=0
  for want in "$TARKIN_ML_COMPAT" "$TARKIN_ML_SOC_COMPAT"; do
    if LC_ALL=C grep -qaF "$want" "$CHECK"; then
      info "[ok]   contains \"$want\""
      local_ok=$((local_ok + 1))
    else
      info "[!!]   does NOT contain \"$want\""
    fi
  done
  if command -v fdtget >/dev/null 2>&1; then
    info "model:    $(fdtget -t s "$CHECK" / model 2>/dev/null || echo '(none)')"
    info "compatible: $(fdtget -t s "$CHECK" / compatible 2>/dev/null | tr '\n' ' ' || echo '(none)')"
  else
    info "install device-tree-compiler for a full decode (fdtget/dtc)"
  fi
  (( local_ok == 2 )) || die "this is not a Tarkin device tree"
  exit 0
fi

# --- capture ----------------------------------------------------------------
[[ -r /sys/firmware/fdt ]] || die "no /sys/firmware/fdt: this kernel does not expose its DT (not a Chromebook?)"
compat="$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null || true)"
[[ "$compat" == *"$TARKIN_ML_COMPAT"* ]] \
  || die "this machine is not $TARKIN_ML_COMPAT (compatible: ${compat:-unreadable})"

mkdir -p "$DIR"
OUT="$DIR/tarkin-fdt.dtb"
cp /sys/firmware/fdt "$OUT"
chmod 644 "$OUT"
say "Saved $OUT ($(stat -c %s "$OUT") bytes)"
info "sha256: $(sha256sum "$OUT" | awk '{print $1}')"

# Decode it if the tools are there: a .dts is what a human diffs against the
# mainline one.
if command -v dtc >/dev/null 2>&1; then
  if dtc -q -I dtb -O dts -o "$DIR/tarkin-fdt.dts" "$OUT" 2>/dev/null; then
    say "Decoded to $DIR/tarkin-fdt.dts"
    info "nodes: $(grep -c '{' "$DIR/tarkin-fdt.dts")"
    info "the mainline port starts by diffing this file against"
    info "arch/arm64/boot/dts/mediatek/mt8189-tarkin*.dts, node by node"
  else
    info "dtc could not decode the blob (it may contain overlays applied by the firmware)"
  fi
else
  info "install device-tree-compiler (dtc) to get a readable .dts as well"
fi

# A short inventory, because it is what the porting work needs first.
if [[ -d /proc/device-tree ]]; then
  say "Wiring the mainline port needs (from this machine)"
  for n in sound gpu mfgcfg ap_i2c_aud ap_i2c_tchpad ap_i2c_tchscr i2c_tunnel pcie mfgcfg; do
    if compgen -G "/proc/device-tree/${n}*" >/dev/null; then
      info "present: $n"
    else
      info "absent:  $n"
    fi
  done
fi

echo
echo "Next: translate this tree to mainline bindings (docs/KERNEL-MAINLINE.md §4.1)."
echo "Do not paste ChromeOS property names into a mainline DTS: most of them were"
echo "renamed, and a wrong property is silently ignored by the kernel."
