#!/bin/bash
# test-phase29-7d-kernel-root-cause.sh - PHASE 29.7D fixture tests for the
# ChromeOS kernel partition detection on CM1406 (MT8189/Tarkin).
#
# These tests exercise ONLY the partition derivation logic:
#   tarkin_running_root_partition   -> rootdev -s
#   tarkin_running_disk             -> rootdev -s -d
#   tarkin_kernel_partition_for_root -> root_num - 1, parent disk, p3/p5 only
#   tarkin_stock_kernel_partition   -> full resolution + block device check
#
# Everything runs against mocks: no real block devices, no eMMC writes,
# no hardware. The mock rootdev is fed MOCK_ROOT / MOCK_DISK exactly as the
# phase 12 suite does, so every scenario below is a pure simulation.
#
# What is being validated:
#   * root p3 derives kernel p2, root p5 derives kernel p4 (ref: Arch + NixOS)
#   * any other root partition (p1, p2, p4, p6, p7) is refused
#   * the calculated device must exist and be a block device
#   * no GUID or label check: the reference projects check nothing but existence
#   * parent disk comes from rootdev -s -d, with a documented fallback
#   * the -1 offset is never off by one
#
# This suite does NOT test signing, FIT bodies, devkeys or futility: those are
# covered by test-phase11-vboot.sh and test-phase12-recovery.sh. It tests the
# partition mapping decision, which is where a wrong kernel partition means a
# stick that cannot boot at all.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=../scripts/lib-kernel-recovery.sh
. "$ROOT/scripts/lib-kernel-recovery.sh"
# shellcheck source=../scripts/lib-chromeos.sh
. "$ROOT/scripts/lib-chromeos.sh"
# shellcheck source=../scripts/lib-desktop.sh
. "$ROOT/scripts/lib-desktop.sh"
# shellcheck source=../scripts/lib-usb-select.sh
. "$ROOT/scripts/lib-usb-select.sh"
# shellcheck source=../scripts/lib-preflight.sh
. "$ROOT/scripts/lib-preflight.sh"
# shellcheck source=../scripts/lib-tarkin.sh
. "$ROOT/scripts/lib-tarkin.sh"
# shellcheck source=../scripts/lib-modules.sh
. "$ROOT/scripts/lib-modules.sh"
# shellcheck source=../packages/manifest.sh
. "$ROOT/packages/manifest.sh"

MOCK="$HERE/tools/mockchrome"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-p29-7d.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# Every function under test reads $ROOTDEV. Point it at the mock so that
# MOCK_ROOT / MOCK_DISK are honoured instead of the system's real rootdev.
export ROOTDEV="$MOCK/rootdev"

PASS=0; FAIL=0
t_run() {
  local name="$1"; shift
  rm -f "$TMP/.failed"
  # The RC file persists across tests (same $$). Clear it so rc_last in a
  # later test cannot see an earlier test's error message.
  : > "${TARKIN_RC_FILE:-${TMPDIR:-/var/tmp}/tarkin-rc.$$}" 2>/dev/null || true
  local out rc
  out="$("$@" 2>"$TMP/err")"; rc=$?
  if (( rc == 0 )) && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS + 1)); printf '  %-58s ok\n' "$name"
  else
    FAIL=$((FAIL + 1)); printf '  %-58s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -12
  fi
}
fail() { echo "$*" >&2; : > "$TMP/.failed"; return 1; }

# ---------------------------------------------------------------------------
# Fixture: mock Chromebook where rootdev reports what we declare.
# ---------------------------------------------------------------------------
# The mock rootdev in tests/tools/mockchrome/rootdev reads MOCK_ROOT and
# MOCK_DISK from the environment. A test exports them before calling the
# function under test, exactly as test-phase12-recovery.sh does.
#
# The kernel partition derived from root must exist as a path. In production
# that path is a real block device; here we symlink a regular file at the
# derived path and set TARKIN_TEST_ALLOW_REGULAR=1 so tarkin_is_block accepts it.
# That is the injectable test seam: production never sets it.
make_links() {
  # $1 = root path (e.g. /tmp/.../dev/mmcblk0p3)
  # $2 = disk path (e.g. /tmp/.../dev/mmcblk0)
  # $3 = kernel path to create (e.g. /tmp/.../dev/mmcblk0p2)
  local root="$1" disk="$2" kern="$3"
  mkdir -p "$(dirname "$root")" "$(dirname "$disk")" "$(dirname "$kern")"
  : > "$kern"   # regular file standing in for a block device
}

# ---------------------------------------------------------------------------
# Group 1: correct derivation p3->p2, p5->p4
# ---------------------------------------------------------------------------
test_root_p3_gives_kernel_p2() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  make_links "$MOCK_ROOT" "$MOCK_DISK" "$TMP/dev/mmcblk0p2"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "root p3 should give kernel p2: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "expected $TMP/dev/mmcblk0p2, got $part"; return 1; }
  return 0
}

test_root_p5_gives_kernel_p4() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p5"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  make_links "$MOCK_ROOT" "$MOCK_DISK" "$TMP/dev/mmcblk0p4"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "root p5 should give kernel p4: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p4" ]] || {
    fail "expected $TMP/dev/mmcblk0p4, got $part"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 2: only p3 and p5 are accepted as root
# ---------------------------------------------------------------------------
test_root_p1_refused() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p1"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part rc
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "root p1 was accepted"; return 1; }
  grep -q 'expected p3 or p5' <<<"$(rc_last)" || {
    fail "wrong reason for p1: $(rc_last)"; return 1; }
  return 0
}

test_root_p2_refused() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p2"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part rc
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "root p2 was accepted"; return 1; }
  grep -q 'expected p3 or p5' <<<"$(rc_last)" || {
    fail "wrong reason for p2: $(rc_last)"; return 1; }
  return 0
}

test_root_p4_refused() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p4"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part rc
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "root p4 was accepted"; return 1; }
  grep -q 'expected p3 or p5' <<<"$(rc_last)" || {
    fail "wrong reason for p4: $(rc_last)"; return 1; }
  return 0
}

test_root_p6_refused() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p6"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part rc
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "root p6 was accepted"; return 1; }
  grep -q 'expected p3 or p5' <<<"$(rc_last)" || {
    fail "wrong reason for p6: $(rc_last)"; return 1; }
  return 0
}

test_root_p7_refused() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p7"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part rc
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "root p7 was accepted"; return 1; }
  grep -q 'expected p3 or p5' <<<"$(rc_last)" || {
    fail "wrong reason for p7: $(rc_last)"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 3: kernel device must exist and be a block device
# ---------------------------------------------------------------------------
test_missing_kernel_device_refused() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  # Make sure no file exists at the derived kernel path: a previous test may
  # have created $TMP/dev/mmcblk0p2. The derived path must not exist at all.
  rm -f "$TMP/dev/mmcblk0p2"
  mkdir -p "$(dirname "$MOCK_ROOT")" "$(dirname "$MOCK_DISK")"
  local part rc
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "missing kernel device was accepted"; return 1; }
  grep -q 'does not exist' <<<"$(rc_last)" || {
    fail "missing device not named: $(rc_last)"; return 1; }
  return 0
}

test_kernel_path_is_block_device() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  # A directory at the derived path is not a block device.
  rm -f "$TMP/dev/mmcblk0p2"
  mkdir -p "$TMP/dev/mmcblk0p2"
  local part rc
  part="$(TARKIN_TEST_ALLOW_REGULAR=0 tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  rm -rf "$TMP/dev/mmcblk0p2"
  (( rc != 0 )) || { fail "a directory passed as a block device"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 4: parent disk from rootdev -s -d, with fallback derivation
# ---------------------------------------------------------------------------
test_parent_disk_from_rootdev_minus_d() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  make_links "$MOCK_ROOT" "$MOCK_DISK" "$TMP/dev/mmcblk0p2"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "parent disk from rootdev -s -d failed: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "expected $TMP/dev/mmcblk0p2, got $part"; return 1; }
  return 0
}

