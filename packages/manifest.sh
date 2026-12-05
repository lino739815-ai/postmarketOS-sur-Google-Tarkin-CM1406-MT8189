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

# Wi-Fi (MediaTek MT7925, PCIe 14c3:7925) and Bluetooth (MT7925, USB
# 13d3:3602) -- docs/WIRELESS.md has the evidence.
#
# What is NOT here and why:
#   linux-firmware-mediatek  supplies mediatek/mt7925/*.bin. The firmware is
#                            redistributable (linux-firmware has a licence for
#                            it) but it is not a *userspace* dependency: the
#                            kernel loads it, and installing it through the
#                            firmware channel keeps one source of truth. See
#                            kernel/mainline/scripts/mainline-firmware.sh and
#                            `tarkin-firmware`.
#   bluez-openrc             IS here: bluez alone ships no /etc/init.d/bluetooth
#                            (checked in Alpine main/bluez APKBUILD, where the
#                            initd is in the -openrc subpackage). Without it the
#                            installer's `enable_svc bluetooth default` finds no
#                            service and Bluetooth never starts, while `bluez`
#                            installs cleanly -- a silent hole.
#   pciutils/usbutils        are what the two doctors use to name the part
#                            (lspci -nn / lsusb). They are already in
#                            TARKIN_PKGS_TOOLS, so they are not repeated here.
TARKIN_PKGS_NETWORK="
wpa_supplicant
dhcpcd
iw
wireless-regdb
bluez
bluez-openrc
bluez-deprecated
"

# graphics userspace: Mesa with BOTH renderers.
# The aarch64 build of Alpine's Mesa always contains gallium/panfrost, so the
# *same* packages carry the software rasteriser (llvmpipe/pixman, always usable)
# and the hardware driver (panfrost, only usable if the ChromeOS kernel exposes a
# DRM render node -- see docs/GRAPHICS.md, section "What is proven").
TARKIN_PKGS_GRAPHICS="
mesa
mesa-egl
mesa-gbm
mesa-dri-gallium
mesa-gles
"

# tools a person needs on the machine to diagnose it
TARKIN_PKGS_TOOLS="
python3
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
"

# PipeWire as a *per-user* daemon (dsec) for the console session: it gives
# profile switching and a volume mixer that alsamixer alone cannot do, and it is
# what browsers/wayland clients expect. Optional: without it the session falls
# back to plain ALSA, which is what the reference project uses too.
TARKIN_PKGS_AUDIO_PIPEWIRE="
pipewire
pipewire-alsa
pipewire-tools
wireplumber
"

# Everything about the desktop is optional: the stick boots to a terminal
# without any of it.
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

# Userspace of the experimental mainline kernel (docs/GRAPHICS.md, docs/SESSIONS.md).
# None of this is installed by default: it only becomes useful once a mainline
# kernel boots on the board and exposes a DRM render node.
#
#   A) the render stack, for ANY session  (Mesa panfrost = GLES/GL 3.1 on Mali-G57)
#   B) the boxes that work in software and in hardware, no compositor needed
#   C) the full-desktop boxes, offered but never default (see docs/SESSIONS.md)
TARKIN_PKGS_GPU_PANFROST="
mesa-dri-gallium
mesa-egl
mesa-gles
mesa-gbm
mesa-utils
"

# The "minimal" choice reuses the old TARKIN_PKGS_DESKTOP_MINIMAL list, which was
# never exercised: it had no display manager (correct) but also no way to start
# an X session in the configured account (xinit as root is not a desktop). The
# .xinitrc and the `startx -- vt1` invocation that make it work are written by
# install/install-usb.sh; xinit and xorg-server are what they call.
TARKIN_PKGS_DESKTOP_MINIMAL="
xfwm4
xfce4-terminal
xfce4-panel
thunar
tint2
xterm
xinit
xorg-server
xf86-input-libinput
elogind
font-noto
"

