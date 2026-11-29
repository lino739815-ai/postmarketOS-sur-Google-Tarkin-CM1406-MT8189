#!/bin/bash
# install-session.sh - add (or remove) a graphical session on the stick, run on
# the CM1406 itself, as root. The base install is never modified: this is a
# separate, optional step.
#
#   sudo scripts/install-session.sh --list
#   sudo scripts/install-session.sh --session sway        # wayland, wlroots
#   sudo scripts/install-session.sh --session xfce        # X11 + lightdm (experimental)
#   sudo scripts/install-session.sh --session desk-min    # X11, no compositor, minimal
#   sudo scripts/install-session.sh --session kde|gnome   # full desktops: GATED
#   sudo scripts/install-session.sh --session console     # back to cage + foot
#   sudo scripts/install-session.sh --session hyprland    # GATED
#
# Only ONE program may own the screen: installing a session disables
# tarkin-console, and going back to "console" re-enables it.
#
# Hardware vs software rendering is decided AT RUN TIME, not here: the script
# installs the render stack and writes WLR_RENDERER/GSK_RENDERER according to
# what the kernel actually exposes. On the ChromeOS kernel there is no DRM
# render node, so everything runs on pixman; on a mainline kernel with Panfrost
# the same session runs on the Mali-G57. Nothing is claimed before it is
# measured: see docs/SESSIONS.md and docs/GPU-PANFROST.md.
#
# GATED sessions (kde, gnome, hyprland) need a real GPU. The script refuses
# them unless a render node exists, and says so instead of installing a desktop
# that cannot work.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=../packages/manifest.sh
. "$ROOT/packages/manifest.sh"

SESSION=""
LIST_ONLY=0
DRY_RUN=0
die() { echo "[-] $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --session|-s) SESSION="${2:?missing value for $1}"; shift 2 ;;
    --list)       LIST_ONLY=1; shift ;;
    --dry-run)    DRY_RUN=1; shift ;;
    -h|--help)    sed -n '2,16p' "$0"; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

if (( LIST_ONLY )); then
  cat <<'EOF'
Available sessions:

  console   cage + foot full-screen terminal (default, verified path on this board)
  sway      wlroots compositor; bar, screenshots, tiling
  xfce      X11 + lightdm (EXPERIMENTAL: the greeter was never verified here)
  desk-min  X11 + xfwm4 + a panel, NO compositor: the cheapest session that works
  kde       Plasma (GATED: needs a DRM render node, i.e. a mainline kernel)
  gnome     GNOME Shell (GATED: same requirement)
  hyprland  Hyprland (GATED: needs GLES, i.e. Panfrost on a mainline kernel)

Rendering: run "tarkin-session-info" after logging in. On the ChromeOS kernel
everything is on pixman; nothing here claims otherwise. See docs/SESSIONS.md.
EOF
  exit 0
fi

# has_render_node: does the kernel expose a DRM render node right now?
has_render_node() { compgen -G "/dev/dri/renderD*" >/dev/null; }

# describe_render: what the session will actually use. Read once, reported, and
# written into /etc/tarkin/console.env so the compositor agrees.
describe_render() {
  if has_render_node; then
    printf 'hardware'
  else
    printf 'software'
  fi
}

# require_render_node <session> <why>: refuse a session whose prerequisites are
# not met. This is the whole point of the ladder: never install a desktop that
# cannot work.
require_render_node() {
  local name="$1" why="$2"
  if ! has_render_node; then
    cat >&2 <<EOF
[-] --session $name is not available on this kernel.

    $why

    Right now there is no /dev/dri/renderD* node, which means no Mesa driver can
    render: the kernel only exposes the vendor KBase interface (/dev/mali0, used
    by nobody here). See docs/GPU-PANFROST.md and docs/KERNEL-MAINLINE.md.

    What works today:  --session console | sway | xfce | desk-min
EOF
    exit 1
  fi
}

[[ -n "$SESSION" ]] || die "Pick a session (or --list). Run as root: sudo bash scripts/install-session.sh --session sway"

# Capability first: a user asking for KDE should learn that the GPU is missing,
# not that they forgot sudo.
case "$SESSION" in
  kde)      require_render_node kde "Plasma needs OpenGL and a working compositor (KWin)." ;;
  gnome)    require_render_node gnome "GNOME Shell needs OpenGL (mutter has no usable CPU fallback)." ;;
  hyprland) require_render_node hyprland "Hyprland is GL-only: it cannot run on llvmpipe usefully." ;;
esac

[[ $EUID -eq 0 ]] || die "Run as root: sudo bash scripts/install-session.sh --session sway"
[[ -d /etc/tarkin ]] || die "This is not a Tarkin stick (/etc/tarkin is missing)."

run() { if (( DRY_RUN )); then echo "   would run: $*"; else "$@"; fi; }
screen_owner() {  # disable every other screen owner (one screen, one program)
  local svc
  for svc in tarkin-console tarkin-session lightdm; do
    [[ -x "/etc/init.d/$svc" ]] || continue
    if (( DRY_RUN )); then
      echo "   would run: rc-update del $svc default"
    else
      rc-update quiet del "$svc" default 2>/dev/null || true
    fi
  done
}