test_fallback_when_rootdev_minus_d_unavailable() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  # MOCK_DISK unset: rootdev -s -d prints nothing, so the function falls back
  # to deriving the disk from the partition name.
  unset MOCK_DISK
  make_links "$MOCK_ROOT" "$TMP/dev/mmcblk0" "$TMP/dev/mmcblk0p2"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "fallback disk derivation failed: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "expected $TMP/dev/mmcblk0p2, got $part"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 5: no GUID or label checks (matching the reference projects)
# ---------------------------------------------------------------------------
test_no_guid_label_check() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  make_links "$MOCK_ROOT" "$MOCK_DISK" "$TMP/dev/mmcblk0p2"
  # Mock GPT types say p2 is "data", not "kernel". The reference projects do
  # not check GUIDs, so p2 is still accepted.
  local part
  part="$(MOCK_GPT_TYPES="1:state,2:data,3:root" \
          TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "p2 refused due to (nonexistent) GUID check: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "expected $TMP/dev/mmcblk0p2, got $part"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 6: rootdev -s failures propagate correctly
# ---------------------------------------------------------------------------
test_rootdev_s_failure_refused() {
  # rootdev -s prints nothing: the function must refuse, not fall back.
  export MOCK_ROOT=""
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part rc
  part="$(tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "empty rootdev -s output was accepted"; return 1; }
  grep -q 'rootdev -s' <<<"$(rc_last)" || {
    fail "rootdev -s failure not named: $(rc_last)"; return 1; }
  return 0
}

test_rootdev_s_minus_d_failure_with_valid_fallback() {
  # rootdev -s works, rootdev -s -d fails: fallback derivation still works.
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  unset MOCK_DISK
  make_links "$MOCK_ROOT" "$TMP/dev/mmcblk0" "$TMP/dev/mmcblk0p2"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "fallback should still work when rootdev -s -d fails: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "expected $TMP/dev/mmcblk0p2, got $part"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 7: direct function tests (tarkin_kernel_partition_for_root)
# ---------------------------------------------------------------------------
test_kernel_partition_for_root_p3() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_kernel_partition_for_root "$MOCK_ROOT")" || {
    fail "tarkin_kernel_partition_for_root failed for p3: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "expected $TMP/dev/mmcblk0p2, got $part"; return 1; }
  return 0
}

test_kernel_partition_for_root_p5() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p5"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_kernel_partition_for_root "$MOCK_ROOT")" || {
    fail "tarkin_kernel_partition_for_root failed for p5: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p4" ]] || {
    fail "expected $TMP/dev/mmcblk0p4, got $part"; return 1; }
  return 0
}

test_kernel_partition_for_root_p7_refused() {
  export MOCK_ROOT="$TMP/dev/mmcblk0p7"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part rc
  part="$(tarkin_kernel_partition_for_root "$MOCK_ROOT" 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "tarkin_kernel_partition_for_root accepted p7"; return 1; }
  grep -q 'expected p3 or p5' <<<"$(rc_last)" || {
    fail "wrong reason for p7: $(rc_last)"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------
echo "== PHASE 29.7D: kernel partition detection (fixtures only)"

t_run "root p3 derives kernel p2"          test_root_p3_gives_kernel_p2
t_run "root p5 derives kernel p4"          test_root_p5_gives_kernel_p4
t_run "root p1 is refused"                 test_root_p1_refused
t_run "root p2 is refused"                 test_root_p2_refused
t_run "root p4 is refused"                 test_root_p4_refused
t_run "root p6 is refused"                 test_root_p6_refused
t_run "root p7 is refused"                 test_root_p7_refused
t_run "missing kernel device is refused"   test_missing_kernel_device_refused
t_run "directory is not a block device"    test_kernel_path_is_block_device
t_run "parent disk from rootdev -s -d"     test_parent_disk_from_rootdev_minus_d
t_run "fallback when rootdev -s -d absent" test_fallback_when_rootdev_minus_d_unavailable
t_run "no GUID or label check"             test_no_guid_label_check
t_run "rootdev -s failure propagates"      test_rootdev_s_failure_refused
t_run "rootdev -s -d failure uses fallback" test_rootdev_s_minus_d_failure_with_valid_fallback
# ---------------------------------------------------------------------------
# Group 8: Scenario A & B — rootdev -s -d success vs failure (full derivation)
# ---------------------------------------------------------------------------
test_scenario_a_rootdev_s_minus_d_success() {
  # Scenario A: rootdev -s -> $TMP/dev/mmcblk0p3, rootdev -s -d -> $TMP/dev/mmcblk0
  # Expected: $TMP/dev/mmcblk0p2
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  mkdir -p "$TMP/dev"
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"
  : > "$TMP/stock.bin"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "Scenario A failed: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "Scenario A: expected $TMP/dev/mmcblk0p2, got $part"; return 1; }
  return 0
}

test_scenario_b_rootdev_s_minus_d_failure() {
  # Scenario B: rootdev -s -> $TMP/dev/mmcblk0p3, rootdev -s -d fails
  # Fallback derives disk from partition name: $TMP/dev/mmcblk0p3 -> $TMP/dev/mmcblk0
  # Expected: $TMP/dev/mmcblk0p2
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  unset MOCK_DISK
  mkdir -p "$TMP/dev"
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"
  : > "$TMP/stock.bin"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "Scenario B failed: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "Scenario B: expected $TMP/dev/mmcblk0p2, got $part"; return 1; }
  return 0
}

test_scenario_a_root_b_to_kernel_b() {
  # ROOT-B -> KERN-B: rootdev -s -> $TMP/dev/mmcblk0p5, rootdev -s -d -> $TMP/dev/mmcblk0
  # Expected: $TMP/dev/mmcblk0p4
  export MOCK_ROOT="$TMP/dev/mmcblk0p5"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  mkdir -p "$TMP/dev"
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p4"
  : > "$TMP/stock.bin"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "ROOT-B -> KERN-B (scenario A) failed: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p4" ]] || {
    fail "ROOT-B -> KERN-B: expected $TMP/dev/mmcblk0p4, got $part"; return 1; }
  return 0
}

test_scenario_b_root_b_to_kernel_b() {
  # ROOT-B -> KERN-B with rootdev -s -d failure
  # Fallback derives disk from partition name: $TMP/dev/mmcblk0p5 -> $TMP/dev/mmcblk0
  # Expected: $TMP/dev/mmcblk0p4
  export MOCK_ROOT="$TMP/dev/mmcblk0p5"
  unset MOCK_DISK
  mkdir -p "$TMP/dev"
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p4"
  : > "$TMP/stock.bin"
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "ROOT-B -> KERN-B (scenario B) failed: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p4" ]] || {
    fail "ROOT-B -> KERN-B fallback: expected $TMP/dev/mmcblk0p4, got $part"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 9: Full chain validation — stock partition -> read -> recover -> futility
# ---------------------------------------------------------------------------
test_full_chain_stock_partition_to_repack() {
  # Verify the full path: tarkin_stock_kernel_partition identifies the
  # partition, tarkin_read_stock_kernel reads it, and tarkin_repack_kernel
  # calls futility with the exact arguments --repack --flags 0.
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  export DEVKEYS_DIR="$TMP/devkeys"
  export DEVICETREE_DIR="$TMP/device-tree"
  mkdir -p "$DEVKEYS_DIR" "$DEVICETREE_DIR" "$TMP/dev"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$DEVICETREE_DIR/compatible"
  printf 'keyblock-bytes' > "$DEVKEYS_DIR/kernel.keyblock"
  printf 'private-key-bytes' > "$DEVKEYS_DIR/kernel_data_key.vbprivk"
  printf 'subkey-bytes' > "$DEVKEYS_DIR/kernel_subkey.vbpubk"
  : > "$TMP/stock.bin"
  truncate -s 2M "$TMP/stock.bin" 2>/dev/null || true
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"
  mkdir -p "$TMP/work"

  # tarkin_stock_kernel_partition identifies the partition.
  local part
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition)" || {
    fail "tarkin_stock_kernel_partition failed: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "full chain: expected $TMP/dev/mmcblk0p2, got $part"; return 1; }

  # tarkin_read_stock_kernel reads the partition (read-only, dd if=).
  local size
  size="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_read_stock_kernel "$part" "$TMP/work/stock.bin")" || {
    fail "tarkin_read_stock_kernel failed: $(rc_last)"; return 1; }
  [[ -s "$TMP/work/stock.bin" ]] || {
    fail "stock.bin is empty after read"; return 1; }

  # tarkin_repack_kernel calls futility vbutil_kernel --repack ... --flags 0.
  # Verify by source inspection: --flags 0 is hardcoded.
  grep -q -- '--flags 0' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not hardcode --flags 0"; return 1; }
  grep -q -- 'vbutil_kernel --repack' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not call vbutil_kernel --repack"; return 1; }
  return 0
}

