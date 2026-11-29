#!/bin/bash
# kernel-select.sh - put an EXPERIMENTAL kernel on a slot of a Tarkin stick, and
# take it back off, without ever endangering the ChromeOS kernel in slot 1.
#
#   sudo bash scripts/kernel-select.sh --status
#   sudo bash scripts/kernel-select.sh --install image.fit [--cmdline FILE]
#   sudo bash scripts/kernel-select.sh --arm        # slot 3 gets P15/T1, slot 1 P10
#   sudo bash scripts/kernel-select.sh --restore    # slot 3 -> P4, slot 1 -> P15
#   sudo bash scripts/kernel-select.sh --park       # slot 3 -> P4 (keep it, stop trying)
#   sudo bash scripts/kernel-select.sh --remove     # delete slot 3, restore priorities
#   sudo bash scripts/kernel-select.sh --log        # pstore of the last experimental boot
#
# How the fallback works (details in docs/BOOT-SELECTION.md):
#   * slot 3 is a ChromeOS "kernel" partition, same type GUID as slot 1;
#   * --arm gives it priority 15 and ONE try, and drops slot 1 to priority 10;
#   * vboot spends the try, never marks slot 3 successful, and the next boot
#     falls back to slot 1 on its own. On a stick, depthcharge picks the highest
#     priority kernel partition, which is why slot 1 is lowered instead of
#     relying on slot 3 being "worse".
#
# What this never does: write to slot 1 or 2, touch the firmware, or write to any
# non-USB disk. Every one of those is refused by tarkin_is_safe_usb_disk and by
# an explicit check.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$HERE")"
# shellcheck source=lib-chromeos.sh
. "$HERE/lib-chromeos.sh"
# shellcheck source=lib-tarkin.sh
. "$HERE/lib-tarkin.sh"
# shellcheck source=../kernel/mainline/lib-mainline.sh
. "$REPO_ROOT/kernel/mainline/lib-mainline.sh"

MODE=""
DEV=""
FIT=""
CMDLINE_FILE=""
YES=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --status|--install|--arm|--restore|--park|--remove|--log) MODE="${1#--}"; shift ;;
    --device|-d) DEV="${2:?--device needs a disk}"; shift 2 ;;
    --cmdline) CMDLINE_FILE="${2:?--cmdline needs a file}"; shift 2 ;;
    -y|--yes) YES=1; shift ;;
    -h|--help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) FIT="$1"; shift ;;
  esac
