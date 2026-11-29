#!/bin/bash
# build-kernel.sh - build the EXPERIMENTAL MT8189 kernel, in its own tree.
#
# Run on a build host (x86_64 or arm64) with a cross toolchain or clang. Never
# run this on the Chromebook: it needs ~20 GB and hours on 8 slow cores.
#
#   kernel/mainline/scripts/build-kernel.sh --fetch          clone linux-next (shallow)
#   kernel/mainline/scripts/build-kernel.sh --config         defconfig + fragment -> .config
#   kernel/mainline/scripts/build-kernel.sh --build           Image + dtbs + modules
#   kernel/mainline/scripts/build-kernel.sh --package        FIT candidate + manifest
#   kernel/mainline/scripts/build-kernel.sh --all            the four, in order
#   kernel/mainline/scripts/build-kernel.sh --check          what is missing, in one page
#
# The build directory is $TARKIN_ML_OUT (default ~/tarkin-kernel/out), the source
# is $TARKIN_ML_SRC (default ~/tarkin-kernel/src). Neither is inside the repo.
#
# What this does NOT do: it does not claim the kernel boots. Nothing here has
# been run against a CM1406. --package produces a candidate for
# scripts/kernel-select.sh, which is the only thing that puts it on a stick.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

MODE=""
JOBS="$(nproc 2>/dev/null || echo 4)"
KEEP_GOING=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fetch|--config|--build|--package|--check|--all) MODE="${1#--}"; shift ;;
    -j|--jobs) JOBS="${2:?--jobs needs a number}"; shift 2 ;;
    -k|--keep-going) KEEP_GOING=1; shift ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$MODE" ]] || { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

# --- toolchain ---------------------------------------------------------------
toolchain() {
  if command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
    printf 'CROSS_COMPILE=aarch64-linux-gnu- '
  elif command -v clang >/dev/null 2>&1 && clang --print-targets 2>/dev/null | grep -q aarch64; then
    printf 'LLVM=1 '
  elif [[ "$(uname -m)" == aarch64 ]]; then
    printf ''
  else
    die "no aarch64 toolchain: install aarch64-linux-gnu-gcc, or clang with the aarch64 target"
  fi
}

need_tools() {
  local t missing=""
  for t in make git tar gzip; do command -v "$t" >/dev/null 2>&1 || missing+=" $t"; done
  [[ -z "$missing" ]] || die "missing tools:$missing"
}

# --- fetch -------------------------------------------------------------------
do_fetch() {
  need_tools
  mkdir -p "$TARKIN_ML_BUILD_ROOT"
  if [[ -d "$TARKIN_ML_SRC/.git" ]]; then
    say "Source tree already present: $TARKIN_ML_SRC"
    info "ref: $(git -C "$TARKIN_ML_SRC" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    info "tag: $(git -C "$TARKIN_ML_SRC" describe --tags 2>/dev/null || echo none)"
    return 0
  fi
  say "Cloning ${TARKIN_ML_BASE_TAG} (shallow) into $TARKIN_ML_SRC"
  git clone --depth 1 --branch "$TARKIN_ML_BASE_TAG" "$TARKIN_ML_BASE_URL" "$TARKIN_ML_SRC" \
    || die "clone failed. linux-next tags move; set TARKIN_ML_BASE_TAG to an existing one."
  info "$(git -C "$TARKIN_ML_SRC" rev-parse --short HEAD)"
  say "Next: apply the series (kernel/mainline/scripts/fetch-series.sh), then --config"
}

