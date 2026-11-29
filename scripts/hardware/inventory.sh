#!/bin/bash
# inventory.sh - read-only hardware inventory of the ASUS Chromebook CM1406.
#
# Run ON THE CHROMEBOOK, in ChromeOS (Developer Mode) or in postmarketOS:
#
#   bash scripts/hardware/inventory.sh                  # human-readable
#   bash scripts/hardware/inventory.sh --json OUT.json  # also write JSON
#   bash scripts/hardware/inventory.sh --out DIR        # write JSON + raw dump
#
# It only reads: /proc, /sys, /dev/device-tree, crossystem, lspci -nn, lsusb,
# iw, rfkill, aplay -l, amixer, upower and the tools listed in docs/HARDWARE_TESTING.md.
# Nothing is written outside --out, nothing is mounted, nothing is flashed,
# no module is loaded or unloaded, no partition table is touched.
#
# Exit codes: 0 = inventory collected, 2 = usage error, 3 = not on a CM1406
# (the inventory is still printed; the code only says "this is not Tarkin").
set -uo pipefail

JSON_OUT=""
OUT_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --json) JSON_OUT="${2:-}"; shift 2 ;;
    --out)  OUT_DIR="${2:-}";  shift 2 ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ -n "$OUT_DIR" ]]; then
  mkdir -p "$OUT_DIR" || { echo "cannot create $OUT_DIR" >&2; exit 2; }
  [[ -z "$JSON_OUT" ]] && JSON_OUT="$OUT_DIR/inventory.json"
fi

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
SECTION=""
JSON_LINES=()
fail_count=0

# jitem <key> <value> : store one flat key/value pair for the JSON output.
# Arrays are joined by the caller; quoting is done once, here.
jitem() {
  local k="$1" v="$2"
  v="${v//\\/\\\\}"
  v="${v//\"/\\\"}"
  v="${v//$'\t'/ }"
  v="${v//$'\n'/ }"
  JSON_LINES+=("    \"${k}\": \"${v}\"")
}

# field <label> <command...> : print "label: value", capture stderr as "?".
field() {
  local label="$1"; shift
  local val
  val="$("$@" 2>/dev/null | head -n 1 | tr -s ' ')" || val=""
  printf '  %-28s %s\n' "$label:" "${val:-<unavailable>}"
  jitem "$SECTION.$label" "$val"
}

# readfile <label> <path> : read a sysfs/procfs file, NUL-stripped.
readfile() {
  local label="$1" path="$2" val=""
  [[ -r "$path" ]] && val="$(tr -d '\0' < "$path" 2>/dev/null | head -c 200)"
  printf '  %-28s %s\n' "$label:" "${val:-<unavailable>}"
  jitem "$SECTION.$label" "$val"
}

section() {
  SECTION="$1"
  echo
  echo "== $1"
}

have() { command -v "$1" >/dev/null 2>&1; }

# --- board identity -----------------------------------------------------------
section board
COMPAT="$(tr -d '\0' 2>/dev/null < /proc/device-tree/compatible || true)"
MODEL="$(tr -d '\0' 2>/dev/null < /proc/device-tree/model || true)"
readfile "compatible" /proc/device-tree/compatible
readfile "model" /proc/device-tree/model
readfile "board-version" /sys/firmware/devicetree/base/version
SKU="$(crossystem sku_id 2>/dev/null || true)"
field "chromeos-sku" printf '%s' "$SKU"
field "os-release" sh -c '. /etc/os-release 2>/dev/null && printf "%s %s" "$ID" "$VERSION_ID"'
field "hostname" hostname

on_tarkin=0
if [[ "$COMPAT" == *google,tarkin* ]]; then
  on_tarkin=1
  echo "  --> this IS a google,tarkin board (ASUS Chromebook CM1406)"
else
  echo "  --> this is NOT a google,tarkin board; the dump below is still useful,"
  echo "      but it does not describe the CM1406."
fi
jitem "board.is_tarkin" "$on_tarkin"

