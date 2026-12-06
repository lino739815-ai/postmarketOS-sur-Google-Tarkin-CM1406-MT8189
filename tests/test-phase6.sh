#!/bin/bash
# test-phase6.sh - the phase-6 deliverables: inventory and validators.
#
# No hardware, no network, no root. These tests check that the scripts are
# read-only, that their self-tests catch what they claim, and that a wrong
# artefact is refused. They never assert anything about the CM1406 itself:
# that is what scripts/hardware/inventory.sh is for, on the board.
#
#   tests/test-phase6.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

INV="$ROOT/scripts/hardware/inventory.sh"
VK="$ROOT/scripts/validate/kernel.sh"
VD="$ROOT/scripts/validate/dtb.sh"
DOCS=("$ROOT/docs/HARDWARE_TESTING.md" "$ROOT/docs/BOOT_COMPATIBILITY.md")

# --- files and shape ----------------------------------------------------------

test_files_exist() {
  local f rc=0
  for f in "$INV" "$VK" "$VD" "${DOCS[@]}"; do
    [[ -f "$f" ]] || { echo "missing ${f#"$ROOT"/}"; rc=1; }
    [[ "$f" == *.md ]] || { [[ -x "$f" ]] || { echo "${f#"$ROOT"/} is not executable"; rc=1; }; }
  done
  return $rc
}

test_syntax() {
  bash -n "$INV" || { echo "inventory.sh: bash syntax"; return 1; }
  bash -n "$VK"  || { echo "kernel.sh: bash syntax"; return 1; }
  bash -n "$VD"  || { echo "dtb.sh: bash syntax"; return 1; }
  return 0
}

# --- read-only guarantee ------------------------------------------------------
# The inventory must not contain a write verb aimed at a device or a mount.
# This is a static check on the source, and it is the one that matters: the
# script is meant to be run on the user's only Chromebook.
test_inventory_is_read_only() {
  local bad=0 pat
  # destructive verbs that must never appear in the inventory
  # '> */dev/' would also match '2>/dev/null', so the redirections are spelled
  # out: a write to a block or char device, with or without quotes.
  for pat in 'mount ' 'umount' 'mkfs' 'dd if=' 'dd of=' 'flashrom' 'cgpt add' 'cgpt repair' \
             'rm -rf' '>[ ]*"[^"]*/dev/' '[^2]>>[ ]*/dev/' 'tee [^|]*/dev/' \
             'modprobe' 'insmod' 'rmmod' 'reboot' 'shutdown' 'systemctl ' 'apk add' \
             'chmod ' 'chown '; do
    if grep -qE -- "$pat" "$INV"; then echo "inventory.sh contains '$pat'"; bad=1; fi
  done
  return $bad
}

test_inventory_declares_its_intent() {
  grep -q 'read-only' "$INV" || { echo "the header does not say it is read-only"; return 1; }
  grep -q 'Nothing is written outside --out' "$INV" || { echo "the write policy is not stated"; return 1; }
  return 0
}

test_inventory_runs_offboard() {
  # Off-board it must still produce a dump and exit 3, never 0 and never crash.
  local out rc
  out="$(bash "$INV" 2>&1)"
  rc=$?
  [[ $rc -eq 3 ]] || { echo "expected exit 3 off-board, got $rc"; return 1; }
  case "$out" in
    *"this is NOT a google,tarkin board"*) ;;
    *) echo "it did not say that this is not a tarkin board"; return 1 ;;
  esac
  case "$out" in
    *"== done"*) ;;
    *) echo "the dump did not complete"; return 1 ;;
  esac
  return 0
}

test_inventory_json_parses() {
  command -v python3 >/dev/null 2>&1 || { echo "python3 missing"; return 1; }
  local tmp rc
  tmp="$(mktemp -d)"
  bash "$INV" --json "$tmp/inv.json" >/dev/null 2>&1
  rc=$?
  [[ $rc -eq 3 ]] || { echo "unexpected exit $rc"; rm -rf "$tmp"; return 1; }
  python3 - "$tmp/inv.json" <<'PY' || { rm -rf "$tmp"; return 1; }
import json, sys
d = json.load(open(sys.argv[1]))
for k in ("schema", "timestamp_utc", "kernel.uname-r", "cpu.arch", "board.is_tarkin"):
    assert k in d, "missing key %s" % k
assert d["schema"] == "tarkin-inventory/1"
PY
  rm -rf "$tmp"
  return 0
}

# --- validators ---------------------------------------------------------------

test_kernel_self_test() {
  bash "$VK" --self-test >/dev/null 2>&1 || { echo "kernel.sh --self-test failed"; return 1; }
  return 0
}

test_dtb_self_test() {
  bash "$VD" --self-test >/dev/null 2>&1 || { echo "dtb.sh --self-test failed"; return 1; }
  return 0
}

test_kernel_rejects_garbage() {
  local tmp rc
  tmp="$(mktemp -d)"
  printf 'this is not a kernel' > "$tmp/fake"
  bash "$VK" "$tmp/fake" >/dev/null 2>&1
  rc=$?
  rm -rf "$tmp"
  [[ $rc -ne 0 ]] || { echo "an 18-byte file was accepted as an Image"; return 1; }
  return 0
}

