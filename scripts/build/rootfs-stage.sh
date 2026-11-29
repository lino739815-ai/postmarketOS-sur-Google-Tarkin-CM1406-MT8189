#!/bin/bash
# rootfs-stage.sh - build the Tarkin rootfs tree offline, without a boot.
#
#   sudo bash scripts/build/rootfs-stage.sh --base alpine-minirootfs.tar.gz \
#        --out dist/rootfs [--keymap fr] [--user tarkin]
#
# --base is REQUIRED, and it is a real aarch64 Alpine minirootfs. This script
# does not invent a userspace: it extracts the distribution, then overlays this
# repository's rootfs/ tree on top of it (services, tools, device init, console).
# Overlaying onto an empty skeleton would produce a directory that looks like a
# rootfs and is not one -- no init, no shell, no libc -- and the failure would
# only appear on the Chromebook. So there is no second mode.
#
# CI passes the minirootfs it downloaded; a person staging a tree by hand passes
# the same file from dl-cdn.alpinelinux.org (docs/PHASE9-BUILD.md).
#
# It does not need root: chown is skipped unless running as root, and the
# package list is written but not installed. Package installation (apk) is a
# separate step, because it needs network and a package database.
#
# Exit codes: 0 ok, 1 failure, 2 usage, 3 missing input.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib-tarkin.sh
. "$REPO_ROOT/scripts/lib-tarkin.sh"

OUT=""
BASE=""
KEYMAP="$TARKIN_DEFAULT_KEYMAP"
USER_NAME="$TARKIN_USER"

die()  { printf '[-] %s\n' "$*" >&2; exit 1; }
say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out)     OUT="${2:?--out needs a path}"; shift 2 ;;
    --base)    BASE="${2:?--base needs a tarball}"; shift 2 ;;
    --keymap)  KEYMAP="${2:?--keymap needs a layout}"; shift 2 ;;
    --user)    USER_NAME="${2:?--user needs a name}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *)         die "unknown option: $1" ;;
  esac
done

[[ -n "$OUT" ]] || die "--out is required"
[[ -n "$BASE" ]] || die "--base is required: this script extracts a real Alpine rootfs, it does not invent one (see --help)"
[[ -e "$OUT" ]] && die "$OUT already exists: remove it first (this script never reuses a tree)"

step "Root filesystem stage"
say "   output : $OUT"
say "   user   : $USER_NAME"
say "   keymap : $KEYMAP"

# Checked BEFORE anything is created: a failed run must not leave a directory
# that a later step could mistake for a staged rootfs.
[[ -s "$BASE" ]] || { printf '[-] base tarball not found or empty: %s\n' "$BASE" >&2; exit 3; }

mkdir -p "$OUT" || die "cannot create $OUT"

say "   base   : $BASE"
# bsdtar first (it restores xattrs and handles the Alpine tarball's device
# nodes when run as root); GNU tar otherwise.
if command -v bsdtar >/dev/null 2>&1; then
  bsdtar -xpf "$BASE" -C "$OUT" || die "extracting $BASE failed"
else
  tar -xpf "$BASE" -C "$OUT" 2>/dev/null || tar -xpf "$BASE" -C "$OUT" --no-same-owner \
    || die "extracting $BASE failed"
fi
# Sanity: a real Alpine base has these. If they are missing the tarball is not
# what was asked for, and pretending otherwise would produce a tree that fails
# much later, on the Chromebook.
for f in etc/passwd etc/inittab bin/sh; do
  [[ -e "$OUT/$f" ]] || die "$BASE does not look like an Alpine minirootfs: no $f"
done
# Directories a running system mounts over; they must exist even before that.
for d in dev/pts dev/shm run/lock proc sys tmp var/log var/tmp mnt root home; do
  mkdir -p "$OUT/$d"
done
chmod 1777 "$OUT/tmp" "$OUT/var/tmp" 2>/dev/null || true
# /lib must be a real directory: the module loader and modprobe read /lib, not
# /usr/lib, and the firmware loader has no /usr/lib in its search path at all.
mkdir -p "$OUT"/{lib/modules,lib/firmware,lib/firmware/updates,lib/modules-load.d} \
         "$OUT"/{sbin,bin,usr/bin,usr/sbin,usr/lib,usr/local/bin,usr/local/libexec}

