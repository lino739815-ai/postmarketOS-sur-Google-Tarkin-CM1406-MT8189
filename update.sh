#!/bin/bash
# update.sh - update a Tarkin stick safely.
#
# On the stick   : sudo bash update.sh            (safe apk upgrade, kernel untouched)
# On the stick   : sudo bash update.sh --check    (what would change)
# From ChromeOS  : sudo bash update.sh --offline  (what needs rebuilding: kernel drift)
#
# The kernel and its modules come from ChromeOS and are never updated by apk.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "${1:-}" in
  -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  --offline)
    # Running in ChromeOS: report the state of a plugged stick, change nothing.
    exec bash "$HERE/scripts/check-usb.sh" "${2:-}" --full
    ;;
esac

if [[ -x /usr/local/bin/tarkin-update ]]; then
  exec /usr/local/bin/tarkin-update "$@"
fi
echo "[-] tarkin-update is not installed: this is not a Tarkin stick." >&2
echo "    On ChromeOS, use: sudo bash update.sh --offline" >&2
exit 1
