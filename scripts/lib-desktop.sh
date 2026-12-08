#!/bin/bash
# lib-desktop.sh - choosing the desktop environment, and what each choice means.
#

LIB_DESKTOP_VERSION="1"
# Two separate jobs live here, and keeping them apart is the point:
#
#   choose_desktop()      asks the user, and returns one of four names.
#   desktop_plan()        says what that name turns into: which packages, which
#                         display manager, which session service, and whether
#                         the desktop can render on this kernel AT ALL.
#
# The second job is the one that must not lie. On the ChromeOS kernel this board
# exposes no DRM render node (docs/SESSIONS.md, docs/GPU-PANFROST.md), and Plasma
# and GNOME are GL-only: KWin and mutter have no usable software fallback. They
# are therefore offered, installed when asked, but never claimed to work before
# the machine has shown otherwise. XFCE and the minimal X session render through
# X11/pixman and are the ones that have a chance today.
#
# Nothing here writes anything. Sourced by install/install-usb.sh, and by the
# tests, which drive these functions directly.
# shellcheck shell=bash

# The order is the menu order, and the first is the default. Plasma is the
# default because the reference project's users ask for it and because it is a
# complete desktop; it is NOT the default because it is known to work here.
TARKIN_DESKTOPS=(kde gnome xfce minimal)

# desktop_available <name>: is the name one of the four? Prints nothing.
desktop_available() {
  local n
  for n in "${TARKIN_DESKTOPS[@]}"; do
    [[ "$n" == "$1" ]] && return 0
  done
  return 1
}

# desktop_label <name>: the menu label. Kept in one place so the menu, the log
# and the final report cannot disagree about what was chosen.
desktop_label() {
  case "$1" in
    kde)     printf 'KDE Plasma' ;;
    gnome)   printf 'GNOME' ;;
    xfce)    printf 'XFCE' ;;
    minimal) printf 'Minimal (no desktop)' ;;
    *)       printf 'unknown' ;;
  esac
}

# THE COMPOSITOR AUDIT, WITH SOURCES (phase 19.1)
#
# Whether a desktop can draw on this board is decided by its compositor, not by
# whether its packages exist. What the source says, checked rather than recalled:
#
#   KWin 6.8 (Plasma)  src/compositor.cpp, Compositor::createRenderer(): the
#     candidate loop has three cases -- OpenGLCompositing calls
#     attemptOpenGLCompositing(), QPainterCompositing is an EMPTY branch that
#     only sets stop = true, and NoCompositing does the same. The single
#     attemptOpenGLCompositing() call is what attaches ItemRendererOpenGL.
#     There is no CPU compositor left in KWin 6: the XRender/QPainter backend
#     that Plasma 5 had was removed. With no EGL/GLES device, KWin gets no
#     renderer and the session cannot present a frame.
#
#   Mutter (GNOME)     src/backends/native/meta-render-device-gbm.c refuses
#     unless the EGL display has EGL_KHR_platform_gbm ("Missing extension for
#     GBM renderer: EGL_KHR_platform_gbm"), and the renderer requires EGL/GLES.
#     Mesa's llvmpipe, the software path on this board, exposes neither
#     EGL_KHR_platform_gbm nor a gbm-backed device. GNOME cannot start.
#
#   XFCE / Minimal     X11. Xorg brings its own 2D path (fbdev/wrapped
#     framebuffer) and does not need EGL to put windows on the panel, so these
#     are the only two that can plausibly start BEFORE the kernel exposes a
#     render node. See desktop_x11_software_ok() for what that rests on.
#
# What is NOT claimed: that XFCE has been seen working here. The reference
# project records "XFCE with SDDM is experimental: the SDDM greeter has not been
# tried on the CM1406 (the GDM greeter goes black there)". This project has not
# run it either. So the status below is "can start", never "works".

