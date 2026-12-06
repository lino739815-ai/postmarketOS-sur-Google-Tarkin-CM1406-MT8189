#!/bin/bash
# build.sh - check and package the postmarketOS-CM1406 payload.
#
#   ./build.sh --check            offline checks (syntax, structure, boot maths)
#   ./build.sh --test             the same plus the full offline test suite
#   ./build.sh --check-packages   package names against the Alpine/pmOS trees (network)
#   ./build.sh --release          build dist/postmarketOS-CM1406-<version>.tar.gz
#   ./build.sh --all              --test --check-packages --release
#
# This script never builds a kernel: the kernel comes from ChromeOS and is
# re-signed on the Chromebook. It needs no root and touches no disk device.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION="$(cat "$ROOT/VERSION" 2>/dev/null || echo dev)"
DIST="$ROOT/dist"
TARBALL="$DIST/postmarketOS-CM1406-$VERSION.tar.gz"

# shellcheck source=scripts/lib-tarkin.sh
. "$ROOT/scripts/lib-tarkin.sh"

die() { echo "[-] $*" >&2; exit 1; }
step() { printf '\n=== %s\n' "$*"; }

need_cmd() {
  local c
  for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "required command missing: $c"; done
}

check_offline() {
  step "Offline checks"
  need_cmd bash sh tar gzip find
  # One entry point: run-all.sh registers every suite, so a new suite cannot be
  # forgotten here (tests/test-structure.sh asserts the registration).
  bash "$ROOT/tests/run-all.sh"
}

run_tests() {
  step "Full offline test suite"
  bash "$ROOT/tests/run-all.sh"
}

check_packages() {
  step "Package names (network)"
  if ! command -v curl >/dev/null 2>&1; then
    echo "   skipped: curl not available"
    return 0
  fi
  bash "$ROOT/tests/check-packages.sh"
}

build_release() {
  step "Release tarball"
  need_cmd tar gzip
  mkdir -p "$DIST"
  # Everything the Chromebook needs, nothing else: no .git, no dist, no images.
  tar --create --gzip --file "$TARBALL" \
      --directory "$(dirname "$ROOT")" \
      --exclude='.git' --exclude='dist' --exclude='*.log' --exclude='*.img*' \
      --exclude='*.tar.gz' --exclude='__pycache__' \
      "$(basename "$ROOT")"
  printf '   %s (%s)\n' "$TARBALL" "$(tarkin_human "$(stat -c %s "$TARBALL")")"
  # SHA256 only: the release artefact carries one checksum file, nothing else.
  ( cd "$DIST" && sha256sum "$(basename "$TARBALL")" > "$(basename "$TARBALL").sha256" )
  printf '   sha256: %s\n' "$(sha256sum "$TARBALL" | awk '{print $1}')"
  printf '   written: %s\n' "$DIST/$(basename "$TARBALL").sha256"
  echo
  echo "   Copy it to the Chromebook, then:"
  echo "     cd ~/Downloads && tar xzf $(basename "$TARBALL")"
  echo "     cd $(basename "$ROOT") && sudo bash install.sh"
}

usage() {
  sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
}

[[ $# -gt 0 ]] || { usage; exit 2; }
for arg in "$@"; do
  case "$arg" in
    --check)          check_offline ;;
    --test)           run_tests ;;
    --check-packages) check_packages ;;
    --release)        build_release ;;
    --all)            check_offline; run_tests; check_packages; build_release ;;
    -h|--help)        usage; exit 0 ;;
    *) die "unknown option: $arg (see --help)" ;;
  esac
done
