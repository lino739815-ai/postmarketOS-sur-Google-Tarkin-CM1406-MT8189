#!/bin/bash
# repair.sh - repair the boot chain of a Tarkin stick, from ChromeOS, without
# erasing anything. Re-signs the running ChromeOS kernel, recopies its modules
# and firmware, restores the GPT attributes and the USB boot flags.
#
#   sudo bash repair.sh [/dev/sdX] [--cmdline "..."]
#
# Use it when:
#   - the stick stopped booting after a ChromeOS update (kernel changed);
#   - the screen stays black after the firmware logo;
#   - the firmware refuses the stick ("dev_boot_signed_only").
#
# The root filesystem is never formatted. Delegates to scripts/repair-boot.sh.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi

exec bash "$HERE/scripts/repair-boot.sh" "$@"
