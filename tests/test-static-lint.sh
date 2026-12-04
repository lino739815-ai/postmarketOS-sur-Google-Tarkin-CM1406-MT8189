#!/bin/bash
# test-static-lint.sh - run the same shellcheck gate CI runs.
#
# The CI job "offline tests and static checks" runs three shellcheck passes.
# This suite runs those three passes locally, with the same flags, so a lint
# error is caught before a push instead of after it.
#
# This is not a duplicate of CI for its own sake: the gate was once `|| true`,
# then when it was made strict, a comment in tests/test-structure.sh that began
# with the linter's own name made it fail to parse the file, and the first sign
# of that was a red run on GitHub. `tests/run-all.sh` never invoked the linter
# at all, so every local suite stayed green.
#
# Note for anyone editing this file: never start a comment line with
# "# shellcheck " -- the linter reads that as a directive for the next line and
# fails the parse (SC1072/SC1073). That is the very bug this suite watches for.
#
# Exit codes: 0 every pass is clean; 1 a pass reported something; 77 shellcheck
# is not installed here, so NOTHING was checked -- which is a skip, never a pass.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

if ! command -v shellcheck >/dev/null 2>&1; then
  echo "shellcheck is not installed; nothing was checked"
  exit 77
fi

cd "$ROOT" || exit 1
rc=0
fails=0
ran=0

report() {
  local name="$1"; shift
  local out
  ran=$((ran + 1))
  out="$("$@" 2>&1)" || {
    echo "  ${name}: FAILED"
    printf '%s\n' "$out" | sed 's/^/      /' | head -40
    rc=1; fails=$((fails + 1))
    return
  }
  echo "  ${name}: ok"
}

# Same flags as .github/workflows/build.yml: errors only, and the two codes that
# are noise here (SC1091: source target not consulted; SC2034: unused variable
# that a sourced library or a trap actually reads).
mapfile -t EXT < <(find scripts install tests -name '*.sh' | sort)
report "scripts, install, tests" \
  shellcheck -S error -e SC1091,SC2034 "${EXT[@]}"

# OpenRC services: the shebang is /sbin/openrc-run, which shellcheck does not
# recognise, so -s sh has to be explicit or every one of them reports SC1008.
mapfile -t OPENRC < <(find rootfs -type f -exec sh -c \
  'head -n1 "$1" 2>/dev/null | grep -qE "^#!/sbin/openrc-run"' _ {} \; -print | sort)
report "rootfs OpenRC services (-s sh)" \
  shellcheck -s sh -S error -e SC1091,SC2034 "${OPENRC[@]}"

# The rest of rootfs/: bin/tarkin-*, libexec/*. None is named *.sh, which is
# exactly why the original "find -name '*.sh'" finder covered none of them.
mapfile -t RS < <(find rootfs -type f -exec sh -c \
  'head -n1 "$1" 2>/dev/null | grep -qE "^#!/bin/(ba)?sh"' _ {} \; -print | sort)
report "rootfs shell scripts" \
  shellcheck -S error -e SC1091,SC2034 "${RS[@]}"

# A gate that checked no file is not a gate. Refuse to report success when the
# finders matched nothing, which is what would happen if rootfs/ were moved.
if (( ${#EXT[@]} == 0 || ${#OPENRC[@]} == 0 || ${#RS[@]} == 0 )); then
  echo "  a finder matched no files: ext=${#EXT[@]} openrc=${#OPENRC[@]} rootfs=${#RS[@]}"
  echo "  refusing to report a pass for a check that examined nothing"
  rc=1
fi

echo
if (( rc == 0 )); then
  echo "== $ran pass(es) over $(( ${#EXT[@]} + ${#OPENRC[@]} + ${#RS[@]} )) file(s): clean"
else
  echo "== $fails of $ran pass(es) reported a problem"
fi
exit "$rc"
