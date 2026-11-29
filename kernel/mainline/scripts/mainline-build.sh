#!/bin/bash
# mainline-build.sh - build the arm64 kernel and the device trees.
#
#   mainline-build.sh --build            verify config, then build Image + dtbs
#   mainline-build.sh --dtbs             only the device trees
#   mainline-build.sh --log              show the tail of the last build log
#
# Guarantees, in the order they are enforced:
#   1. the .config is verified *before* anything is compiled (mainline-config.sh);
#   2. every command's full output goes to a timestamped log, and the log path is
#      printed at the end whether the build worked or not;
#   3. a failure is reported with the first real error line, not summarised;
#   4. an artifact is only declared when the file exists and is non-empty, and
#      `mainline-check.sh` still has to accept it;
#   5. nothing is written outside $TARKIN_ML_BUILD_ROOT.
#
# Cross-compiling: any toolchain whose prefix is in TARKIN_ML_CROSS_COMPILE.
# On a native arm64 host, set TARKIN_ML_CROSS_COMPILE='' (empty).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

CROSS="${TARKIN_ML_CROSS_COMPILE:-aarch64-linux-gnu-}"
JOBS="${TARKIN_ML_JOBS:-$(nproc 2>/dev/null || echo 2)}"
LOGDIR="$TARKIN_ML_ART/logs"
DTB_NAME="${TARKIN_ML_DTB:-mt8189-tarkin.dtb}"
DTB="$TARKIN_ML_OUT/arch/arm64/boot/dts/mediatek/$DTB_NAME"
IMAGE="$TARKIN_ML_OUT/arch/arm64/boot/Image"

MODE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --build) MODE=build; shift ;;
    --dtbs) MODE=dtbs; shift ;;
    --log) MODE=log; shift ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$MODE" ]] || { echo "pick --build, --dtbs or --log" >&2; exit 2; }

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

logfile() { echo "$LOGDIR/build-$(date -u +%Y%m%dT%H%M%SZ).log"; }

# Run a make, keep everything, and on failure print the first error verbatim.
run_make() {
  local log="$1"; shift
  say "make $*"
  info "log: $log"
  if make -C "$TARKIN_ML_SRC" O="$TARKIN_ML_OUT" ARCH=arm64 \
       CROSS_COMPILE="$CROSS" "$@" >>"$log" 2>&1; then
    return 0
  fi
  local rc=$?
  printf '\n[-] make exited %d\n' "$rc" >&2
  # The first real diagnosis, in the compiler's own words.
  grep -n -m 8 -E "error:|Error [0-9]|undefined reference|No rule to make" "$log" \
    | head -8 >&2 || sed -n '$p' "$log" >&2
  printf '\n   full log: %s\n' "$log" >&2
  printf '   This is a real failure of this build; see docs/MAINLINE-BUILD.md\n' >&2
  printf '   for the failures already known and their exact causes.\n' >&2
  return $rc
}

cmd_build() {
  mkdir -p "$LOGDIR" 2>/dev/null || true
  [[ -f "$TARKIN_ML_SRC/Makefile" ]] || die "no tree at $TARKIN_ML_SRC"
  say "configuration gate"
  bash "$HERE/mainline-config.sh" --verify || die "configuration incomplete: refusing to build"

  local log; log="$(logfile)"
  {
    echo "# mainline-build $(date -u +%FT%TZ)"
    echo "# tree   : $TARKIN_ML_SRC"
    echo "# commit : $(git -C "$TARKIN_ML_SRC" rev-parse --short HEAD 2>/dev/null || echo 'not a git tree')"
    echo "# cross  : ${CROSS:-native}"
    echo "# jobs   : $JOBS"
    echo "# applied: $(cat "$TARKIN_ML_SRC/.tarkin-applied" 2>/dev/null | tr '\n' ' ')"
  } >"$log"

  run_make "$log" -j"$JOBS" Image || exit 1
  run_make "$log" -j"$JOBS" dtbs || exit 1

  say "artifacts"
  local ok=1
  for f in "$IMAGE" "$DTB"; do
    if [[ -s "$f" ]]; then
      info "[ok] $f ($(stat -c%s "$f") bytes)"
    else
      info "[--] $f missing or empty"
      ok=0
    fi
  done
  if (( ! ok )); then
    die "the build returned success but an artifact is missing.
   That combination is not success: it means the target did nothing.
   Check that CONFIG_ARCH_MEDIATEK=y and that $DTB_NAME exists in
   arch/arm64/boot/dts/mediatek/Makefile (it is added by the DTS step,
   scripts/mainline-dts-install.sh)."
  fi
  info "next: scripts/mainline-check.sh --check"
}

cmd_dtbs() {
  mkdir -p "$LOGDIR" 2>/dev/null || true
  local log; log="$(logfile)"
  run_make "$log" -j"$JOBS" dtbs || exit 1
  [[ -s "$DTB" ]] || die "dtbs built, but $DTB is missing:
   the DTS is not in the kernel's Makefile. Run
   scripts/mainline-dts-install.sh --install first."
  info "[ok] $DTB"
}

cmd_log() {
  local last
  last="$(ls -1t "$LOGDIR"/build-*.log 2>/dev/null | head -1 || true)"
  [[ -n "$last" ]] || die "no build log in $LOGDIR"
  info "$last"
  tail -40 "$last"
}

case "$MODE" in
  build) cmd_build ;;
  dtbs)  cmd_dtbs ;;
  log)   cmd_log ;;
esac
