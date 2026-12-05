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
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
MODE="${1:-auto}"

# shellcheck source=../packages/manifest.sh
. "$ROOT/packages/manifest.sh"

fail=0
unknown=()
GITHUB="https://api.github.com/repos/alpinelinux/aports/contents"

gh_get() {  # $1 = API path ; prints body, empty on 404
  curl -sS --max-time 25 -H 'Accept: application/vnd.github+json' "$GITHUB/$1?ref=master" 2>/dev/null
}

# Base64 payload of a GitHub contents answer, decoded, on stdout.
gh_file() {  # $1 = API path of a file
  local body
  body="$(gh_get "$1")"
  printf '%s' "$body" | python3 -c '
import base64, json, sys
try:
    data = json.load(sys.stdin)
    sys.stdout.write(base64.b64decode(data["content"]).decode("utf-8", "replace"))
except Exception:
    sys.exit(1)
' 2>/dev/null
}

aports_exists() {  # $1 = package name
  local repo body
  for repo in main community; do
    body="$(gh_get "$repo/$1")"
    [[ "$body" == *'"name": "APKBUILD"'* ]] && { printf '%s' "$repo"; return 0; }
  done
  return 1
}

echo "== Manifest"
bash -n "$ROOT/packages/manifest.sh" || { echo "[-] packages/manifest.sh does not parse" >&2; exit 1; }
echo "  [ok] packages/manifest.sh parses"

# --- consistency -------------------------------------------------------------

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
  exit "$fail"
fi

if ! curl -sS -o /dev/null --max-time 15 https://api.github.com/rate_limit 2>/dev/null; then
  echo "== No network: package names not checked (run again with a connection)" >&2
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
    if repo="$(aports_exists "$p")"; then
      printf '  [ok]   %-24s %-10s %s\n' "$p" "$repo" "$label"
      continue
    fi
    parent="${declared_parent[$p]:-}"
    if [[ -n "$parent" ]]; then
      # In an APKBUILD a subpackage is written "$pkgname-<suffix>" (or literally
      # "<parent>-<suffix>"), never as the full expanded name. Compare suffixes.
      parent_name="${parent##*/}"
      suffix="${p#"$parent_name"}"
      suffix="${suffix#-}"
      body="$(gh_file "$parent/APKBUILD")"
      # a subpackage is declared as "$pkgname-egl" or with a function "egl() {"
      sub_re="(\\\$pkgname|\\\${pkgname}|$parent_name)[-:]?$suffix([[:space:]]|:|\"|\$)"
      fn_re="^${suffix//-/_}\\(\\)"
      # A subpackage need not be named after its parent at all: mesa-utils lives
      # in community/mesa-demos, declared literally as "mesa-utils:_utils". The
      # suffix heuristic cannot see that, so accept the full name appearing as a
      # whole word in the APKBUILD -- still a literal check against the file,
      # never an assumption about how the name was built.
      lit_re="(^|[^A-Za-z0-9._+-])${p//./\\.}([^A-Za-z0-9._+-]|$)"
      if [[ -n "$body" ]] && { printf '%s' "$body" | grep -Eq -- "$sub_re" \
                               || printf '%s' "$body" | grep -Eq -- "$fn_re" \
                               || printf '%s' "$body" | grep -Eq -- "$lit_re"; }; then
        printf '  [ok]   %-24s %-10s %s (subpackage)\n' "$p" "$parent" "$label"
        continue
      fi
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
echo "  [info] ${TARKIN_PKGS_PMOS//$'\n'/ } come from pmaports; checked on the stick"
echo "         by tests/check-packages-live.sh (APKINDEX of the mirror)."

if (( fail )); then
  echo
  echo "== ${#unknown[@]} problem(s): ${unknown[*]}"
  echo "   A renamed package silently skips a feature: fix packages/manifest.sh."
  exit 1
fi
echo "== All package names resolve."
