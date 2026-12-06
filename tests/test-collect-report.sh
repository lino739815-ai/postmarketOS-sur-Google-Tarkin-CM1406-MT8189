#!/bin/bash
# test-collect-report.sh - tests for scripts/diagnostics/tarkin-collect-report.
#
# Runs offline, without hardware, without root. The collect script is read-only:
# it only writes to its --out directory. These tests verify:
#
#   * the script runs and exits 0;
#   * it produces both a .txt and a .jsonl report;
#   * the report contains the required sections;
#   * it does not modify configuration outside its output directory;
#   * absent tools are reported as not-tested, never as operational;
#   * non-Tarkin boards are handled (warning, not failure).
#
# The script itself is not executed against real hardware here: its hardware
# probes read whatever /sys and /proc the test machine exposes (none on x86_64
# CI), so every hardware status is "not-tested" or "absent". That is the point:
# the script must not invent results.
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0; SKIPPED=0

t_run() {
  local name="$1"; shift
  rm -f "$TMP/.failed"
  if "$@" >"$TMP/err" 2>&1 && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS + 1)); printf '  %-56s ok\n' "$name"
  else
    FAIL=$((FAIL + 1)); printf '  %-56s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -14
    printf 'FAILURE|%s|%s\n' "$name" \
      "$(tr '\n' ' ' < "$TMP/err" | cut -c1-300)"
  fi
}
fail() { echo "$*"; : > "$TMP/.failed"; return 1; }

COLLECTOR="$ROOT/scripts/diagnostics/tarkin-collect-report"
REPORT_DIR="$TMP/reports"

