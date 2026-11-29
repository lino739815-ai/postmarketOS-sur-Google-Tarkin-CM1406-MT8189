#!/bin/bash
# package-fit.sh - wrap Image + board DTB into a FIT depthcharge can boot.
#
#   DTB=/path/mt8189-tarkin.dtb [TARKIN_ML_TAG=...] kernel/mainline/scripts/package-fit.sh
#
# Produces, in $TARKIN_ML_ART:
#   kernel-<tag>.fit        the FIT (kernel_noload, lz4, plus the DTB)
#   kernel-<tag>.cmdline    the kernel command line to go with it
#   kernel-<tag>.its        the source of the FIT, for review
#   kernel-<tag>.sha256     SHA256 of the FIT
#
# What it refuses to do:
#   * build a FIT whose DTB does not contain the board compatible;
#   * build a FIT bigger than the slot (depthcharge reads a fixed-size blob);
#   * write anywhere except $TARKIN_ML_ART.
#
# Depthcharge picks a FIT configuration by the "compatible" list of the board it
# runs on. Getting that wrong yields "missing OS" with no further explanation,
# so it is checked here rather than discovered on the machine.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ML_ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ML_ROOT/lib-mainline.sh"

if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then
  sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi

IMG="${IMG:-$TARKIN_ML_OUT/arch/arm64/boot/Image}"
DTB="${DTB:-}"
TAG="${TARKIN_ML_TAG:-$(date -u +%Y%m%dT%H%M%SZ)}"

say()  { printf '== %s\n' "$*"; }
info() { printf '   %s\n' "$*"; }
die()  { printf '[-] %s\n' "$*" >&2; exit 1; }

[[ -n "$DTB" ]] || die "DTB=... is required (the board device tree to embed)"
[[ -f "$IMG" ]] || die "no kernel Image at $IMG (build it first, or set IMG=...)"
[[ -f "$DTB" ]] || die "no DTB at $DTB"
for t in dtc lz4 sha256sum awk; do
  command -v "$t" >/dev/null 2>&1 || die "missing tool: $t (apt install device-tree-compiler lz4)"
done

say "Checking the DTB describes the board"
tarkin_ml_dtb_has_compat "$DTB" "$TARKIN_ML_COMPAT" \
  || die "$DTB has no \"$TARKIN_ML_COMPAT\": depthcharge would not select this configuration."
# Both strings must be there: the board one for selection, the SoC one for sanity.
tarkin_ml_dtb_has_compat "$DTB" "$TARKIN_ML_SOC_COMPAT" \
  || die "$DTB has no \"$TARKIN_ML_SOC_COMPAT\": this is not an MT8189 device tree."

mkdir -p "$TARKIN_ML_ART"
W="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-fit.XXXXXX")"
trap 'rm -rf "$W"' EXIT

say "Compressing the kernel (lz4, depthcharge applies no decompressor of its own)"
lz4 -q -9 -f "$IMG" "$W/Image.lz4"
cp "$DTB" "$W/tarkin.dtb"

cat > "$W/image.its" <<ITS
/dts-v1/;
/ {
	description = "Tarkin mainline $TAG";
	#address-cells = <1>;
	images {
		kernel {
			description = "Linux $TAG";
			data = /incbin/("Image.lz4");
			type = "kernel_noload";
			arch = "arm64";
			os = "linux";
			compression = "lz4";
			load = <0>;
			entry = <0>;
		};
		fdt-1 {
			description = "$(basename "$DTB")";
			data = /incbin/("tarkin.dtb");
			type = "flat_dt";
			arch = "arm64";
			compression = "none";
		};
	};
	configurations {
		default = "conf-1";
		conf-1 {
			/*
			 * Order matters: depthcharge walks this list and picks the
			 * first configuration whose compatible string it recognises.
			 */
			compatible = "$TARKIN_ML_COMPAT", "$TARKIN_ML_SOC_COMPAT";
			description = "Tarkin mainline $TAG";
			kernel = "kernel";
			fdt = "fdt-1";
		};
	};
};
ITS

say "Building the FIT"
( cd "$W" && dtc -q -I dts -O dtb -o image.fit image.its ) || die "dtc failed on the ITS"

size="$(stat -c %s "$W/image.fit")"
limit=$((TARKIN_ML_SLOT_SECTORS * 512))
info "FIT: $(tarkin_human "$size")"
(( size <= limit )) || die "the FIT ($size bytes) exceeds the slot ($limit bytes)."

# The FIT must itself contain the board string: a sanity check on the output,
# not on the intent.
LC_ALL=C grep -qaF "$TARKIN_ML_COMPAT" "$W/image.fit" \
  || die "the produced FIT does not contain \"$TARKIN_ML_COMPAT\" (internal error)."

cp "$W/image.fit" "$TARKIN_ML_ART/kernel-$TAG.fit"
cp "$W/image.its" "$TARKIN_ML_ART/kernel-$TAG.its"
# The command line is written without a root= UUID: it is filled in by
# scripts/kernel-select.sh --install, which knows the stick's p2 UUID.
{
  echo "# Tarkin mainline $TAG"
  echo "# root= is replaced by scripts/kernel-select.sh with the stick's p2 PARTUUID."
  echo "# Do not add panic=N to a stable kernel line; it is required here."
  echo "$TARKIN_ML_CMDLINE_TEMPLATE"
} > "$TARKIN_ML_ART/kernel-$TAG.cmdline"
( cd "$TARKIN_ML_ART" && sha256sum "kernel-$TAG.fit" > "kernel-$TAG.fit.sha256" )

info "artifacts:"
info "  $TARKIN_ML_ART/kernel-$TAG.fit"
info "  $TARKIN_ML_ART/kernel-$TAG.cmdline"
info "  $TARKIN_ML_ART/kernel-$TAG.its"
info "  $TARKIN_ML_ART/kernel-$TAG.fit.sha256"
echo
echo "Next, on the Chromebook (the stick carries no kernel yet):"
echo "  sudo bash scripts/kernel-select.sh --install $TARKIN_ML_ART/kernel-$TAG.fit"
echo "  sudo bash scripts/kernel-select.sh --arm"
echo
echo "Nothing here proves this kernel boots. See docs/KERNEL-MAINLINE.md §8 for"
echo "the stop conditions, and docs/BOOT-SELECTION.md for the return path."
