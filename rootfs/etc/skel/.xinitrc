#!/bin/sh
# Default .xinitrc for Xfce on postmarketOS / CM1406.
#
# Starts Xfce with software rendering (llvmpipe/pixman). No hardware
# acceleration is claimed: Xfce works without GL on this board because it
# renders through X11, not EGL. The greeter (lightdm) is separate and was
# never verified on this board -- this file starts the session directly.
#
#   startx        # reads this file
#   startx -- vt1 # on the panel VT

# Source the shared graphics environment: software rendering only.
if [ -r /etc/tarkin/graphics.env ]; then
    . /etc/tarkin/graphics.env
fi

# X11 does not need a DRM render node to start: the modesetting driver and
# software GL are enough for a desktop. Export WLR_RENDERER is irrelevant
# here (no Wayland), but LIBGL_ALWAYS_SOFTWARE keeps any GL client on llvmpipe.
export LIBGL_ALWAYS_SOFTWARE=1
export GBM_ALWAYS_SOFTWARE=1
export MESA_LOADER_DRIVER_OVERRIDE=llvmpipe

# Start Xfce. xfwm4 without compositing is the lightest, most reliable choice
# on a board with no verified GPU rendering.
dbus-launch --exit-with-session startxfce4 --no-compositing 2>/dev/null \
    || exec xfwm4 --no-compositing 2>/dev/null \
    || exec xterm