step "Overlaying the Tarkin configuration tree"
# rootfs/ carries the services, the console, the UCM profile, the sysctl and the
# helper scripts. It is copied over the base, never the other way round.
cp -R --no-preserve=ownership "$REPO_ROOT/rootfs/." "$OUT/" || die "copying rootfs/ failed"

# The installer substitutes @TARKIN_USER@; so does this stage, for the same
# reason: the service files must know the account name.
while IFS= read -r f; do
  grep -q '@TARKIN_USER@' "$f" 2>/dev/null || continue
  sed -i "s|@TARKIN_USER@|$USER_NAME|g" "$f"
done < <(grep -rl '@TARKIN_USER@' "$OUT/etc" "$OUT/usr" 2>/dev/null || true)

# Console defaults, in the one file the console service reads.
mkdir -p "$OUT/etc/tarkin"
printf 'XKB_DEFAULT_LAYOUT=%s\nTARKIN_SESSION=terminal\n' "$KEYMAP" > "$OUT/etc/tarkin/console.env"

# The account the services run as.
if ! grep -q "^$USER_NAME:" "$OUT/etc/passwd" 2>/dev/null; then
  say "   creating the $USER_NAME account"
  printf '%s:x:1000:1000::/home/%s:/bin/sh\n' "$USER_NAME" "$USER_NAME" >> "$OUT/etc/passwd"
  printf '%s:x:1000:\n' "$USER_NAME" >> "$OUT/etc/group"
  printf '%s:!::0:::::\n' "$USER_NAME" >> "$OUT/etc/shadow"
  mkdir -p "$OUT/home/$USER_NAME"
fi

step "Writing the package list the device will install"
# The list is data, not an installation: apk runs on the Chromebook, where the
# mirror, the architecture and the keys are real.
# shellcheck source=../../packages/manifest.sh
. "$REPO_ROOT/packages/manifest.sh"
mkdir -p "$OUT/etc/tarkin"
# Names only, one per line. The manifest variables are multi-line; the obvious
# spelling of this -- splitting a block that also contains the comment header on
# spaces -- turns every word of the header into a package name, so apk is asked
# for "no such package: expects," and the build fails much later, in CI, on a
# line that looks unrelated. The header is therefore written separately, and
# only the variables are split.
{
  printf '%s\n' "$TARKIN_PKGS_MANDATORY" "$TARKIN_PKGS_AUDIO" \
    "$TARKIN_PKGS_NETWORK" "$TARKIN_PKGS_TOOLS" \
    | tr -s '[:space:]' '\n' | grep -vE '^[[:space:]]*(#|$)' | sort -u
} > "$OUT/etc/tarkin/packages.names"
{
  echo "# Packages this image expects, in install order."
  echo "# Installed on the device by install/install-usb.sh (apk), not by CI:"
  echo "# a cross-built package set would not be the one the user's mirror serves."
  cat "$OUT/etc/tarkin/packages.names"
} > "$OUT/etc/tarkin/packages.list"
rm -f "$OUT/etc/tarkin/packages.names"

# apk repository and architecture, so the device does not have to guess.
#
# The base minirootfs ships its own repositories file, pinned to the release it
# came from; that file is kept rather than overwritten, because rewriting it to
# "latest-stable" would let a later `apk upgrade` move an installed system to a
# different Alpine release than the one it was built against. What is enforced
# is only that `community` is listed: several mandatory packages live there
# (cage, mesa-*, foot) and without it the install would fail one by one.
mkdir -p "$OUT/etc/apk"
if [[ ! -f "$OUT/etc/apk/repositories" ]]; then
  cat > "$OUT/etc/apk/repositories" <<'REPOS'
