#!/bin/bash
# postmarketOS on the ASUS CM1406 (google-tarkin): the one command.
#
#     bash install-usb.sh
#
# This is the name the documentation and the phase 19 guide use, and it is a
# thin forwarder on purpose. install.sh (-> install/go.sh -> install/install-usb.sh)
# is the same chain that has done this since phase 13, with one chooser, one set
# of USB-safety checks and one kernel repack. Adding a second implementation at
# the repository root would mean two answers to "is this disk safe to erase",
# and they would drift.
#
# Sudo is not required to run this: the installer asks for what it needs, and
# the first thing it does is say so if it cannot continue.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$HERE/install/install-usb.sh" "$@"