# ---------------------------------------------------------------------------
# 1. Script exists and is executable
# ---------------------------------------------------------------------------
test_collector_exists() {
  [[ -x "$COLLECTOR" ]] || { echo "$COLLECTOR missing or not executable"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 2. Script runs and exits 0
# ---------------------------------------------------------------------------
test_collector_runs() {
  bash "$COLLECTOR" --out "$REPORT_DIR" >"$TMP/run.out" 2>&1 || { echo "collector exited non-zero"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 3. Both report files produced
# ---------------------------------------------------------------------------
test_report_files_produced() {
  bash "$COLLECTOR" --out "$REPORT_DIR" >/dev/null 2>&1
  local txt jsonl
  txt="$(ls "$REPORT_DIR"/tarkin-report-*.txt 2>/dev/null | head -1)"
  jsonl="$(ls "$REPORT_DIR"/tarkin-report-*.jsonl 2>/dev/null | head -1)"
  [[ -n "$txt" && -s "$txt" ]] || { echo "no .txt report produced"; return 1; }
  [[ -n "$jsonl" && -s "$jsonl" ]] || { echo "no .jsonl report produced"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 4. Report contains required sections
# ---------------------------------------------------------------------------
test_report_sections() {
  bash "$COLLECTOR" --out "$REPORT_DIR" >/dev/null 2>&1
  local txt
  txt="$(ls "$REPORT_DIR"/tarkin-report-*.txt 2>/dev/null | head -1)"
  [[ -n "$txt" ]] || { echo "no report to inspect"; return 1; }
  for s in "Rapport de validation Phase 30" "Boot validation" "Hardware validation" \
           "Display / eDP / backlight" "Keyboard / touchpad / input" "Wi-Fi (MT7925)" \
           "Bluetooth" "Audio (RT5650)" "Battery / power" "GPU (Mali-G57 / Panfrost)" \
           "Video decoding" "zRAM (optional)" "Thermal / CPUfreq" "Desktop validation" \
           "Diagnostics tools" "Conclusion"; do
    grep -qF "$s" "$txt" || { echo "missing section: $s"; return 1; }
  done
  return 0
}

# ---------------------------------------------------------------------------
# 5. Hardware statuses are not-tested on non-hardware (no invention)
# ---------------------------------------------------------------------------
test_no_invented_hardware() {
  bash "$COLLECTOR" --out "$REPORT_DIR" >/dev/null 2>&1
  local txt
  txt="$(ls "$REPORT_DIR"/tarkin-report-*.txt 2>/dev/null | head -1)"
  [[ -n "$txt" ]] || { echo "no report to inspect"; return 1; }
  # On x86_64 CI there is no DRM, no Wi-Fi, no audio card, no power supplies.
  # Every hardware probe must report not-tested/absent/non-functional, never
  # "operational" for hardware that cannot exist here.
  if grep -q '\[operational\]' "$txt"; then
    # The only operational entries are non-hardware: the script itself,
    # version/install-target files, and report collection. Check that none of
    # the hardware labels claim operational.
    local bad
    bad="$(grep '\[operational\]' "$txt" | grep -i -e display -e backlight -e keyboard -e touchpad -e wifi -e bluetooth -e audio -e battery -e gpu -e video -e zram -e thermal -e xfce -e kde -e gnome -e minimal || true)"
    [[ -z "$bad" ]] || { echo "hardware claimed operational without hardware: $bad"; return 1; }
  fi
  return 0
}

# ---------------------------------------------------------------------------
# 6. JSONL is valid one-JSON-per-line
# ---------------------------------------------------------------------------
test_jsonl_valid() {
  bash "$COLLECTOR" --out "$REPORT_DIR" >/dev/null 2>&1
  local jsonl
  jsonl="$(ls "$REPORT_DIR"/tarkin-report-*.jsonl 2>/dev/null | head -1)"
  [[ -n "$jsonl" && -s "$jsonl" ]] || { echo "no jsonl report"; return 1; }
  local n=0 bad=0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    n=$((n + 1))
    # Minimal JSON sanity: must contain "label", "status", "detail"
    echo "$line" | grep -q '"label"' || bad=1
    echo "$line" | grep -q '"status"' || bad=1
    echo "$line" | grep -q '"detail"' || bad=1
  done < "$jsonl"
  (( n > 0 )) || { echo "no JSON lines"; return 1; }
  (( bad == 0 )) || { echo "malformed JSON lines"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 7. Script does not write outside --out (read-only guarantee)
# ---------------------------------------------------------------------------
test_no_write_outside_out() {
  # Snapshot a few config files before and after; they must be unchanged.
  local before="" after="" f
  for f in /etc/tarkin/version /etc/tarkin/install-target /etc/tarkin/desktop /etc/tarkin/kernel-release /etc/fstab; do
    [[ -e "$f" ]] && before="$before$f:$(sha256sum "$f" 2>/dev/null | awk '{print $1}')"$'\n'
  done
  bash "$COLLECTOR" --out "$REPORT_DIR" >/dev/null 2>&1
  for f in /etc/tarkin/version /etc/tarkin/install-target /etc/tarkin/desktop /etc/tarkin/kernel-release /etc/fstab; do
    [[ -e "$f" ]] && after="$after$f:$(sha256sum "$f" 2>/dev/null | awk '{print $1}')"$'\n'
  done
  [[ "$before" == "$after" ]] || { echo "configuration files modified by collector"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# 8. Collector mentions the board identity (read-only from device tree)
# ---------------------------------------------------------------------------
test_board_identity_reported() {
  bash "$COLLECTOR" --out "$REPORT_DIR" >/dev/null 2>&1
  local txt
  txt="$(ls "$REPORT_DIR"/tarkin-report-*.txt 2>/dev/null | head -1)"
  grep -qF "compatible" "$txt" || { echo "board compatible not reported"; return 1; }
  grep -qF "kernel" "$txt" || { echo "kernel version not reported"; return 1; }
  return 0
}

# ===================================================================== main ==
echo "== tarkin-collect-report tests (offline, no hardware)"

t_run "collector exists and is executable" test_collector_exists
t_run "collector runs and exits 0" test_collector_runs
t_run "report files produced" test_report_files_produced
t_run "report sections present" test_report_sections
t_run "no invented hardware results" test_no_invented_hardware
t_run "jsonl valid" test_jsonl_valid
t_run "no writes outside --out" test_no_write_outside_out
t_run "board identity reported" test_board_identity_reported

echo
echo "== $((PASS + FAIL + SKIPPED)) test(s): $PASS passed, $FAIL failed, $SKIPPED skipped"
if (( FAIL > 0 )); then
  exit 1
fi
exit 0