# --- config ------------------------------------------------------------------
do_config() {
  [[ -f "$TARKIN_ML_SRC/Makefile" ]] || die "no source tree at $TARKIN_ML_SRC (run --fetch)"
  local tc frag="$ML_ROOT/config/tarkin-mainline.fragment"
  tc="$(toolchain)"
  mkdir -p "$TARKIN_ML_OUT"
  say "arm64 defconfig -> $TARKIN_ML_OUT/.config"
  # shellcheck disable=SC2086
  make -s -C "$TARKIN_ML_SRC" O="$TARKIN_ML_OUT" ARCH=arm64 $tc defconfig
  say "Trimming to MediaTek"
  # Drop every other ARCH_* that defconfig enabled: an image trimmed this way is
  # ~30 MB instead of 90+, which matters because depthcharge decompresses into a
  # fixed buffer sized for the ChromeOS kernel.
  local a
  while IFS= read -r a; do
    case "$a" in
      ARCH_MEDIATEK|ARCH_HAS_*|ARCH_SUPPORTS_*|ARCH_USE_*|ARCH_WANT*|ARCH_MMAP_*|\
      ARCH_INLINE_*|ARCH_PROC_*|ARCH_SPARSEMEM_*|ARCH_HIBERNATION_*|ARCH_SUSPEND_*|\
      ARCH_SELECT_*|ARCH_ENABLE_*|ARCH_BINFMT_*|ARCH_KEEP_*|ARCH_CORRECT_*|ARCH_STACK*|\
      ARCH_HAVE_*|ARCH_DMA_*|ARCH_SPLIT_*|ARCH_FORCE_*|ARCH_NR_*|ARCH_SEC_*|ARCH_MHP_*|\
      ARCH_DEFAULT_*|ARCH_CLOCK*|ARCH_RANDOM*|ARCH_FLAT*|ARCH_PFN*|ARCH_MIGHT*|\
      ARCH_HIBER*|ARCH_HUGETLB*|ARCH_DIS*) : ;;
      *) "$TARKIN_ML_SRC/scripts/config" --file "$TARKIN_ML_OUT/.config" -d "$a" ;;
    esac
  done < <(grep -o '^CONFIG_ARCH_[A-Z0-9_]*=y' "$TARKIN_ML_OUT/.config" | sed 's/CONFIG_//; s/=y//')
  say "Merging the fragment"
  [[ -f "$frag" ]] || die "no fragment at $frag"
  # merge_config.sh applies the fragment last, so its choices win.
  "$TARKIN_ML_SRC/scripts/kconfig/merge_config.sh" -m -O "$TARKIN_ML_OUT" \
    "$TARKIN_ML_OUT/.config" "$frag" >/dev/null || die "fragment merge failed"
  # shellcheck disable=SC2086
  make -s -C "$TARKIN_ML_SRC" O="$TARKIN_ML_OUT" ARCH=arm64 $tc olddefconfig
  say "Checking the options the experiment depends on"
  if ! tarkin_ml_kernel_config_ok "$TARKIN_ML_OUT/.config"; then
    warn "the configuration is incomplete (see above)."
    warn "Most of these come from the series in kernel/mainline/series/; apply them first."
    (( KEEP_GOING )) || return 1
  fi
  info "config: $TARKIN_ML_OUT/.config"
}

# --- build -------------------------------------------------------------------
do_build() {
  local tc dtb
  [[ -f "$TARKIN_ML_OUT/.config" ]] || die "no .config (run --config)"
  tc="$(toolchain)"
  dtb="$(ls "$TARKIN_ML_SRC"/arch/arm64/boot/dts/mediatek/mt8189-tarkin*.dts 2>/dev/null | head -n1 || true)"
  [[ -n "$dtb" ]] || {
    warn "no mt8189-tarkin*.dts in the tree: the board device tree does not exist yet."
    warn "See docs/KERNEL-MAINLINE.md §4. Building the kernel image alone."
  }
  say "Building Image + modules ($JOBS jobs)"
  # shellcheck disable=SC2086
  make -C "$TARKIN_ML_SRC" O="$TARKIN_ML_OUT" ARCH=arm64 $tc -j"$JOBS" Image modules
  if [[ -n "$dtb" ]]; then
    say "Building $(basename "$dtb" .dts).dtb"
    # shellcheck disable=SC2086
    make -C "$TARKIN_ML_SRC" O="$TARKIN_ML_OUT" ARCH=arm64 $tc -j"$JOBS" \
      "mediatek/$(basename "$dtb" .dts).dtb"
  fi
  # A size report, because the FIT has a hard limit.
  local img="$TARKIN_ML_OUT/arch/arm64/boot/Image"
  [[ -f "$img" ]] || die "no Image produced"
  local sz; sz="$(stat -c %s "$img")"
  info "Image: $((sz / 1024 / 1024)) MiB uncompressed (the ChromeOS kernel is ~33 MiB)"
  if (( sz > 40 * 1024 * 1024 )); then
    warn "image is bigger than the ChromeOS one: depthcharge may not fit it."
    warn "Trim more (CONFIG_DEBUG_INFO, other ARCH_*, other DRM drivers) before packaging."
  fi
}