test_dtb_rejects_garbage() {
  local tmp rc
  tmp="$(mktemp -d)"
  printf 'this is not a dtb' > "$tmp/fake.dtb"
  bash "$VD" "$tmp/fake.dtb" >/dev/null 2>&1
  rc=$?
  rm -rf "$tmp"
  [[ $rc -ne 0 ]] || { echo "an 18-byte file was accepted as a DTB"; return 1; }
  return 0
}

test_kernel_config_gate_is_real() {
  # A config naming the drivers must pass, one without them must fail: this
  # proves the gate reads the file instead of returning a constant.
  command -v python3 >/dev/null 2>&1 || { echo "python3 missing"; return 1; }
  local tmp
  tmp="$(mktemp -d)"
  python3 - "$tmp/good.img" <<'PY'
import struct, sys
h = bytearray(64)
struct.pack_into("<Q", h, 8, 0)
h[56:60] = b"ARMd"
open(sys.argv[1], "wb").write(bytes(h) + b"\0" * (2 * 1024 * 1024))
PY
  cat > "$tmp/good.config" <<'EOF'
CONFIG_ARM64=y
CONFIG_ARCH_MEDIATEK=y
CONFIG_DRM=y
CONFIG_DRM_MEDIATEK=m
CONFIG_DRM_PANFROST=m
CONFIG_DRM_PANEL_EDP=m
CONFIG_MMC=y
CONFIG_MMC_MTK=y
CONFIG_I2C_MT65XX=y
CONFIG_MTK_PMIC_WRAP=y
CONFIG_SPMI=y
CONFIG_REGULATOR_MT6359=y
CONFIG_MTK_IOMMU=y
CONFIG_MTK_SMI=y
CONFIG_SERIAL_8250_MT6577=y
CONFIG_PM_DEVFREQ=y
CONFIG_OF=y
CONFIG_PINCTRL=y
CONFIG_COMMON_CLK=y
CONFIG_ARM64_ERRATUM_843419=y
EOF
  local rc_good rc_bad
  bash "$VK" "$tmp/good.img" --config "$tmp/good.config" >/dev/null 2>&1; rc_good=$?
  bash "$VK" "$tmp/good.img" --config "$tmp/good.config" >/dev/null 2>&1
  printf 'CONFIG_ARM64=y\n' > "$tmp/bad.config"
  bash "$VK" "$tmp/good.img" --config "$tmp/bad.config" >/dev/null 2>&1; rc_bad=$?
  rm -rf "$tmp"
  [[ $rc_good -eq 0 ]] || { echo "a complete config was rejected (rc=$rc_good)"; return 1; }
  [[ $rc_bad -ne 0 ]] || { echo "an empty config was accepted"; return 1; }
  return 0
}

# --- documentation ------------------------------------------------------------

test_docs_have_commands() {
  local doc f rc=0
  for doc in "${DOCS[@]}"; do
    [[ -f "$doc" ]] || continue
    f="$(basename "$doc")"
    grep -q '```' "$doc" || { echo "$f has no code blocks"; rc=1; }
  done
  return $rc
}

test_docs_do_not_claim_hardware_tested() {
  # Every doc in this project must keep saying that nothing was run on a board.
  local doc bad=0
  for doc in "${DOCS[@]}"; do
    [[ -f "$doc" ]] || continue
    if grep -qiE 'we (have )?tested on (the )?(chromebook|cm1406)|booted on the (cm1406|chromebook)' "$doc"; then
      echo "$(basename "$doc") claims a hardware test"; bad=1
    fi
  done
  return $bad
}

test_testing_doc_lists_safe_and_unsafe() {
  grep -qi 'read-only' "$ROOT/docs/HARDWARE_TESTING.md" || { echo "no read-only section"; return 1; }
  grep -qiE 'do NOT|must not|interdit' "$ROOT/docs/HARDWARE_TESTING.md" || { echo "no prohibitions"; return 1; }
  return 0
}

# --- runner -------------------------------------------------------------------

echo "== phase 6: hardware preparation"
t_run "deliverables exist and are executable"            test_files_exist
t_run "scripts parse"                                    test_syntax
t_run "inventory contains no destructive verb"           test_inventory_is_read_only
t_run "inventory states its read-only policy"            test_inventory_declares_its_intent
t_run "inventory runs off-board and says so (exit 3)"    test_inventory_runs_offboard
t_run "inventory --json emits valid JSON"                test_inventory_json_parses
t_run "kernel.sh self-test passes"                       test_kernel_self_test
t_run "dtb.sh self-test passes"                          test_dtb_self_test
t_run "kernel.sh rejects a non-Image"                    test_kernel_rejects_garbage
t_run "dtb.sh rejects a non-DTB"                         test_dtb_rejects_garbage
t_run "kernel config gate accepts and refuses correctly" test_kernel_config_gate_is_real
t_run "docs contain runnable command blocks"             test_docs_have_commands
t_run "docs never claim a hardware test"                 test_docs_do_not_claim_hardware_tested
t_run "HARDWARE_TESTING.md has safe/unsafe sections"     test_testing_doc_lists_safe_and_unsafe

t_summary
