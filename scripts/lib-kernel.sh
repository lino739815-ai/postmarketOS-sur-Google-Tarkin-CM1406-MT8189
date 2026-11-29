# shellcheck shell=bash
# shellcheck disable=SC2034  # every constant here is consumed by a sourcing script
# lib-kernel.sh - one definition of "the kernel set" for the CM1406 stick.
#
# The kernel is not built here: it comes from ChromeOS. What *this* file makes
# reproducible is the set of things that must travel with it, so that a stick can
# be re-provisioned after a ChromeOS update and verified against a manifest.
#
# Sourced by scripts/kernel-sync.sh, install/install-usb.sh and tests/test-kernel.sh.
#
# What is hashed, and why:
#   - /lib/modules/<ver>/       : modules must match the running kernel exactly
#   - /lib/firmware/            : MT7925 + display + GPU blobs
#   - the FIT image             : the kernel+DTB+DTBOs bundle, as signed
# What is NOT hashed: the signing keys (not part of the payload) and the command
# line (it is ours, not ChromeOS's, and scripts/set-cmdline.sh changes it).

# Device tree of the board, as booted (ChromeOS devicetree is a merged tree).
TARKIN_DT_PATH="/sys/firmware/devicetree/base"

# Modules without which the stick is unusable. A missing one means the copied
# kernel set is wrong for this machine, not that the build is broken.
TARKIN_KERNEL_MODULES_REQUIRED="
mt7925e
mtk_drm
mtk_dsi
mtk_mutex
cros_ec_spi
cros_ec_keyb
i2c_hid
hid_multitouch
snd_soc_rt5650
snd_soc_mt8189
"

# Modules that are nice to have; their absence degrades a feature (reported, not fatal).
TARKIN_KERNEL_MODULES_OPTIONAL="
mt7925_common
mt7921_common
mt76_connac_lib
cros_ec_typec
elan_i2c
ucsi_ccg
hci_uart
btusb
"

# Firmware the board needs to be a computer at all.
TARKIN_KERNEL_FIRMWARE_REQUIRED="
mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin
mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin
mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin
"

# Where the kernel pieces live once installed on the stick.
#
# These two paths are defined ONCE, in lib-modules.sh, because they are not a
# matter of taste: the kernel's firmware loader and Alpine's modprobe read
# /lib/..., and Alpine is not usr-merged. See the header of that file for the
# three sources (v6.6 firmware_loader/main.c, kmod meson.build,
# alpine-baselayout) that fix them.
# shellcheck source=lib-modules.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib-modules.sh"
TARKIN_KERNEL_MANIFEST="/etc/tarkin/kernel-manifest"

# tarkin_kernel_version: the kernel version of the running ChromeOS.
tarkin_kernel_version() { uname -r; }

# tarkin_kernel_parts <ver> <outfile> [root]: write a deterministic listing of
# the set. Format: <sha256>  <size>  <path>, path relative to <root> (default /),
# sorted with LC_ALL=C so two machines compare byte for byte.
tarkin_kernel_parts() {
  local ver="$1" out="$2" root="${3:-/}"
  root="${root%/}"
  : > "$out"
  {
    # modules of this exact version
    find "$root$TARKIN_MODULES_DIR/$ver" -type f 2>/dev/null
    # firmware this project controls (the update path) ...
    find "$root$TARKIN_FIRMWARE_DIR" -type f 2>/dev/null
    # ... and the vendor firmware ChromeOS ships, recorded under its own path
    find "$root/lib/firmware" -maxdepth 3 -type f 2>/dev/null
  } | sed "s|^$root||" | LC_ALL=C sort -u | while IFS= read -r rel; do
    local p="$root$rel"
    [[ -f "$p" ]] || continue
    printf '%s  %10d  %s\n' \
      "$(sha256sum "$p" | awk '{print $1}')" "$(stat -c %s "$p")" "${rel#/}"
  done >> "$out"
}

# tarkin_kernel_summary <manifest>: human summary of a manifest file
tarkin_kernel_summary() {
  local m="$1"
  [[ -f "$m" ]] || { echo "no manifest: $m"; return 1; }
  printf 'files: %s\n' "$(grep -c . "$m")"
  printf 'bytes: %s\n' "$(awk '{s += $2} END {print s + 0}' "$m")"
  printf 'modules: %s\n' "$(grep -c "/lib/modules/" "$m" || true)"
  printf 'firmware: %s\n' "$(grep -c "/firmware/" "$m" || true)"
}

# tarkin_kernel_modules_present <ver> <root>: check the required module list.
# Modules may be built in (no .ko) and still satisfy the requirement; the check
# accepts a /sys/module entry when it runs on the board itself.
tarkin_kernel_modules_present() {
  local ver="$1" root="${2:-}" m f ok=0
  for m in $TARKIN_KERNEL_MODULES_REQUIRED; do
    if ls "$root/$TARKIN_MODULES_DIR/$ver"/kernel/**/"$m".ko* >/dev/null 2>&1 \
       || find "$root/$TARKIN_MODULES_DIR/$ver" -name "$m.ko*" -print -quit 2>/dev/null | grep -q . \
       || [[ -d "/sys/module/$m" ]]; then
      continue
    fi
    printf 'missing module: %s\n' "$m"
    ok=1
  done
  return $ok
}

# tarkin_kernel_firmware_present <root>: check the required firmware list.
tarkin_kernel_firmware_present() {
  local root="${1:-}" f ok=0
  for f in $TARKIN_KERNEL_FIRMWARE_REQUIRED; do
    if [[ -s "$root/$TARKIN_FIRMWARE_DIR/$f" || -s "$root/lib/firmware/$f" ]]; then continue; fi
    printf 'missing firmware: %s\n' "$f"
    ok=1
  done
  return $ok
}