# --- package -----------------------------------------------------------------
do_package() {
  local img="$TARKIN_ML_OUT/arch/arm64/boot/Image" dtb="" tag
  [[ -f "$img" ]] || die "no Image (run --build)"
  dtb="$(ls "$TARKIN_ML_OUT"/arch/arm64/boot/dts/mediatek/mt8189-tarkin*.dtb 2>/dev/null | head -n1 || true)"
  [[ -n "$dtb" ]] || die "no mt8189-tarkin*.dtb: without a board DTB there is nothing to boot (see docs/KERNEL-MAINLINE.md §4)"
  tarkin_ml_dtb_has_compat "$dtb" "$TARKIN_ML_COMPAT" \
    || die "the DTB does not describe $TARKIN_ML_COMPAT: it is not a Tarkin tree."
  tag="$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$TARKIN_ML_ART"
  TARKIN_ML_TAG="$tag" DTB="$dtb" "$ML_ROOT/scripts/package-fit.sh"
}

# --- check -------------------------------------------------------------------
do_check() {
  local ok=0
  say "Mainline experiment: what is in place"
  if [[ -d "$TARKIN_ML_SRC/.git" ]]; then
    info "[ok]   source tree $TARKIN_ML_SRC ($(git -C "$TARKIN_ML_SRC" describe --tags --always 2>/dev/null))"
  else
    info "[--]   no source tree yet (--fetch)"; ok=1
  fi
  if [[ -f "$TARKIN_ML_OUT/.config" ]]; then
    if tarkin_ml_kernel_config_ok "$TARKIN_ML_OUT/.config" >/tmp/ml-cfg.$$ 2>&1; then
      info "[ok]   .config has every required option"
    else
      info "[!]    .config is missing:"; sed 's/^/          /' /tmp/ml-cfg.$$
      ok=1
    fi
    rm -f /tmp/ml-cfg.$$
  else
    info "[--]   no .config yet (--config)"; ok=1
  fi
  local dtb
  dtb="$(ls "$TARKIN_ML_SRC"/arch/arm64/boot/dts/mediatek/mt8189-tarkin*.dts 2>/dev/null | head -n1 || true)"
  if [[ -n "$dtb" ]]; then
    info "[ok]   board device tree present: $(basename "$dtb")"
  else
    info "[!!]   no mt8189-tarkin*.dts: THE blocking item (docs/KERNEL-MAINLINE.md §4.1)"; ok=1
  fi
  [[ -f "$TARKIN_ML_OUT/arch/arm64/boot/Image" ]] && info "[ok]   Image built" || { info "[--]   no Image yet (--build)"; ok=1; }
  ls "$TARKIN_ML_ART"/*.fit >/dev/null 2>&1 && info "[ok]   FIT candidate in $TARKIN_ML_ART" || info "[--]   no FIT candidate yet (--package)"
  return $ok
}

case "$MODE" in
  fetch)   do_fetch ;;
  config)  do_config ;;
  build)   do_build ;;
  package) do_package ;;
  check)   do_check ;;
  all)     do_fetch; do_config; do_build; do_package ;;
esac
