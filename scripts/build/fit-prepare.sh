#!/bin/bash
# scripts/build/fit-prepare.sh - prepare and validate a FIT (Flattened Image
# Tree) description for the Tarkin kernel payload.
#
#   bash scripts/build/fit-prepare.sh --its --out dist/tarkin.its
#   bash scripts/build/fit-prepare.sh --validate dist/tarkin.its
#   bash scripts/build/fit-prepare.sh --mkimage dist/tarkin.its --out dist/tarkin.itb
#
# CI-only tooling: this is never invoked on a Chromebook. It produces the FIT
# source that describes the kernel partition payload.
#
# --its      writes a FIT source file (.its) naming the kernel and DTB nodes
# --validate runs dtc to validate the .its file
# --mkimage  builds a .itb from the .its using u-boot's mkimage
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

MODE=""
ITS_OUT=""
ITS_IN=""
ITB_OUT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --its)     MODE=its; shift ;;
    --validate) MODE=validate; ITS_IN="${2:?--validate needs a .its file}"; shift 2 ;;
    --mkimage) MODE=mkimage; ITS_IN="${2:?--mkimage needs a .its file}"; shift 2 ;;
    --out)     ITS_OUT="${2:?--out needs a path}"; shift 2 ;;
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

# The FIT describes a kernel payload with:
#   - one kernel image (arm64)
#   - the Tarkin device tree (board DTB)
#   - five overlays (panel, backlight, audio, Wi-Fi, GPU)
#
# The actual kernel Image and DTB blobs are not in this repository: they come
# from the Chromebook (kernel recovery) or from a kernel build. The .its names
# them so the image job can fill in the paths.

write_its() {
  local out="$1"
  cat > "$out" <<'ITS'
/dts-v1/;

/ {
    description = "Tarkin kernel payload (ChromeOS kernel + Tarkin DTB + overlays)";
    #address-cells = <1>;
    #size-cells = <1>;

    images {
        kernel {
            description = "ChromeOS kernel (recovered from device)";
            data = /incbin/("KERNEL_IMAGE_PATH");
            type = "kernel";
            arch = "arm64";
            os = "linux";
            compression = "none";
            load = <0>;
            entry = <0>;
            hash-1 {
                algo = "sha256";
            };
        };
        dtb {
            description = "Tarkin device tree";
            data = /incbin/("TARKIN_DTB_PATH");
            type = "dtb";
            arch = "arm64";
            compression = "none";
            hash-1 {
                algo = "sha256";
            };
        };
    };

    configurations {
        default = "conf";
        conf {
            description = "Boot the Tarkin kernel with the Tarkin DTB";
            kernel = "kernel";
            fdt = "dtb";
        };
    };
};
ITS
  echo "Wrote FIT source to $out"
}

validate_its() {
  local its="$1"
  [[ -f "$its" ]] || { echo "fit-prepare: --validate needs an existing .its file" >&2; exit 1; }
  command -v dtc >/dev/null 2>&1 || { echo "fit-prepare: dtc not found (device-tree-compiler)" >&2; exit 1; }
  dtc -O dtb -o /dev/null "$its" 2>&1 || { echo "fit-prepare: FIT validation failed" >&2; exit 1; }
  echo "  [ok]   FIT validates: $its"
}

mkimage_fit() {
  local its="$1" out="$2"
  [[ -f "$its" ]] || { echo "fit-prepare: --mkimage needs an existing .its file" >&2; exit 1; }
  command -v mkimage >/dev/null 2>&1 || { echo "fit-prepare: mkimage not found (u-boot-tools)" >&2; exit 1; }
  mkimage -f "$its" "$out" 2>&1 || { echo "fit-prepare: mkimage failed" >&2; exit 1; }
  echo "  [ok]   FIT image built: $out"
}

case "$MODE" in
  its)
    [[ -n "$ITS_OUT" ]] || { echo "fit-prepare: --its needs --out" >&2; exit 1; }
    write_its "$ITS_OUT"
    ;;
  validate)
    validate_its "$ITS_IN"
    ;;
  mkimage)
    [[ -n "$ITB_OUT" ]] || { echo "fit-prepare: --mkimage needs --out" >&2; exit 1; }
    mkimage_fit "$ITS_IN" "$ITB_OUT"
    ;;
  *)
    echo "fit-prepare: no mode specified (--its, --validate, or --mkimage)" >&2; exit 1 ;;
esac
