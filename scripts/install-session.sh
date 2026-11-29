#!/bin/bash
# install-session.sh - add (or remove) a graphical session on the stick, run on
# the CM1406 itself, as root. The base install is never modified: this is a
# separate, optional step.
#
#   sudo scripts/install-session.sh --list
#   sudo scripts/install-session.sh --session sway      # wlroots, software rendered
#   sudo scripts/install-session.sh --session xfce      # experimental, X11
#   sudo scripts/install-session.sh --session console   # back to cage + foot
#
# Only ONE program may own the screen: installing a session disables
# tarkin-console, and going back to "console" re-enables it.
#
# Acceleration: there is no DRM render node for the Mali-G57 on this kernel, so
# every session here renders with pixman. See docs/GRAPHICS.md. Nothing is
# presented as GPU accelerated.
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

[[ $EUID -eq 0 ]] || die "Run as root: sudo bash scripts/install-session.sh --session sway"
[[ -d /etc/tarkin ]] || die "This is not a Tarkin stick (/etc/tarkin is missing)."

if (( LIST_ONLY )); then
  cat <<'EOF'
Available sessions:

  console   cage + foot full-screen terminal (default, verified path on this board)
  sway      wlroots compositor, software rendered; bar, screenshots, tiling
  xfce      X11 + lightdm (EXPERIMENTAL: the greeter was never verified here)

There is no GPU acceleration on this configuration: see docs/GRAPHICS.md.
Use --session <name> to install one.
EOF
  exit 0
fi

[[ -n "$SESSION" ]] || die "Pick a session: --session console|sway|xfce (or --list)."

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
    echo "== Installing sway (software rendered)"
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

  *) die "Unknown session '$SESSION'. Use --list." ;;
esac
