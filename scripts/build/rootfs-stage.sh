#!/bin/bash
# scripts/build/rootfs-stage.sh - stage a postmarketOS rootfs from an Alpine
# aarch64 minirootfs, then overlay the Tarkin files.
#
#   sudo bash scripts/build/rootfs-stage.sh \
#       --base alpine-minirootfs-*-aarch64.tar.gz \
#       --out dist/rootfs \
#       --keymap us \
#       --user tarkin
#
# CI-only tooling: this is never invoked on a Chromebook. It assembles the
# rootfs tarball that the image job packs and the USB installer later extracts.
#
# Needs root (for chown). No block device is touched.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

BASE=""
OUT=""
KEYMAP="us"
USER="tarkin"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base)  BASE="${2:?missing value for $1}"; shift 2 ;;
    --out)   OUT="${2:?missing value for $1}"; shift 2 ;;
    --keymap) KEYMAP="${2:?missing value for $1}"; shift 2 ;;
    --user)  USER="${2:?missing value for $1}"; shift 2 ;;
    -h|--help)
      sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ -n "$BASE" && -f "$BASE" ]] || { echo "rootfs-stage: --base must be an existing tarball" >&2; exit 1; }
[[ -n "$OUT" ]] || { echo "rootfs-stage: --out is required" >&2; exit 1; }
[[ "$EUID" -eq 0 ]] || { echo "rootfs-stage: needs root (chown)" >&2; exit 1; }

MNT="$(mktemp -d)"
trap 'rm -rf "$MNT"' EXIT

echo "== Extracting Alpine minirootfs $BASE into $MNT"
tar -xzf "$BASE" -C "$MNT"

echo "== Overlaying Tarkin files"
cp -R --no-preserve=ownership "$ROOT/rootfs/." "$MNT/"

# Replace @TARKIN_USER@ in service files
while IFS= read -r f; do
  grep -q '@TARKIN_USER@' "$f" 2>/dev/null || continue
  sed -i "s|@TARKIN_USER@|$USER|g" "$f"
done < <(grep -rl '@TARKIN_USER@' "$MNT/etc" 2>/dev/null || true)

# Fix ownership and permissions
cd "$ROOT/rootfs"
find . -type f -print0 | while IFS= read -r -d '' f; do
  chown 0:0 "$MNT/$f"
  case "$f" in
    ./usr/local/bin/*|./usr/local/sbin/*|./usr/local/libexec/*|./etc/init.d/*|./etc/local.d/*.start)
      chmod 755 "$MNT/$f" ;;
    *) chmod 644 "$MNT/$f" ;;
  esac
done
find . -type l -print0 | while IFS= read -r -d '' f; do
  chown -h 0:0 "$MNT/$f"
done

# Record the packages that were installed (from the manifest)
MANIFEST="$ROOT/packages/manifest.sh"
if [[ -r "$MANIFEST" ]]; then
  mkdir -p "$MNT/etc/tarkin"
  {
    echo "# Tarkin package manifest (recorded by rootfs-stage.sh)"
    grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$MANIFEST" \
      | grep -E '^TARKIN_PKGS_' \
      | sed 's/=.*//' \
      | while read -r var; do
          eval "echo \$$var" | tr ' ' '\n'
        done \
      | sort -u
  } > "$MNT/etc/tarkin/packages.list"
fi

# Keyboard layout
mkdir -p "$MNT/etc/tarkin"
printf 'XKB_DEFAULT_LAYOUT=%s\nTARKIN_USER=%s\nTARKIN_SESSION=terminal\n' "$KEYMAP" "$USER" > "$MNT/etc/tarkin/console.env"
chmod 644 "$MNT/etc/tarkin/console.env"

echo "== Moving staged rootfs to $OUT"
mkdir -p "$OUT"
# Move everything from MNT to OUT, preserving hidden files
mv "$MNT"/.* "$OUT/" 2>/dev/null || true
mv "$MNT"/* "$OUT/" 2>/dev/null || true

echo "== Rootfs staged at $OUT"
