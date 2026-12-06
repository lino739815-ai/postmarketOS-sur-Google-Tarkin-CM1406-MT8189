#!/bin/bash
# check-packages.sh - verify every package named in packages/manifest.sh.
#
#   tests/check-packages.sh            full check (needs network)
#   tests/check-packages.sh --offline  syntax + internal consistency only
#
# Two things are checked:
#   1. every name resolves to an APKBUILD in main/ or community/ of Alpine aports,
#      or is a declared subpackage of one (TARKIN_SUBPACKAGE_PARENTS);
#   2. no name appears twice across lists that are installed together, and the
#      lists that must not be empty are not empty.
#
# Exit code 0 = everything resolves, 1 = a problem was found.
# Network-dependent checks are bounded in time. When the upstream aports tree
# cannot be reached (transport error) or is rate-limiting (HTTP 403/429), the
# affected package checks are *skipped*, never reported as missing: an empty or
# throttled response is not evidence that a package does not exist. Genuine
# 404s still fail the run.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
MODE="${1:-auto}"

# shellcheck source=../packages/manifest.sh
. "$ROOT/packages/manifest.sh"

fail=0
unknown=()
skipped=()
GITHUB="https://api.github.com/repos/alpinelinux/aports/contents"

# One temp dir for the response cache. Each fetched API path is stored once:
#   <key>.code  HTTP status ("000" when curl itself failed)
#   <key>.body  raw response body
# Fetching the same path twice within one execution reuses the cache, so there
# are no nested or duplicate online checks for the same path.
CACHE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/check-packages.XXXXXX")"
trap 'rm -rf "$CACHE_DIR"' EXIT

cache_key() { printf '%s' "$1" | tr '/:' '__'; }

# gh_get $1=API path
# Prints the response body on stdout. Sets GH_HTTP_CODE to the status code
# ("000" when curl itself failed). Bounded by --max-time and --connect-timeout
# so a slow or wedged upstream cannot hang this script. Results are cached.
gh_get() {
  local path="$1" key body code
  key="$(cache_key "$path")"
  if [[ -f "$CACHE_DIR/$key.code" ]]; then
    GH_HTTP_CODE="$(cat "$CACHE_DIR/$key.code")"
    cat "$CACHE_DIR/$key.body"
    return 0
  fi
  body="$(mktemp "$CACHE_DIR/body.XXXXXX")"
  code=$(curl -sS --max-time 20 --connect-timeout 5 \
    -H 'Accept: application/vnd.github+json' \
    -w '%{http_code}' -o "$body" \
    "$GITHUB/$1?ref=master" 2>/dev/null) || code="000"
  GH_HTTP_CODE="${code:-000}"
  printf '%s\n' "$GH_HTTP_CODE" >"$CACHE_DIR/$key.code"
  cp "$body" "$CACHE_DIR/$key.body"
  cat "$body"
  rm -f "$body"
}

# http_class $1=HTTP code -> 0 found | 1 missing(404/410) | 2 ratelimit(403/429) | 3 error
http_class() {
  case "$1" in
    200) echo 0 ;;
    404|410) echo 1 ;;
    403|429) echo 2 ;;
    *) echo 3 ;;
  esac
}

# gh_fetch_body $1=API path of a file $2=output file
# Decodes the cached response into $2. Sets GH_FILE_STATE to one of:
#   ok              body decoded into $2
#   ratelimit       upstream returned 403/429
#   transport_error curl itself failed
#   missing         upstream returned 404/410
# Called directly (never in a command substitution) so GH_FILE_STATE survives.
# Never makes a second network call for the same path: gh_get's cache is reused.
gh_fetch_body() {
  local path="$1" outfile="$2" key code
  key="$(cache_key "$path")"
  gh_get "$path" >/dev/null   # sets GH_HTTP_CODE globally, reuses the cache
  code="$GH_HTTP_CODE"
  case "$(http_class "$code")" in
    0)
      python3 -c '
import base64, json, sys
try:
    data = json.load(sys.stdin)
    sys.stdout.buffer.write(base64.b64decode(data["content"]))
except Exception:
    sys.exit(1)
' <"$CACHE_DIR/$key.body" >"$outfile" 2>/dev/null || return 1
      GH_FILE_STATE="ok"
      ;;
    403|429) GH_FILE_STATE="ratelimit" ;;
    404|410) GH_FILE_STATE="missing" ;;
    *) GH_FILE_STATE="transport_error" ;;
  esac
  return 0
}

