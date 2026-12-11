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
  "phase19.1:test-phase19-1.sh"
  "phase20:test-phase20.sh"
  "phase21:test-phase21.sh"
  "phase22:test-phase22.sh"
  "phase23:test-phase23.sh"
  "phase24:test-phase24.sh"
  "phase25:test-phase25.sh"
  "phase26:test-phase26.sh"
  "phase27:test-phase27.sh"
  "phase28:test-phase28.sh"
  "phase29:test-phase29.sh"
  "collect-report:test-collect-report.sh"
  "usb-install-clean:test-usb-install-clean.sh"
  "usb-wipe-security:test-usb-wipe-security.sh"
  "error-display:test-error-display.sh"
  "audio:test-audio.sh"
  "network:test-network.sh"
  "kernel:test-kernel.sh"
  "install-phases:test-install-phases.sh"
  "mainline:test-kernel-mainline.sh"
  "mainline-phase4:test-mainline-phase4.sh"
  "sessions:test-sessions.sh"
  "phase29.10:test-phase29-10.sh"
  "phase29.10b:test-phase29-10b.sh"
  "phase6:test-phase6.sh"
  "phase7:test-phase7.sh"
  "phase8:test-phase8.sh"
  "phase9-emmc:test-phase9-emmc.sh"
  "phase9-build:test-phase9-build.sh"
  "phase11-vboot:test-phase11-vboot.sh"
  "phase12-recovery:test-phase12-recovery.sh"
  "phase13-installer:test-phase13-installer.sh"
  "target-detection:test-target-detection.sh"
  "phase13-e2e:test-phase13-e2e.sh"
  "phase29.7d-kernel-root-cause:test-phase29-7d-kernel-root-cause.sh"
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

# A suite that hangs must fail, not outlive the job.
#
# Every suite is run through a command substitution, which blocks until the
# child's stdout closes -- so a suite that stops making progress blocks run-all
# forever, and CI's own job timeout kills the run with no diagnosis at all.
# That is exactly what happened on the phase 19 push: the job sat for 25 minutes
# and was cancelled, with the log unreachable, which says nothing about which
# suite was stuck.
#
# The bound is generous: the slowest suite observed here takes ~20 s, and CI is
# slower than this sandbox. Anything past TARKIN_SUITE_TIMEOUT (default 600 s)
# is a hang, and a hang is reported as a failure naming the suite that hung.
# timeout(1) is coreutils; if it is absent the suite runs unbounded, as before,
# rather than the whole harness refusing to work.
TARKIN_SUITE_TIMEOUT="${TARKIN_SUITE_TIMEOUT:-600}"
RUNNER=()
if command -v timeout >/dev/null 2>&1; then
  RUNNER=(timeout --signal=TERM --kill-after=20 "$TARKIN_SUITE_TIMEOUT")
  export TARKIN_SUITE_TIMEOUT
fi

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
  # Time each suite. CI has a hard job budget, and a run that dies of it says
  # nothing about which suite grew -- that cost a debugging round in phase 20,
  # where the answer was visible in this sandbox in 90 seconds. A one-line
  # duration per suite makes the next such run self-diagnosing. printf's %(%s)T
  # is bash 4.2+, absent on macOS's /bin/bash 3.2, so seconds come from SECONDS
  # arithmetic instead.
  started=$SECONDS
  if (( VERBOSE )); then
    echo "########## $name"
    # Captured so a failure can be bracketed and re-printed, exactly as the
    # compact path does. Without this, a verbose CI run has no markers for the
    # failing suite -- and a reader who cannot fetch the job log then has
    # nothing to annotate.
    out="$("${RUNNER[@]}" bash "$file" 2>&1)"; rc=$?
    printf '%s\n' "$out"
    case $rc in
      0) : ;;
      124|137)
        failed+=("$name")
        echo "----- $name: HUNG (no output for ${TARKIN_SUITE_TIMEOUT}s, killed) -----"
        echo "FAILURE|$name|the suite stopped making progress for ${TARKIN_SUITE_TIMEOUT}s and was killed"
        ;;
      77) SKIPPED+=("$name") ;;
      *)
        failed+=("$name")
        echo "----- $name: full output of the failing suite -----"
        printf '%s\n' "$out"
        echo "----- end of $name -----"
        ;;
    esac
  else
    out="$("${RUNNER[@]}" bash "$file" 2>&1)"
    rc=$?
    # print the per-test lines but keep it compact
    printf '%s\n' "$out" | sed -n '/^  /p;/^== [0-9]/p'
    case $rc in
      0) : ;;
      124|137)
        failed+=("$name")
        echo "----- $name: HUNG (no output for ${TARKIN_SUITE_TIMEOUT}s, killed) -----"
        echo "FAILURE|$name|the suite stopped making progress for ${TARKIN_SUITE_TIMEOUT}s and was killed"
        ;;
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
  printf '== %-24s %3ds\n' "$name" "$((SECONDS - started))"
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
