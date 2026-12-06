#!/bin/bash
# verify.sh - read-only verification of a Tarkin stick (run from ChromeOS).
#
#   sudo bash verify.sh [/dev/sdX] [--full]
#
# Nothing is modified: the root filesystem is mounted read-only and unmounted
# again. Checks the signature, the GPT attributes, the modules/firmware, the
# console payload, the accounts and the Wi-Fi configuration.
#
# This is a thin, discoverable entry point: the work is done by
# scripts/check-usb.sh, so there is exactly one implementation.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi

exec bash "$HERE/scripts/check-usb.sh" "$@"
