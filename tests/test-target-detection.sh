#!/bin/bash
# Regression coverage for ChromeOS sysfs block-device detection and USB choice.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib-fake-sysfs.sh
. "$ROOT/tests/lib-fake-sysfs.sh"
# shellcheck source=../scripts/lib-target.sh
. "$ROOT/scripts/lib-target.sh"
# shellcheck source=../scripts/lib-usb-select.sh
. "$ROOT/scripts/lib-usb-select.sh"
# shellcheck source=../scripts/lib-choose-usb.sh
. "$ROOT/scripts/lib-choose-usb.sh"

pass=0 fail=0
ok() { printf '  %-55s ok\n' "$1"; pass=$((pass+1)); }
bad() { printf '  %-55s FAILED: %s\n' "$1" "$2"; fail=$((fail+1)); }

FX="$TMP/sysfs"
fake_sysfs_init "$FX"
FAKE_SYSFS_MI=0
FAKE_SYSFS_MID=400
fake_sysfs_add_disk "$FX" mmcblk0 32000000000 mmc 'eMMC 5.1'
fake_sysfs_add_disk "$FX" sda 8000000000 usb 'SanDisk Ultra'
fake_sysfs_add_disk "$FX" loop0 67108864 loop
fake_sysfs_add_disk "$FX" zram0 1073741824 zram
export TARKIN_SYS="$FX/sys" TARKIN_PROC="$FX/proc" ROOTDEV="$TMP/no-rootdev"

printf '%s\n' '== USB target detection: real major:minor sysfs values and virtual block devices'
if [[ "$(cat "$TARKIN_SYS/block/sda/dev")" == *:* && "$(cat "$TARKIN_SYS/block/sda/sda1/dev")" == *:* ]]; then
  ok 'fixtures use Linux MAJOR:MINOR dev attributes'
else bad 'fixtures use Linux MAJOR:MINOR dev attributes' 'expected major:minor'; fi
if [[ "$(tarkin_normalize_devnum '179:0')" == '179:0' && "$(tarkin_normalize_devnum '254:1')" == '254:1' && "$(tarkin_normalize_devnum '7:1')" == '7:1' && "$(tarkin_normalize_devnum '0008:0016')" == '8:16' ]] \
  && ! tarkin_normalize_devnum '179:0x' >/dev/null 2>&1 && ! tarkin_normalize_devnum '179 0' >/dev/null 2>&1; then
  ok 'major:minor is validated and canonicalized without arithmetic'
else bad 'major:minor is validated and canonicalized without arithmetic' 'normalization or rejection failed'; fi
if [[ "$(tarkin_disk_iface /dev/loop0)" == virtual && "$(tarkin_disk_iface /dev/zram0)" == virtual ]]; then
  ok 'loop0 and zram0 are explicitly classified as virtual'
else bad 'loop0 and zram0 are explicitly classified as virtual' 'virtual classification failed'; fi

cands="$(tarkin_usb_candidates 2>"$TMP/candidates.err")"
if [[ "$cands" == /dev/sda && ! -s "$TMP/candidates.err" ]]; then
  ok 'only the actual USB disk is offered; no loop/zram arithmetic errors'
else bad 'only the actual USB disk is offered; no loop/zram arithmetic errors' "candidates=$cands stderr=$(cat "$TMP/candidates.err")"; fi
compat_disks="$(bash -c '. "$1/scripts/lib-chromeos.sh"; tarkin_usb_disks' _ "$ROOT" 2>"$TMP/compat.err")"
if [[ "$compat_disks" == /dev/sda && ! -s "$TMP/compat.err" ]]; then
  ok 'legacy maintenance API delegates to the shared USB candidate detector'
else bad 'legacy maintenance API delegates to the shared USB candidate detector' "disks=$compat_disks stderr=$(cat "$TMP/compat.err")"; fi
if ! tarkin_usb_is_candidate /dev/mmcblk0 && [[ "$(tarkin_usb_refusal /dev/mmcblk0)" == *internal* ]]; then
  ok 'mmcblk0 eMMC is refused by name and MMC transport'
else bad 'mmcblk0 eMMC is refused by name and MMC transport' 'eMMC was accepted'; fi

row="$(tarkin_usb_row /dev/sda)"
IFS=$'\t' read -r dev bytes bus model candidate refusal <<<"$row"
if [[ "$dev" == /dev/sda && "$bytes" == 8000000000 && "$bus" == usb && "$model" == 'SanDisk Ultra' && "$candidate" == 1 ]]; then
  ok 'USB listing returns the sysfs size and model in the expected fields'
else bad 'USB listing returns the sysfs size and model in the expected fields' "$row"; fi

# A missing device/name is normal; it must produce no shell redirection error.
rm -rf "$TARKIN_SYS/block/sda/device"
model_out="$(tarkin_disk_model /dev/sda 2>"$TMP/model.err")"
if [[ "$model_out" == unknown && ! -s "$TMP/model.err" ]] && tarkin_usb_is_candidate /dev/sda; then
  ok 'optional model/name attributes may be absent without noise'
else bad 'optional model/name attributes may be absent without noise' "model=$model_out stderr=$(cat "$TMP/model.err")"; fi

