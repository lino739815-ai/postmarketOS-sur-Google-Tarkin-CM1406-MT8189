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
# libdrm is the userspace half of DRM/KMS: seatd, Mesa and any DRM client
# need it. It is listed explicitly (it is also pulled in by mesa as a
# dependency) so the display stack's dependency is explicit instead of silent.
# No package-name words appear in this comment on purpose: check-packages.sh
# expands these variables unquoted and would otherwise treat comment words as
# package names.
TARKIN_PKGS_GRAPHICS="
libdrm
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

# Power management and thermal reporting (phase 25) -- docs/POWER.md.
#
# These are MANDATORY in spirit (a laptop with no battery reading is a laptop
# that shuts down without warning) but they are kept in their own set so
# `tarkin-power-doctor` can tell "the daemon is missing" from "the battery is
# missing", which are different failures with different fixes.
#
#   upower    the org.freedesktop.UPower daemon. Alpine ships it with a
#             *systemd* unit only -- no -openrc subpackage and no
#             /etc/init.d/upower anywhere in community/upower -- so this project
#             ships rootfs/etc/init.d/upower and the installer enables it.
#             Without the daemon `upower -d` answers nothing and desktops show
#             no battery at all.
#   dbus-openrc
#             the system bus, which upowerd needs. dbus-openrc is a real
#             subpackage of main/dbus (verified: subpackages= includes
#             $pkgname-openrc) and provides /etc/init.d/dbus.
#   elogind   + elogind-openrc: logind-compatible seat/session management. It is
#             also the thing a desktop calls to suspend, so "can this machine
#             suspend" is answerable through it. Already pulled in by the
#             desktop sets; declared here so a --minimal install still has a
#             way to suspend.
#   lm-sensors
#             `sensors`, for reading thermal zones by hand. The board has no
#             LM78-style chip; this is only the hwmon/thermal sysfs front end.
#
# DELIBERATELY NOT INSTALLED:
#   power-profiles-daemon, tlp, tuned, thermald. All four are real Alpine
#   packages, and all four are wrong here:
#     - power-profiles-daemon owns cpufreq and sets its own governor/policy; on
#       MT8189 cpufreq is a *hardware* DVFS engine whose frequency table is read
#       out of the SoC's LUT registers. A userspace daemon writing perf states
#       on top of it is at best redundant and at worst fights the hardware.
#     - tlp and tuned are the same conflict with more knobs, and both assume an
#       x86-style ACPI platform.
#     - thermald is Intel-only by construction.
#   The thermal policy that matters is in the kernel: LVTS zones with step_wise
#   passive trips at 85 C and critical at 115 C (docs/POWER.md section 4). A
#   userspace thermal daemon next to it would be a second, disagreeing policy.
TARKIN_PKGS_POWER="
upower
dbus-openrc
elogind
elogind-openrc
lm-sensors
"

# --- ARM64 performance tuning (phase 28) -------------------------------------
# zRAM + VM tuning for the 8 GB LPDDR5X + flash rootfs. Deliberately optional:
# the stick works without it, but desktops are more responsive with compressed
# RAM instead of flash swap. The service file and sysctl snippets live in
# packages/performance/ and are copied into the rootfs by rootfs-stage.sh.
#
# Justification: zramctl (from `util-linux-misc`, pulled in by `util-linux`
# which is already mandatory) creates a compressed block device in RAM. The
# `zram-init` Alpine package (community/) provides the reference init script and
# conf.d; we ship our own `tarkin-zram` service instead, so `zram-init` is
# listed here only to guarantee `zramctl` is available on the stick.
# zramctl (from util-linux-misc, pulled in by util-linux which is mandatory)
# creates a compressed block device in RAM. zstd decompresses fast on
# Cortex-A78/A55. Swapping to zRAM is faster than swapping to flash and saves
# flash write cycles. vm.swappiness=100 makes the kernel prefer zRAM over
# flash; vm.vfs_cache_pressure=200 reclaims page cache so applications keep
# memory.
TARKIN_PKGS_PERFORMANCE="
zram-init
"

# Wayland: Weston is the reference compositor. It is opt-in because it needs
# a DRM render node for hardware acceleration, but it can run on software
# (pixman) when no render node exists -- which is the state of the ChromeOS
# kernel on this board today. weston exists in Alpine community for aarch64.
# Defined before TARKIN_PKGS_OPTIONAL so it can be referenced there under set -u.
TARKIN_PKGS_WAYLAND="
weston
"

# Everything about the desktop is optional: the stick boots to a terminal
# without any of it.
TARKIN_PKGS_OPTIONAL="
$TARKIN_PKGS_AUDIO
$TARKIN_PKGS_POWER
$TARKIN_PKGS_PERFORMANCE
$TARKIN_PKGS_WAYLAND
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
xinit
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

# Wayland: Weston is the reference compositor. It is opt-in because it needs
# a DRM render node for hardware acceleration, but it can run on software
# (pixman) when no render node exists -- which is the state of the ChromeOS
# kernel on this board today. weston exists in Alpine community for aarch64.
#
# When weston starts with no render node it uses the "headless-backend" or
# falls back to software; when a render node + panfrost exist it uses DRM.

# The four desktop choices offered by install/install-usb.sh, one variable each
# so the installer can never install a mixture and a test can assert on the set.
# The package lists live in packages/desktops/<desktop>/packages and are sourced
# here; every name was checked against the Alpine aports tree, all exist in
# community with arch="all !armhf", so aarch64 builds are published.
#
# Plasma and GNOME are GL-only: KWin and mutter have no usable software
# fallback, so on this board (no DRM render node on the ChromeOS kernel) they
# install but cannot draw. That is reported, never hidden.

DESKTOP_DIR="$(dirname "${BASH_SOURCE[0]}")/desktops"

TARKIN_PKGS_DESKTOP_KDE="$(grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$DESKTOP_DIR/plasma/packages")"
TARKIN_PKGS_DESKTOP_GNOME="$(grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$DESKTOP_DIR/gnome/packages")"
TARKIN_PKGS_DESKTOP_XFCE_FULL="$(grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$DESKTOP_DIR/xfce/packages")"

# The minimal choice reuses the old TARKIN_PKGS_DESKTOP_MINIMAL list, which was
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

# Kept for backward compatibility with install-session.sh: this is the set the
# gated kde/gnome/hyprland path used before Phase 27 formalised per-desktop
# files. It is not installed by default.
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
dbus-openrc:main/dbus
elogind-openrc:community/elogind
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