# The four desktop choices offered by install/install-usb.sh, one variable each so
# the installer can never install a mixture and a test can assert on the set.
# Every name below was checked against aports: all four exist in community with
# arch="all !armhf", so aarch64 builds are published. Versions at the time of
# writing: plasma-desktop 6.8.4, sddm 0.21.0, gnome-shell 51.2, gdm 48.0,
# xfce4 4.20, lightdm 1.33.0.
#
# Plasma and GNOME are GL-only: KWin and mutter have no usable software
# fallback, so on this board (no DRM render node on the ChromeOS kernel) they
# install but cannot draw. That is reported, never hidden.
TARKIN_PKGS_DESKTOP_KDE="
plasma-desktop
plasma-workspace
plasma-systemmonitor
plasma-nm
plasma-pa
kde-gtk-config
breeze
sddm
sddm-kcm
konsole
dolphin
kwallet
xorg-server
xf86-input-libinput
elogind
polkit
font-noto
"
TARKIN_PKGS_DESKTOP_GNOME="
gnome-shell
gnome-session
gnome-control-center
gnome-terminal
nautilus
gnome-tweaks
gdm
xorg-server
xf86-input-libinput
elogind
polkit
font-noto
"
TARKIN_PKGS_DESKTOP_XFCE_FULL="
xfce4
xfce4-terminal
xfce4-session
xfce4-panel
thunar
thunar-volman
xfce4-pulseaudio-plugin
network-manager-applet
lightdm
lightdm-gtk-greeter
xorg-server
xf86-input-libinput
elogind
polkit
font-noto
"
TARKIN_PKGS_DESKTOP_FULL="
plasma-desktop
gnome-shell
gnome-session
mutter
"

# Packages that must never be installed or upgraded by apk here: the kernel and
# its modules come from ChromeOS and are copied by the installer.
TARKIN_PKGS_PINNED="
linux-lts
linux-virt
linux-edge
linux-postmarketos-mediatek-mt8183
"

# Hardware video decoding: an OPT-IN set, installed by nobody by default.
#
# Why it is opt-in and not part of TARKIN_PKGS_MANDATORY: on the ChromeOS
# kernel we boot, the MT8189 decoder node exists in the device tree but its SCP
# co-processor is disabled, so no /dev/video* decoder node is created and these
# packages can decode nothing. They are shipped as a set because the moment a
# kernel does bind the decoder (the experimental mainline one, once the posted
# MT8189 vcodec series is in), the userspace half must already be right -- and
# because a tester needs gst-inspect-1.0 to tell the difference between
# "no client" and "no node". See docs/HARDWARE-VIDEO-DECODING.md.
#
# The split matters: the MediaTek decoder is STATELESS, so the client must be a
# V4L2-requests client. In GStreamer that is the v4l2codecs plugin from
# gst-plugins-bad (v4l2slh264dec, v4l2slvp9dec, ...). ffmpeg's v4l2_m2m is
# STATEFUL and cannot drive this hardware; ffmpeg is here for software decoding
# and for probing, never as the hardware path.
#
# linux-firmware-mediatek is in this set because it carries
# mediatek/mt8189/scp.img, and the decoder is driven by that co-processor: no
# firmware means no SCP means -EPROBE_DEFER forever. Phase 15 believed the blob
# could not be redistributed and therefore left it out of every install path,
# which was wrong -- its WHENCE entry says "Licence: Redistributable" and Alpine
# packages it. Installing the distribution's package is how a project may ship it
# without republishing MediaTek's binary; see docs/SCP-FIRMWARE.md.
#
# It is ~4 MiB of firmware for one SoC family and is harmless on any board, but
# it stays in the opt-in set rather than the mandatory one: nothing in the
# default (ChromeOS-kernel) configuration can use the decoder.
TARKIN_PKGS_HWVIDEO="
gst-plugins-bad
gstreamer-tools
v4l-utils
ffmpeg
linux-firmware-mediatek
libva
libva-utils
"
# libva/libva-utils are VANILLA libva and vainfo. They are here because they are
# what proves the VA-API stack is installed and what names the driver that is
# actually loaded; they are NOT enough to decode on this SoC, because stock
# libva ships no driver for a V4L2 stateless decoder.
#
# The driver that does exist is `libva-v4l2_request` (sofus13), the only VA-API
# backend that drives the kernel's V4L2 stateless decoder. Alpine packages it as
# libva-v4l2_request in testing/, arch="aarch64" -- it is genuinely available for
# this board. It is installed by the opt-in step below, NOT by this list, because
# (a) it lives in testing/ and the base lists stay on stable repos, and (b) it
# cannot decode MM21 without the tiled-format patch this project ships.
TARKIN_PKGS_HWVIDEO_VAAPI_V4L2_REQUEST="
libva-v4l2_request
"