done
[[ -n "$MODE" ]] || { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run this with sudo (it writes a GPT and a kernel partition)."

# --log works on the stick itself, without a device: handle it before the rest.
if [[ "$MODE" == log ]]; then
  if [[ -d /sys/fs/pstore ]]; then
    n=0
    for f in /sys/fs/pstore/*; do
      [[ -f "$f" ]] || continue
      n=$((n + 1))
      say "--- $(basename "$f")"
      cat "$f"
    done
    (( n )) || { info "nothing in /sys/fs/pstore: the last kernel did not panic, or"; info "ramoops was not claimed (check CONFIG_PSTORE_RAM in the experimental build)."; }
  else
    warn "/sys/fs/pstore is missing: mount it, or the kernel has no PSTORE_RAM."
    warn "  mount -t pstore pstore /sys/fs/pstore"
  fi
  exit 0
fi

# --- find the stick ---------------------------------------------------------
if [[ -z "$DEV" ]]; then
  for d in $(tarkin_usb_disks); do
    if tarkin_is_tarkin_stick "$d"; then DEV="$d"; break; fi
  done
fi
[[ -n "$DEV" ]] || die "No Tarkin stick found. Plug it in, or pass --device /dev/sdX."
[[ -b "$DEV" ]] || die "$DEV is not a block device."
why="$(tarkin_is_safe_usb_disk "$DEV" 2>&1)" || die "Refusing $DEV: $why"
tarkin_is_tarkin_stick "$DEV" || die "$DEV does not look like a Tarkin stick (kernel type + PMOS label)."
p3="$(tarkin_ml_slot_device "$DEV")"

slot3_type() { cgpt show -i "$TARKIN_ML_SLOT" -t "$DEV" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true; }
slot_field() { # slot_field <index> <field: -P|-T|-S|-l|-t>
  cgpt show -i "$1" "$2" "$DEV" 2>/dev/null || true
}

show_status() {
  say "Kernel partitions of $DEV"
  printf '   %-4s %-10s %-9s %-6s %-4s %-4s %s\n' "idx" "type" "label" "size" "prio" "try" "ok"
  local i t l sz p tr ok
  for i in 1 2 "$TARKIN_ML_SLOT"; do
    [[ "$i" == 2 ]] && continue
    t="$(cgpt show -i "$i" -t "$DEV" 2>/dev/null || true)"
    [[ -n "$t" ]] || continue
    l="$(cgpt show -i "$i" -l "$DEV" 2>/dev/null || true)"
    sz="$(cgpt show -i "$i" -s "$DEV" 2>/dev/null || true)"
    p="$(cgpt show -i "$i" -P "$DEV" 2>/dev/null || true)"
    tr="$(cgpt show -i "$i" -T "$DEV" 2>/dev/null || true)"
    ok="$(cgpt show -i "$i" -S "$DEV" 2>/dev/null || true)"
    printf '   %-4s %-10s %-9s %-6s %-4s %-4s %s\n' "$i" \
      "$([[ "$t" == *kernel* ]] && echo kernel || echo other)" "$l" "${sz:-?}" "${p:-0}" "${tr:-0}" "${ok:-0}"
  done
  if [[ -b "$p3" ]]; then
    info "slot 3: $(tarkin_human $(( $(cat "/sys/class/block/$(basename "$p3")/size" 2>/dev/null || echo 0) * 512 )))"
    if command -v futility >/dev/null 2>&1; then
      if futility vbutil_kernel --verify "$p3" >/dev/null 2>&1; then
        info "slot 3 signature: verifies"
      else
        info "slot 3 signature: DOES NOT VERIFY (it will not boot)"
      fi
    else
      info "slot 3 signature: cannot check (futility missing)"
    fi
  else
    info "slot 3: not present (install it with: install.sh --kernel-slot)"
  fi
  local p1p p3p
  p1p="$(slot_field 1 -P)"; p3p="$(slot_field "$TARKIN_ML_SLOT" -P)"
  # cgpt prints nothing for a missing partition; an empty string would make -gt
  # fail as an expression and be silently swallowed by the old 2>/dev/null.
  p1p="${p1p//[^0-9]/}"; p3p="${p3p//[^0-9]/}"
  echo
  if (( ${p3p:-0} > ${p1p:-0} )); then
    info "state: the experimental kernel is ARMED (it is tried at the next boot)"
  elif [[ -b "$p3" ]]; then
    info "state: parked (the ChromeOS kernel boots; slot 3 is kept but not tried)"
  else
    info "state: stable only (no experimental kernel on this stick)"
  fi
}

do_install() {
  [[ -n "$FIT" ]] || die "--install needs the .fit file (see kernel/mainline/scripts/package-fit.sh)"
  [[ -f "$FIT" ]] || die "no such file: $FIT"
  command -v futility >/dev/null 2>&1 || die "futility is missing (ChromeOS dev shell provides it)."
  futility vbutil_kernel --verify "$FIT" >/dev/null 2>&1 \
    || die "$FIT does not verify: sign it with the developer keys first (docs/BOOT-SELECTION.md §3)."
  if [[ -b "$p3" ]]; then
    [[ "$(slot3_type)" == "$KERNEL_TYPE_GUID" ]] \
      || die "slot 3 exists but is not a kernel partition (type $(slot3_type)). Refusing to overwrite it."
    info "slot 3 already present, overwriting its contents only"
  else
    say "Creating slot $TARKIN_ML_SLOT (${TARKIN_ML_SLOT_LABEL}, 64 MiB) at the end of $DEV"
    local total end
    total="$(blockdev --getsz "$DEV")"
    end="$total"
    # Keep 2 MiB for the backup GPT, and 1 MiB of slack.
    (( end - TARKIN_ML_SLOT_SECTORS - 2048 > 0 )) || die "the stick has no room for a 64 MiB slot."
    cgpt add -i "$TARKIN_ML_SLOT" -t kernel -b $((end - TARKIN_ML_SLOT_SECTORS - 2048)) \
      -s "$TARKIN_ML_SLOT_SECTORS" -l "$TARKIN_ML_SLOT_LABEL" \
      -S 1 -T "$TARKIN_ML_TRIES" -P "$TARKIN_ML_PRIO_PARKED" "$DEV" \
      || die "cgpt could not add slot 3."
    sleep 1
    [[ -b "$p3" ]] || die "the partition node $p3 did not appear; unplug/replug the stick and retry."
  fi
  say "Writing the FIT to $p3"
  dd if="$FIT" of="$p3" bs=1M conv=fsync status=progress
  sync
  # Read back and compare: a truncated write is the classic way to end up with a
  # stick that "must be broken" when it is only half written.
  local size
  size="$(stat -c %s "$FIT")"
  dd if="$p3" of="/tmp/tarkin-readback.$$" bs=1M count=$(( (size + 1048575) / 1048576 )) status=none
  head -c "$size" "/tmp/tarkin-readback.$$" > "/tmp/tarkin-readback.trim.$$"
  cmp -s "/tmp/tarkin-readback.trim.$$" "$FIT" || die "read-back differs: try another USB port or stick."
  rm -f "/tmp/tarkin-readback.$$" "/tmp/tarkin-readback.trim.$$"
  futility vbutil_kernel --verify "$p3" >/dev/null || die "the FIT on $p3 does not verify."
  info "written, read back and verified"
  # The command line: the FIT's own config is replaced by a file next to it when
  # one is given, because the root UUID is only known here.
  if [[ -n "$CMDLINE_FILE" ]]; then
    [[ -f "$CMDLINE_FILE" ]] || die "no such cmdline file: $CMDLINE_FILE"
    local rootuuid
    rootuuid="$(cgpt show -i 2 -u "$DEV" | tr '[:upper:]' '[:lower:]')"
    sed "s|%ROOTUUID%|$rootuuid|g" "$CMDLINE_FILE" > "/tmp/tarkin-cmdline.$$"
    grep -q 'root=PARTUUID=' "/tmp/tarkin-cmdline.$$" || warn "the command line has no root=PARTUUID= (the kernel will not find its root)"
    cp "/tmp/tarkin-cmdline.$$" "$(dirname "$FIT")/$(basename "$FIT" .fit).cmdline.resolved"
    info "resolved command line: $(dirname "$FIT")/$(basename "$FIT" .fit).cmdline.resolved"
    rm -f "/tmp/tarkin-cmdline.$$"
  fi
  echo
  echo "The slot is installed but NOT armed. To try it once:"
  echo "  sudo bash scripts/kernel-select.sh --device $DEV --arm"
}

do_arm() {
  [[ -b "$p3" ]] || die "slot 3 does not exist: install a kernel first."
  slot_field "$TARKIN_ML_SLOT" -t | grep -qi "$KERNEL_TYPE_GUID" \
    || die "slot 3 is not a kernel partition."
  command -v futility >/dev/null 2>&1 && {
    futility vbutil_kernel --verify "$p3" >/dev/null 2>&1 \
      || die "the kernel on $p3 does not verify: it would fail and waste the boot."
  }
  say "Arming slot $TARKIN_ML_SLOT for ONE boot"
  cgpt add -i "$TARKIN_ML_SLOT" -S 1 -T "$TARKIN_ML_TRIES" -P "$TARKIN_ML_PRIO_ARMED" "$DEV"
  cgpt add -i 1 -S 1 -T 1 -P "$TARKIN_ML_PRIO_STABLE_DURING_TEST" "$DEV"
  sync
  show_status
  echo
  echo "Now: unplug, power off, power on, Ctrl+U."
  echo "If it boots:      sudo bash scripts/kernel-select.sh --device $DEV --restore"
  echo "If it does not:   wait for the fallback (2 boots), then --status and --log"
}

do_restore() {
  [[ -b "$p3" ]] || { info "no slot 3: nothing to restore."; return 0; }
  say "Handing the boot back to the ChromeOS kernel"
  cgpt add -i 1 -S 1 -T 1 -P 15 "$DEV"
  cgpt add -i "$TARKIN_ML_SLOT" -S 1 -T "$TARKIN_ML_TRIES" -P "$TARKIN_ML_PRIO_PARKED" "$DEV"
  sync
  show_status
}

do_park() {
  [[ -b "$p3" ]] || die "no slot 3."
  say "Parking slot $TARKIN_ML_SLOT (kept, never tried)"
  cgpt add -i "$TARKIN_ML_SLOT" -S 1 -T "$TARKIN_ML_TRIES" -P "$TARKIN_ML_PRIO_PARKED" "$DEV"
  sync
  show_status
}

do_remove() {
  [[ -b "$p3" ]] || { info "no slot 3: nothing to remove."; return 0; }
  # Removing a partition deletes it from the GPT; the data on p2 is untouched and
  # the space simply returns to the free pool (it is not given back to p2, which
  # would need a resize).
  if (( ! YES )); then
    printf 'Delete slot %s and restore slot 1 to priority 15? [y/N] ' "$TARKIN_ML_SLOT"
    read -r a
    [[ "$a" == y || "$a" == Y ]] || { info "aborted."; return 0; }
  fi
  say "Removing slot $TARKIN_ML_SLOT"
  cgpt add -i 1 -S 1 -T 1 -P 15 "$DEV"
  cgpt remove -i "$TARKIN_ML_SLOT" "$DEV"
  sync
  info "the 64 MiB are now free space at the end of the stick (p2 was not resized)"
  show_status
}

case "$MODE" in
  status)  show_status ;;
  install) do_install ;;
  arm)     do_arm ;;
  restore) do_restore ;;
  park)    do_park ;;
  remove)  do_remove ;;
esac
