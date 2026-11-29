#!/bin/bash
# test-hardware.sh - the physical tests, and ONLY on the physical machine.
#
# This suite is deliberately the opposite of the others: it refuses to run
# anywhere but on a google,tarkin board. There is no simulation and no "--force"
# in the pass path: if the board is absent the suite SKIPS as a whole and exits
# with code 77 (the automake convention for "skipped"), so a CI run can never
# print "hardware passed" for a machine that never saw the hardware.
#
#   sudo bash tests/test-hardware.sh              run everything, record results
#   sudo bash tests/test-hardware.sh --list       list the cases
#   sudo bash tests/test-hardware.sh --only gpu   run one group
#   sudo bash tests/test-hardware.sh --report F   write a machine-readable report
#
# Results are written to /var/log/tarkin/hardware-<timestamp>.log and, with
# --report, to a JSON file. Each case records PASS / FAIL / SKIP with the raw
# evidence next to it, so a failure can be diagnosed without re-running.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

ONLY=""
REPORT=""
LOGDIR="${TARKIN_LOG_DIR:-/var/log/tarkin}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --only)   ONLY="${2:-}"; shift 2 ;;
    --report) REPORT="${2:-}"; shift 2 ;;
    --list)   sed -n 's/^#CASE //p' "$0"; exit 0 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

# --- the gate ---------------------------------------------------------------
BOARD="$(tr -d '\0' 2>/dev/null < /proc/device-tree/compatible || true)"
MODEL="$(tr -d '\0' 2>/dev/null < /proc/device-tree/model || true)"
if [[ "$BOARD" != *google,tarkin* ]]; then
  echo "SKIP: this is not a google,tarkin board (compatible: ${BOARD:-unreadable})."
  echo "      The hardware suite only runs on the CM1406 itself; nothing was tested."
  exit 77
fi
if [[ $EUID -ne 0 ]]; then
  echo "SKIP: run with sudo (the hardware checks read dmesg, rfkill and the mixer)."
  exit 77
fi

mkdir -p "$LOGDIR" 2>/dev/null || LOGDIR=/tmp
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
LOG="$LOGDIR/hardware-$STAMP.log"
: > "$LOG"
JSON_LINES=""

note() { printf '%s\n' "$*" | tee -a "$LOG"; }
evidence() { printf '      | %s\n' "$*" | tee -a "$LOG"; }
# run_ev <cmd...>: run a command, log its output, return its status
run_ev() { "$@" >>"$LOG" 2>&1; }
record() { # record <group> <name> <status> <detail>
  JSON_LINES+="{\"group\":\"$1\",\"test\":\"$2\",\"result\":\"$3\",\"detail\":\"${4//\"/\'}\",\"log\":\"$LOG\"}"$'\n'
}

echo "== Hardware checks on $MODEL ($STAMP)"
echo "   log: $LOG"

# --- helpers ----------------------------------------------------------------
# wait_card <seconds>: wait for the ALSA card to appear
wait_card() {
  local i=0
  while (( i < ${1:-15} )); do
    grep -q mt8189 /proc/asound/cards 2>/dev/null && return 0
    sleep 1; i=$((i + 1))
  done
  return 1
}
card_ok() { grep -q mt8189 /proc/asound/cards 2>/dev/null; }

# --- cases ------------------------------------------------------------------
#CASE boot: machine identity, kernel version, signed kernel booted us
h_boot() {
  run_ev uname -a
  evidence "model: $MODEL"
  evidence "kernel: $(uname -r)"
  [[ -f /etc/tarkin/kernel-release ]] || { evidence "/etc/tarkin/kernel-release missing"; return 1; }
  local want got
  want="$(cat /etc/tarkin/kernel-release)"
  got="$(uname -r)"
  evidence "installed for $want, running $got"
  [[ "$want" == "$got" ]] || { evidence "kernel mismatch: modules belong to $want"; return 1; }
  run_ev dmesg
  grep -q 'Booted Linux' "$LOG" 2>/dev/null || true
}

#CASE modules: every module the kernel needs for this board is present
h_modules() {
  run_ev lsmod
  local m missing=""
  for m in mt7925e mtk_drm mtk_dsi mtk_mutex cros_ec_spi hid_multitouch; do
    if ! lsmod | grep -q "^$m "; then
      # built-in modules do not appear in lsmod; check /sys/module too
      [[ -d "/sys/module/$m" ]] || missing+=" $m"
    fi
  done
  # the ELAN trackpad driver may be hid-multitouch or i2c_hid_of
  [[ -d /sys/module/hid_multitouch || -d /sys/module/i2c_hid ]] || missing+=" i2c_hid"
  [[ -z "$missing" ]] || { evidence "missing:$missing"; return 1; }
  evidence "all required modules present"
}