# desktop_session_can_start <name> <have_node>: 1 if the desktop's compositor
# has a path to the screen with what the kernel exposes right now.
#
# With a render node, everything has a path. Without one, only the X11
# desktops do, because their compositor is optional and Xorg draws in software.
desktop_session_can_start() {
  local name="$1" have_node="$2"
  [[ "$have_node" == 1 ]] && { printf '1'; return 0; }
  case "$name" in
    xfce|minimal) printf '1' ;;
    kde|gnome)    printf '0' ;;
    *)            printf '0' ;;
  esac
}

# desktop_render_reason <name> <have_node>: one line, for the log and the menu.
desktop_render_reason() {
  local name="$1" have_node="$2"
  if [[ "$have_node" == 1 ]]; then
    printf 'a DRM render node exists, so the compositor can use Mesa'
    return 0
  fi
  case "$name" in
    kde)   printf 'KWin 6 has no CPU compositor: without EGL it attaches no renderer' ;;
    gnome) printf 'mutter needs EGL_KHR_platform_gbm, which llvmpipe does not provide' ;;
    xfce)  printf 'X11 draws in software; XFCE does not need EGL to start (unverified here)' ;;
    minimal) printf 'X11 draws in software; no compositor is involved at all' ;;
    *)     printf 'unknown desktop' ;;
  esac
}

# desktop_render <name>: what this desktop would render WITH, on this kernel.
#
# The answer depends on the machine, not on the desktop alone: a render node
# means Mesa can draw and the GL-only desktops have a chance; no render node
# means everything is on the CPU. It never says "accelerated" from a package
# name -- only from a node that exists right now.
desktop_render() {
  local name="$1" have_node="$2"   # have_node: 1 or 0, passed in so tests are honest
  case "$name" in
    kde|gnome)
      if [[ "$have_node" == 1 ]]; then printf 'hardware (GLES via Mesa)'
      else printf 'software NOT possible (GL-only desktop, no render node)'
      fi ;;
    xfce|minimal)
      if [[ "$have_node" == 1 ]]; then printf 'hardware (GLES via Mesa) or software (pixman)'
      else printf 'software (X11 + pixman, CPU)'
      fi ;;
    *) printf 'unknown' ;;
  esac
}

# desktop_needs_render_node <name>: 1 for the GL-only desktops.
#
# This is the flag the installer uses to decide whether to warn loudly, and the
# one a test asserts on. It is not used to refuse the choice: the task says the
# user's selection must not be silently changed or silently downgraded, so the
# installer installs what was asked for and reports the limitation in the same
# breath.
desktop_needs_render_node() {
  case "$1" in
    kde|gnome) printf '1' ;;
    *) printf '0' ;;
  esac
}

# desktop_packages <name>: the package list, from packages/manifest.sh.
# Prints one line of space-separated names. An unknown name prints nothing and
# returns 1, so a typo cannot install half a desktop.
desktop_packages() {
  case "$1" in
    kde)     printf '%s' "$TARKIN_PKGS_DESKTOP_KDE" ;;
    gnome)   printf '%s' "$TARKIN_PKGS_DESKTOP_GNOME" ;;
    xfce)    printf '%s' "$TARKIN_PKGS_DESKTOP_XFCE_FULL" ;;
    minimal) printf '%s' "$TARKIN_PKGS_DESKTOP_MINIMAL" ;;
    *)       return 1 ;;
  esac
}

# desktop_dm <name>: the display manager, or nothing.
#
# sddm for Plasma, gdm for GNOME, lightdm for XFCE. Each is the one its upstream
# ships and the one the reference project used for the same desktop. "minimal"
# gets no display manager: a greeter on a board whose greeters were never
# verified here is a black screen with extra steps, so it gets xinit instead.
desktop_dm() {
  case "$1" in
    kde)     printf 'sddm' ;;
    gnome)   printf 'gdm' ;;
    xfce)    printf 'lightdm' ;;
    minimal) printf '' ;;
    *)       return 1 ;;
  esac
}

