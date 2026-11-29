#!/bin/bash
# run-all.sh - the offline test suite. No hardware, no network, no root.
#
#   tests/run-all.sh              run everything
#   tests/run-all.sh -v           show each suite's full output
#   tests/run-all.sh --tests a b  only the named suites (structure, boot, rootfs, packages, scripts)
#
# Exit code 0 = every suite passed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERBOSE=0
ONLY=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -v|--verbose) VERBOSE=1; shift ;;
    --tests) shift; while [[ $# -gt 0 && "$1" != -* ]]; do ONLY+=("$1"); shift; done ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

SUITES=(
  "structure:test-structure.sh"
  "boot:test-boot.sh"
  "rootfs:test-rootfs.sh"
  "packages:test-packages.sh"
  "scripts:test-scripts.sh"
)

selected() {
  local name="$1"
  (( ${#ONLY[@]} == 0 )) && return 0
  local o
  for o in "${ONLY[@]}"; do [[ "$o" == "$name" ]] && return 0; done
  return 1
}

failed=()
ran=0
for entry in "${SUITES[@]}"; do
  name="${entry%%:*}"
  file="$HERE/${entry#*:}"
  selected "$name" || continue
  if [[ ! -f "$file" ]]; then
    echo "[-] missing suite $file"; failed+=("$name"); continue
  fi
  ran=$((ran + 1))
  if (( VERBOSE )); then
    echo "########## $name"
    if ! bash "$file"; then failed+=("$name"); fi
  else
    out="$(bash "$file" 2>&1)"
    rc=$?
    # print the per-test lines but keep it compact
    printf '%s\n' "$out" | sed -n '/^  /p;/^== [0-9]/p'
    (( rc == 0 )) || failed+=("$name")
  fi
  echo
done

if (( ran == 0 )); then
  echo "[-] no suite selected" >&2
  exit 2
fi

if (( ${#failed[@]} )); then
  echo "== FAILED: ${failed[*]}"
  exit 1
fi
echo "== All $ran suite(s) passed."