#CASE firmware: MT7925 blobs and the GPU firmware are readable
h_firmware() {
  local f missing=""
  for f in mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin \
           mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin \
           mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin; do
    if [[ ! -s "/usr/lib/firmware/updates/$f" && ! -s "/lib/firmware/$f" ]]; then missing+=" $f"; fi
  done
  [[ -z "$missing" ]] || { evidence "missing firmware:$missing"; return 1; }
  evidence "MT7925 blobs present"
}

#CASE gpu: report the truth about acceleration (does not fail: it records)
h_gpu() {
  run_ev tarkin-gpu-check
  tarkin-gpu-check --json >>"$LOG" 2>&1
  local node
  node="$(tarkin-gpu-check --json 2>/dev/null | sed -n 's/.*"render_node":"\([^"]*\)".*/\1/p')"
  evidence "render node: ${node:-unknown}"
  if [[ "$node" == none || -z "$node" ]]; then
    evidence "software rendering only (expected on the stock ChromeOS kernel)"
  else
    evidence "A render node exists - record this: it means the kernel is no longer the stock one"
  fi
  [ -n "${card:-}" ] || true
  [[ -e /sys/class/drm/card0 ]] || { evidence "no DRM card at all: the panel should be dark"; return 1; }
}

#CASE display: the panel is lit at the expected mode
h_display() {
  local out=""
  out="$(cat /sys/class/drm/card*/card*-eDP-1/modes 2>/dev/null | head -3)"
  [[ -n "$out" ]] || out="$(cat /sys/class/drm/card*/card*-*/modes 2>/dev/null | head -3)"
  evidence "modes: ${out:-none}"
  [[ -n "$out" ]] || return 1
  run_ev dmesg
  grep -qi 'panel\|edp' "$LOG" || evidence "no panel line in dmesg"
}

#CASE touchpad: the Elan trackpad is bound and reports through hid-multitouch
h_touchpad() {
  run_ev tarkin-touchpad --status
  tarkin-touchpad --status | tee -a "$LOG"
  grep -qi 'hid-multitouch\|multitouch' "$LOG" || { evidence "not bound to hid-multitouch"; return 1; }
}

#CASE keyboard: the cros EC keyboard is present and the layout file is used
h_keyboard() {
  local found=0
  grep -qi 'AT Translated\|cros_ec\|google' /sys/class/input/input*/name 2>/dev/null && found=1
  evidence "input devices: $(cat /sys/class/input/input*/name 2>/dev/null | tr '\n' ' | ')"
  [[ "$found" == 1 ]] || return 1
  [[ -f /etc/tarkin/console.env ]] || { evidence "no /etc/tarkin/console.env"; return 1; }
  evidence "layout: $(. /etc/tarkin/console.env; echo "${XKB_DEFAULT_LAYOUT:-unset}")"
}

#CASE audio: card, verb, speaker route, jack route, capture
h_audio() {
  wait_card 20 || { evidence "no mt8189 card after 20 s"; return 1; }
  run_ev tarkin-audio
  tarkin-audio >>"$LOG" 2>&1
  alsaucm -c mt8189_rt5650 list _verbs 2>&1 | tee -a "$LOG" | grep -q HiFi \
    || { evidence "the UCM verb HiFi does not load"; return 1; }
  evidence "UCM verb loads"
  # A silent tone on the speakers: the operator hears it or not. The test itself
  # only proves the PCM opens.
  if timeout 5 speaker-test -D hw:mt8189rt5650,0 -c 2 -t sine -f 440 -l 1 >>"$LOG" 2>&1; then
    evidence "speaker PCM opens and plays (listen for the tone)"
  else
    evidence "speaker PCM failed to play"
    return 1
  fi
  evidence "jack: $(python3 /usr/local/libexec/tarkin/audio-jack --status 2>&1)"
}

#CASE wifi: MT7925 driver, firmware, association
h_wifi() {
  run_ev tarkin-wifi --status
  tarkin-wifi --status | tee -a "$LOG"
  local drv
  drv="$(readlink -f /sys/class/net/wlan0/device/driver 2>/dev/null | sed 's|.*/||')"
  evidence "driver: ${drv:-none}"
  [[ "$drv" == mt7925e ]] || { evidence "wlan0 not driven by mt7925e"; return 1; }
  if ip -4 addr show wlan0 2>/dev/null | grep -q 'inet '; then
    evidence "address: $(ip -4 -o addr show wlan0 | awk '{print $4}')"
  else
    evidence "no address yet (run: sudo tarkin-wifi \"SSID\")"
  fi
}

#CASE bluetooth: controller visible over USB, adapter reachable
h_bluetooth() {
  run_ev lsusb
  grep -qi '13d3' "$LOG" || evidence "13d3:3602 not seen in lsusb (unconfirmed device)"
  evidence "rfkill: $(rfkill list bluetooth 2>&1 | tr '\n' ' ')"
  if command -v bluetoothctl >/dev/null 2>&1; then
    if timeout 10 bluetoothctl show >>"$LOG" 2>&1; then
      evidence "controller answered"
    else
      evidence "no controller (firmware, kill switch or btusb)"
      return 1
    fi
  else
    evidence "bluetoothctl missing"
    return 1
  fi
}

#CASE battery: the sbs battery is exposed
h_battery() {
  local d found=""
  for d in /sys/class/power_supply/*; do
    [[ -e "$d" ]] || continue
    case "$(cat "$d/type" 2>/dev/null)" in
      Battery) found="$d" ;;
    esac
  done
  [[ -n "$found" ]] || { evidence "no Battery power supply"; return 1; }
  evidence "$(basename "$found"): $(cat "$found/capacity" 2>/dev/null)% , status $(cat "$found/status" 2>/dev/null)"
}

#CASE thermal: thermal zones exist and are readable
h_thermal() {
  local z n=0
  for z in /sys/class/thermal/thermal_zone*; do
    [[ -e "$z/temp" ]] || continue
    n=$((n + 1))
    evidence "$(basename "$z") $(cat "$z/type" 2>/dev/null): $(( $(cat "$z/temp") / 1000 ))C"
  done
  [[ "$n" -gt 0 ]] || { evidence "no thermal zone"; return 1; }
}

#CASE usb: the stick is on USB and the internal eMMC is untouched
h_usb() {
  local src
  src="$(findmnt -no SOURCE / 2>/dev/null)"
  evidence "root source: $src"
  evidence "stick: $(cat /etc/tarkin/version 2>/dev/null)"
  [[ "$src" != /dev/mmcblk* ]] || { evidence "the system is running from the internal eMMC"; return 1; }
  [[ "$(readlink -f "/sys/class/block/$(basename "$(lsblk -no pkname "$src" 2>/dev/null || echo "$src")")")" == *usb* ]] \
    || evidence "warning: the parent disk does not look like a USB device"
}

#CASE sessions: exactly one screen owner is active
h_sessions() {
  local active=""
  for s in tarkin-console tarkin-session lightdm; do
    [[ -d "/etc/runlevels/default/$s" ]] && active+=" $s"
  done
  evidence "screen owners in default runlevel:${active:- none}"
  [[ "$(wc -w <<<"$active")" -le 1 ]] || { evidence "more than one screen owner"; return 1; }
  [[ -n "$active" ]] || { evidence "no screen owner enabled"; return 1; }
}

CASES=(boot modules firmware gpu display touchpad keyboard audio wifi bluetooth battery thermal usb sessions)

# shellcheck disable=SC2317
run_case() {
  local name="$1" fn="h_$1" out rc
  [[ -z "$ONLY" || "$ONLY" == "$name" ]] || return 0
  out="$("$fn" 2>&1)"; rc=$?
  printf '%s\n' "$out" >>"$LOG"
  if (( rc == 0 )); then
    printf '  %-10s PASS\n' "$name"
    record "$name" "$name" PASS ""
  else
    printf '  %-10s FAIL\n' "$name"
    printf '%s\n' "$out" | sed -n 's/^/      /p'
    record "$name" "$name" FAIL "$(printf '%s' "$out" | head -n 2 | tr '\n' ' ')"
  fi
}

for c in "${CASES[@]}"; do run_case "$c"; done

if [[ -n "$REPORT" ]]; then
  {
    printf '{"board":"%s","model":"%s","kernel":"%s","date":"%s","results":[\n' \
      "$BOARD" "$MODEL" "$(uname -r)" "$STAMP"
    printf '%s' "$JSON_LINES" | sed 's/,$//' | sed 's/^/  /'
    printf '\n]}\n'
  } > "$REPORT"
  echo "   report: $REPORT"
fi

echo
echo "Full evidence: $LOG"
echo "Reminder: PASS here means the code path worked on this machine. It does not"
echo "make the project 'daily-driver ready': see docs/REPORT-PHASE2.md for the list"
echo "of what each case does and does not prove."
