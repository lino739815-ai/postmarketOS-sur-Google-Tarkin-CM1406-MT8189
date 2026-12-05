#!/bin/bash
# mainline-config.sh - prepare and verify the arm64 kernel configuration.
#
#   mainline-config.sh --prepare     defconfig + our fragment, then verify
#   mainline-config.sh --verify      verify $TARKIN_ML_OUT/.config, change nothing
#   mainline-config.sh --report      print the values of the symbols that matter
#
# The configuration is the one place where a silent default can lose the whole
# experiment: DRM_PANFROST not set means the GPU node binds to nothing, and the
# log says "no driver" instead of "not compiled in".
#
# kconfig needs flex and bison. When they are absent this script says so with
# the exact error, it does not paraphrase it, and it exits non-zero.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

FRAGMENT="$ML_ROOT/config/tarkin-mainline.fragment"
CROSS="${TARKIN_ML_CROSS_COMPILE:-aarch64-linux-gnu-}"
JOBS="${TARKIN_ML_JOBS:-$(nproc 2>/dev/null || echo 2)}"

MODE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --prepare) MODE=prepare; shift ;;
    --verify) MODE=verify; shift ;;
    --report) MODE=report; shift ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$MODE" ]] || { echo "pick --prepare, --verify or --report" >&2; exit 2; }

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

CONFIG="$TARKIN_ML_OUT/.config"

# The symbols the experiment cannot run without. "n" means: must be absent.
REQUIRED="
CONFIG_ARM64=y
CONFIG_ARCH_MEDIATEK=y
CONFIG_DRM=y
CONFIG_DRM_PANFROST=y
CONFIG_DRM_MEDIATEK=y
CONFIG_PCI=y
CONFIG_PCIE_MEDIATEK_GEN3=y
CONFIG_PHY_MTK_XSPHY=y
CONFIG_SERIAL_8250_MT6577=y
CONFIG_MEDIATEK_WATCHDOG=y
CONFIG_PSTORE=y
CONFIG_PSTORE_RAM=y
CONFIG_CROS_EC=y
CONFIG_CROS_EC_SPI=y
CONFIG_DEVTMPFS=y
CONFIG_DEVTMPFS_MOUNT=y
CONFIG_EXT4_FS=y
CONFIG_BLK_DEV_INITRD=y
CONFIG_USB_XHCI_HCD=y
CONFIG_USB_MTU3=n
# The GPU node is only meaningful if the driver, its OPP/devfreq back end, its
# thermal hook, its regulator provider and the power-domain provider that
# registers MFG2/MFG3 are all in the same kernel.
CONFIG_COMMON_CLK_MT8189_MFG=y
CONFIG_PM_OPP=y
CONFIG_DEVFREQ_GOV_SIMPLE_ONDEMAND=y
CONFIG_DEVFREQ_THERMAL=y
CONFIG_REGULATOR_MT6359=y
CONFIG_MTK_SCPSYS_PM_DOMAINS=y
# Phase 22: the video decoder. CONFIG_COMMON_CLK_MT8189_VCODEC is the one that
# is easy to get wrong -- it is not an upstream symbol, it is created by
# mainline-mt8189-vcodec.patch, so a tree built without row 11 of ORDER.md has
# no such option and the decoder node's clocks never resolve. The three below it
# are the driver, the co-processor firmware loader and the mailbox channel the
# decoder's register writes go through.
CONFIG_MEDIA_SUPPORT=y
CONFIG_VIDEO_DEV=y
CONFIG_COMMON_CLK_MT8189_VCODEC=y
CONFIG_VIDEO_MEDIATEK_VCODEC=y
CONFIG_VIDEO_MEDIATEK_VCODEC_SCP=y
CONFIG_MTK_SCP=y
CONFIG_RPMSG_MTK_SCP=y
CONFIG_MTK_IOMMU=y
CONFIG_MTK_SMI=y
"

# Is the target a kernel tree? A source tree has Makefile + Kconfig at its root;
# a temporary directory made by a test has neither. Checked before the toolchain
# so the message names the first real problem.
is_kernel_tree() {
  [[ -f "$TARKIN_ML_SRC/Makefile" && -f "$TARKIN_ML_SRC/Kconfig" ]] && \
    grep -q '^VERSION = ' "$TARKIN_ML_SRC/Makefile" 2>/dev/null
}

