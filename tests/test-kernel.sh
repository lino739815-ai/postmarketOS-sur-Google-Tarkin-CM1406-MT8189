#!/bin/bash
# test-kernel.sh - reproducibility of the kernel set, offline.
#
# What is testable without a CM1406: that the manifest format is stable, that
# two runs over the same tree produce the same bytes, that a changed file is
# detected, that a stale module tree is rejected, and that the scripts never
# touch the internal disk. What is NOT testable: whether the kernel boots.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=../scripts/lib-kernel.sh
. "$ROOT/scripts/lib-kernel.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-kernel-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
SYNC="$ROOT/scripts/kernel-sync.sh"

# A stick root with the kernel set where the booted system reads it.
#
# This fixture used to be built at usr/lib/modules, i.e. derived from the
# installer rather than from Alpine, so it could only ever agree with the bug.
# It now follows alpinelinux/aports: /lib is a real directory.
make_root() {
  local r="$1" ver="$2"
  mkdir -p "$r/lib/modules/$ver/kernel/drivers/net/wireless/mediatek" \
           "$r/lib/firmware/updates/mediatek/mt7925" "$r/etc/tarkin"
  printf 'ko' > "$r/lib/modules/$ver/kernel/drivers/net/wireless/mediatek/mt7925e.ko"
  printf 'fw' > "$r/lib/firmware/updates/mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin"
  printf '%s\n' "$ver" > "$r/etc/tarkin/kernel-release"
}

test_manifest_is_deterministic() {
  local r="$TMP/r1"
  make_root "$r" 6.6.147
  tarkin_kernel_parts 6.6.147 "$TMP/m1" "$r"
  tarkin_kernel_parts 6.6.147 "$TMP/m2" "$r"
  cmp -s "$TMP/m1" "$TMP/m2" || { echo "two runs produced different manifests"; return 1; }
  grep -q 'lib/modules/6.6.147/kernel/drivers/net/wireless/mediatek/mt7925e.ko' "$TMP/m1" \
    || { echo "the module is not in the manifest"; return 1; }
  # the format is fixed: sha256, size, path
  awk 'length($1) != 64 || $1 !~ /^[0-9a-f]+$/ || $3 == "" { exit 1 }' "$TMP/m1" \
    || { echo "manifest line format is wrong"; return 1; }
}

test_manifest_detects_change() {
  local r="$TMP/r2"
  make_root "$r" 6.6.147
  tarkin_kernel_parts 6.6.147 "$TMP/base" "$r"
  printf 'different' > "$r/lib/firmware/updates/mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin"
  tarkin_kernel_parts 6.6.147 "$TMP/changed" "$r"
  if cmp -s "$TMP/base" "$TMP/changed"; then
    echo "a modified firmware file did not change the manifest"; return 1
  fi
  # exactly one line differs
  local n
  n="$(diff "$TMP/base" "$TMP/changed" | grep -c '^[<>]')"
  [[ "$n" == 2 ]] || { echo "expected one changed file, got $n lines"; return 1; }
}

test_required_lists_are_not_empty() {
  [[ -n "$TARKIN_KERNEL_MODULES_REQUIRED" ]] || { echo "no required module list"; return 1; }
  [[ -n "$TARKIN_KERNEL_FIRMWARE_REQUIRED" ]] || { echo "no required firmware list"; return 1; }
}

test_required_modules_present_helper() {
  local r="$TMP/r3"
  make_root "$r" 6.6.147
  # Only mt7925e exists: the helper must list the others, not crash.
  local out
  out="$(tarkin_kernel_modules_present 6.6.147 "$r" 2>&1)" && { echo "helper accepted a partial set"; return 1; }
  printf '%s' "$out" | grep -q 'missing module: mtk_drm' || { echo "helper did not name a missing module"; return 1; }
  if printf '%s' "$out" | grep -q 'missing module: mt7925e'; then
    echo "helper reported a module that is present"; return 1
  fi
}

