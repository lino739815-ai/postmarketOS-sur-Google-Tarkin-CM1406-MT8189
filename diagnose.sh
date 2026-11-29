#!/bin/bash
# diagnose.sh - hardware diagnosis, run on the CM1406 (on the stick).
#
#   sudo bash diagnose.sh            one-page report (dmesg filtered, DRM, audio…)
#   sudo bash diagnose.sh --save     also writes it to ~/tarkin-diag.txt
#
# On the stick this is a thin wrapper around tarkin-diag, which is also installed
# in /usr/local/bin so it works without the repository.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SAVE=0
[[ "${1:-}" == "--save" ]] && SAVE=1
[[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

tool=""
for c in "${TARKIN_DIAG:-}" "$HERE/rootfs/usr/local/bin/tarkin-diag" /usr/local/bin/tarkin-diag; do
  [[ -n "$c" && -f "$c" ]] && { tool="$c"; break; }
done
[[ -n "$tool" ]] || { echo "[-] tarkin-diag not found (run this from the repository or on the stick)." >&2; exit 1; }

if (( SAVE )); then
  out="${HOME:-/tmp}/tarkin-diag.txt"
  bash "$tool" | tee "$out"
  echo
  echo "Saved to $out"
else
  exec bash "$tool"
fi