preflight() {
  is_kernel_tree \
    || die "no kernel tree at $TARKIN_ML_SRC (run mainline-fetch.sh --fetch)"
  # The two tools kconfig is built from. Naming them here means the failure is
  # reported once, precisely, instead of halfway through a build.
  local missing=()
  command -v flex  >/dev/null 2>&1 || missing+=(flex)
  command -v bison >/dev/null 2>&1 || missing+=(bison)
  if (( ${#missing[@]} )); then
    say "kconfig prerequisites"
    info "missing: ${missing[*]}"
    die "this host cannot build the kernel configuration.
   scripts/kconfig/lexer.l and parser.y are compiled by flex and bison; without
   them 'make defconfig' stops with:
       /bin/sh: flex: not found
   That is the exact cause, not a guess: it was reproduced here with
   'make O=... defconfig' on Linux 6.6 and on the 7.3 tree.
   Fix: install flex and bison on the build host (apt install flex bison).
   There is no supported workaround: generate_config.sh and the ply-based
   substitution were attempted and are not a valid kconfig."
  fi
  command -v "${CROSS}gcc" >/dev/null 2>&1 \
    || die "no ${CROSS}gcc in PATH. Set TARKIN_ML_CROSS_COMPILE, or install a
   toolchain; a native arm64 host needs TARKIN_ML_CROSS_COMPILE=''."
}

cmd_prepare() {
  preflight
  mkdir -p "$TARKIN_ML_OUT"
  say "defconfig ARCH=arm64 (CROSS_COMPILE=$CROSS)"
  make -C "$TARKIN_ML_SRC" O="$TARKIN_ML_OUT" ARCH=arm64 \
       CROSS_COMPILE="$CROSS" defconfig
  if [[ -s "$FRAGMENT" ]]; then
    say "merging $(basename "$FRAGMENT")"
    # scripts/kconfig/merge_config.sh refuses a symbol it does not know: that is
    # the point, a typo in the fragment must not be silently ignored.
    "$TARKIN_ML_SRC/scripts/kconfig/merge_config.sh" -m \
      "$TARKIN_ML_OUT/.config" "$FRAGMENT"
  fi
  make -C "$TARKIN_ML_SRC" O="$TARKIN_ML_OUT" ARCH=arm64 \
       CROSS_COMPILE="$CROSS" olddefconfig
  cmd_verify
}

cmd_verify() {
  [[ -f "$CONFIG" ]] || die "no .config at $CONFIG (run --prepare)"
  local incomplete=0 sym want got
  say "verifying $CONFIG"
  while read -r want; do
    # REQUIRED is written like a config file, so it may carry comments. A '#'
    # line is documentation, not a symbol: treating it as one made every check
    # past the first comment fail with "found: nothing".
    [[ -n "$want" ]] || continue
    [[ "$want" == \#* ]] && continue
    sym="${want%%=*}"
    if grep -qxF "$want" "$CONFIG"; then
      info "[ok] $want"
    else
      got="$(grep -E "^${sym}=|^# ${sym} is not set" "$CONFIG" | head -1)"
      info "[!!] $want (found: ${got:-nothing})"
      incomplete=1
    fi
  done <<<"$REQUIRED"
  echo
  if (( incomplete )); then
    info "configuration INCOMPLETE: the experiment would build a kernel missing"
    info "the drivers it exists to test. Nothing will be claimed from it."
    return 1
  fi
  info "configuration complete for the declared scope (GPU, display, PCIe, USB, EC)"
  info "note: this says the symbols are set, not that the drivers will probe"
}

cmd_report() {
  [[ -f "$CONFIG" ]] || die "no .config at $CONFIG"
  say "symbols of interest"
  for s in DRM_PANFROST DRM_MEDIATEK PCIE_MEDIATEK_GEN3 PHY_MTK_XSPHY \
           MEDIATEK_WATCHDOG CROS_EC_SPI KEYBOARD_CROS_EC I2C_HID_OF_ELAN \
           MT7921E MT7925E SERIAL_8250_MT6577 PSTORE_RAM COMMON_CLK_MT8189_MFG \
           PM_OPP DEVFREQ_THERMAL REGULATOR_MT6359 MTK_SCPSYS_PM_DOMAINS; do
    grep -E "^${s}=|^CONFIG_${s}=|^# CONFIG_${s} is not set" "$CONFIG" \
      | sed 's/^/   /' || printf '   CONFIG_%s: not present in this tree\n' "$s"
  done
  say "kernel release string (will be the name of the artifact)"
  if [[ -f "$TARKIN_ML_OUT/include/config/kernel.release" ]]; then
    info "$(cat "$TARKIN_ML_OUT/include/config/kernel.release")"
  else
    info "not generated yet"
  fi
}

case "$MODE" in
  prepare) cmd_prepare ;;
  verify)  cmd_verify ;;
  report)  cmd_report ;;
esac