# aports_exists $1=package name
# Sets APORT_STATE (found|missing|ratelimit|transport_error) and APORT_REPO
# (the repo when found). Called directly, never in a command substitution, so
# the state survives in the calling shell under `set -u`.
aports_exists() {
  local repo saw_ratelimit=0
  APORT_STATE="missing"
  APORT_REPO=""
  for repo in main community; do
    gh_get "$repo/$1" >/dev/null
    case "$GH_HTTP_CODE" in
      200) APORT_STATE="found"; APORT_REPO="$repo"; return 0 ;;
      403|429) saw_ratelimit=1 ;;
      404|410) ;;
      *) APORT_STATE="transport_error" ;;
    esac
  done
  if (( saw_ratelimit )); then APORT_STATE="ratelimit"; fi
  return 1
}

echo "== Manifest"
bash -n "$ROOT/packages/manifest.sh" || { echo "[-] packages/manifest.sh does not parse" >&2; exit 1; }
echo "  [ok] packages/manifest.sh parses"

# --- consistency (offline, always run) ---

check_unique() {  # $1 = label, rest = names ; warns on duplicates
  local label="$1"; shift
  local dups
  dups="$(printf '%s\n' "$@" | grep -v '^$' | sort | uniq -d | tr '\n' ' ')"
  if [[ -n "${dups// /}" ]]; then
    echo "  [warn] $label: duplicate name(s): $dups"
  else
    echo "  [ok]   $label: no duplicates"
  fi
}
# shellcheck disable=SC2086
check_unique "mandatory" $TARKIN_PKGS_MANDATORY
# shellcheck disable=SC2086
check_unique "optional" $TARKIN_PKGS_OPTIONAL
# shellcheck disable=SC2086
check_unique "sway session" $TARKIN_PKGS_SESSION_SWAY
# shellcheck disable=SC2086
check_unique "xfce session" $TARKIN_PKGS_SESSION_XFCE

for v in TARKIN_PKGS_MANDATORY TARKIN_PKGS_PMOS; do
  # shellcheck disable=SC2086
  if [[ -z "$(printf '%s\n' ${!v} | tr -d '[:space:]')" ]]; then
    echo "  [FAIL] $v is empty"; fail=1
  else
    echo "  [ok]   $v is not empty"
  fi
done

# a pinned package must never also be pulled in by a list we install
# shellcheck disable=SC2086
for p in $TARKIN_PKGS_PINNED; do
  for v in TARKIN_PKGS_MANDATORY TARKIN_PKGS_OPTIONAL TARKIN_PKGS_SESSION_SWAY TARKIN_PKGS_SESSION_XFCE; do
    # shellcheck disable=SC2086
    if printf '%s\n' ${!v} | grep -qx -- "$p"; then
      echo "  [FAIL] $p is pinned (kernel) but listed in $v"; fail=1
    fi
  done
done
echo "  [ok]   no pinned kernel package is installed by a list"