# Where the patched backend is installed. Deliberately NOT /usr/lib/dri: this
# project never overwrites a system Mesa or libva file (phase 16 rule, enforced
# by tests/test-video.sh and test-phase22.sh). LIBVA_DRIVERS_PATH points here.
TARKIN_VAAPI_DRIVERS_PATH="/opt/tarkin-va/dri"

# Experimental GPU path: panfrost's *Vulkan* driver exists in Mesa for aarch64 in
# Alpine (subpackage mesa-vulkan-panfrost), so Vulkan can be attempted without
# any blob. It is NOT installed by default: without a render node it only adds
# weight, and docs/GRAPHICS.md refuses to present it as working before it is
# proven on the board.
#
# vulkan-tools is what provides `vulkaninfo`, and it is the only package that
# does: tarkin-gpu-check used to tell the user to install mesa-utils for it,
# which would never have produced the binary. Checking the aports tree, the
# mesa-demos `_utils` subpackage ships eglinfo/es2_info/glxinfo and nothing
# Vulkan, while main/vulkan-tools ships vulkaninfo. Without this package the
# Vulkan branch of tarkin-gpu-check reports "ICD present, vulkaninfo not
# installed" forever, i.e. PanVK could never be measured on the machine.
TARKIN_PKGS_GPU_EXPERIMENTAL="
mesa-vulkan-panfrost
vulkan-loader
vulkan-tools
mesa-utils
gcc
musl-dev
libdrm-dev
"
# The last three are for tarkin-gpu-mali install, which compiles the EGL shim
# and the probe ON the machine (docs/VENDOR-GPU.md 5). They are in this opt-in
# list rather than in the base set because a Compiler on every stick for a path
# nobody has validated would be the wrong default. The vendor library itself is
# never packaged: it is proprietary and comes from the machine's own ChromeOS
# partition, under the user's control.

# The diagnostics need nothing beyond what the base set already installs:
# tarkin-gpu-report, tarkin-gpu-mali and scripts/device/* are shell and are
# copied from this repository's rootfs/ tree, so they are present on every
# stick whether or not any experimental component is enabled.

# Alternative network stacks. The default (TARKIN_NET_MODE=wpa) installs nothing
# from here: wpa_supplicant + dhcpcd are already in TARKIN_PKGS_NETWORK.
# NetworkManager is offered because the reference project's desktop flow assumes
# a tray applet; it is opt-in because it replaces dhcpcd as the DHCP client and
# that configuration is unverified on this board.
TARKIN_PKGS_NETWORK_NM="
networkmanager
networkmanager-wifi
networkmanager-openrc
networkmanager-cli
"

# Names that are *subpackages* of another APKBUILD (checked by
# tests/check-packages.sh): name parent-apkbuild-path
TARKIN_SUBPACKAGE_PARENTS="
bluez-openrc:main/bluez
bluez-deprecated:main/bluez
ca-certificates-bundle:main/ca-certificates
foot-extra-terminfo:community/foot
mesa-egl:main/mesa
mesa-gbm:main/mesa
mesa-dri-gallium:main/mesa
mesa-gles:main/mesa
mesa-vulkan-panfrost:main/mesa
networkmanager-wifi:community/networkmanager
networkmanager-openrc:community/networkmanager
networkmanager-cli:community/networkmanager
pipewire-alsa:community/pipewire
pipewire-tools:community/pipewire
e2fsprogs-extra:main/e2fsprogs
# Phase 21: the experimental GPU list was never validated online, and three of
# its names are subpackages, not packages. All three are real:
#   mesa-utils  = community/mesa-demos, subpackages="mesa-utils:_utils" (eglinfo,
#                 es2_info, glxinfo)
#   musl-dev    = main/musl; it is the *pkgname* itself under BOOTSTRAP=nocc and
#                 a -dev subpackage otherwise, which is why it is listed as the
#                 subpackage of main/musl rather than as a package of its own
#   libdrm-dev  = main/libdrm, which lists its -dev and -tests subpackages
mesa-utils:community/mesa-demos
musl-dev:main/musl
libdrm-dev:main/libdrm
"
