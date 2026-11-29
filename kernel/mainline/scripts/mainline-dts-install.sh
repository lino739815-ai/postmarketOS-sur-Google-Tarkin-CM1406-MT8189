#!/bin/bash
# mainline-dts-install.sh - put our device tree into the kernel tree, reproducibly.
#
#   mainline-dts-install.sh --check     is the tree ready for our DTS, and is it
#                                       already there (and identical)?
#   mainline-dts-install.sh --install   copy dts/mt8189-tarkin.dts into the tree
#                                       and add its Makefile entry
#   mainline-dts-install.sh --remove    take it back out (reverses exactly)
#
# Why a script and not a copy-paste: the DTS in this repository is the source of
# truth, and a build must be able to say *which* revision of it was compiled.
# The script therefore records the SHA-256 in the tree, and --check compares it.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

SRC_DTS="$ML_ROOT/dts/mt8189-tarkin.dts"
DT_DIR="$TARKIN_ML_SRC/arch/arm64/boot/dts/mediatek"
DST_DTS="$DT_DIR/mt8189-tarkin.dts"
MAKEFILE="$DT_DIR/Makefile"
DTB_NAME="mt8189-tarkin.dtb"
MARK_FILE="$DT_DIR/.tarkin-dts-sha256"

MODE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) MODE=check; shift ;;
    --install) MODE=install; shift ;;
    --remove) MODE=remove; shift ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$MODE" ]] || { echo "pick --check, --install or --remove" >&2; exit 2; }

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

want_sha() { sha256sum "$SRC_DTS" | cut -d' ' -f1; }

cmd_check() {
  [[ -d "$DT_DIR" ]] || die "no $DT_DIR: is $TARKIN_ML_SRC a kernel tree?"
  say "device tree"
  info "source : $SRC_DTS ($(want_sha | cut -c1-16))"
  info "target : $DST_DTS"
  if [[ ! -f "$DST_DTS" ]]; then
    info "[--] not installed yet (--install)"
  else
    local got; got="$(sha256sum "$DST_DTS" | cut -d' ' -f1)"
    if [[ "$got" == "$(want_sha)" ]]; then
      info "[ok] installed and identical"
    else
      info "[!!] installed but DIFFERENT (tree has $(echo "$got" | cut -c1-16))"
      info "     the tree was modified after install; --install will overwrite"
      return 1
    fi
  fi
  if grep -q "mt8189-tarkin.dtb" "$MAKEFILE" 2>/dev/null; then
    info "[ok] Makefile entry present"
  else
    info "[--] Makefile entry absent (--install adds it)"
    return 1
  fi
}

cmd_install() {
  [[ -d "$DT_DIR" ]] || die "no $DT_DIR: is $TARKIN_ML_SRC a kernel tree?"
  [[ -f "$SRC_DTS" ]] || die "no $SRC_DTS"
  say "installing the Tarkin DTS"
  # The DTS #includes mt8189.dtsi, which only exists once the 10-dtsi series is
  # applied. Saying so now is cheaper than a compiler error later.
  if [[ ! -f "$DT_DIR/mt8189.dtsi" ]]; then
    info "[!!] mt8189.dtsi is NOT in the tree"
    info "     the DTS will fail to compile until series 10-dtsi is applied"
    info "     (kernel/mainline/series/10-dtsi.series) -- this is expected at"
    info "     this stage, not a bug in the DTS"
  fi
  cp "$SRC_DTS" "$DST_DTS"
  want_sha >"$MARK_FILE"
  if ! grep -q "mt8189-tarkin.dtb" "$MAKEFILE"; then
    # Alphabetical placement next to the other mt8189 entries, if any.
    if grep -q "mt8189" "$MAKEFILE"; then
      local anchor; anchor="$(grep -n 'mt8189' "$MAKEFILE" | tail -1 | cut -d: -f1)"
      sed -i "${anchor}a dtb-\$(CONFIG_ARCH_MEDIATEK) += $DTB_NAME" "$MAKEFILE"
    else
      printf '\ndtb-$(CONFIG_ARCH_MEDIATEK) += %s\n' "$DTB_NAME" >>"$MAKEFILE"
    fi
    info "Makefile entry added"
  else
    info "Makefile entry already present"
  fi
  info "[ok] installed $(want_sha | cut -c1-16)"
}

cmd_remove() {
  [[ -f "$DST_DTS" ]] || { info "nothing to remove"; exit 0; }
  say "removing the Tarkin DTS from the tree"
  # Refuse to delete a file the tree has drifted from: that would destroy work.
  if [[ -f "$MARK_FILE" && "$(sha256sum "$DST_DTS" | cut -d' ' -f1)" != "$(cat "$MARK_FILE")" ]]; then
    die "$DST_DTS was modified after install; refusing to delete it.
   Inspect the differences first, then remove it yourself."
  fi
  rm -f "$DST_DTS" "$MARK_FILE"
  sed -i "\#dtb-\$(CONFIG_ARCH_MEDIATEK) += $DTB_NAME#d" "$MAKEFILE"
  info "[ok] removed; the tree is as it was"
}

case "$MODE" in
  check)   cmd_check ;;
  install) cmd_install ;;
  remove)  cmd_remove ;;
esac