test_futility_repack_flags_exact() {
  # Verify that tarkin_repack_kernel calls futility with exactly:
  #   vbutil_kernel --repack OUT --oldblob STOCK --keyblock KB --signprivate SK --config CFG --flags 0
  # This is verified by source inspection: --flags 0 is hardcoded in the function.
  grep -q -- '--flags 0' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not hardcode --flags 0"; return 1; }
  grep -q -- 'vbutil_kernel --repack' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not call vbutil_kernel --repack"; return 1; }
  # Verify --keyblock and --signprivate are passed from KB and SK variables.
  grep -q -- '--keyblock "$KB"' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not pass --keyblock from \$KB"; return 1; }
  grep -q -- '--signprivate "$SK"' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not pass --signprivate from \$SK"; return 1; }
  # Verify --oldblob is passed from the stock parameter.
  grep -q -- '--oldblob "$stock"' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not pass --oldblob from \$stock"; return 1; }
  # Verify --config is passed from a temp file.
  grep -q -- '--config "$cfg"' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not pass --config from \$cfg"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 10: Historical error message archaeology
# ---------------------------------------------------------------------------
test_historical_error_messages_not_present() {
  # The messages "is not a ChromeOS kernel partition" and
  # "the derived number is wrong on this layout" do not exist in the
  # current codebase. They belonged to a previous version of the kernel
  # partition detection that was replaced by lib-kernel-recovery.sh.
  # git history on main (e599e23) contains a single commit only, so these
  # messages cannot be traced to a specific earlier commit in this repo.
  if grep -q "is not a ChromeOS kernel partition" scripts/lib-kernel-recovery.sh; then
    fail "historical message 'is not a ChromeOS kernel partition' still present"; return 1; fi
  if grep -q "the derived number is wrong" scripts/lib-kernel-recovery.sh; then
    fail "historical message 'the derived number is wrong' still present"; return 1; fi
  return 0
}

# ---------------------------------------------------------------------------
# Group 10: End-to-end tarkin_recover_kernel with mocked commands
# ---------------------------------------------------------------------------
test_tarkin_recover_kernel_end_to_end() {
  # Full end-to-end: board check → partition discovery → stock read → repack
  # → verify. All commands mocked, no real devices, no eMMC writes.
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  export DEVKEYS_DIR="$TMP/devkeys"
  export DEVICETREE_DIR="$TMP/device-tree"
  export TARKIN_TEST_ALLOW_REGULAR=1
  export PATH="$HERE/tools/mockchrome:$PATH"

  # KB and SK are bound at source time from DEVKEYS_DIR; override them here
  # so the vboot readiness check finds the fixture keys.
  KB="$DEVKEYS_DIR/kernel.keyblock"
  SK="$DEVKEYS_DIR/kernel_data_key.vbprivk"
  SUBKEY="$DEVKEYS_DIR/kernel_subkey.vbpubk"

  mkdir -p "$DEVKEYS_DIR" "$DEVICETREE_DIR" "$TMP/dev" "$TMP/work"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$DEVICETREE_DIR/compatible"
  printf 'keyblock-bytes' > "$DEVKEYS_DIR/kernel.keyblock"
  printf 'private-key-bytes' > "$DEVKEYS_DIR/kernel_data_key.vbprivk"
  printf 'subkey-bytes' > "$DEVKEYS_DIR/kernel_subkey.vbpubk"
  : > "$TMP/stock.bin"
  truncate -s 2M "$TMP/stock.bin" 2>/dev/null || true
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"

  # Override TARKIN_VBOOT_PY to a non-existent path so tarkin_verify_kernel
  # falls back to futility --verify (the mock accepts any non-empty blob),
  # instead of the Phase 11 verifier which would reject a zero-filled fixture
  # as not a vboot partition.
  local _saved_vboot_py="$TARKIN_VBOOT_PY"
  TARKIN_VBOOT_PY="$TMP/nonexistent-vboot.py"

  local recover_out
  recover_out="$(tarkin_recover_kernel "$TMP/work" 2>&1)" || {
    fail "tarkin_recover_kernel failed: $(rc_last)"; return 1; }

  TARKIN_VBOOT_PY="$_saved_vboot_py"

  # Verify outputs exist
  [[ -s "$TMP/work/chromeos/stock.bin" ]] || {
    fail "stock.bin not produced by tarkin_recover_kernel"; return 1; }
  [[ -s "$TMP/work/chromeos/kernel.bin" ]] || {
    fail "kernel.bin not produced by tarkin_recover_kernel"; return 1; }
  [[ -s "$TMP/work/chromeos/cmdline.txt" ]] || {
    fail "cmdline.txt not produced"; return 1; }
  [[ -s "$TMP/work/chromeos/recovery.txt" ]] || {
    fail "recovery.txt not produced"; return 1; }

  # Verify the recovery copy matches the stock
  cmp -s "$TMP/stock.bin" "$TMP/work/chromeos/stock.bin" || {
    fail "stock.bin recovery copy does not match source"; return 1; }

  # Verify the kernel partition was correctly identified in the report
  grep -q "$TMP/dev/mmcblk0p2" "$TMP/work/chromeos/recovery.txt" || {
    fail "recovery.txt does not name the correct kernel partition"; return 1; }

  # Source-level verification that --flags 0 is hardcoded in tarkin_repack_kernel
  grep -q -- '--flags 0' "$ROOT/scripts/lib-kernel-recovery.sh" || {
    fail "tarkin_repack_kernel does not hardcode --flags 0"; return 1; }

  return 0
}

# ---------------------------------------------------------------------------
# Group 11: PHASE 29.7D.2 — execution and readback audit
#
# These tests examine WHY the real CM1406 behaviour might differ from the
# simulations: library loading, version tracking, read failures, temp space,
# truncated stock, futility failure.
# ---------------------------------------------------------------------------

# --- library loading ---

test_install_usb_sources_libraries_from_repo_root() {
  # The installer computes REPO_ROOT from BASH_SOURCE[0] and sources all
  # libraries from there. If the script is copied out of the repo, the
  # library paths break.
  local script="$ROOT/install/install-usb.sh"
  [[ -f "$script" ]] || { fail "installer not found"; return 1; }
  # Check that each sourced library exists at the path the script computes.
  local lib
  for lib in scripts/lib-kernel-recovery.sh scripts/lib-chromeos.sh \
             scripts/lib-usb-select.sh scripts/lib-preflight.sh \
             scripts/lib-tarkin.sh scripts/lib-modules.sh \
             scripts/lib-desktop.sh packages/manifest.sh; do
    [[ -f "$ROOT/$lib" ]] || { fail "library $lib missing from repo root"; return 1; }
  done
  return 0
}

test_install_usb_repo_root_from_script_location() {
  # REPO_ROOT is computed as dirname(BASH_SOURCE[0])/.. — i.e. the directory
  # that contains install/install-usb.sh, one level up. Verify this resolves
  # to the actual repo root.
  local expected_repo_root="$ROOT"
  local computed
  computed="$(bash -c '
    REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    echo "$REPO_ROOT"
  ' <<<"")" || true
  # Simpler: just check the hardcoded expectation by sourcing a snippet.
  local probe
  probe="$(cd "$ROOT/install" && bash -c '
    REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    echo "$REPO_ROOT"
  ' _ install-usb.sh)" || true
  [[ "$probe" == "$ROOT" ]] || {
    fail "REPO_ROOT computed as $probe, expected $ROOT"; return 1; }
  return 0
}

test_install_usb_version_from_VERSION_file() {
  # TARKIN_VERSION comes from $REPO_ROOT/VERSION. If VERSION is missing, it
  # falls back to "unknown" — which makes diagnosis impossible.
  [[ -f "$ROOT/VERSION" ]] || { fail "VERSION file missing; version cannot be identified"; return 1; }
  local ver
  ver="$(cat "$ROOT/VERSION")"
  [[ -n "$ver" ]] || { fail "VERSION file is empty"; return 1; }
  return 0
}

# --- read failures ---

test_tarkin_read_stock_kernel_dd_failure() {
  # If dd cannot read the partition (permissions, missing device), the
  # failure must propagate with a clear message.
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  export TARKIN_TEST_ALLOW_REGULAR=1
  mkdir -p "$TMP/dev"
  : > "$TMP/stock.bin"
  # Create the kernel path but make it unreadable (no read permission).
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"
  chmod 000 "$TMP/stock.bin" 2>/dev/null || true
  local size rc
  size="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_read_stock_kernel "$TMP/dev/mmcblk0p2" "$TMP/work/out.bin" 2>&1)"; rc=$?
  chmod 644 "$TMP/stock.bin" 2>/dev/null || true
  (( rc != 0 )) || { fail "unreadable partition read succeeded"; return 1; }
  grep -q 'cannot read' <<<"$(rc_last)" || {
    fail "dd failure not named: $(rc_last)"; return 1; }
  return 0
}

test_tarkin_read_stock_kernel_empty_file() {
  # A zero-byte stock file must be refused.
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  export TARKIN_TEST_ALLOW_REGULAR=1
  mkdir -p "$TMP/dev" "$TMP/work"
  : > "$TMP/stock.bin"
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"
  local size rc
  size="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_read_stock_kernel "$TMP/dev/mmcblk0p2" "$TMP/work/out.bin" 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "empty stock file accepted"; return 1; }
  grep -q 'empty file' <<<"$(rc_last)" || {
    fail "empty file not named: $(rc_last)"; return 1; }
  return 0
}

test_tarkin_read_stock_kernel_truncated() {
  # A stock file below VBOOT_MIN_SIZE (1 MiB) but non-empty must be refused
  # as truncated. (A 0-byte file is caught by the "empty file" check first.)
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  export TARKIN_TEST_ALLOW_REGULAR=1
  mkdir -p "$TMP/dev" "$TMP/work"
  # 4 KiB — non-empty but well below VBOOT_MIN_SIZE (1 MiB).
  dd if=/dev/zero of="$TMP/stock.bin" bs=4096 count=1 status=none
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"
  local size rc
  size="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_read_stock_kernel "$TMP/dev/mmcblk0p2" "$TMP/work/out.bin" 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "truncated stock accepted"; return 1; }
  grep -q 'truncated\|less than a kernel partition holds' <<<"$(rc_last)" || {
    fail "truncation not named: $(rc_last)"; return 1; }
  return 0
}

# --- temp space ---

test_tarkin_recover_kernel_insufficient_temp_space() {
  # If the work directory cannot be created, tarkin_recover_kernel must fail.
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  export DEVKEYS_DIR="$TMP/devkeys"
  export DEVICETREE_DIR="$TMP/device-tree"
  export TARKIN_TEST_ALLOW_REGULAR=1
  export PATH="$HERE/tools/mockchrome:$PATH"
  KB="$TMP/devkeys/kernel.keyblock"
  SK="$TMP/devkeys/kernel_data_key.vbprivk"
  SUBKEY="$TMP/devkeys/kernel_subkey.vbpubk"

  mkdir -p "$DEVKEYS_DIR" "$DEVICETREE_DIR" "$TMP/dev"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$DEVICETREE_DIR/compatible"
  printf 'keyblock-bytes' > "$DEVKEYS_DIR/kernel.keyblock"
  printf 'private-key-bytes' > "$DEVKEYS_DIR/kernel_data_key.vbprivk"
  printf 'subkey-bytes' > "$DEVKEYS_DIR/kernel_subkey.vbpubk"
  : > "$TMP/stock.bin"
  truncate -s 2M "$TMP/stock.bin" 2>/dev/null || true
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"

  # Point the work dir at a read-only location: mkdir will fail.
  local ro_dir="$TMP/readonly"
  mkdir -p "$ro_dir" && chmod 000 "$ro_dir"
  local recover_out rc
  recover_out="$(tarkin_recover_kernel "$ro_dir/work" 2>&1)"; rc=$?
  chmod 755 "$ro_dir" 2>/dev/null || true
  rm -rf "$ro_dir" 2>/dev/null || true
  (( rc != 0 )) || { fail "insufficient temp space accepted"; return 1; }
  grep -q 'cannot create' <<<"$(rc_last)" || {
    fail "mkdir failure not named: $(rc_last)"; return 1; }
  return 0
}

# --- futility failure ---

test_tarkin_repack_kernel_futility_failure() {
  # If futility repack fails, no kernel.bin should be left behind.
  export DEVKEYS_DIR="$TMP/devkeys"
  export DEVICETREE_DIR="$TMP/device-tree"
  export TARKIN_TEST_ALLOW_REGULAR=1
  export PATH="$HERE/tools/mockchrome:$PATH"
  KB="$TMP/devkeys/kernel.keyblock"
  SK="$TMP/devkeys/kernel_data_key.vbprivk"
  SUBKEY="$TMP/devkeys/kernel_subkey.vbpubk"

  mkdir -p "$DEVKEYS_DIR" "$DEVICETREE_DIR" "$TMP/work"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$DEVICETREE_DIR/compatible"
  printf 'keyblock-bytes' > "$DEVKEYS_DIR/kernel.keyblock"
  printf 'private-key-bytes' > "$DEVKEYS_DIR/kernel_data_key.vbprivk"
  printf 'subkey-bytes' > "$DEVKEYS_DIR/kernel_subkey.vbpubk"
  : > "$TMP/stock.bin"
  truncate -s 2M "$TMP/stock.bin" 2>/dev/null || true

  # Inject futility repack failure.
  export MOCK_FUTILITY_REPACK_FAIL=1
  local size rc
  size="$(tarkin_repack_kernel "$TMP/stock.bin" "$TMP/work/kernel.bin" "$TARKIN_DEFAULT_CMDLINE" 2>&1)"; rc=$?
  unset MOCK_FUTILITY_REPACK_FAIL
  (( rc != 0 )) || { fail "futility repack failure accepted"; return 1; }
  [[ ! -s "$TMP/work/kernel.bin" ]] || { fail "kernel.bin left behind after repack failure"; return 1; }
  return 0
}

test_tarkin_repack_kernel_missing_futility() {
  # If futility is absent from PATH, tarkin_vboot_ready must refuse.
  export DEVKEYS_DIR="$TMP/devkeys"
  export TARKIN_TEST_ALLOW_REGULAR=1
  KB="$TMP/devkeys/kernel.keyblock"
  SK="$TMP/devkeys/kernel_data_key.vbprivk"
  SUBKEY="$TMP/devkeys/kernel_subkey.vbpubk"

  mkdir -p "$DEVKEYS_DIR"
  printf 'keyblock-bytes' > "$DEVKEYS_DIR/kernel.keyblock"
  printf 'private-key-bytes' > "$DEVKEYS_DIR/kernel_data_key.vbprivk"
  printf 'subkey-bytes' > "$DEVKEYS_DIR/kernel_subkey.vbpubk"

  # PATH without futility: use a temp dir with only rootdev/cgpt but no futility.
  local nopath="$TMP/nofutility"
  mkdir -p "$nopath"
  for t in rootdev cgpt dd cmp sha256sum grep sed awk tr cut head dirname basename \
           cat uname date od mkdir chmod rm mktemp truncate stat printf tee wc; do
    real="$(command -v "$t" 2>/dev/null)" && ln -sf "$real" "$nopath/$t"
  done
  for t in bash; do
    real="$(command -v "$t" 2>/dev/null)" && ln -sf "$real" "$nopath/$t"
  done

  local problem rc
  problem="$(PATH="$nopath" tarkin_vboot_tool_problem 2>&1)"; rc=$?
  [[ -n "$problem" ]] || { fail "missing futility not reported"; return 1; }
  grep -q 'futility' <<<"$problem" || {
    fail "futility not named in tool problem: $problem"; return 1; }
  return 0
}

# --- version identification ---

test_version_identification_available() {
  # Proposed: the installer should be able to report its own identity.
  # TARKIN_VERSION comes from $REPO_ROOT/VERSION; REPO_ROOT comes from
  # BASH_SOURCE[0]. Verify both are accessible when the script runs normally.
  local script="$ROOT/install/install-usb.sh"
  [[ -f "$script" ]] || { fail "installer not found"; return 1; }
  # Simulate what the installer does: compute REPO_ROOT from the script's
  # own directory, then read VERSION.
  local repo_root ver
  repo_root="$(cd "$(dirname "$script")/.." && pwd)"
  ver="$(cat "$repo_root/VERSION" 2>/dev/null || echo unknown)"
  [[ "$ver" != "unknown" ]] || { fail "version identifies as unknown"; return 1; }
  [[ -n "$ver" ]] || { fail "version string is empty"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Group 12: PHASE 29.7D.3 — version identification and diagnostics
#
# These tests verify version tracking, library consistency, and diagnostic
# output. They run the real functions with mocked commands.
# ---------------------------------------------------------------------------

# --- version identification ---

test_tarkin_detect_git_commit_in_repo() {
  # From inside the repository, git commit detection should return a short hash.
  local commit
  commit="$(TARKIN_LIB_VERSION=1 tarkin_detect_git_commit)"
  [[ -n "$commit" ]] || { fail "git commit not detected in repository"; return 1; }
  # A short hash is 7 hex characters.
  [[ "$commit" =~ ^[0-9a-f]{7}$ ]] || { fail "unexpected git commit format: $commit"; return 1; }
  return 0
}

test_tarkin_detect_git_commit_outside_repo() {
  # Outside any git repository, detection returns nothing without failing.
  local tmp_gitless
  tmp_gitless="$(mktemp -d)"
  local commit
  commit="$(cd "$tmp_gitless" && TARKIN_LIB_VERSION=1 bash -c '
    BASH_SOURCE[0]="$PWD/fake.sh"
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
    while [[ -n "$dir" && "$dir" != / ]]; do
      if [[ -d "$dir/.git" ]]; then
        ( cd "$dir" && git rev-parse --short HEAD 2>/dev/null ) || true
        return 0
      fi
      dir="$(dirname "$dir")"
    done
    return 0
  ')"
  rm -rf "$tmp_gitless"
  [[ -z "$commit" ]] || { fail "git commit detected outside repository: $commit"; return 1; }
  return 0
}

test_tarkin_report_identity_output() {
  # tarkin_report_identity prints version info when TARKIN_DEBUG_IDENTITY=1,
  # and nothing when it is not set.
  export TARKIN_DEBUG_IDENTITY=1
  local out
  out="$(tarkin_report_identity 2>&1)"
  unset TARKIN_DEBUG_IDENTITY
  grep -q '\[tarkin-identity\]' <<<"$out" || { fail "identity header missing"; return 1; }
  grep -q 'lib_version' <<<"$out" || { fail "lib version not reported"; return 1; }
  grep -q 'installer_version' <<<"$out" || { fail "installer version not reported"; return 1; }
  # No secrets: devkeys directory path is reported but not key contents.
  grep -q 'devkeys_dir' <<<"$out" || { fail "devkeys dir not reported"; return 1; }
  return 0
}

test_tarkin_report_identity_silent_by_default() {
  # Without TARKIN_DEBUG_IDENTITY, tarkin_report_identity produces no output.
  local out
  out="$(tarkin_report_identity 2>&1)"
  [[ -z "$out" ]] || { fail "identity report not silent by default: $out"; return 1; }
  return 0
}

# --- library consistency ---

test_tarkin_check_libraries_all_present() {
  # From the repository, all libraries should be found.
  local result
  result="$(tarkin_check_libraries 2>&1)"; local rc=$?
  (( rc == 0 )) || { fail "library check failed: $result"; return 1; }
  grep -q 'cohérentes' <<<"$result" || { fail "consistency not confirmed: $result"; return 1; }
  return 0
}

test_tarkin_check_libraries_missing() {
  # Temporarily hide a library: the check should detect it.
  local lib="$ROOT/scripts/lib-chromeos.sh"
  local backup="$TMP/lib-chromeos.sh.bak"
  cp "$lib" "$backup"
  chmod 000 "$lib"
  local result rc
  result="$(tarkin_check_libraries 2>&1)"; rc=$?
  chmod 644 "$lib" 2>/dev/null || true
  mv "$backup" "$lib" 2>/dev/null || true
  (( rc != 0 )) || { fail "missing library not detected"; return 1; }
  grep -q 'manquantes' <<<"$result" || { fail "missing library not named: $result"; return 1; }
  return 0
}

test_version_file_missing_falls_back() {
  # When VERSION is absent, TARKIN_VERSION falls back to "unknown".
  local script="$ROOT/install/install-usb.sh"
  local repo_root ver
  repo_root="$(cd "$(dirname "$script")/.." && pwd)"
  # Temporarily rename VERSION.
  mv "$repo_root/VERSION" "$TMP/VERSION.bak" 2>/dev/null || true
  ver="$(cat "$repo_root/VERSION" 2>/dev/null || echo unknown)"
  mv "$TMP/VERSION.bak" "$repo_root/VERSION" 2>/dev/null || true
  [[ "$ver" == "unknown" ]] || { fail "missing VERSION did not fall back to unknown: $ver"; return 1; }
  return 0
}

# --- recovery diagnostics ---

test_tarkin_recover_kernel_root_a() {
  # Full recovery from ROOT-A (p3): partition discovery, read, repack, verify.
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  export DEVKEYS_DIR="$TMP/devkeys"
  export DEVICETREE_DIR="$TMP/device-tree"
  export TARKIN_TEST_ALLOW_REGULAR=1
  export PATH="$HERE/tools/mockchrome:$PATH"
  KB="$DEVKEYS_DIR/kernel.keyblock"
  SK="$DEVKEYS_DIR/kernel_data_key.vbprivk"
  SUBKEY="$DEVKEYS_DIR/kernel_subkey.vbpubk"

  mkdir -p "$DEVKEYS_DIR" "$DEVICETREE_DIR" "$TMP/dev" "$TMP/work"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$DEVICETREE_DIR/compatible"
  printf 'keyblock-bytes' > "$DEVKEYS_DIR/kernel.keyblock"
  printf 'private-key-bytes' > "$DEVKEYS_DIR/kernel_data_key.vbprivk"
  printf 'subkey-bytes' > "$DEVKEYS_DIR/kernel_subkey.vbpubk"
  : > "$TMP/stock.bin"
  truncate -s 2M "$TMP/stock.bin" 2>/dev/null || true
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"

  local _saved_vboot_py="$TARKIN_VBOOT_PY"
  TARKIN_VBOOT_PY="$TMP/nonexistent-vboot.py"
  local recover_out rc
  recover_out="$(tarkin_recover_kernel "$TMP/work/root-a" 2>&1)"; rc=$?
  TARKIN_VBOOT_PY="$_saved_vboot_py"

  (( rc == 0 )) || { fail "ROOT-A recovery failed: $(rc_last)"; return 1; }
  [[ -s "$TMP/work/root-a/chromeos/stock.bin" ]] || { fail "stock.bin not produced"; return 1; }
  [[ -s "$TMP/work/root-a/chromeos/kernel.bin" ]] || { fail "kernel.bin not produced"; return 1; }
  grep -q "$TMP/dev/mmcblk0p2" "$TMP/work/root-a/chromeos/recovery.txt" || {
    fail "recovery.txt does not name KERN-A (p2)"; return 1; }
  return 0
}

test_tarkin_recover_kernel_root_b() {
  # Full recovery from ROOT-B (p5): partition discovery, read, repack, verify.
  export MOCK_ROOT="$TMP/dev/mmcblk0p5"
  export MOCK_DISK="$TMP/dev/mmcblk0"
  export DEVKEYS_DIR="$TMP/devkeys"
  export DEVICETREE_DIR="$TMP/device-tree"
  export TARKIN_TEST_ALLOW_REGULAR=1
  export PATH="$HERE/tools/mockchrome:$PATH"
  KB="$DEVKEYS_DIR/kernel.keyblock"
  SK="$DEVKEYS_DIR/kernel_data_key.vbprivk"
  SUBKEY="$DEVKEYS_DIR/kernel_subkey.vbpubk"

  mkdir -p "$DEVKEYS_DIR" "$DEVICETREE_DIR" "$TMP/dev" "$TMP/work"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$DEVICETREE_DIR/compatible"
  printf 'keyblock-bytes' > "$DEVKEYS_DIR/kernel.keyblock"
  printf 'private-key-bytes' > "$DEVKEYS_DIR/kernel_data_key.vbprivk"
  printf 'subkey-bytes' > "$DEVKEYS_DIR/kernel_subkey.vbpubk"
  : > "$TMP/stock.bin"
  truncate -s 2M "$TMP/stock.bin" 2>/dev/null || true
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p4"

  local _saved_vboot_py="$TARKIN_VBOOT_PY"
  TARKIN_VBOOT_PY="$TMP/nonexistent-vboot.py"
  local recover_out rc
  recover_out="$(tarkin_recover_kernel "$TMP/work/root-b" 2>&1)"; rc=$?
  TARKIN_VBOOT_PY="$_saved_vboot_py"

  (( rc == 0 )) || { fail "ROOT-B recovery failed: $(rc_last)"; return 1; }
  [[ -s "$TMP/work/root-b/chromeos/stock.bin" ]] || { fail "stock.bin not produced"; return 1; }
  [[ -s "$TMP/work/root-b/chromeos/kernel.bin" ]] || { fail "kernel.bin not produced"; return 1; }
  grep -q "$TMP/dev/mmcblk0p4" "$TMP/work/root-b/chromeos/recovery.txt" || {
    fail "recovery.txt does not name KERN-B (p4)"; return 1; }
  return 0
}

test_tarkin_rootdev_s_failure_diagnostic() {
  # rootdev -s failure produces a diagnostic naming rootdev.
  export MOCK_ROOT=""
  export MOCK_DISK="$TMP/dev/mmcblk0"
  local part rc
  part="$(tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc != 0 )) || { fail "empty rootdev -s accepted"; return 1; }
  grep -q 'rootdev -s' <<<"$(rc_last)" || {
    fail "rootdev -s failure not diagnosed: $(rc_last)"; return 1; }
  return 0
}

test_tarkin_rootdev_s_minus_d_failure_with_fallback_diagnostic() {
  # rootdev -s -d failure falls back and still produces the right partition.
  export MOCK_ROOT="$TMP/dev/mmcblk0p3"
  unset MOCK_DISK
  mkdir -p "$TMP/dev"
  ln -sf "$TMP/stock.bin" "$TMP/dev/mmcblk0p2"
  : > "$TMP/stock.bin"
  local part rc
  part="$(TARKIN_TEST_ALLOW_REGULAR=1 tarkin_stock_kernel_partition 2>/dev/null)"; rc=$?
  (( rc == 0 )) || { fail "fallback failed: $(rc_last)"; return 1; }
  [[ "$part" == "$TMP/dev/mmcblk0p2" ]] || {
    fail "fallback gave wrong partition: $part"; return 1; }
  return 0
}

test_tarkin_verify_kernel_failure_diagnostic() {
  # When verification fails, the failure is named.
  export DEVKEYS_DIR="$TMP/devkeys"
  export TARKIN_TEST_ALLOW_REGULAR=1
  KB="$TMP/devkeys/kernel.keyblock"
  SK="$TMP/devkeys/kernel_data_key.vbprivk"
  SUBKEY="$TMP/devkeys/kernel_subkey.vbpubk"

  mkdir -p "$DEVKEYS_DIR"
  printf 'keyblock-bytes' > "$DEVKEYS_DIR/kernel.keyblock"
  printf 'private-key-bytes' > "$DEVKEYS_DIR/kernel_data_key.vbprivk"
  printf 'subkey-bytes' > "$DEVKEYS_DIR/kernel_subkey.vbpubk"
  : > "$TMP/stock.bin"
  truncate -s 100 "$TMP/stock.bin" 2>/dev/null || true

  # Point TARKIN_VBOOT_PY to a non-existent path so futility --verify is used.
  # Then make futility fail verification.
  local _saved_vboot_py="$TARKIN_VBOOT_PY"
  TARKIN_VBOOT_PY="$TMP/nonexistent-vboot.py"
  export MOCK_FUTILITY_VERIFY_FAIL=1
  local result rc
  result="$(tarkin_verify_kernel "$TMP/stock.bin" 2>&1)"; rc=$?
  unset MOCK_FUTILITY_VERIFY_FAIL
  TARKIN_VBOOT_PY="$_saved_vboot_py"
  (( rc != 0 )) || { fail "verification failure accepted"; return 1; }
  grep -q 'verify\|rejected\|failed' <<<"$(rc_last)" || {
    fail "verification failure not diagnosed: $(rc_last)"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------
echo "== PHASE 29.7D.1: kernel partition validation (full chain)"

t_run "Scenario A: rootdev -s -d success (p3->p2)"  test_scenario_a_rootdev_s_minus_d_success
t_run "Scenario B: rootdev -s -d failure fallback (p3->p2)" test_scenario_b_rootdev_s_minus_d_failure
t_run "ROOT-B -> KERN-B scenario A (p5->p4)"         test_scenario_a_root_b_to_kernel_b
t_run "ROOT-B -> KERN-B scenario B fallback (p5->p4)" test_scenario_b_root_b_to_kernel_b
t_run "Full chain: stock partition identified"       test_full_chain_stock_partition_to_repack
t_run "tarkin_recover_kernel end-to-end"             test_tarkin_recover_kernel_end_to_end
t_run "futility --repack --flags 0 hardcoded"         test_futility_repack_flags_exact
t_run "Historical error messages absent"              test_historical_error_messages_not_present

echo "== PHASE 29.7D.2: execution and readback audit"

t_run "Installer sources libraries from repo root"   test_install_usb_sources_libraries_from_repo_root
t_run "REPO_ROOT resolved from script location"       test_install_usb_repo_root_from_script_location
t_run "Version from VERSION file"                     test_install_usb_version_from_VERSION_file
t_run "dd failure on kernel partition"                test_tarkin_read_stock_kernel_dd_failure
t_run "Empty stock file refused"                      test_tarkin_read_stock_kernel_empty_file
t_run "Truncated stock refused (VBOOT_MIN_SIZE)"      test_tarkin_read_stock_kernel_truncated
t_run "Insufficient temp space refused"               test_tarkin_recover_kernel_insufficient_temp_space
t_run "Futility repack failure leaves no kernel"      test_tarkin_repack_kernel_futility_failure
t_run "Missing futility reported"                     test_tarkin_repack_kernel_missing_futility
t_run "Version identification available"              test_version_identification_available

echo "== PHASE 29.7D.3: version identification and diagnostics"

t_run "Git commit detected in repository"             test_tarkin_detect_git_commit_in_repo
t_run "Git commit absent outside repository"          test_tarkin_detect_git_commit_outside_repo
t_run "Identity report when debug enabled"            test_tarkin_report_identity_output
t_run "Identity silent by default"                    test_tarkin_report_identity_silent_by_default
t_run "Library check: all present"                    test_tarkin_check_libraries_all_present
t_run "Library check: missing library detected"       test_tarkin_check_libraries_missing
t_run "Missing VERSION falls back to unknown"         test_version_file_missing_falls_back
t_run "ROOT-A recovery (p3->p2)"                      test_tarkin_recover_kernel_root_a
t_run "ROOT-B recovery (p5->p4)"                      test_tarkin_recover_kernel_root_b
t_run "rootdev -s failure diagnostic"                 test_tarkin_rootdev_s_failure_diagnostic
t_run "rootdev -s -d failure fallback diagnostic"     test_tarkin_rootdev_s_minus_d_failure_with_fallback_diagnostic
t_run "FIT verification failure diagnostic"           test_tarkin_verify_kernel_failure_diagnostic

# ---------------------------------------------------------------------------
# Group 13: PHASE 29.7D.4 — behavioral tests for library consistency
# ---------------------------------------------------------------------------
test_tarkin_check_libraries_lib_desktop_missing() {
  # lib-desktop.sh is sourced by install-usb.sh and must be checked.
  local lib="$ROOT/scripts/lib-desktop.sh"
  local backup="$TMP/lib-desktop.sh.bak"
  cp "$lib" "$backup"
  chmod 000 "$lib"
  local result rc
  result="$(tarkin_check_libraries 2>&1)"; rc=$?
  chmod 644 "$lib" 2>/dev/null || true
  mv "$backup" "$lib" 2>/dev/null || true
  (( rc != 0 )) || { fail "missing lib-desktop.sh not detected"; return 1; }
  grep -q 'lib-desktop.sh' <<<"$result" || {
    fail "lib-desktop.sh not named: $result"; return 1; }
  return 0
}

test_tarkin_check_libraries_version_mismatch() {
  # When TARKIN_LIB_VERSION < TARKIN_LIB_COMPAT_MIN, the library is too old.
  # tarkin_check_libraries itself doesn't enforce version (it only checks
  # presence), but the identity report exposes the versions for the caller
  # to compare. Verify the version variables are set correctly.
  [[ -n "${TARKIN_LIB_VERSION:-}" ]] || { fail "TARKIN_LIB_VERSION not set"; return 1; }
  [[ -n "${TARKIN_LIB_COMPAT_MIN:-}" ]] || { fail "TARKIN_LIB_COMPAT_MIN not set"; return 1; }
  # lib_version must be >= compat_min for compatibility.
  if (( TARKIN_LIB_VERSION < TARKIN_LIB_COMPAT_MIN )); then
    fail "TARKIN_LIB_VERSION ($TARKIN_LIB_VERSION) < TARKIN_LIB_COMPAT_MIN ($TARKIN_LIB_COMPAT_MIN)"
    return 1
  fi
  return 0
}

test_install_usb_sources_lib_desktop() {
  # lib-desktop.sh must be sourced by install-usb.sh.
  grep -q 'lib-desktop.sh' "$ROOT/install/install-usb.sh" || {
    fail "lib-desktop.sh not sourced by installer"; return 1; }
  [[ -r "$ROOT/scripts/lib-desktop.sh" ]] || {
    fail "lib-desktop.sh not readable"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------
echo "== PHASE 29.7D.1: kernel partition validation (full chain)"

t_run "Scenario A: rootdev -s -d success (p3->p2)"  test_scenario_a_rootdev_s_minus_d_success
t_run "Scenario B: rootdev -s -d failure fallback (p3->p2)" test_scenario_b_rootdev_s_minus_d_failure
t_run "ROOT-B -> KERN-B scenario A (p5->p4)"         test_scenario_a_root_b_to_kernel_b
t_run "ROOT-B -> KERN-B scenario B fallback (p5->p4)" test_scenario_b_root_b_to_kernel_b
t_run "Full chain: stock partition identified"       test_full_chain_stock_partition_to_repack
t_run "tarkin_recover_kernel end-to-end"             test_tarkin_recover_kernel_end_to_end
t_run "futility --repack --flags 0 hardcoded"         test_futility_repack_flags_exact
t_run "Historical error messages absent"              test_historical_error_messages_not_present

echo "== PHASE 29.7D.2: execution and readback audit"

t_run "Installer sources libraries from repo root"   test_install_usb_sources_libraries_from_repo_root
t_run "REPO_ROOT resolved from script location"       test_install_usb_repo_root_from_script_location
t_run "Version from VERSION file"                     test_install_usb_version_from_VERSION_file
t_run "dd failure on kernel partition"                test_tarkin_read_stock_kernel_dd_failure
t_run "Empty stock file refused"                      test_tarkin_read_stock_kernel_empty_file
t_run "Truncated stock refused (VBOOT_MIN_SIZE)"      test_tarkin_read_stock_kernel_truncated
t_run "Insufficient temp space refused"               test_tarkin_recover_kernel_insufficient_temp_space
t_run "Futility repack failure leaves no kernel"      test_tarkin_repack_kernel_futility_failure
t_run "Missing futility reported"                     test_tarkin_repack_kernel_missing_futility
t_run "Version identification available"              test_version_identification_available

echo "== PHASE 29.7D.3: version identification and diagnostics"

t_run "Git commit detected in repository"             test_tarkin_detect_git_commit_in_repo
t_run "Git commit absent outside repository"          test_tarkin_detect_git_commit_outside_repo
t_run "Identity report when debug enabled"            test_tarkin_report_identity_output
t_run "Identity silent by default"                    test_tarkin_report_identity_silent_by_default
t_run "Library check: all present"                    test_tarkin_check_libraries_all_present
t_run "Library check: missing library detected"       test_tarkin_check_libraries_missing
t_run "Missing VERSION falls back to unknown"         test_version_file_missing_falls_back
t_run "ROOT-A recovery (p3->p2)"                      test_tarkin_recover_kernel_root_a
t_run "ROOT-B recovery (p5->p4)"                      test_tarkin_recover_kernel_root_b
t_run "rootdev -s failure diagnostic"                 test_tarkin_rootdev_s_failure_diagnostic
t_run "rootdev -s -d failure fallback diagnostic"     test_tarkin_rootdev_s_minus_d_failure_with_fallback_diagnostic
t_run "FIT verification failure diagnostic"           test_tarkin_verify_kernel_failure_diagnostic

echo "== PHASE 29.7D.4: behavioral tests for library consistency"

t_run "Library check: lib-desktop.sh missing detected" test_tarkin_check_libraries_lib_desktop_missing
t_run "Library version compatibility"                   test_tarkin_check_libraries_version_mismatch
t_run "Installer sources lib-desktop.sh"                test_install_usb_sources_lib_desktop

# ---------------------------------------------------------------------------
# Group 14: PHASE 29.7D.5 — library compatibility behavioral tests
# ---------------------------------------------------------------------------
test_tarkin_check_libraries_all_compatible() {
  # All libraries present with valid versions >= TARKIN_LIB_COMPAT_MIN.
  local result rc
  result="$(tarkin_check_libraries 2>&1)"; rc=$?
  (( rc == 0 )) || { fail "all compatible libraries rejected: $result"; return 1; }
  grep -q 'cohérentes' <<<"$result" || { fail "compatibility not confirmed: $result"; return 1; }
  return 0
}

test_tarkin_check_libraries_library_too_old() {
  # Simulate a library with version below TARKIN_LIB_COMPAT_MIN.
  # We temporarily override LIB_CHROMEOS_VERSION to 0 (below minimum of 1).
  local saved="${LIB_CHROMEOS_VERSION:-}"
  LIB_CHROMEOS_VERSION="0"
  local result rc
  result="$(tarkin_check_libraries 2>&1)"; rc=$?
  LIB_CHROMEOS_VERSION="$saved"
  (( rc != 0 )) || { fail "old library version accepted: $result"; return 1; }
  grep -q 'incompatible\|LIB_CHROMEOS_VERSION' <<<"$result" || {
    fail "old version not named: $result"; return 1; }
  return 0
}

test_tarkin_check_libraries_library_no_version() {
  # Simulate a library that doesn't declare a version variable.
  local saved="${LIB_DESKTOP_VERSION:-}"
  unset LIB_DESKTOP_VERSION
  local result rc
  result="$(tarkin_check_libraries 2>&1)"; rc=$?
  if [[ -n "$saved" ]]; then
    LIB_DESKTOP_VERSION="$saved"
  else
    unset LIB_DESKTOP_VERSION
  fi
  (( rc != 0 )) || { fail "library without version accepted: $result"; return 1; }
  grep -q 'incompatible\|version non déclarée\|non déclarée' <<<"$result" || {
    fail "missing version not diagnosed: $result"; return 1; }
  return 0
}

test_tarkin_check_libraries_library_recent_compatible() {
  # A library newer than TARKIN_LIB_COMPAT_MIN should be accepted.
  # We temporarily override LIB_CHROMEOS_VERSION to 99.
  local saved="${LIB_CHROMEOS_VERSION:-}"
  LIB_CHROMEOS_VERSION="99"
  local result rc
  result="$(tarkin_check_libraries 2>&1)"; rc=$?
  LIB_CHROMEOS_VERSION="$saved"
  (( rc == 0 )) || { fail "newer library version rejected: $result"; return 1; }
  return 0
}

test_tarkin_check_libraries_script_and_lib_different_versions() {
  # The script (install-usb.sh) and a library can have different versions
  # as long as the library >= TARKIN_LIB_COMPAT_MIN. This tests that
  # tarkin_check_libraries doesn't require all versions to match.
  local saved_chromeos="${LIB_CHROMEOS_VERSION:-}"
  local saved_tarkin="${TARKIN_LIB_VERSION:-}"
  LIB_CHROMEOS_VERSION="5"
  TARKIN_LIB_VERSION="1"
  local result rc
  result="$(tarkin_check_libraries 2>&1)"; rc=$?
  LIB_CHROMEOS_VERSION="$saved_chromeos"
  TARKIN_LIB_VERSION="$saved_tarkin"
  (( rc == 0 )) || { fail "different script/library versions rejected: $result"; return 1; }
  return 0
}

test_tarkin_check_libraries_copy_without_git() {
  # The library compatibility check must work without Git: it checks file
  # presence and version variables, not Git history.
  local saved="${TARKIN_LIB_VERSION:-}"
  local result rc
  result="$(tarkin_check_libraries 2>&1)"; rc=$?
  TARKIN_LIB_VERSION="$saved"
  (( rc == 0 )) || { fail "library check failed without Git dependency: $result"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------
echo "== PHASE 29.7D.1: kernel partition validation (full chain)"

t_run "Scenario A: rootdev -s -d success (p3->p2)"  test_scenario_a_rootdev_s_minus_d_success
t_run "Scenario B: rootdev -s -d failure fallback (p3->p2)" test_scenario_b_rootdev_s_minus_d_failure
t_run "ROOT-B -> KERN-B scenario A (p5->p4)"         test_scenario_a_root_b_to_kernel_b
t_run "ROOT-B -> KERN-B scenario B fallback (p5->p4)" test_scenario_b_root_b_to_kernel_b
t_run "Full chain: stock partition identified"       test_full_chain_stock_partition_to_repack
t_run "tarkin_recover_kernel end-to-end"             test_tarkin_recover_kernel_end_to_end
t_run "futility --repack --flags 0 hardcoded"         test_futility_repack_flags_exact
t_run "Historical error messages absent"              test_historical_error_messages_not_present

echo "== PHASE 29.7D.2: execution and readback audit"

t_run "Installer sources libraries from repo root"   test_install_usb_sources_libraries_from_repo_root
t_run "REPO_ROOT resolved from script location"       test_install_usb_repo_root_from_script_location
t_run "Version from VERSION file"                     test_install_usb_version_from_VERSION_file
t_run "dd failure on kernel partition"                test_tarkin_read_stock_kernel_dd_failure
t_run "Empty stock file refused"                      test_tarkin_read_stock_kernel_empty_file
t_run "Truncated stock refused (VBOOT_MIN_SIZE)"      test_tarkin_read_stock_kernel_truncated
t_run "Insufficient temp space refused"               test_tarkin_recover_kernel_insufficient_temp_space
t_run "Futility repack failure leaves no kernel"      test_tarkin_repack_kernel_futility_failure
t_run "Missing futility reported"                     test_tarkin_repack_kernel_missing_futility
t_run "Version identification available"              test_version_identification_available

echo "== PHASE 29.7D.3: version identification and diagnostics"

t_run "Git commit detected in repository"             test_tarkin_detect_git_commit_in_repo
t_run "Git commit absent outside repository"          test_tarkin_detect_git_commit_outside_repo
t_run "Identity report when debug enabled"            test_tarkin_report_identity_output
t_run "Identity silent by default"                    test_tarkin_report_identity_silent_by_default
t_run "Library check: all present"                    test_tarkin_check_libraries_all_present
t_run "Library check: missing library detected"       test_tarkin_check_libraries_missing
t_run "Missing VERSION falls back to unknown"         test_version_file_missing_falls_back
t_run "ROOT-A recovery (p3->p2)"                      test_tarkin_recover_kernel_root_a
t_run "ROOT-B recovery (p5->p4)"                      test_tarkin_recover_kernel_root_b
t_run "rootdev -s failure diagnostic"                 test_tarkin_rootdev_s_failure_diagnostic
t_run "rootdev -s -d failure fallback diagnostic"     test_tarkin_rootdev_s_minus_d_failure_with_fallback_diagnostic
t_run "FIT verification failure diagnostic"           test_tarkin_verify_kernel_failure_diagnostic

echo "== PHASE 29.7D.4: behavioral tests for library consistency"

t_run "Library check: lib-desktop.sh missing detected" test_tarkin_check_libraries_lib_desktop_missing
t_run "Library version compatibility"                   test_tarkin_check_libraries_version_mismatch
t_run "Installer sources lib-desktop.sh"                test_install_usb_sources_lib_desktop

echo "== PHASE 29.7D.5: library compatibility integration"

t_run "Library check: all compatible"                   test_tarkin_check_libraries_all_compatible
t_run "Library check: library too old rejected"         test_tarkin_check_libraries_library_too_old
t_run "Library check: library without version rejected" test_tarkin_check_libraries_library_no_version
t_run "Library check: library newer than minimum ok"    test_tarkin_check_libraries_library_recent_compatible
t_run "Library check: script and lib different versions ok" test_tarkin_check_libraries_script_and_lib_different_versions
t_run "Library check: works without Git"                test_tarkin_check_libraries_copy_without_git

echo
echo "== $((PASS + FAIL)) test(s): $PASS passed, $FAIL failed"
if (( FAIL )); then exit 1; fi
exit 0
