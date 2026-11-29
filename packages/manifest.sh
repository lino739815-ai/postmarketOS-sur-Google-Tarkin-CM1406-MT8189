# Package manifest of the postmarketOS stick for the ASUS CM1406 (google-tarkin).
# Sourced by install/install-usb.sh, scripts/*.sh and tests/check-packages.sh.
# Plain shell: package names only, comments allowed.
#
# Repository note: `apk add` searches every repository listed in
# /etc/apk/repositories, so a package living in `community/` installs fine as
# long as `community` is listed (this project lists it). What matters is that the
# NAME exists; a wrong name silently skips a feature (the installer then reports
# a degradation instead of pretending everything is fine).
#
# Verification: tests/check-packages.sh checks every name below against the
# Alpine aports tree and against TARKIN_SUBPACKAGE_PARENTS.

# --- Mandatory: the machine is useless without these -------------------------

# init, device management, accounts, shell
TARKIN_PKGS_BASE="
openrc
eudev
udev-init-scripts
kmod
alpine-baselayout
busybox
util-linux
shadow
doas
sudo
ca-certificates-bundle
alpine-conf
"

# terminal on the panel: cage owns the DRM node, foot is the terminal
TARKIN_PKGS_CONSOLE="
cage
foot
foot-extra-terminfo
seatd
font-dejavu
xkeyboard-config
libinput
brightnessctl
"

# Wi-Fi (MT7925) and Bluetooth
TARKIN_PKGS_NETWORK="
wpa_supplicant
dhcpcd
iw
wireless-regdb
bluez
"

# graphics userspace: Mesa software rasteriser only (no DRM render node for the
# Mali-G57 on this kernel, see docs/GRAPHICS.md)
TARKIN_PKGS_GRAPHICS="
mesa
mesa-egl
mesa-gbm
mesa-dri-gallium
mesa-gles
"

# tools a person needs on the machine to diagnose it
TARKIN_PKGS_TOOLS="
pciutils
usbutils
nano
less
dialog
e2fsprogs
e2fsprogs-extra
chrony
tzdata
"

TARKIN_PKGS_MANDATORY="
$TARKIN_PKGS_BASE
$TARKIN_PKGS_CONSOLE
$TARKIN_PKGS_NETWORK
$TARKIN_PKGS_GRAPHICS
$TARKIN_PKGS_TOOLS
"

# --- Optional: the install continues without them, features degrade ----------

# sound: ALSA userspace, the ChromeOS UCM profile comes from tarkin-config
TARKIN_PKGS_AUDIO="
alsa-utils
alsa-ucm-conf
alsa-plugins
"

TARKIN_PKGS_OPTIONAL="
$TARKIN_PKGS_AUDIO
tree
htop
"

# --- postmarketOS layer ------------------------------------------------------
# Installed after the Alpine base, one by one: a failure leaves a working Alpine
# system instead of a broken one. These names come from pmaports (not patchable
# by this project); a missing one is reported and skipped.

TARKIN_PKGS_PMOS="
postmarketos-base
postmarketos-base-openrc
postmarketos-artwork-icons
"

# --- Graphical sessions (separate step: scripts/install-session.sh) ----------
# Only sessions that can render without a usable DRM/EGL driver are offered by
# default. XFCE is listed but marked experimental: it needs X11 and a display
# manager, which was never verified on this board.

TARKIN_PKGS_SESSION_SWAY="
sway
swaybg
swayidle
swaylock
waybar
wmenu
grim
slurp
wl-clipboard
"

TARKIN_PKGS_SESSION_XFCE="
xfce4
xfce4-terminal
xfce4-session
lightdm
lightdm-gtk-greeter
xorg-server
xf86-input-libinput
elogind
polkit
"

# Packages that must never be installed or upgraded by apk here: the kernel and
# its modules come from ChromeOS and are copied by the installer.
TARKIN_PKGS_PINNED="
linux-lts
linux-virt
linux-edge
linux-postmarketos-mediatek-mt8183
"

# Names that are *subpackages* of another APKBUILD (checked by
# tests/check-packages.sh): name parent-apkbuild-path
TARKIN_SUBPACKAGE_PARENTS="
ca-certificates-bundle:main/ca-certificates
foot-extra-terminfo:community/foot
mesa-egl:main/mesa
mesa-gbm:main/mesa
mesa-dri-gallium:main/mesa
mesa-gles:main/mesa
e2fsprogs-extra:main/e2fsprogs
"
