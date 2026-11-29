#!/bin/bash
# set-cmdline.sh - rewrite the kernel command line of a Tarkin stick, from ChromeOS.
# Usage: sudo bash scripts/set-cmdline.sh [/dev/sdX] [--show] [--add "opt"] [--reset]
#
# The kernel on partition 1 is unpacked, the command line is edited, and the
# kernel is re-signed with the developer keys (flags 0, as required on the CM1406).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-chromeos.sh
. "$HERE/lib-chromeos.sh"

DEFAULT_CMDLINE='console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo irqchip.gicv3_pseudo_nmi=1'
KB=/usr/share/vboot/devkeys/kernel.keyblock
SK=/usr/share/vboot/devkeys/kernel_data_key.vbprivk
die() { echo "[-] $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root."

DEV=""
ADD=()
SHOW=0
RESET=0
SET=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --show) SHOW=1; shift ;;
    --reset) RESET=1; shift ;;
    --add) ADD+=("${2:?missing value for --add}"); shift 2 ;;
    --set) SET="${2:?missing value for --set}"; shift 2 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *) DEV="$1"; shift ;;
  esac
done

if [[ -z "$DEV" ]]; then
  for d in $(tarkin_usb_disks); do
    if tarkin_is_tarkin_stick "$d"; then DEV="$d"; break; fi
  done
fi
[[ -n "$DEV" ]] || die "No Tarkin stick found (pass the device, e.g. /dev/sda)."
[[ -b "$DEV" ]] || die "$DEV is not a block device."
why="$(tarkin_is_safe_usb_disk "$DEV" 2>&1)" || die "Refusing $DEV: $why"
part1="$(tarkin_part "$DEV" 1)"
[[ -b "$part1" ]] || die "$part1 does not exist."

blockers="$(tarkin_stick_blockers "$DEV")"
[[ -z "$blockers" ]] || die "$DEV is in use: $(printf '%s' "$blockers" | cut -f2- | tr '\n' ';')"

tmp="$(mktemp -d /var/tmp/tarkin-cmdline.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
dd if="$part1" of="$tmp/blob.bin" bs=1M status=none

current="$(futility vbutil_kernel --verify "$tmp/blob.bin" --verbose 2>/dev/null \
  | awk '/Kernel command line/ {getline; sub(/^[ \t]+/, ""); print; exit}')"
if (( SHOW )) || { [[ -z "$SET" ]] && (( ${#ADD[@]} == 0 )) && (( ! RESET )); }; then
  echo "Current command line on $part1:"
  printf '  %s\n' "${current:-(empty)}"
  (( SHOW )) && exit 0
  [[ -z "$SET" && ${#ADD[@]} -eq 0 && $RESET -eq 0 ]] && { echo; echo "Nothing to change. Use --add \"opt\", --set \"full line\" or --reset."; exit 0; }
fi

if (( RESET )); then
  new="$DEFAULT_CMDLINE"
elif [[ -n "$SET" ]]; then
  new="$SET"
else
  new="$current"
  for opt in "${ADD[@]}"; do
    case " $new " in
      *" $opt "*) echo "[i] '$opt' is already there." ;;
      *) new="${new:+$new }$opt" ;;
    esac
  done
fi
echo "New command line:"
printf '  %s\n' "$new"

printf '%s\n' "$new" > "$tmp/cmdline"
futility vbutil_kernel --repack "$tmp/kernel.bin" --oldblob "$tmp/blob.bin" \
  --keyblock "$KB" --signprivate "$SK" --config "$tmp/cmdline" --flags 0
futility vbutil_kernel --verify "$tmp/kernel.bin" >/dev/null || die "The re-signed kernel does not verify."
dd if="$tmp/kernel.bin" of="$part1" bs=1M conv=fsync status=none
sync
cgpt add -i 1 -S 1 -T 1 -P 15 "$DEV"
echo "== Written and verified. Reboot with Ctrl+U."