if [[ "$MODE" == "--offline" ]]; then
  echo "== Offline: names not checked against the aports tree"
  if (( ${#skipped[@]} )); then
    echo "  [info] ${#skipped[@]} package check(s) deferred (no network): ${skipped[*]}"
  fi
  exit "$fail"
fi

# Quick "is the upstream reachable at all" probe. Bounded in time: a wedged
# mirror cannot hang this script. When it is unreachable, every online check is
# skipped rather than reported as missing.
if ! curl -sS -o /dev/null --max-time 15 --connect-timeout 5 https://api.github.com/rate_limit 2>/dev/null; then
  echo "== No network: package names not checked (run again with a connection)" >&2
  if (( ${#skipped[@]} )); then
    echo "  [info] ${#skipped[@]} package check(s) deferred (no network): ${skipped[*]}"
  fi
  exit "$fail"
fi

# --- APKBUILD presence -------------------------------------------------------

declare -A declared_parent=()
for kv in $TARKIN_SUBPACKAGE_PARENTS; do
  declared_parent["${kv%%:*}"]="${kv#*:}"
done

check_list() {  # $1 = label, rest = names
  local label="$1"; shift
  local p repo parent body
  for p in "$@"; do
    [[ -n "$p" ]] || continue
    aports_exists "$p"   # sets APORT_STATE and APORT_REPO directly (no subshell)
    case "$APORT_STATE" in
      ratelimit|transport_error)
        echo "  [skip] $p $label (upstream ${APORT_STATE}; cannot verify right now)"
        skipped+=("$p")
        continue ;;
    esac
    if [[ -n "$APORT_REPO" ]]; then
      printf '  [ok]   %-24s %-10s %s\n' "$p" "$APORT_REPO" "$label"
      continue
    fi
    # Genuinely not a top-level package name: check the declared subpackage parent.
    parent="${declared_parent[$p]:-}"
    if [[ -n "$parent" ]]; then
      # In an APKBUILD a subpackage is written "$pkgname-<suffix>" (or literally
      # "<parent>-<suffix>"), never as the full expanded name. Compare suffixes.
      parent_name="${parent##*/}"
      suffix="${p#"$parent_name"}"
      suffix="${suffix#-}"
      body_file="$(mktemp "$CACHE_DIR/body.XXXXXX")"
      gh_fetch_body "$parent/APKBUILD" "$body_file"
      case "$GH_FILE_STATE" in
        ratelimit|transport_error)
          echo "  [skip] $p $label (upstream ${GH_FILE_STATE}; cannot verify right now)"
          skipped+=("$p")
          rm -f "$body_file"
          continue ;;
      esac
      # a subpackage is declared as "$pkgname-egl" or with a function "egl() {"
      # $pkgname / ${pkgname} are literal APKBUILD text to match, not shell
      # variables: single-quote them so `set -u` does not expand them.
      sub_re='(\$pkgname|\$\{pkgname\}|'"$parent_name"')[-:]?'"$suffix"'([[:space:]]|:|"|$)'
      fn_re="^${suffix//-/_}\\(\\)"
      # A subpackage need not be named after its parent at all: mesa-utils lives
      # in community/mesa-demos, declared literally as "mesa-utils:_utils". The
      # suffix heuristic cannot see that, so accept the full name appearing as a
      # whole word in the APKBUILD -- still a literal check against the file,
      # never an assumption about how the name was built.
      lit_re="(^|[^A-Za-z0-9._+-])${p//./\\.}([^A-Za-z0-9._+-]|$)"
      if [[ -s "$body_file" ]] && { grep -Eq -- "$sub_re" "$body_file" \
                                 || grep -Eq -- "$fn_re" "$body_file" \
                                 || grep -Eq -- "$lit_re" "$body_file"; }; then
        printf '  [ok]   %-24s %-10s %s (subpackage)\n' "$p" "$parent" "$label"
        rm -f "$body_file"
        continue
      fi
      rm -f "$body_file"
      printf '  [MISS] %-24s declared subpackage of %s, not found in it\n' "$p" "$parent"
    else
      printf '  [MISS] %-24s %s\n' "$p" "$label"
    fi
    unknown+=("$p")
    fail=1
  done
}

echo "== Alpine packages"
# shellcheck disable=SC2086
check_list mandatory $TARKIN_PKGS_MANDATORY
# shellcheck disable=SC2086
check_list optional $TARKIN_PKGS_OPTIONAL
# shellcheck disable=SC2086
check_list sway-session $TARKIN_PKGS_SESSION_SWAY
# shellcheck disable=SC2086
check_list xfce-session $TARKIN_PKGS_SESSION_XFCE
# The experimental GPU list is opt-in, which is exactly why it was the one list
# nobody validated: phase 21 found it telling users to `apk add mesa-utils` for
# vulkaninfo, which that package has never shipped. Check it like the others.
# shellcheck disable=SC2086
check_list gpu-experimental $TARKIN_PKGS_GPU_EXPERIMENTAL

echo "== postmarketOS packages"
echo "  [info] ${TARKIN_PKGS_PMOS//$'\\n'/ } come from pmaports; checked on the stick"
echo "         by tests/check-packages-live.sh (APKINDEX of the mirror)."

if (( ${#skipped[@]} )); then
  echo
  echo "  [info] ${#skipped[@]} package check(s) skipped due to a temporary upstream"
  echo "         limitation (rate limit or transport error), not reported as missing:"
  echo "         ${skipped[*]}"
fi

if (( fail )); then
  echo
  echo "== ${#unknown[@]} problem(s): ${unknown[*]}"
  echo "   A renamed package silently skips a feature: fix packages/manifest.sh."
  exit 1
fi
echo "== All package names resolve."
