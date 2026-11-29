# shellcheck shell=bash
# shellcheck disable=SC2034  # every TARKIN_ML_* constant is read by the scripts that source this file
# lib-mainline.sh - constants and helpers for the EXPERIMENTAL mainline kernel.
#
# This file is shared by:
#   kernel/mainline/*.sh        (fetch/series/build/package, run on a build host)
#   scripts/kernel-select.sh    (arm the experimental slot on a stick)
#   tests/test-kernel-mainline.sh
#
# Nothing here touches the stable path: the ChromeOS kernel, its modules, its DTB
# and its boot method stay exactly as phase 1 and 2 left them.

# --- identity -----------------------------------------------------------------

# Kernel version targeted by the experiment. Pinned to the tree quigon's patches
# were cut from (docs/QUIGON-ANALYSIS.md §3 measures this from their pre-image
# blob hashes, it is not a guess). linux-next, because the MT8189
# device trees and clocks are not in a release yet.
TARKIN_ML_BASE_DEFAULT="next-20261008"
TARKIN_ML_BASE_URL="https://git.kernel.org/pub/scm/linux/kernel/git/next/linux-next.git"
TARKIN_ML_BASE_TAG="next-20261008"

# Board, as the firmware knows it.
TARKIN_ML_COMPAT="google,tarkin"
TARKIN_ML_SOC_COMPAT="mediatek,mt8189"

# Where the build happens. Outside the repository on purpose: a kernel tree is
# ~2 GB and must never land in a commit.
TARKIN_ML_BUILD_ROOT="${TARKIN_ML_BUILD_ROOT:-$HOME/tarkin-kernel}"
TARKIN_ML_SRC="${TARKIN_ML_SRC:-$TARKIN_ML_BUILD_ROOT/src}"
TARKIN_ML_OUT="${TARKIN_ML_OUT:-$TARKIN_ML_BUILD_ROOT/out}"
TARKIN_ML_ART="${TARKIN_ML_ART:-$TARKIN_ML_BUILD_ROOT/artifacts}"

# --- boot slot ----------------------------------------------------------------

# Partition 3 of the stick: the experimental kernel. 64 MiB like p1, because
# depthcharge is happiest with the stock geometry.
TARKIN_ML_SLOT=3
TARKIN_ML_SLOT_LABEL="KERN-EXP"
TARKIN_ML_SLOT_SECTORS=131072
# Priority while armed, and the value the ChromeOS kernel is dropped to meanwhile.
TARKIN_ML_PRIO_ARMED=15
TARKIN_ML_PRIO_STABLE_DURING_TEST=10
TARKIN_ML_PRIO_PARKED=4
# One try, never marked successful: a failed boot hands the machine back.
TARKIN_ML_TRIES=1

# Kernel command line of the experimental kernel. Deliberately different from
# TARKIN_CMDLINE: root is addressed by PARTUUID (the slot is not at PARTNROFF +1),
# panic=5 reboots instead of freezing, the watchdog is armed early, and the
# *_ignore_unused flags stop the kernel from gating clocks the firmware left on.
TARKIN_ML_CMDLINE_TEMPLATE='console=tty0 loglevel=7 panic=5 mtk_wdt.start_timeout=31 clk_ignore_unused pd_ignore_unused regulator_ignore_unused irqchip.gicv3_pseudo_nmi=1 root=PARTUUID=%ROOTUUID% rootwait rw'

# --- helpers ------------------------------------------------------------------

tarkin_ml_compat() { printf '%s' "$TARKIN_ML_COMPAT"; }

# tarkin_ml_cmdline <root-partuuid>
tarkin_ml_cmdline() {
  local uuid="${1:?root partition uuid required}"
  printf '%s\n' "${TARKIN_ML_CMDLINE_TEMPLATE//%ROOTUUID%/$uuid}"
}

# tarkin_ml_series <dir>: list the .series files, in order, one per line.
tarkin_ml_series() {
  local d="${1:?series dir}"
  find "$d" -maxdepth 1 -name '*.series' -print 2>/dev/null | LC_ALL=C sort
}

# tarkin_ml_series_entries <file>: the patch URLs of a series file, comments and
# blank lines removed.
tarkin_ml_series_entries() {
  local f="${1:?series file}"
  [[ -f "$f" ]] || return 0
  sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$f" | grep -v '^$' || true
}

# tarkin_ml_kernel_config_ok <config-file>: the options the experiment needs.
# Returns a list of missing symbols on stderr, non-zero if any is missing.
tarkin_ml_kernel_config_ok() {
  local cfg="${1:?config file}" sym val missing=0 line
  [[ -f "$cfg" ]] || { printf 'no such config: %s\n' "$cfg"; return 1; }
  while read -r line; do
    [[ -n "$line" ]] || continue
    # "SYM=VAL" exactly; read with IFS would strip the '=' into $val and make
    # every symbol look absent, which is a silent false negative.
    sym="${line%%=*}"
    val="${line#*=}"
    if ! grep -qxE "CONFIG_${sym}=${val}" "$cfg"; then
      printf 'missing CONFIG_%s=%s\n' "$sym" "$val"
      missing=1
    fi
  done <<'SYMS'
DRM=y
DRM_PANFROST=y
DRM_MEDIATEK=y
PINCTRL_MT8189=y
ARM_MEDIATEK_CPUFREQ_HW=y
MTK_THERMAL=y
PSTORE=y
PSTORE_RAM=y
SERIAL_8250_MT6577=y
MEDIATEK_WATCHDOG=y
CROS_EC=y
CROS_EC_SPI=y
KEYBOARD_CROS_EC=m
I2C_HID_OF_ELAN=m
MT7921E=m
PHY_MTK_XSPHY=y
PCI=y
PCIE_MEDIATEK_GEN3=y
SYMS
  return $missing
}

# tarkin_ml_dtb_has_compat <dtb> <compatible>: a real check, not a grep on
# names: the string must be present in the DTB itself.
tarkin_ml_dtb_has_compat() {
  local dtb="${1:?dtb}" want="${2:?compatible}"
  [[ -f "$dtb" ]] || { printf 'no such dtb: %s\n' "$dtb"; return 1; }
  # The DTB stores property strings NUL-terminated; compatible lists keep them
  # back to back. LC_ALL=C grep -c on a binary file with -a is enough and needs
  # no dtc.
  LC_ALL=C grep -qaF "$want" "$dtb" || { printf '%s does not contain "%s"\n' "$dtb" "$want"; return 1; }
}

# tarkin_ml_slot_device <disk>: device node of the experimental partition.
tarkin_ml_slot_device() {
  # shellcheck source=lib-chromeos.sh
  printf '%s\n' "$(tarkin_part "${1:?disk}" "$TARKIN_ML_SLOT")"
}

# tarkin_ml_slot_exists <disk>
tarkin_ml_slot_exists() {
  local dev
  dev="$(tarkin_ml_slot_device "$1")"
  [[ -b "$dev" ]]
}

# tarkin_ml_slot_type <disk>: the GPT type of slot 3, empty when absent.
tarkin_ml_slot_type() {
  cgpt show -i "$TARKIN_ML_SLOT" -t "$1" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true
}