# --- CPU / SoC ----------------------------------------------------------------
section cpu
if [[ -r /proc/cpuinfo ]]; then
  cpu_model="$(awk -F: '/^model name|^Hardware|^Processor/{gsub(/^ +/,"",$2); print $2; exit}' /proc/cpuinfo)"
  cpu_cores="$(grep -c '^processor' /proc/cpuinfo)"
  cpu_impl="$(awk -F: '/^CPU implementer/{gsub(/[ \t]/,"",$2); print $2; exit}' /proc/cpuinfo)"
  cpu_part="$(awk -F: '/^CPU part/{gsub(/[ \t]/,"",$2); print $2; exit}' /proc/cpuinfo)"
  cpu_arch="$(uname -m)"
  printf '  %-28s %s\n' "cpu-model:" "${cpu_model:-<unavailable>}"
  printf '  %-28s %s\n' "cpu-cores:" "${cpu_cores:-?}"
  printf '  %-28s %s\n' "cpu-implementer:" "${cpu_impl:-?}"
  printf '  %-28s %s\n' "cpu-part:" "${cpu_part:-?}"
  printf '  %-28s %s\n' "arch:" "$cpu_arch"
  jitem "cpu.model" "$cpu_model"
  jitem "cpu.cores" "$cpu_cores"
  jitem "cpu.implementer" "$cpu_impl"
  jitem "cpu.part" "$cpu_part"
  jitem "cpu.arch" "$cpu_arch"
fi
# ARM MIDR tells MT8189 apart from a mislabelled MT8188/MT8195 board.
if [[ -r /sys/devices/system/cpu/cpu0/regs/identification/midr_el1 ]]; then
  midr="$(tr -d '\n' < /sys/devices/system/cpu/cpu0/regs/identification/midr_el1)"
  printf '  %-28s %s\n' "midr_el1:" "$midr"
  jitem "cpu.midr_el1" "$midr"
fi

# --- RAM ----------------------------------------------------------------------
section ram
if [[ -r /proc/meminfo ]]; then
  memtotal="$(awk '/^MemTotal:/{print $2 " " $3}' /proc/meminfo)"
  printf '  %-28s %s\n' "memtotal:" "${memtotal:-?}"
  jitem "ram.memtotal" "$memtotal"
fi
node_count=0
for n in /sys/devices/system/node/node*; do
  [[ -d "$n" ]] && node_count=$((node_count + 1))
done
printf '  %-28s %s\n' "numa-nodes:" "$node_count"
jitem "ram.numa_nodes" "$node_count"
if have dmidecode && [[ $EUID -eq 0 ]]; then
  # x86-only in practice; kept because it is harmless and read-only.
  field "dmi-memory" sh -c 'dmidecode -t memory 2>/dev/null | grep -m1 "Size:"'
fi

# --- storage (read-only: nothing is mounted or written) ------------------------
section storage
if have lsblk; then
  lsblk_out="$(lsblk -b -o NAME,SIZE,TYPE,RO,MODEL 2>/dev/null | sed -n '1,20p')"
  printf '%s\n' "$lsblk_out" | sed 's/^/  /'
  jitem "storage.lsblk" "$(printf '%s' "$lsblk_out" | tr '\n' '|')"
