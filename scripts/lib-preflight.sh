# shellcheck shell=bash
# lib-preflight.sh - every check that must pass before the first byte is written.
#

LIB_PREFLIGHT_VERSION="1"
# Phase 13's contract is that the user types one command, so the preparation
# that used to be three separate scripts (preflight-tarkin.sh, extract-kernel.sh,
# repack-kernel.sh) now runs inside the installer. This file is that
# preparation, and it has one property that matters:
#
#   NOTHING HERE WRITES TO ANY DEVICE.
#
# Everything it does is a read (the device tree, the partition table, the
# kernel partition, the devkeys) or a write into a temporary directory that the
# installer cleans up. So when a check fails, the answer is always "nothing was
# changed" -- and the installer can say that truthfully.
#
# The checks run in the order a human would do them, and stop at the first thing
# that cannot work, because a later check's result is meaningless without an
# earlier one (there is no point validating a FIT in a kernel partition we could
# not identify).

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
# Each check appends to PF_FAIL / PF_WARN and keeps a list of what was checked,
# so the installer can print one honest report at the end.
PF_FAIL=0
PF_WARN=0
PF_OK=()
PF_BAD=()
PF_SOFT=()

pf_ok()   { PF_OK+=("$*");   printf '  [ok]   %s\n' "$*"; }
pf_bad()  { PF_BAD+=("$*");  PF_FAIL=$((PF_FAIL + 1)); printf '  [FAIL] %s\n' "$*"; }
pf_warn() { PF_SOFT+=("$*"); PF_WARN=$((PF_WARN + 1)); printf '  [warn] %s\n' "$*"; }
pf_info() { printf '         %s\n' "$*"; }

# ---------------------------------------------------------------------------
# 1. This machine
# ---------------------------------------------------------------------------
# tarkin_pf_machine: board identity and the architecture of the kernel we are
# about to sign.
tarkin_pf_machine() {
  local compat model
  # The board test is the one thing that must not be skipped: a kernel partition
  # from another board carries another board's device tree, and a stick built
  # from it boots with no display, no keyboard and no eMMC.
  if [[ "${FORCE_BOARD:-0}" == 1 ]]; then
    pf_warn "board check overridden with FORCE_BOARD=1: assuming this is a CM1406"
  else
    if tarkin_board_is_tarkin; then
      pf_ok "board is google,tarkin (ASUS Chromebook CM1406, MT8189)"
    else
      pf_bad "$RC_MSG"
    fi
  fi
  compat="$(tarkin_board_compatible 2>/dev/null || true)"
  [[ -n "$compat" ]] && pf_info "compatible: $compat"
  model="$(tr -d '\0' < "${DEVICETREE_DIR:-/proc/device-tree}/model" 2>/dev/null || true)"
  [[ -n "$model" ]] && pf_info "model: $model"

  if tarkin_arch_is_aarch64; then
    pf_ok "this is an aarch64 machine ($(uname -m))"
  else
    pf_bad "this is not an aarch64 machine ($(uname -m)): the CM1406 is aarch64, and a kernel signed here would be for the wrong architecture"
  fi
  pf_info "kernel: $(tarkin_running_kernel_version)"
}

# ---------------------------------------------------------------------------
# 2. The tools, before anything else touches a disk
# ---------------------------------------------------------------------------
# The list is the union of what every stage needs, checked once, up front.
# "The partitioning worked and then the kernel step found mkfs missing" is a
# half-written stick; this is the check that prevents it.
TARKIN_PF_COMMANDS=(
  cgpt futility rootdev crossystem
  dd blockdev blkid findmnt mountpoint umount mount sync
  mkfs.ext4 bsdtar chroot unshare
  sha256sum awk sed grep od cut tr stat mktemp
  curl
)