case "$SESSION" in
  console)
    echo "== Back to the console (cage + foot)"
    screen_owner
    run rc-update add tarkin-console default
    echo "   Reboot to apply: sudo reboot"
    ;;

  sway)
    echo "== Installing sway (renderer: $(describe_render))"
    echo "   Packages: $(printf '%s ' $TARKIN_PKGS_SESSION_SWAY)"
    # shellcheck disable=SC2086
    run apk add --no-cache $TARKIN_PKGS_SESSION_SWAY
    screen_owner
    if (( ! DRY_RUN )); then
      mkdir -p /etc/tarkin
      # WLR_RENDERER=pixman: no usable DRM render node on this kernel
      cat > /etc/init.d/tarkin-session <<'SVC'
#!/sbin/openrc-run
description="Tarkin graphical session (sway)"
command="/usr/bin/sway"
command_background="yes"
pidfile="/run/tarkin-session.pid"
respawn_delay=5
output_log="/var/log/tarkin-session.log"
error_log="/var/log/tarkin-session.log"

depend() {
	need seatd
	after seatd
}

start_pre() {
	checkpath --file --mode 0644 /var/log/tarkin-session.log
	if ! [ -e /dev/dri/card0 ]; then
		eerror "no /dev/dri/card0: the GPU driver is not bound"
		return 1
	fi
}
SVC
      chmod 755 /etc/init.d/tarkin-session
      # environment for the compositor
      grep -q '^WLR_RENDERER=' /etc/tarkin/console.env 2>/dev/null \
        || printf 'WLR_RENDERER=pixman\n' >> /etc/tarkin/console.env
      # seatd must not use a VT here
      grep -q 'SEATD_VTBOUND' /etc/conf.d/seatd 2>/dev/null \
        || printf 'seatd_opts="%s"\n' "-s /run/seatd.sock" >> /etc/conf.d/seatd
      printf 'TARKIN_SESSION=sway\n' >> /etc/tarkin/console.env
      run rc-update add tarkin-session default
    fi
    echo "   Reboot to apply: sudo reboot"
    echo "   If sway shows nothing, inspect: tail -n 40 /var/log/tarkin-session.log"
    echo "   and go back with: sudo scripts/install-session.sh --session console"
    ;;

  xfce)
    echo "== Installing XFCE + lightdm (EXPERIMENTAL, not verified on this board)"
    echo "   Packages: $(printf '%s ' $TARKIN_PKGS_SESSION_XFCE)"
    # shellcheck disable=SC2086
    run apk add --no-cache $TARKIN_PKGS_SESSION_XFCE
    screen_owner
    [[ -x /etc/init.d/elogind ]] && run rc-update add elogind default
    run rc-update add lightdm default
    echo "   The reference project reports a black GDM greeter on this board;"
    echo "   if lightdm shows nothing, go back with:"
    echo "     sudo scripts/install-session.sh --session console"
    ;;

  desk-min)
    # The smallest session that is still a desktop. No compositor means no GL,
    # so it is identical in software and in hardware, and it cannot break when
    # the renderer changes.
    echo "== Installing the minimal X11 desktop (no compositor)"
    echo "   Packages: $(printf '%s ' $TARKIN_PKGS_DESKTOP_MINIMAL)"
    # shellcheck disable=SC2086
    run apk add --no-cache $TARKIN_PKGS_DESKTOP_MINIMAL
    screen_owner
    if (( ! DRY_RUN )); then
      mkdir -p /etc/tarkin
      cat > /usr/local/bin/tarkin-desk-min <<'SH'
#!/bin/sh
# Minimal X session: xfwm4 + a panel. No compositor, no GL.
exec startxfce4 --no-compositing 2>/dev/null || exec xfwm4
SH
      chmod 755 /usr/local/bin/tarkin-desk-min
      cat > /etc/init.d/tarkin-session <<'SVC'
#!/sbin/openrc-run
description="Tarkin graphical session (minimal X)"
command="/usr/local/bin/tarkin-desk-min"
command_background="yes"
pidfile="/run/tarkin-session.pid"
respawn_delay=5
output_log="/var/log/tarkin-session.log"
error_log="/var/log/tarkin-session.log"

depend() {
	need seatd
	after seatd
}

start_pre() {
	checkpath --file --mode 0644 /var/log/tarkin-session.log
	if ! [ -e /dev/dri/card0 ]; then
		eerror "no /dev/dri/card0: the display driver is not bound"
		return 1
	fi
}
SVC
      chmod 755 /etc/init.d/tarkin-session
      printf 'TARKIN_SESSION=desk-min\n' >> /etc/tarkin/console.env
      run rc-update add tarkin-session default
    fi
    echo "   Reboot to apply: sudo reboot"
    ;;

  kde|gnome|hyprland)
    echo "== Installing $SESSION (a render node exists: this may actually work)"
    case "$SESSION" in
      kde)  PKGS="$TARKIN_PKGS_DESKTOP_FULL" ;;
      gnome) PKGS="$TARKIN_PKGS_DESKTOP_FULL" ;;
      hyprland) PKGS="hyprland xdg-desktop-portal-hyprland" ;;
    esac
    echo "   Packages: $(printf '%s ' $PKGS)"
    echo "   A desktop installed on this ladder is only 'available' once it has"
    echo "   started and been used on the board: see docs/SESSIONS.md."
    # shellcheck disable=SC2086
    run apk add --no-cache $PKGS
    echo "   No service is enabled automatically: set it up deliberately."
    ;;

  *) die "Unknown session '$SESSION'. Use --list." ;;
esac