fi
mmc_hosts=""
for h in /sys/class/mmc_host/*; do
  [[ -e "$h" ]] || continue
  dev="$(basename "$(readlink -f "$h/device" 2>/dev/null)" 2>/dev/null)"
  name="$(tr -d '\0' < "$h/device/name" 2>/dev/null || true)"
  cid="$(tr -d '\0' < "$h/device/cid" 2>/dev/null || true)"
  mmc_hosts="$mmc_hosts $dev($name)"
  printf '  %-28s %s\n' "mmc-host:" "$dev name=${name:-?}"
  [[ -n "$cid" ]] && printf '  %-28s %s\n' "  cid:" "$cid"
done
jitem "storage.mmc_hosts" "$mmc_hosts"
# The internal eMMC of a CM1406 shows up as mmcblk0 (ufs would be different).
readfile "internal-block" /sys/block/mmcblk0/size
readfile "internal-block-ro" /sys/block/mmcblk0/ro
if [[ -r /sys/block/mmcblk0/size ]]; then
  sectors="$(tr -d '\n' < /sys/block/mmcblk0/size)"
  printf '  %-28s %s\n' "internal-size-bytes:" "$(( sectors * 512 ))"
  jitem "storage.internal_bytes" "$(( sectors * 512 ))"
fi
if have cgpt; then
  cgpt_out="$(cgpt show /dev/mmcblk0 2>/dev/null | sed -n '1,25p')"
  [[ -n "$cgpt_out" ]] && { printf '%s\n' "$cgpt_out" | sed 's/^/  /'
    jitem "storage.cgpt" "$(printf '%s' "$cgpt_out" | tr '\n' '|')"; }
fi

# --- GPU ----------------------------------------------------------------------
section gpu
readfile "gpu-node" /sys/class/drm/card0/device/uevent
if [[ -r /sys/class/drm/card0/device/device ]]; then
  gpu_id="$(tr -d '\n' < /sys/class/drm/card0/device/device)"
  gpu_ven="$(tr -d '\n' < /sys/class/drm/card0/device/vendor)"
  printf '  %-28s %s:%s\n' "pci-id:" "$gpu_ven" "$gpu_id"
  jitem "gpu.pci_id" "$gpu_ven:$gpu_id"
fi
for f in /sys/class/misc/mali0/device/*; do
  [[ -e "$f" ]] || continue
  printf '  %-28s %s\n' "mali0:" "$(basename "$f")"
done
render_nodes="$(ls /dev/dri 2>/dev/null | tr '\n' ' ')"
printf '  %-28s %s\n' "dri-nodes:" "${render_nodes:-<none>}"
jitem "gpu.dri_nodes" "$render_nodes"
if have lspci; then
  lspci_out="$(lspci -nn 2>/dev/null | grep -iE 'vga|display|3d' || true)"
  printf '  %-28s %s\n' "lspci:" "${lspci_out:-<none>}"
  jitem "gpu.lspci" "$lspci_out"
fi
# Panfrost/Mali driver binding is readable, never assumed.
readfile "drm-driver" /sys/class/drm/card0/device/driver/module/drivers
if [[ -r /sys/kernel/debug/dri/0/name ]] && [[ $EUID -eq 0 ]]; then
  readfile "drm-name" /sys/kernel/debug/dri/0/name
fi

# --- display ------------------------------------------------------------------
section display
if [[ -d /sys/class/drm ]]; then
  for c in /sys/class/drm/card*-*; do
    [[ -e "$c" ]] || continue
    st="$(cat "$c/status" 2>/dev/null || echo '?')"
    en="$(cat "$c/enabled" 2>/dev/null || echo '?')"
    printf '  %-28s %s (enabled=%s)\n' "$(basename "$c"):" "$st" "$en"
    jitem "display.$(basename "$c")" "$st/enabled=$en"
  done
fi
field "panel-compatible" sh -c 'grep -m1 -o "panel-[a-z0-9-]*" /proc/device-tree/model 2>/dev/null || true'
if [[ -r /sys/class/backlight ]]; then
  echo "  backlight: $(ls /sys/class/backlight 2>/dev/null | tr '\n' ' ')"
fi
readfile "edp-node" /proc/device-tree/soc/edp@1c500000/compatible

# --- touchscreen / trackpad / keyboard ----------------------------------------
section input
if have libinput; then
  field "libinput-devices" sh -c 'libinput list-devices 2>/dev/null | grep -c "^Device:"'
fi
input_names=""
for d in /sys/class/input/input*; do
  [[ -r "$d/name" ]] || continue
  n="$(tr -d '\n' < "$d/name")"
  input_names="$input_names|$n"
done
printf '  %-28s %s\n' "input-names:" "${input_names:-<none>}"
jitem "input.names" "$input_names"
# Binding names are recorded, never assumed: a missing one is a fact, not an error.
if grep -qs "elan" /proc/bus/input/devices 2>/dev/null; then jitem "input.has_elan" 1; fi
if grep -qs "Goodix\|GT" /proc/bus/input/devices 2>/dev/null; then jitem "input.has_goodix" 1; fi
field "usb-input-summary" sh -c 'lsusb 2>/dev/null | wc -l'

# --- network ------------------------------------------------------------------
section network
for n in /sys/class/net/*; do
  [[ -e "$n" ]] || continue
  iface="$(basename "$n")"
  [[ "$iface" == "lo" ]] && continue
  drv="$(basename "$(readlink -f "$n/device/driver" 2>/dev/null)" 2>/dev/null)"
  mac="$(tr -d '\n' < "$n/address" 2>/dev/null || true)"
  printf '  %-28s %s driver=%s mac=%s\n' "iface:" "$iface" "${drv:-?}" "${mac:-?}"
  jitem "network.$iface" "driver=${drv:-?}"
done
if have iw; then
  iw_out="$(iw dev 2>/dev/null | sed -n '1,12p')"
  [[ -n "$iw_out" ]] && printf '%s\n' "$iw_out" | sed 's/^/  /'
fi
if have rfkill; then
  rf_out="$(rfkill list 2>/dev/null | sed -n '1,12p')"
  printf '%s\n' "${rf_out:-<no rfkill>}" | sed 's/^/  /'
  jitem "network.rfkill" "$(printf '%s' "$rf_out" | tr '\n' '|')"
fi
field "bluetooth-hci" sh -c 'ls /sys/class/bluetooth 2>/dev/null | tr "\n" " "'

# --- audio --------------------------------------------------------------------
section audio
if have aplay; then
  aplay_out="$(aplay -l 2>/dev/null | sed -n '1,12p')"
  printf '%s\n' "${aplay_out:-<aplay: no card>}" | sed 's/^/  /'
  jitem "audio.aplay" "$(printf '%s' "$aplay_out" | tr '\n' '|')"
fi
if have amixer; then
  field "amixer-controls" sh -c 'amixer -c 0 scontrols 2>/dev/null | head -5'
fi
readfile "audio-compatible" /proc/device-tree/soc/audio-controller@11210000/compatible

# --- battery / power ----------------------------------------------------------
section battery
for b in /sys/class/power_supply/*; do
  [[ -e "$b" ]] || continue
  t="$(cat "$b/type" 2>/dev/null || echo '?')"
  printf '  %-28s type=%s\n' "$(basename "$b"):" "$t"
  for f in status capacity voltage_now current_now; do
    [[ -r "$b/$f" ]] && printf '    %-26s %s\n' "$f:" "$(cat "$b/$f" 2>/dev/null)"
  done
  jitem "battery.$(basename "$b").type" "$t"
done
readfile "charger-compatible" /proc/device-tree/charger/compatible

# --- kernel / boot architecture ------------------------------------------------
section kernel
field "uname-r" uname -r
field "uname-a" uname -a
field "cmdline" cat /proc/cmdline
readfile "dt-compatible" /proc/device-tree/compatible
if have crossystem; then
  cs_out="$(crossystem 2>/dev/null | grep -E '^(fwid|ro_fwid|mainfw_type|mainfw_act|devsw_boot|dev_boot_signed_only|dev_boot_usb|dev_boot_legacy|tpm_fwver|recovery_reason) ' | tr '\n' '|')"
  [[ -n "$cs_out" ]] && { printf '  %-28s %s\n' "crossystem:" "${cs_out//|/ }"
    jitem "kernel.crossystem" "$cs_out"; }
fi
EFI_DIR="/sys/firmware/efi/efivars"
if [[ -d "$EFI_DIR" ]]; then
  echo "  EFI variables present: $(ls "$EFI_DIR" 2>/dev/null | wc -l) entries"
  jitem "kernel.efivars" 1
else
  echo "  EFI variables: absent (ChromeCore boot path, not UEFI)"
  jitem "kernel.efivars" 0
fi
if [[ -r /proc/config.gz ]]; then
  echo "  kernel config: /proc/config.gz available"
  jitem "kernel.config_gz" 1
fi
loaded="$(ls /sys/module 2>/dev/null | tr '\n' ' ')"
jitem "kernel.modules" "$loaded"

# --- output -------------------------------------------------------------------
echo
echo "== done ($STAMP)"
if (( fail_count )); then
  echo "   $fail_count item(s) could not be read; they are marked <unavailable>."
fi

if [[ -n "$JSON_OUT" ]]; then
  # One flat object; every value is already escaped by jitem.
  {
    echo "{"
    echo "  \"schema\": \"tarkin-inventory/1\","
    echo "  \"timestamp_utc\": \"$STAMP\","
    printf '%s\n' "${JSON_LINES[@]}" | awk 'BEGIN{first=1} {if(!first) printf ",\n"; printf "%s", $0; first=0} END{printf "\n"}'
    echo "}"
  } > "$JSON_OUT"
  echo "   JSON written to $JSON_OUT"
  if have python3; then
    python3 -c 'import json,sys; json.load(open(sys.argv[1])); print("   JSON parses as valid JSON")' "$JSON_OUT" \
      || echo "   WARNING: $JSON_OUT is not valid JSON (this is a bug in the script)"
  fi
fi

(( on_tarkin )) && exit 0 || exit 3