# mountinfo and sysfs carry the same colon-form device ID.
part_id="$(cat "$TARKIN_SYS/block/sda/sda1/dev")"
fake_sysfs_mount "$FX" "$part_id" /media/USB
if [[ "$(tarkin_disk_has_mounts /dev/sda)" == /media/USB ]] && [[ "$(tarkin_usb_mounts /dev/sda)" == /media/USB ]]; then
  ok 'mounted USB partition matches mountinfo major:minor and is reported'
else bad 'mounted USB partition matches mountinfo major:minor and is reported' 'mount was not matched'; fi
: > "$TARKIN_PROC/1/mountinfo"

# A malformed sysfs number is not an arithmetic expression and cannot become
# a candidate; it is rejected before any target can be confirmed.
printf '179:0:garbage\n' > "$TARKIN_SYS/block/sda/dev"
if ! tarkin_usb_is_candidate /dev/sda; then
  ok 'malformed sysfs dev value is rejected rather than evaluated'
else bad 'malformed sysfs dev value is rejected rather than evaluated' 'malformed number accepted'; fi
# Restore the proper ID for remaining cases.
printf '8:16\n' > "$TARKIN_SYS/block/sda/dev"

# Disconnection removes the backing sysfs object; a stale discovery must not
# survive a dangling /sys/block symlink.
usb_link="$(readlink "$TARKIN_SYS/block/sda")"
rm -rf "$TARKIN_SYS/devices/${usb_link#../devices/}"
if [[ -z "$(tarkin_usb_candidates)" ]]; then
  ok 'disconnected USB device disappears from candidates'
else bad 'disconnected USB device disappears from candidates' "$(tarkin_usb_candidates)"; fi

# Restore a stick and add a second one: selection must stop as ambiguous before
# a path is emitted, even in a non-interactive shell.
fake_sysfs_add_disk "$FX" sda 8000000000 usb 'SanDisk Ultra'
fake_sysfs_add_disk "$FX" sdb 16000000000 usb 'Kingston DataTraveler'
if [[ "$(tarkin_usb_candidates | wc -l)" -eq 2 ]]; then
  ok 'multiple independent USB disks remain visible as separate candidates'
else bad 'multiple independent USB disks remain visible as separate candidates' "$(tarkin_usb_candidates)"; fi
if out="$(HAVE_TTY=0 bash -c '. "$1/scripts/lib-target.sh"; . "$1/scripts/lib-usb-select.sh"; . "$1/scripts/lib-choose-usb.sh"; ask_for_device' _ "$ROOT" 2>&1)"; then
  bad 'ambiguous USB choice aborts without selecting a disk' "unexpected output: $out"
else
  if grep -q 'does not guess' <<<"$out" && grep -q /dev/sda <<<"$out" && grep -q /dev/sdb <<<"$out"; then
    ok 'ambiguous USB choice names both disks and stops without selection'
  else bad 'ambiguous USB choice names both disks and stops without selection' "$out"; fi
fi

# The exact rootdev argv is contractual: call the command with two args, not a
# malformed combined token, then preserve its device path.
cat > "$TMP/rootdev" <<'ROOTDEV'
#!/bin/bash
printf '<%s>\n' "$*" >> "$ROOTDEV_LOG"
[[ "$#" -eq 2 && "$1" == -s && "$2" == -d ]] || exit 64
printf '/dev/mmcblk0\n'
ROOTDEV
chmod +x "$TMP/rootdev"
ROOTDEV_LOG="$TMP/rootdev.args" ROOTDEV="$TMP/rootdev" bash -c '. "$1/scripts/lib-target.sh"; . "$1/scripts/lib-usb-select.sh"; tarkin_root_disk' _ "$ROOT" > "$TMP/root.out"
if [[ "$(cat "$TMP/root.out")" == /dev/mmcblk0 && "$(cat "$TMP/rootdev.args")" == '<-s -d>' ]]; then
  ok 'rootdev receives the real separate -s and -d arguments'
else bad 'rootdev receives the real separate -s and -d arguments' "out=$(cat "$TMP/root.out") args=$(cat "$TMP/rootdev.args")"; fi

# Capture the actual sysfs path passed to readlink; classification must inspect
# /sys/class/block/<whole-disk>, not a guessed /device/name path.
mkdir -p "$TMP/bin"
READLINK_REAL="$(command -v readlink)"
cat > "$TMP/bin/readlink" <<'READLINK'
#!/bin/bash
printf '<%s>\n' "$*" >> "$READLINK_LOG"
exec "$READLINK_REAL" "$@"
READLINK
chmod +x "$TMP/bin/readlink"
PATH="$TMP/bin:$PATH" READLINK_LOG="$TMP/readlink.args" READLINK_REAL="$READLINK_REAL" \
  TARKIN_SYS="$TARKIN_SYS" bash -c '. "$1/scripts/lib-target.sh"; tarkin_disk_iface /dev/sda' _ "$ROOT" > "$TMP/iface.out"
if [[ "$(cat "$TMP/iface.out")" == usb ]] && grep -Fq "<-f $TARKIN_SYS/class/block/sda>" "$TMP/readlink.args"; then
  ok 'readlink receives the exact sysfs block-class path'
else bad 'readlink receives the exact sysfs block-class path' "iface=$(cat "$TMP/iface.out") args=$(cat "$TMP/readlink.args")"; fi

printf '\n== target detection result: %d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
