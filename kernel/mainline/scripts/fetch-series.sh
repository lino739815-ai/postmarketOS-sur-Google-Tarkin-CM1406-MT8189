#!/bin/bash
# fetch-series.sh - apply the MT8189 series to the experimental kernel tree.
#
#   fetch-series.sh --check              show each series and where to get it (no network write)
#   fetch-series.sh --list               the .series files, in order
#   fetch-series.sh 20                   download and apply kernel/mainline/series/20-clocks.series
#   fetch-series.sh --all                apply every series in order
#
# A .series file lists patch URLs, one per line, in order. Everything else is a
# comment. The patches are NOT vendored in this repository: they change weekly,
# and a stale copy pretending to be exact would be worse than no copy.
#
# The GPU compatible is the one thing nobody has posted upstream. It is NOT a
# separate patch in the stack: patches/quigon/mainline-mt8189-gpu.patch already
# carries it, next to the mfgcfg clock driver that has to exist before panfrost
# can power the GPU up. patches/gpu-mt8189-compatible.patch is kept as a
# one-hunk reference of that change for reviewers, and apply_gpu() below refuses
# to apply it when the compatible is already present -- applying both made
# `git am` fail on the second copy, which looked like a broken stack.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

MODE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) MODE=check; shift ;;
    --list)  MODE=list; shift ;;
    --all)   MODE=all; shift ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown option: $1" ;;
    *) MODE="${1#./}"; MODE="${MODE%.series}"; shift ;;
  esac
done
[[ -n "$MODE" ]] || { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

case "$MODE" in
  list)
    tarkin_ml_series "$ML_ROOT/series" | while IFS= read -r f; do
      n="$(basename "$f" .series)"
      c="$(tarkin_ml_series_entries "$f" | grep -c . || true)"
      printf '%-14s %s url(s)\n' "$n" "$c"
    done
    exit 0
    ;;
  check)
    say "Series referenced by this repository (state at the time of writing)"
    printf '%-14s %-6s %s\n' "series" "urls" "file"
    tarkin_ml_series "$ML_ROOT/series" | while IFS= read -r f; do
      n="$(basename "$f" .series)"
      c="$(tarkin_ml_series_entries "$f" | grep -c . || true)"
      printf '%-14s %-6s %s\n' "$n" "$c" "${f#"$ML_ROOT"/}"
    done
    echo
    echo "A series file with 0 url(s) is a placeholder: it records WHAT must be"
    echo "taken from the list, not a revision. Fill it from the Patchwork query in"
    echo "its header, then run: $0 <series>"
    echo
    echo "Query used for the MT8189 state:"
    echo "  https://patchwork.kernel.org/project/linux-mediatek/list/?q=mt8189"
    exit 0
    ;;
esac

[[ -d "$TARKIN_ML_SRC/.git" ]] || die "no source tree at $TARKIN_ML_SRC (run build-kernel.sh --fetch)"
cd "$TARKIN_ML_SRC"
git status --porcelain | head -n 5
if [[ -n "$(git status --porcelain)" ]]; then
  warn "the tree is not clean; git am will probably fail. Continue? (Ctrl-C to stop)"
  sleep 3
fi

apply_series() {
  local file="$1" url n=0
  [[ -f "$file" ]] || die "no such series: $file"
  say "Applying $(basename "$file" .series)"
  while IFS= read -r url; do
    [[ -n "$url" ]] || continue
    case "$url" in
      http://*|https://*) : ;;
      *) warn "not a URL, skipped: $url"; continue ;;
    esac
    n=$((n + 1))
    info "[$n] $url"
    if ! curl -fsSL --max-time 60 "$url" | git am -3 --keep-non-patch -q; then
      die "applying $url failed. Resolve it (git am --abort to start over), then rerun."
    fi
  done < <(tarkin_ml_series_entries "$file")
  if (( n == 0 )); then
    warn "no URL in $(basename "$file"): placeholder, nothing applied."
    return 0
  fi
  info "$n patch(es) applied"
}

apply_gpu() {
  local p="$ML_ROOT/patches/gpu-mt8189-compatible.patch"
  [[ -f "$p" ]] || { warn "no GPU patch"; return 0; }
  # The compatible is already in the tree once quigon/mainline-mt8189-gpu.patch
  # has been applied. Applying the reference patch on top of that duplicates the
  # same hunk and fails with a conflict that looks like a stack problem. Check
  # first, and say which case we are in.
  if grep -q 'mediatek,mt8189-mali' "$TARKIN_ML_SRC/drivers/gpu/drm/panfrost/panfrost_drv.c" 2>/dev/null; then
    info "the mt8189 compatible is already applied (via quigon/mainline-mt8189-gpu.patch); nothing to do"
    return 0
  fi
  say "Applying the GPU compatible (proposal, may need a rebase)"
  if git apply --check "$p" 2>/dev/null; then
    git apply "$p"
    info "applied cleanly"
  else
    warn "it no longer applies: rebase it by hand. This is expected, and the patch"
    warn "says exactly which line to add (one compatible in panfrost_drv.c)."
    return 0
  fi
}

case "$MODE" in
  all)
    tarkin_ml_series "$ML_ROOT/series" | while IFS= read -r f; do apply_series "$f"; done
    apply_gpu
    ;;
  *)
    f="$ML_ROOT/series/$MODE.series"
    [[ -f "$f" ]] || f="$ML_ROOT/series/$MODE"
    apply_series "$f"
    [[ "$MODE" == *gpu* ]] && apply_gpu
    ;;
esac

say "Done. Verify the tree builds: kernel/mainline/scripts/build-kernel.sh --config"
