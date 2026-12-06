#!/bin/bash
# install-modules.sh - put the EXPERIMENTAL kernel's modules on a Tarkin stick.
#
#   sudo bash install-modules.sh --stick /dev/sdX --moddir /path/to/modroot
#   sudo bash install-modules.sh --mount /mnt/tarkin   --moddir /path/to/modroot
#
# The modules of the mainline kernel land in /lib/modules/<release>/ next to
# the ChromeOS ones. /lib, not /usr/lib: Alpine is not usr-merged, and modprobe
# reads /lib/modules only (see scripts/lib-modules.sh). That is safe because the
# releases differ
# (e.g. 7.3.0-rc6 vs 6.6.147), but it is only safe as long as nothing removes
# the ChromeOS tree: kernel-sync.sh does exactly that (it prunes every release
# that is not the running one), so the two tools must not be used blind.
# This script therefore:
#   * refuses to touch a ChromeOS module directory (it only adds a new release);
#   * strips the build/ and source/ symlinks (they point at a tree the stick does
#     not have, and some tools follow them);
#   * runs depmod inside the stick, not on the host;
#   * records the release in /etc/tarkin/mainline-releases so that the next
#     kernel-sync.sh --update can tell it apart from a stale tree.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
REPO_ROOT="$(dirname "$(dirname "$ML_ROOT")")"
# shellcheck source=/dev/null
. "$REPO_ROOT/scripts/lib-chromeos.sh"
# shellcheck source=/dev/null
. "$REPO_ROOT/scripts/lib-tarkin.sh"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

STICK=""
MOUNTED=""
MODDIR=""
YES=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --stick)  STICK="${2:?--stick needs a device}"; shift 2 ;;
    --mount)  MOUNTED="${2:?--mount needs a directory}"; shift 2 ;;
    --moddir) MODDIR="${2:?--moddir needs the modules_install tree}"; shift 2 ;;
    -y|--yes) YES=1; shift ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ $EUID -eq 0 ]] || { echo "[-] run with sudo" >&2; exit 1; }
[[ -n "$MODDIR" ]] || { echo "[-] --moddir is required (the INSTALL_MOD_PATH tree)" >&2; exit 2; }
[[ -d "$MODDIR/lib/modules" ]] || { printf '[-] %s has no lib/modules\n' "$MODDIR" >&2; exit 1; }

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

# --- mount ------------------------------------------------------------------
MNT="$MOUNTED"
CREATED=0
if [[ -z "$MNT" ]]; then
  [[ -n "$STICK" ]] || die "give --stick /dev/sdX or --mount /path"
  [[ -b "$STICK" ]] || die "$STICK is not a block device"
  why="$(tarkin_is_safe_usb_disk "$STICK" 2>&1)" || die "Refusing $STICK: $why"
  MNT="$(mktemp -d /tmp/tarkin-modules.XXXXXX)"
  CREATED=1
  mount "${STICK}2" "$MNT" 2>/dev/null || mount "${STICK}p2" "$MNT" 2>/dev/null \
    || die "cannot mount partition 2 of $STICK"
fi
cleanup() { if (( CREATED )); then umount "$MNT" 2>/dev/null || true; rmdir "$MNT" 2>/dev/null || true; fi; }
trap cleanup EXIT

[[ -d "$MNT/etc/tarkin" ]] || die "$MNT is not a Tarkin root (no /etc/tarkin)"
CHROMEOS_REL="$(tr -d ' \n' < "$MNT/etc/tarkin/kernel-release" 2>/dev/null || true)"

# Releases present in the moddir tree (usually exactly one).
mapfile -t RELEASES < <(find "$MODDIR/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)
(( ${#RELEASES[@]} )) || die "no module directory in $MODDIR/lib/modules"
[[ ${#RELEASES[@]} -eq 1 ]] || die "expected one release in --moddir, found: ${RELEASES[*]}"
REL="${RELEASES[0]}"

say "Installing modules for $REL"
if [[ "$REL" == "$CHROMEOS_REL" ]]; then
  die "release $REL is the ChromeOS kernel's own release: this would overwrite it."
fi
if [[ -d "$MNT/lib/modules/$REL" ]]; then
  info "replacing the existing $REL tree (same release, newer build)"
  if (( ! YES )); then
    printf '   Overwrite /lib/modules/%s on the stick? [y/N] ' "$REL"
    read -r a
    [[ "$a" == y || "$a" == Y ]] || die "aborted."
  fi
  rm -rf "$MNT/lib/modules/$REL"
fi
mkdir -p "$MNT/lib/modules"
cp -a "$MODDIR/lib/modules/$REL" "$MNT/lib/modules/"
# The symlinks point into a build tree that does not exist on the stick.
rm -f "$MNT/lib/modules/$REL/build" "$MNT/lib/modules/$REL/source"
chown -R 0:0 "$MNT/lib/modules/$REL"

say "Running depmod inside the stick"
if command -v chroot >/dev/null 2>&1 && [[ -x "$MNT/sbin/depmod" || -x "$MNT/usr/sbin/depmod" ]]; then
  if chroot "$MNT" /sbin/depmod "$REL" 2>/dev/null || chroot "$MNT" /usr/sbin/depmod "$REL"; then
    info "depmod done in the chroot"
  else
    info "depmod failed in the chroot; the kernel will load modules by path, which still works"
  fi
elif command -v depmod >/dev/null 2>&1; then
  depmod -b "$MNT" "$REL" && info "depmod -b done on the host"
else
  info "no depmod available: modules.conf will be missing, loading by name may fail"
fi

# Record it, so the next kernel-sync.sh --update knows this tree is deliberate.
REC="$MNT/etc/tarkin/mainline-releases"
touch "$REC"
grep -qxF "$REL" "$REC" 2>/dev/null || printf '%s\n' "$REL" >> "$REC"
chmod 644 "$REC"
info "recorded in /etc/tarkin/mainline-releases"

# And teach the loader to prefer it only when the experimental kernel is the one
# running: modprobe already keys on uname -r, so nothing else is needed. Say it,
# because it is the question everyone asks next.
say "Done"
info "ChromeOS modules kept: ${CHROMEOS_REL:-unknown}"
info "Experimental modules: $REL"
cat <<'NOTE'

   Reminder: scripts/kernel-sync.sh --update PRUNES every module tree that is
   not the running kernel's release. Run it in ChromeOS only when you have
   decided to abandon the experimental kernel; otherwise use
   scripts/kernel-select.sh --park and keep both trees.
NOTE
