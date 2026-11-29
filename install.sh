#!/bin/bash
# postmarketOS on the ASUS CM1406 (google-tarkin): entry point.
# Run inside ChromeOS with Developer Mode enabled:
#     sudo bash install.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$HERE/install/go.sh" "$@"
