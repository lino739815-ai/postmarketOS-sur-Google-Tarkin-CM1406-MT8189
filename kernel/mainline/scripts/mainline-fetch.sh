#!/bin/bash
# mainline-fetch.sh - obtain the kernel source and the series it needs.
#
#   mainline-fetch.sh --check          what is present, what is missing, what is
#                                      reachable; downloads nothing
#   mainline-fetch.sh --fetch          clone the base tree (shallow) into
#                                      $TARKIN_ML_SRC, then download the series
#   mainline-fetch.sh --series-only    only (re)download the series patches
#
# Design rules, each of which is a past failure:
#   * the base tag is pinned and its version is verified in the Makefile: a
#     linux-next tag that silently resolves to something else is worse than no
#     tag at all;
#   * every downloaded patch is hashed and the hashes go into
#     $TARKIN_ML_ART/series-<date>/SHA256SUMS, so a later build can be compared;
#   * nothing is written outside $TARKIN_ML_BUILD_ROOT and /tmp;
#   * HTTP 429 (rate limit) is reported as such, not retried in a loop.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

MODE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) MODE=check; shift ;;
    --fetch) MODE=fetch; shift ;;
    --series-only) MODE=series; shift ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$MODE" ]] || { echo "pick --check, --fetch or --series-only" >&2; exit 2; }

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
SERIES_ART="$TARKIN_ML_ART/series-$STAMP"
mkdir -p "$TARKIN_ML_ART" 2>/dev/null || true

# What the base must be, as a human statement and as a check.
BASE_FAMILY="7.3.0-rc6"
BASE_TAG="${TARKIN_ML_BASE_TAG:-next-20261008}"

have_net() {
  # One HEAD request, short timeout: the answer is "can we reach it", not
  # "is it fast". Anything else is a guess.
  curl -fsS -m 15 -o /dev/null -I "https://git.kernel.org/" 2>/dev/null
}

cmd_check() {
  say "Base tree"
  info "wanted : Linux $BASE_FAMILY (tag $BASE_TAG, linux-next)"
  info "path   : $TARKIN_ML_SRC"
  if [[ -f "$TARKIN_ML_SRC/Makefile" ]]; then
    local v p s
    v="$(sed -n '1s/^VERSION = //p' "$TARKIN_ML_SRC/Makefile")"
    p="$(sed -n '1s/^PATCHLEVEL = //p' "$TARKIN_ML_SRC/Makefile")"
    s="$(sed -n '1s/^SUBLEVEL = //p' "$TARKIN_ML_SRC/Makefile")"
    info "found  : $v.$p.$s"
    if [[ "$v.$p.$s" == "$BASE_FAMILY" ]]; then
      info "[ok] the tree is the declared base"
    else
      info "[!!] the tree is NOT the base the patches were cut from"
      info "     (they expect $BASE_FAMILY; see docs/QUIGON-ANALYSIS.md §3)"
    fi
    if [[ -d "$TARKIN_ML_SRC/.git" ]]; then
      info "git    : $(git -C "$TARKIN_ML_SRC" rev-parse --short HEAD) on $(git -C "$TARKIN_ML_SRC" rev-parse --abbrev-ref HEAD)"
    fi
  else
    info "[--] no tree"
  fi

  say "Series"
  local sf n
  for sf in "$ML_ROOT"/series/*.series; do
    n="$(tarkin_ml_series_entries "$sf" | wc -l)"
    printf '   %-18s %s\n' "$(basename "$sf")" \
      "$( (( n == 0 )) && echo 'EMPTY' || echo "$n URL(s)")"
  done

  say "Network"
  if have_net; then
    info "[ok] git.kernel.org is reachable"
  else
    info "[--] git.kernel.org unreachable: the base tree cannot be fetched from here"
    info "     (this is measured, not assumed: one HEAD, 15 s timeout)"
  fi
}

fetch_series() {
  local sf="$1"
  local name; name="$(basename "$sf" .series)"
  local n; n="$(tarkin_ml_series_entries "$sf" | wc -l)"
  if (( n == 0 )); then
    info "$name: EMPTY, nothing to download (fill it from Patchwork first)"
    return 0
  fi
  mkdir -p "$SERIES_ART/$name"
  local i=0 url
  while read -r url; do
    i=$((i + 1))
    local out; out="$(printf '%s/%04d.patch' "$SERIES_ART/$name" "$i")"
    if ! curl -fsSL --retry 2 --retry-delay 2 -m 120 "$url" -o "$out"; then
      info "[!!] $name #$i failed: $url"
      # 429 is the one failure worth naming: it is not the patch's fault.
      curl -sS -o /dev/null -w '   http %{http_code}\n' -m 20 "$url" 2>/dev/null || true
      return 1
    fi
    info "$name #$i $(basename "$url") $(sha256sum "$out" | cut -c1-12)"
  done < <(tarkin_ml_series_entries "$sf")
  ( cd "$SERIES_ART/$name" && sha256sum ./*.patch >SHA256SUMS )
  info "$name: $i patch(es) + SHA256SUMS in $SERIES_ART/$name"
}

cmd_series() {
  say "Downloading the series into $SERIES_ART"
  local sf rc=0
  for sf in "$ML_ROOT"/series/*.series; do
    fetch_series "$sf" || rc=1
  done
  [[ -d "$SERIES_ART" ]] && info "artifacts: $SERIES_ART"
  return $rc
}

cmd_fetch() {
  mkdir -p "$TARKIN_ML_BUILD_ROOT"
  if [[ -f "$TARKIN_ML_SRC/Makefile" ]] && \
     [[ -s "$TARKIN_ML_SRC/.git/HEAD" || -f "$TARKIN_ML_SRC/.git" ]]; then
    say "Source already present at $TARKIN_ML_SRC, leaving it alone"
    info "to start over: move it away yourself (this script never deletes a tree)"
  else
    have_net || die "git.kernel.org is unreachable from this host: cannot clone
   the base tree. Nothing was downloaded, and nothing will be faked."
    say "Cloning $BASE_TAG (shallow) into $TARKIN_ML_SRC"
    info "this is ~200 MB of git objects and ~1.4 GB of worktree"
    git clone --depth 1 --branch "$BASE_TAG" "$TARKIN_ML_BASE_URL" "$TARKIN_ML_SRC" \
      || die "clone failed. linux-next tags are daily; set TARKIN_ML_BASE_TAG to
   an existing one. The intended base is stated in docs/QUIGON-ANALYSIS.md §3."
    local v p s
    v="$(sed -n '1s/^VERSION = //p' "$TARKIN_ML_SRC/Makefile")"
    p="$(sed -n '1s/^PATCHLEVEL = //p' "$TARKIN_ML_SRC/Makefile")"
    s="$(sed -n '1s/^SUBLEVEL = //p' "$TARKIN_ML_SRC/Makefile")"
    if [[ "$v.$p.$s" != "$BASE_FAMILY" ]]; then
      die "the cloned tree reports Linux $v.$p.$s, not $BASE_FAMILY.
   The patches in this repository were cut from $BASE_FAMILY (see
   docs/QUIGON-ANALYSIS.md §3). Building on another base would be a guess."
    fi
    info "base verified: Linux $v.$p.$s"
  fi
  cmd_series || true
}

case "$MODE" in
  check)  cmd_check ;;
  fetch)  cmd_fetch ;;
  series) cmd_series ;;
esac
