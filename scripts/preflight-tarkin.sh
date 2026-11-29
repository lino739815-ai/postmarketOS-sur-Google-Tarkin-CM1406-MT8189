#!/bin/bash
# preflight-tarkin.sh - read-only check that this machine and this stick can be used.
# Run in ChromeOS (Developer Mode):   sudo bash scripts/preflight-tarkin.sh [/dev/sdX]
# It changes nothing. Exit code 0 = ready to install.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-chromeos.sh
. "$HERE/lib-chromeos.sh"

case "${1:-}" in
  -h|--help) sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac
DEV="${1:-}"
FAIL=0
WARN=0
ok()   { printf '  [ok]   %s\n' "$*"; }
bad()  { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }
warn() { printf '  [warn] %s\n' "$*"; WARN=$((WARN + 1)); }

echo "== Tarkin preflight (read-only) =="
echo
echo "-- This machine"
compat="$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null || true)"
if [[ "$compat" == *google,tarkin* ]]; then
  ok "board is google,tarkin (ASUS Chromebook CM1406, MT8189)"
else
  warn "board is not google,tarkin (compatible: ${compat:-unreadable}); install with FORCE_BOARD=1 only if you know it is a CM1406"
fi
echo "  kernel: $(uname -r)"
echo "  model : $(tr -d '\0' < /proc/device-tree/model 2>/dev/null || echo '?')"

if command -v crossystem >/dev/null 2>&1; then
  cros_dev="$(crossystem devsw_boot 2>/dev/null || echo '?')"
  signed="$(crossystem dev_boot_signed_only 2>/dev/null || echo '?')"
  if [[ "$cros_dev" == 1 ]]; then ok "Developer Mode is on"; else bad "Developer Mode is off (devsw_boot=$cros_dev): enable it first"; fi
  for f in dev_boot_external dev_boot_usb; do
    v="$(crossystem "$f" 2>/dev/null || true)"
    [[ -n "$v" ]] && echo "  $f = $v"
  done
  echo "  dev_boot_signed_only = $signed (0 is required for a developer-signed kernel)"
  if [[ "$signed" == 1 ]]; then warn "dev_boot_signed_only=1; the installer sets it to 0"; fi
else
  bad "crossystem not found: run this on the Chromebook, not in a container"
fi

echo
echo "-- Tools the installer needs"
for c in cgpt futility rootdev blockdev mkfs.ext4 bsdtar curl sha256sum blkid dd findmnt mountpoint chroot unshare od awk; do
  if command -v "$c" >/dev/null 2>&1; then ok "$c"; else bad "$c is missing"; fi
done
for f in /usr/share/vboot/devkeys/kernel.keyblock /usr/share/vboot/devkeys/kernel_data_key.vbprivk; do
  if [[ -f "$f" ]]; then ok "$f"; else bad "$f is missing (ChromeOS developer keys)"; fi
done

echo
echo "-- Storage and kernel files"
avail_kb="$(df -Pk /var/tmp | awk 'NR==2 {print $4}')"
if (( avail_kb >= 600 * 1024 )); then ok "/var/tmp has $((avail_kb / 1024)) MiB free"; else warn "/var/tmp has only $((avail_kb / 1024)) MiB free (600 MiB recommended)"; fi
if [[ -d "/lib/modules/$(uname -r)" ]]; then ok "kernel modules for $(uname -r) present"; else bad "no /lib/modules/$(uname -r): the installer copies them to the stick"; fi
[[ -d /lib/firmware ]] && ok "/lib/firmware present" || warn "/lib/firmware missing: Wi-Fi and Bluetooth firmware will be missing"

echo
echo "-- USB drives"
mapfile -t disks < <(tarkin_usb_disks)
if (( ${#disks[@]} == 0 )); then
  bad "no USB drive detected (replug the stick, try another port)"
else
  for d in "${disks[@]}"; do
    printf '  %s  %s  %s\n' "$d" "$(blockdev --getsize64 "$d" 2>/dev/null | awk '{printf "%.1f GiB", $1/1073741824}')" "$(cat "/sys/block/$(basename "$d")/device/model" 2>/dev/null || echo '?')"
    if why="$(tarkin_is_safe_usb_disk "$d")"; then ok "$d is safe to use"; else bad "$d: $why"; fi
  done
fi

if [[ -n "$DEV" ]]; then
  echo
  echo "-- Target $DEV"
  if [[ -b "$DEV" ]]; then
    if why="$(tarkin_is_safe_usb_disk "$DEV")"; then ok "$DEV is safe to use"; else bad "$DEV: $why"; fi
    blockers="$(tarkin_stick_blockers "$DEV")"
    if [[ -z "$blockers" ]]; then ok "$DEV is not in use"; else
      warn "$DEV is in use:"; printf '%s\n' "$blockers" | cut -f2- | sed 's/^/         - /'
    fi
  else
    bad "$DEV is not a block device"
  fi
fi

echo
echo "-- Internet"
for u in https://dl-cdn.alpinelinux.org/alpine/ https://mirror.postmarketos.org/postmarketos/; do
  if curl -sSI --connect-timeout 10 --max-time 20 "$u" >/dev/null 2>&1; then ok "$u reachable"; else bad "$u not reachable"; fi
done

echo
if (( FAIL == 0 )); then
  echo "== Ready: $WARN warning(s), 0 failures. Install with:  sudo bash install.sh"
  exit 0
fi
echo "== $FAIL problem(s) to fix before installing ($WARN warning(s))."
exit 1