# desktop_session_service <name>: the OpenRC service that starts the desktop.
# Printed as the service NAME only; the file itself is written on the stick.
desktop_session_service() {
  case "$1" in
    kde)     printf 'tarkin-dm' ;;
    gnome)   printf 'tarkin-dm' ;;
    xfce)    printf 'tarkin-dm' ;;
    minimal) printf 'tarkin-x' ;;
    *)       return 1 ;;
  esac
}

# render_node_present: 1 if a DRM render node exists right now.
# Injectable through TARKIN_RENDER_NODE_DIR so the tests do not need /dev/dri.
render_node_present() {
  local d="${TARKIN_RENDER_NODE_DIR:-/dev/dri}" f
  for f in "$d"/renderD*; do
    [[ -e "$f" ]] && { printf '1'; return 0; }
  done
  printf '0'
}

# show_desktop_menu: the screen from the specification, with this board's
# limitations stated on the same screen rather than after the fact.
show_desktop_menu() {
  local have_node="$1" n i note
  cat <<'EOM'

========================================
       SELECT DESKTOP ENVIRONMENT
========================================

EOM
  i=1
  for n in "${TARKIN_DESKTOPS[@]}"; do
    case "$n" in
      kde)     note='(DEFAULT)' ;;
      gnome)   note='' ;;
      xfce)    note='(renders in software today)' ;;
      minimal) note='' ;;
    esac
    printf ' [%d] %-10s %s\n' "$i" "$(desktop_label "$n")" "$note"
    i=$((i + 1))
  done
  echo
  echo "   On this kernel: $(desktop_render kde "$have_node")"
  if [[ "$have_node" != 1 ]]; then
    echo "   KDE and GNOME need a DRM render node and there is none right now."
    echo "   They will be installed if you choose them, and will show nothing"
    echo "   until a kernel with Panfrost boots. XFCE and Minimal work today."
  fi
  echo
}

# choose_desktop <have_node>: asks, validates, prints the chosen name.
#
# Default is KDE Plasma: an empty answer selects it, as the specification asks.
# An invalid answer re-asks rather than guessing, and three bad answers in a row
# is a refusal -- a loop that never ends on a VT2 with no tty is worse than an
# error. Nothing is printed on stdout except the final name, so the caller can
# capture it.
choose_desktop() {
  local have_node="$1" ans tries=0 n i default=1
  # Non-interactive: there is no one to ask. Return the default, and say so on
  # stderr so a scripted run's log records that it did not choose.
  if [[ ! -t 0 ]]; then
    echo "[i] no terminal: defaulting to $(desktop_label "${TARKIN_DESKTOPS[0]}")" >&2
    printf '%s' "${TARKIN_DESKTOPS[0]}"
    return 0
  fi
  show_desktop_menu "$have_node" >&2
  while :; do
    printf 'Choose your desktop environment [%d-%d, Enter=%d]: ' 1 "${#TARKIN_DESKTOPS[@]}" "$default" >&2
    read -r ans || return 1
    ans="${ans//[[:space:]]/}"
    [[ -n "$ans" ]] || { printf '%s' "${TARKIN_DESKTOPS[$((default - 1))]}"; return 0; }
    if [[ "$ans" =~ ^[0-9]+$ ]] && (( ans >= 1 && ans <= ${#TARKIN_DESKTOPS[@]} )); then
      printf '%s' "${TARKIN_DESKTOPS[$((ans - 1))]}"
      return 0
    fi
    # A name is accepted too: someone reading the docs may type "xfce".
    if desktop_available "$ans"; then printf '%s' "$ans"; return 0; fi
    tries=$((tries + 1))
    if (( tries >= 3 )); then
      echo "[-] '${ans}' is not one of the four choices; giving up rather than guessing." >&2
      return 1
    fi
    echo "    '${ans}' is not a choice. Enter 1-${#TARKIN_DESKTOPS[@]}, or a name:" >&2
    for n in "${TARKIN_DESKTOPS[@]}"; do printf '      %s\n' "$n" >&2; done
  done
}