tarkin_pf_tools() {
  local c miss=()
  for c in "${TARKIN_PF_COMMANDS[@]}"; do
    command -v "$c" >/dev/null 2>&1 || miss+=("$c")
  done
  if (( ${#miss[@]} == 0 )); then
    pf_ok "all ${#TARKIN_PF_COMMANDS[@]} required commands are present"
  else
    pf_bad "missing command(s): ${miss[*]}"
    pf_info "On ChromeOS these ship in the base image; outside it (a container, a"
    pf_info "chroot) they must be installed. Nothing is written until they are."
  fi
  # python3 is NOT required: the on-device path is shell and awk, because
  # ChromeOS does not have python3. When it is there, the stricter Phase 11
  # verifier runs; when it is not, the report says so.
  if command -v python3 >/dev/null 2>&1; then
    pf_info "python3 present: the Phase 11 verifier will be used"
  else
    pf_info "python3 absent: verification will use futility only, and will say so"
  fi
}

# ---------------------------------------------------------------------------
# 3. The signing material
# ---------------------------------------------------------------------------
# The devkeys are the whole reason this works without a Linux PC. There is no
# substitute for them and no workaround: a kernel partition signed with anything
# else is rejected by the firmware before it looks at the kernel.
tarkin_pf_keys() {
  local what
  if tarkin_vboot_ready; then
    pf_ok "developer signing keys are readable ($KB)"
    pf_info "they prove the FORMAT is right; whether this board's GBB trusts"
    pf_info "the subkey is a property of the machine and is not checked here"
  else
    what="$(rc_last)"
    pf_bad "cannot sign a kernel on this machine: $what"
    pf_info "There is no workaround. Enable Developer Mode and check that"
    pf_info "/usr/share/vboot/devkeys/ exists; if this ChromeOS build does not"
    pf_info "ship it, no stick can be built here at all."
  fi
}

# ---------------------------------------------------------------------------
# 4. The kernel we are going to sign
# ---------------------------------------------------------------------------
tarkin_pf_kernel_source() {
  local part
  if ! part="$(tarkin_stock_kernel_partition)"; then
    pf_bad "cannot identify the running ChromeOS kernel partition: $(rc_last)"
    return 0
  fi
  TARKIN_PF_KERNEL_PART="$part"
  pf_ok "ChromeOS kernel partition: $part (derived from rootdev, root_num - 1)"

  # LIB_MODULES and LIB_FIRMWARE point at the running system's trees. They are
  # variables so that a test can provide a fixture; production never sets them.
  local mods="${LIB_MODULES:-/lib/modules}/$(tarkin_running_kernel_version)"
  if [[ -d "$mods" ]]; then
    pf_ok "kernel modules for $(tarkin_running_kernel_version) are present"
  else
    pf_bad "no $mods: the installer copies those to the stick, and without them the system has no drivers at all"
  fi
  if [[ -d "${LIB_FIRMWARE:-/lib/firmware}" ]]; then
    pf_ok "/lib/firmware is present (Wi-Fi and Bluetooth)"
  else
    pf_warn "/lib/firmware is missing: the stick will have no Wi-Fi or Bluetooth"
  fi
}

# ---------------------------------------------------------------------------
# 5. Developer Mode and the firmware switches
# ---------------------------------------------------------------------------
# Read only. The installer sets the boot switches later, after every other check
# has passed; changing them for an install that then fails would leave the
# machine with USB boot allowed and nothing to boot.
tarkin_pf_devmode() {
  local dev signed
  if ! command -v crossystem >/dev/null 2>&1; then
    pf_warn "crossystem not found: cannot report Developer Mode or the USB boot switches"
    return 0
  fi
  dev="$(crossystem devsw_boot 2>/dev/null || echo '?')"
  if [[ "$dev" == 1 ]]; then
    pf_ok "Developer Mode is on (devsw_boot=1)"
  else
    pf_bad "Developer Mode is off (devsw_boot=$dev): the devkeys are not readable and USB boot is not allowed"
  fi
  signed="$(crossystem dev_boot_signed_only 2>/dev/null || echo '?')"
  pf_info "dev_boot_signed_only=$signed (the installer sets it to 0 before booting)"
  local n
  for n in dev_boot_external dev_boot_usb; do
    local v
    v="$(crossystem "$n" 2>/dev/null || true)"
    [[ -n "$v" ]] && pf_info "$n=$v"
  done
}

# ---------------------------------------------------------------------------
# 6. Disk space and network
# ---------------------------------------------------------------------------
tarkin_pf_space() {
  local av tmp
  tmp="${TMPDIR:-/var/tmp}"
  av="$(df -Pk "$tmp" 2>/dev/null | awk 'NR == 2 { print $4 }')"
  av="${av:-0}"
  if (( av >= 900 * 1024 )); then
    pf_ok "$tmp has $((av / 1024)) MiB free"
  else
    pf_bad "$tmp has only $((av / 1024)) MiB free; the rootfs needs about 900 MiB"
  fi
}

tarkin_pf_network() {
  local u
  # ALLOW_NO_PKGS=1 is documented as "skip the network check", and a user who
  # sets it has accepted a stick with only the Alpine base. Failing the
  # preflight anyway was the preflight disagreeing with the manual, which is
  # worse than either behaviour on its own.
  if [[ "${ALLOW_NO_PKGS:-0}" == 1 ]]; then
    pf_warn "network check skipped (ALLOW_NO_PKGS=1): the stick will have no on-screen terminal"
    return 0
  fi
  # The postmarketOS mirror comes from the mirror list; a literal fallback here
  # would be a second, drifting definition of it.
  for u in "https://dl-cdn.alpinelinux.org/alpine/" "${TARKIN_PMOS_MIRRORS[0]:-https://mirror.postmarketos.org/postmarketos}"; do
    if curl -sSI --connect-timeout 8 --max-time 15 "$u" >/dev/null 2>&1; then
      pf_ok "$u is reachable"
    else
      pf_bad "$u is not reachable: connect ChromeOS to the internet first"
    fi
  done
}

# ---------------------------------------------------------------------------
# The whole gate
# ---------------------------------------------------------------------------
# tarkin_preflight: 0 when every hard check passed. Prints a report either way.
# Writes nothing outside $TMPDIR.
tarkin_preflight() {
  PF_FAIL=0; PF_WARN=0; PF_OK=(); PF_BAD=(); PF_SOFT=()
  TARKIN_PF_KERNEL_PART=""

  echo "== Preflight (read-only: nothing is written to any device)"
  echo "-- This machine"
  tarkin_pf_machine
  echo "-- Tools"
  tarkin_pf_tools
  echo "-- Signing material"
  tarkin_pf_keys
  echo "-- Kernel to sign"
  tarkin_pf_kernel_source
  echo "-- Developer Mode and firmware"
  tarkin_pf_devmode
  echo "-- Space and network"
  tarkin_pf_space
  tarkin_pf_network
  echo
  if (( PF_FAIL > 0 )); then
    echo "== Preflight: $PF_FAIL problem(s), $PF_WARN warning(s)."
    echo "   Nothing has been written, and nothing will be until these are fixed."
    return 1
  fi
  echo "== Preflight: OK ($PF_WARN warning(s))."
  return 0
}