# Written by scripts/build/rootfs-stage.sh because the base had no list.
# The installer rewrites these with the mirror it actually used.
https://dl-cdn.alpinelinux.org/alpine/latest-stable/main
https://dl-cdn.alpinelinux.org/alpine/latest-stable/community
REPOS
fi
if ! grep -q 'community' "$OUT/etc/apk/repositories"; then
  say "   [warn] the base lists no community repository: adding it"
  first="$(grep -m1 -E '^https?://' "$OUT/etc/apk/repositories" || true)"
  if [[ -n "$first" ]]; then
    printf '%s\n' "${first%/main}/community" >> "$OUT/etc/apk/repositories"
  else
    printf 'https://dl-cdn.alpinelinux.org/alpine/latest-stable/community\n' \
      >> "$OUT/etc/apk/repositories"
  fi
fi
[[ -f "$OUT/etc/apk/arch" ]] || printf 'aarch64\n' > "$OUT/etc/apk/arch"

step "Permissions and links"
# Alpine is not usr-merged (alpine-baselayout creates real directories), so the
# stage asserts that /lib is a directory and does NOT turn it into a symlink.
[[ -d "$OUT/lib" && ! -L "$OUT/lib" ]] || die "$OUT/lib is not a real directory: the module loaders read /lib only"
say "   [ok] /lib is a real directory"

( cd "$OUT" && find . -path ./proc -prune -o -path ./sys -prune -o -type f -print ) | while read -r f; do
  case "$f" in
    ./usr/local/bin/*|./usr/local/sbin/*|./usr/local/libexec/*|./etc/init.d/*|./etc/local.d/*.start|./etc/periodic/*/*)
      chmod 755 "$OUT/$f" ;;
  esac
done

if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
  ( cd "$OUT" && find . -path ./proc -prune -o -print ) | while read -r f; do
    chown -h 0:0 "$OUT/$f" 2>/dev/null || true
  done
fi

step "Validating the staged tree"
ERRORS=0
ok()  { printf '   [ok]   %s\n' "$*"; }
bad() { printf '   [FAIL] %s\n' "$*"; ERRORS=$((ERRORS + 1)); }

[[ -x "$OUT/sbin/init" || -x "$OUT/init" ]] && ok "init present" || {
  if (( COMPLETE )); then bad "no /sbin/init: the system would not boot"; else say "   [info] no init (incomplete tree, as expected)"; fi
}
[[ -d "$OUT/lib" && ! -L "$OUT/lib" ]] && ok "/lib is real" || bad "/lib must be a real directory"
[[ -d "$OUT/etc/init.d" ]] && ok "OpenRC service directory present" || bad "no /etc/init.d"
for s in tarkin-console tarkin-firstboot tarkin-bootcheck; do
  [[ -f "$OUT/etc/init.d/$s" ]] && ok "service $s" || bad "service $s is missing"
done
for b in tarkin-console tarkin-diag tarkin-wifi tarkin-update; do
  [[ -x "$OUT/usr/local/bin/$b" ]] && ok "tool $b" || bad "tool $b is missing or not executable"
done
[[ -s "$OUT/etc/tarkin/packages.list" ]] && ok "package list ($(wc -l < "$OUT/etc/tarkin/packages.list") entries)" \
  || bad "no package list"
[[ -s "$OUT/etc/apk/arch" ]] && ok "apk architecture: $(cat "$OUT/etc/apk/arch")" || bad "no /etc/apk/arch"
# The console service must be in a runlevel, or nothing appears on the screen.
if [[ -L "$OUT/etc/runlevels/default/tarkin-console" || -f "$OUT/etc/runlevels/default/tarkin-console" ]]; then
  ok "tarkin-console enabled in the default runlevel"
else
  say "   [info] tarkin-console is enabled by the installer (rootfs/ ships no runlevels)"
fi

if (( ERRORS )); then
  printf '\n== %d check(s) failed\n' "$ERRORS" >&2
  exit 1
fi
printf '\n== staged %s (%s), %d check(s) passed\n' "$OUT" \
  "$(du -sh "$OUT" 2>/dev/null | awk '{print $1}')" "$((ERRORS + 1))"
true
