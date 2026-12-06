#!/bin/bash
# postmarketOS on the ASUS CM1406 (google-tarkin): compatibility entry point.
#
#     sudo bash install.sh
#
# This used to be a device chooser of its own: it listed /sys/block/sd*, made
# the FIRST one the default, and answered a single prompt with it. Phase 13
# moved every one of those decisions into install/install-usb.sh, where they go
# through lib-usb-select.sh and lib-choose-usb.sh -- the eMMC, running-disk,
# mounted and ambiguity checks included.
#
# Keeping a second chooser here would have meant keeping a second answer to
# "is this disk safe to erase", and the two would drift. The drift would be in
# the dangerous direction: this file defaults to a disk. So it no longer
# chooses anything; it passes the arguments through and lets the installer ask.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$HERE/install-usb.sh" "$@"
