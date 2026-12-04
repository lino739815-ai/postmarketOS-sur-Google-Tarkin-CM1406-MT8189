#!/bin/bash
# run-all.sh - the offline test suite. No hardware, no network, no root.
#
#   tests/run-all.sh              run everything (offline suites only)
#   tests/run-all.sh -v           show each suite's full output
#   tests/run-all.sh --tests a b  only the named suites
#   tests/run-all.sh --with-hardware   also run tests/test-hardware.sh (it SKIPS
#                                      unless it is really on the CM1406)
#
# The offline suites never touch hardware and always run. The hardware suite is
# separate on purpose: it exits 77 (skip) off-board, so it can never report a
# physical result for a machine that is not the CM1406.
#
# Exit code 0 = every suite passed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERBOSE=0
ONLY=()
WITH_HARDWARE=0
SKIPPED=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -v|--verbose) VERBOSE=1; shift ;;
    --with-hardware) WITH_HARDWARE=1; shift ;;
    --tests) shift; while [[ $# -gt 0 && "$1" != -* ]]; do ONLY+=("$1"); shift; done ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

SUITES=(
  # Static lint first: it needs no root, no loop device and no fixtures, and it
  # is the check whose breakage used to be found only after a push. It exits 77
  # (skipped) when shellcheck is absent, so it never pretends to have checked.
  "static-lint:test-static-lint.sh"
  "structure:test-structure.sh"
  "hardware-matrix:test-hardware-matrix.sh"
  "boot:test-boot.sh"
  "rootfs:test-rootfs.sh"
  "packages:test-packages.sh"
  "scripts:test-scripts.sh"
  "gpu:test-gpu.sh"
  "video:test-video.sh"
  "phase16:test-phase16.sh"
  "vendor-gpu:test-vendor-gpu.sh"
  "phase18:test-phase18.sh"
  "phase19:test-phase19.sh"
  "audio:test-audio.sh"
  "network:test-network.sh"
  "kernel:test-kernel.sh"
  "install-phases:test-install-phases.sh"
  "mainline:test-kernel-mainline.sh"
  "mainline-phase4:test-mainline-phase4.sh"
  "sessions:test-sessions.sh"
  "phase6:test-phase6.sh"
  "phase7:test-phase7.sh"
  "phase8:test-phase8.sh"
  "phase9-emmc:test-phase9-emmc.sh"
  "phase9-build:test-phase9-build.sh"
  "phase11-vboot:test-phase11-vboot.sh"
  "phase12-recovery:test-phase12-recovery.sh"
  "phase13-installer:test-phase13-installer.sh"
  "phase13-e2e:test-phase13-e2e.sh"
  # test-phase10-emmc-runtime.sh is deliberately NOT here. It runs the eMMC
  # installer against real block devices, and the installer must stay
  # unreachable from automation: run that suite by hand, as root, on a machine
  # where nothing on the internal disks matters. See docs/EMMC_INSTALLATION.md.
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
    # Captured so a failure can be bracketed and re-printed, exactly as the
    # compact path does. Without this, a verbose CI run has no markers for the
    # failing suite -- and a reader who cannot fetch the job log then has
    # nothing to annotate.
    out="$(bash "$file" 2>&1)"; rc=$?
    printf '%s\n' "$out"
    case $rc in
      0) : ;;
      77) SKIPPED+=("$name") ;;
      *)
        failed+=("$name")
        echo "----- $name: full output of the failing suite -----"
        printf '%s\n' "$out"
        echo "----- end of $name -----"
        ;;
    esac
  else
    out="$(bash "$file" 2>&1)"
    rc=$?
    # print the per-test lines but keep it compact
    printf '%s\n' "$out" | sed -n '/^  /p;/^== [0-9]/p'
    case $rc in
      0) : ;;
      # 77: the machine cannot host the suite (no root, no loop devices, no
      # partition table tool). Reported as skipped, never as passed.
      77) SKIPPED+=("$name") ;;
      *)
        failed+=("$name")
        # The compact view keeps the per-test lines; a failure needs the detail
        # too, or a red run says "FAILED" and nothing about why. That detail is
        # what a CI annotation carries.
        echo "----- $name: full output of the failing suite -----"
        printf '%s\n' "$out"
        echo "----- end of $name -----"
        ;;
    esac
  fi
  echo
done

if (( WITH_HARDWARE )); then
  ran=$((ran + 1))
  echo "########## hardware (skips unless on the CM1406)"
  bash "$HERE/test-hardware.sh"
  case $? in
    0)   : ;;
    77)  SKIPPED+=("hardware"); echo "== hardware: SKIPPED (not on the board; nothing was tested)"; echo ;;
    *)   failed+=("hardware") ;;
  esac
fi

if (( ran == 0 )); then
  echo "[-] no suite selected" >&2
  exit 2
fi

if (( ${#failed[@]} )); then
  echo "== FAILED: ${failed[*]}"
  exit 1
fi
echo "== All $ran suite(s) passed${SKIPPED[*]:+ (skipped: ${SKIPPED[*]})}."