test_firmware_helper() {
  local r="$TMP/r4"
  make_root "$r" 6.6.147
  tarkin_kernel_firmware_present "$r" >/dev/null 2>&1 && { echo "helper accepted missing firmware"; return 1; }
  printf 'x' > "$r/lib/firmware/updates/mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin"
  printf 'x' > "$r/lib/firmware/updates/mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin"
  tarkin_kernel_firmware_present "$r" >/dev/null 2>&1 || { echo "helper rejected a complete firmware set"; return 1; }
}

test_modules_required_cover_the_hardware() {
  # Every subsystem this project claims must appear in the required list, or the
  # reproducibility check would pass on a stick that cannot do the job.
  local need m
  for need in MT7925E:mt7925e MediaTek-DRM:mtk_drm DSI:mtk_dsi RT5650:snd_soc_rt5650 EC:cros_ec_spi; do
    m="${need#*:}"
    grep -qx "$m" <<<"$TARKIN_KERNEL_MODULES_REQUIRED" \
      || { echo "required module list has no $m"; return 1; }
  done
}

test_sync_never_touches_internal_disk() {
  local f="$SYNC"
  if grep -nE '(dd|mkfs[^ ]*|wipefs|cgpt (create|boot))[^|]*(/dev/mmcblk|/dev/nvme)' "$f" >/dev/null; then
    echo "kernel-sync.sh writes to an internal disk"; return 1
  fi
  assert_grep 'tarkin_is_safe_usb_disk' "$f" "the update path does not validate the device"
  assert_grep 'mount -o ro' "$f" "the verify path does not mount read-only"
}

test_repair_has_kernel_only_mode() {
  assert_grep '--kernel-only' "$ROOT/scripts/repair-boot.sh" "repair-boot has no kernel-only mode"
  assert_grep 'KERNEL_ONLY' "$ROOT/scripts/repair-boot.sh" "the mode is not implemented"
  assert_grep '--kernel-only' "$SYNC" "kernel-sync does not use the kernel-only mode"
}

test_manifest_paths_are_absolute_in_repo() {
  # A path starting with / in the manifest is what make_verify compare; a
  # relative one would silently never match.
  local r="$TMP/r5"
  make_root "$r" 6.6.147
  tarkin_kernel_parts 6.6.147 "$TMP/abs" "$r"
  if grep -q '^[0-9a-f]\{64\}  *[0-9]*  /' "$TMP/abs"; then
    echo "manifest paths must be relative to the root"; return 1
  fi
}

test_sync_help_runs_unprivileged() {
  # --help must not require root: it is the first thing a user runs.
  bash "$SYNC" --help >/dev/null 2>&1 || { echo "kernel-sync.sh --help failed"; return 1; }
  # No mode must be a usage error. "if cmd; then" keeps the non-zero status out
  # of errexit-free but status-visible contexts.
  if bash "$SYNC" >/dev/null 2>&1; then
    echo "kernel-sync.sh with no mode exited 0"; return 1
  fi
  return 0
}

echo "== Kernel reproducibility (offline)"
t_run "the manifest is byte-identical across runs" test_manifest_is_deterministic
t_run "a changed file is detected, and only that file" test_manifest_detects_change
t_run "required module and firmware lists exist" test_required_lists_are_not_empty
t_run "the module helper names what is missing" test_required_modules_present_helper
t_run "the firmware helper accepts a complete set" test_firmware_helper
t_run "the required list covers every claimed subsystem" test_modules_required_cover_the_hardware
t_run "kernel-sync never writes to an internal disk" test_sync_never_touches_internal_disk
t_run "repair-boot has a kernel-only mode, used by sync" test_repair_has_kernel_only_mode
t_run "manifest paths are root-relative" test_manifest_paths_are_absolute_in_repo
t_run "kernel-sync --help works without root" test_sync_help_runs_unprivileged

echo
t_summary
