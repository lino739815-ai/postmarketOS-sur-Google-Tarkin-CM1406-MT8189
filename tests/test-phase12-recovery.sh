#!/bin/bash
# test-phase12-recovery.sh - the on-device kernel recovery, tested against a
# mock Chromebook.
#
# Everything here runs as the sandbox user or as root; nothing touches a real
# device. The mock (tests/tools/mockchrome) provides rootdev, cgpt and futility,
# and a fake /proc/device-tree and /usr/share/vboot/devkeys point the scripts at
# fixtures.
#
# What is being tested is the DECISION, not the cryptography:
#   - the right partition is found, and p1 is never assumed to be it;
#   - every way of being unable to sign is refused, with the right message;
#   - a missing key, a missing tool, a wrong board, a bare Image, a FIT without
#     the DTB, a FIT without an overlay, a failed signature and a bad cmdline are
#     all refused rather than papered over;
#   - a good input produces a blob with flags 0 and the expected cmdline.
#
# The cryptographic verification itself is tested by test-phase11-vboot.sh
# against vboot's own signed fixture. This suite does not re-test it, and it
# does not claim that any of this boots.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
# Some sub-tests run the real scripts under sudo, which leaves root-owned files.
trap 'sudo -n rm -rf "$TMP" 2>/dev/null || rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
# A test fails if it returns non-zero OR if it ever called fail().
#
# The second half matters. `x || fail "msg"` leaves the function's status at
# fail's 1, but the very next `return 0` -- which most of these functions end
# with -- threw that away. So a test could print a failure and still be counted
# as passing. A marker file cannot be masked by a later `return 0`.
t_run() {
  local name="$1"; shift
  rm -f "$TMP/.failed"
  if "$@" 2>"$TMP/err" && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS+1)); printf '  %-58s ok\n' "$name"
  else
    FAIL=$((FAIL+1)); printf '  %-58s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -12
  fi
}
fail() { echo "$*"; : > "$TMP/.failed"; return 1; }

MOCK="$HERE/tools/mockchrome"
RECOVERY="$ROOT/scripts/chromeos"

# ---------------------------------------------------------------------------
# The fixture Chromebook
# ---------------------------------------------------------------------------
# A directory tree that the scripts are pointed at through their environment
# variables, so no system path is touched:
#   $FX/devkeys/       keyblock, private key, subkey
#   $FX/device-tree/   compatible
#   $FX/stock.bin      the "partition" (a regular file: the scripts only check
#                      -b for real devices, so the fixture uses a loop device
#                      only where a block device is required)
# A futility that really repacks: it keeps the body of the old blob and builds
# a fresh vblock and config with the Phase 11 signer, using the key files the
# caller names. This is not vboot's own code, so tests that depend on it are
# tests of the pipeline's logic; the format itself is checked by
# test-phase11-vboot.sh against vboot's fixture.
write_real_futility() {
  mkdir -p "$TMP/realfut"
  cat > "$TMP/realfut/futility" <<'REALFUT'
#!/usr/bin/env python3
import os, sys, subprocess, tempfile
args = sys.argv[1:]
if not args or args[0] != "vbutil_kernel":
    sys.exit(1)
mode = None; blob = None; old = None; cfg = None; kb = None; sk = None; flags = 0
i = 1
while i < len(args):
    a = args[i]
    if a == "--repack": mode = "repack"; blob = args[i+1]; i += 2
    elif a == "--verify": mode = "verify"; blob = args[i+1]; i += 2
    elif a == "--oldblob": old = args[i+1]; i += 2
    elif a == "--config": cfg = args[i+1]; i += 2
    elif a == "--keyblock": kb = args[i+1]; i += 2
    elif a == "--signprivate": sk = args[i+1]; i += 2
    elif a == "--flags": flags = int(args[i+1], 0); i += 2
    elif a == "--verbose": i += 1
    else: i += 1
repo = os.environ["TARKIN_VBOOT_REPO"]
sys.path.insert(0, os.path.join(repo, "scripts", "vboot"))
import vboot_blob as V
if mode == "repack":
    data = open(old, "rb").read()
    kp = V.parse_partition(data)
    # The body is the old blob's kernel payload, copied verbatim: that is what
    # --oldblob means and what preserves the DTB and the overlays.
    body = kp.blob.kernel
    # Sign the body with a key in the same directory as the keyblock handed in.
    # The caller's keyblock is not a real vboot keyblock in the fixtures, so the
    # key is regenerated next to it; that keeps "the keys were used" honest.
    skdir = os.path.dirname(sk) or "."
    dk = os.path.join(skdir, ".data_key")
    sig = os.path.join(skdir, ".sub_key")
    for p in (dk, sig):
        if not os.path.exists(p):
            subprocess.run(["openssl", "genrsa", "-out", p, "2048"], check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    cmd = open(cfg, "rb").read().strip() if cfg else b""
    out = V.sign_kernel_partition(body, cmd, dk, sig, flags=flags)
    open(blob, "wb").write(out)
    open(blob + ".meta", "w").write(
        "flags=0x%x\nkeyblock=%s\nsignprivate=%s\ncmdline=%s\n"
        % (flags, kb, sk, cmd.decode()))
    sys.exit(0)
if mode == "verify":
    if not os.path.exists(blob) or os.path.getsize(blob) == 0:
        sys.exit(1)
    try:
        kp = V.parse_partition(open(blob, "rb").read())
    except Exception as e:
        print("mock: %s" % e, file=sys.stderr); sys.exit(1)
    print("Kernel command line:")
    print("  %s" % kp.config.decode() if hasattr(kp, "config") else "")
    print("Body verification succeeded.")
    sys.exit(0)
sys.exit(1)
REALFUT
  chmod +x "$TMP/realfut/futility"
  for t in rootdev cgpt; do ln -sf "$MOCK/$t" "$TMP/realfut/$t"; done
}

# A fixture whose stock.bin is a genuinely signed vboot partition carrying the
# Tarkin FIT, with real devkey files next to it.
setup_signed_fixture() {
  setup_fixture
  write_real_futility
  rm -rf "$FX/devkeys"; mkdir -p "$FX/devkeys"
  python3 "$HERE/tools/make-signed-kernel.py" "$FX/stock.bin" \
    --keydir "$FX/devkeys" --min-size 2097152 > "$TMP/mksigned.log" 2>&1 \
    || { echo "could not build the signed fixture: $(tail -3 "$TMP/mksigned.log")"; return 1; }
  return 0
}

setup_fixture() {
  # The fixture "device": the mock's rootdev reports MOCK_ROOT (a p3 name or a
  # file), and the kernel partition derived from it is MOCK_ROOT with the last
  # number changed. MOCK_LINK_TARGET lets a test point that derived name at the
  # fixture file without creating a device node.
  FX="$TMP/fx"
  rm -rf "$FX"; mkdir -p "$FX/devkeys" "$FX/device-tree"
  printf 'mock-keyblock-bytes' > "$FX/devkeys/kernel.keyblock"
  printf 'mock-private-key-bytes' > "$FX/devkeys/kernel_data_key.vbprivk"
  printf 'mock-subkey-bytes' > "$FX/devkeys/kernel_subkey.vbpubk"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$FX/device-tree/compatible"
  # A FIT that carries the Tarkin DTB and all five overlays.
  python3 "$HERE/tools/make-fit.py" "$FX/stock.bin" \
    --dtb "google,tarkin,mt8189-skywalker-tarkin,mediatek,mt8189" \
    --overlay tarkin-touchscreen --overlay tarkin-kb-cm1406 \
    --overlay tarkin-kb-cm1406-backlight --overlay tarkin-ca-kb-cm1406 \
    --overlay tarkin-ca-kb-cm1406-backlight >/dev/null
  # Pad it to a realistic partition size: the reader refuses anything under
  # VBOOT_MIN_SIZE, which is deliberate.
  truncate -s 2M "$FX/stock.bin" 2>/dev/null || dd if=/dev/zero of="$FX/stock.bin" bs=1M count=2 seek=1 conv=notrunc status=none
}

# env_for <extra assignments...>: run a script with the mock in front.
# run_recovery [--real] <script> args...
# --real puts the body-preserving futility in front of the mock one, so the
# signature is genuinely built and the Phase 11 verifier has something real to
# check. Without it the mock answers, which is enough for control-flow tests.
run_recovery() {
  local pfx="$MOCK"
  if [[ "${1:-}" == "--real" ]]; then pfx="$TMP/realfut"; shift; fi
  local script="$1"; shift
  PATH="$pfx:$PATH" \
  TARKIN_VBOOT_REPO="$ROOT" \
  DEVKEYS_DIR="$FX/devkeys" \
  DEVICETREE_DIR="$FX/device-tree" \
  ROOTDEV="$MOCK/rootdev" \
  SYS_BLOCK="${SYS_BLOCK:-/sys/block}" \
  MOCK_ROOT="${MOCK_ROOT:-/dev/mmcblk0p3}" \
  MOCK_DISK="${MOCK_DISK:-/dev/mmcblk0}" \
  MOCK_GPT_TYPES="${MOCK_GPT_TYPES:-1:state,2:kernel,3:root,4:kernel,5:root,12:efi}" \
  TARKIN_TEST_NO_ROOT=1 \
    bash "$RECOVERY/$script" "$@"
}

# ---------------------------------------------------------------------------
# Test 1: board detection
# ---------------------------------------------------------------------------
test_board_detection_accepts_tarkin() {
  setup_fixture
  out="$(run_recovery extract-kernel.sh --check-only 2>&1)"
  grep -q 'board      : OK (google,tarkin)' <<<"$out" || fail "the board was not recognised: $out"
  return 0
}

test_board_detection_rejects_other_boards() {
  setup_fixture
  printf 'google,kukui\0mediatek,mt8183\0' > "$FX/device-tree/compatible"
  out="$(run_recovery extract-kernel.sh --check-only 2>&1)"; rc=$?
  (( rc != 0 )) || fail "a non-Tarkin board was accepted"
  grep -q 'BLOCKED.*not a google,tarkin' <<<"$out" || fail "no clear reason given: $out"
  return 0
}

test_board_detection_rejects_missing_devicetree() {
  setup_fixture
  rm -f "$FX/device-tree/compatible"
  out="$(run_recovery extract-kernel.sh --check-only 2>&1)"; rc=$?
  (( rc != 0 )) || fail "a machine with no device tree was accepted"
  grep -q 'cannot read' <<<"$out" || fail "the missing device tree was not named: $out"
  return 0
}

# ---------------------------------------------------------------------------
# Test 2: partition identification
# ---------------------------------------------------------------------------
test_kernel_partition_derived_from_root_not_p1() {
  # The heart of the p1 mistake: on the eMMC, p1 is the stateful partition.
  # root p3 must give kernel p2, and p1 must never be consulted.
  # The disk is a directory here, so that "mmcblk0p2" is a path that can exist:
  # the derivation under test is the same, but a test cannot create
  # /dev/mmcblk0p2. TARKIN_TEST_ALLOW_REGULAR is the injectable form of the -b
  # test; production never sets it.
  setup_fixture
  mkdir -p "$TMP/dev"
  ln -sf "$FX/stock.bin" "$TMP/dev/mmcblk0p2"
  local out
  out="$(MOCK_ROOT="$TMP/dev/mmcblk0p3" MOCK_DISK="$TMP/dev/mmcblk0" \
         TARKIN_TEST_ALLOW_REGULAR=1 run_recovery extract-kernel.sh --check-only 2>&1)"
  grep -q "kernel partition: $TMP/dev/mmcblk0p2" <<<"$out" \
    || fail "root p3 did not give kernel p2: $(grep 'kernel partition' <<<"$out")"
  # and p1 (the stateful partition) is never proposed
  grep -q 'mmcblk0p1' <<<"$out" && { fail "p1 was consulted as a kernel"; return 1; }
  return 0
}

test_kernel_partition_for_the_b_slot() {
  setup_fixture
  mkdir -p "$TMP/dev"
  ln -sf "$FX/stock.bin" "$TMP/dev/mmcblk0p4"
  local out
  out="$(MOCK_ROOT="$TMP/dev/mmcblk0p5" MOCK_DISK="$TMP/dev/mmcblk0" \
         TARKIN_TEST_ALLOW_REGULAR=1 run_recovery extract-kernel.sh --check-only 2>&1)"
  grep -q "kernel partition: $TMP/dev/mmcblk0p4" <<<"$out" \
    || fail "root p5 did not give kernel p4: $(grep 'kernel partition' <<<"$out")"
  return 0
}

test_unexpected_root_partition_is_refused() {
  setup_fixture
  local out
  out="$(FORCE_ARCH=aarch64 MOCK_ROOT=/dev/mmcblk0p7 MOCK_DISK=/dev/mmcblk0 \
         run_recovery extract-kernel.sh --check-only 2>&1)"
  # The reason has to be the root partition, not something downstream. The
  # previous version of this test accepted "could not be derived" -- which is
  # what the script printed, because cgpt was being handed a device path
  # instead of a partition number. A test that accepts the generic message
  # cannot tell a working derivation from a broken one.
  grep -q 'expected p3 or p5' <<<"$out" \
    || fail "the wrong reason was given for refusing p7: $(grep 'kernel partition' <<<"$out")"
  grep -q 'Refusing to guess' <<<"$out" || fail "the refusal does not say why guessing is wrong"
  return 0
}

test_kernel_partition_with_wrong_type_guid_is_refused() {
  # Both the number and the type are checked; a layout where p2 exists but is
  # not a kernel partition must stop the read.
  setup_fixture
  mkdir -p "$TMP/dev"
  ln -sf "$FX/stock.bin" "$TMP/dev/mmcblk0p2"
  MOCK_ROOT="$TMP/dev/mmcblk0p3" MOCK_DISK="$TMP/dev/mmcblk0" TARKIN_TEST_ALLOW_REGULAR=1 \
    MOCK_GPT_TYPES="1:state,2:data,3:root" run_recovery extract-kernel.sh --check-only > "$TMP/o" 2>&1 \
    && { fail "a non-kernel p2 was accepted"; return 1; }
  grep -q 'is not a ChromeOS kernel partition' "$TMP/o" || fail "no type explanation: $(cat "$TMP/o")"
  return 0
}

test_missing_kernel_block_device_is_refused() {
  setup_fixture
  # A disk directory with no p2 inside it: the derived path is real-looking but
  # absent, which is the case a stale partition table produces.
  # A directory of its own: $TMP/dev is reused by other tests, and one of them
  # leaves a symlink called mmcblk0p2 there.
  mkdir -p "$TMP/d3"
  MOCK_ROOT="$TMP/d3/mmcblk0p3" MOCK_DISK="$TMP/d3/mmcblk0" TARKIN_TEST_ALLOW_REGULAR=1 \
    run_recovery extract-kernel.sh --check-only > "$TMP/o" 2>&1 \
    && { fail "a missing kernel partition was accepted"; return 1; }
  grep -q 'mmcblk0p2 does not exist' "$TMP/o" \
    || fail "the missing device is not named: $(grep 'kernel partition' "$TMP/o")"
  return 0
}

# ---------------------------------------------------------------------------
# Test 3: tools and keys
# ---------------------------------------------------------------------------
test_missing_signing_key_is_named_and_blocks() {
  setup_fixture
  rm -f "$FX/devkeys/kernel_data_key.vbprivk"
  out="$(run_recovery extract-kernel.sh --check-only 2>&1)"; rc=$?
  (( rc != 0 )) || fail "an absent private key was accepted"
  grep -q 'private key' <<<"$out" || fail "the missing key was not named: $out"
  grep -qi 'no way to make a bootable' <<<"$out" || fail "the consequence was not stated: $out"
  return 0
}

test_missing_keyblock_is_named() {
  setup_fixture
  rm -f "$FX/devkeys/kernel.keyblock"
  out="$(run_recovery extract-kernel.sh --check-only 2>&1)"
  grep -q 'keyblock' <<<"$out" || fail "the missing keyblock was not named: $out"
  return 0
}

test_missing_futility_is_named_and_blocks() {
  setup_fixture
  # A PATH with everything except futility.
  mkdir -p "$TMP/noful"
  # Everything the script's preamble needs before it can reach the tools
  # section. Leaving out mkdir used to make it die at "cannot create
  # /var/tmp/..." -- a failure that had nothing to do with futility.
  for t in rootdev cgpt dd cmp sha256sum grep sed awk tr cut head dirname basename \
           cat uname date od mkdir chmod rm mktemp truncate stat printf tee wc; do
    real="$(command -v "$t" 2>/dev/null)" && ln -sf "$real" "$TMP/noful/$t"
  done
  for t in bash busybox; do
    real="$(command -v "$t" 2>/dev/null)" && ln -sf "$real" "$TMP/noful/$t"
  done
  # Absolute path to bash: under PATH="$TMP/noful" a bare `bash` is whatever
  # that directory holds, and a missing one makes the script not run at all.
  # A non-zero exit from a script that never ran is not a refusal.
  out="$(PATH="$TMP/noful" DEVKEYS_DIR="$FX/devkeys" DEVICETREE_DIR="$FX/device-tree" \
    ROOTDEV="$MOCK/rootdev" MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 FORCE_ARCH=aarch64 \
    TARKIN_TEST_NO_ROOT=1 "$(command -v bash)" "$RECOVERY/extract-kernel.sh" --check-only 2>&1)"; rc=$?
  [[ -n "$out" ]] || { fail "the script produced no output, so it did not run"; return 1; }
  (( rc != 0 )) || { fail "an absent futility was accepted"; return 1; }
  grep -q 'futility' <<<"$out" || { fail "futility was not named: $out"; return 1; }
  # And it really is the futility check talking, not a generic early exit.
  grep -q 'repack tools' <<<"$out" || { fail "the tools section did not run: $(head -5 <<<"$out")"; return 1; }
  return 0
}

test_repack_without_keys_refuses_before_signing() {
  setup_fixture
  rm -f "$FX/devkeys/kernel_data_key.vbprivk"
  out="$(run_recovery repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" 2>&1)"; rc=$?
  (( rc != 0 )) || fail "repack succeeded without a signing key"
  grep -q 'cannot repack' <<<"$out" || fail "no clear refusal: $out"
  [[ ! -s "$TMP/rp/kernel.bin" ]] || fail "a kernel was produced anyway"
  return 0
}

# ---------------------------------------------------------------------------
# Test 4: the body
# ---------------------------------------------------------------------------
test_bare_image_is_refused() {
  setup_fixture
  dd if=/dev/zero of="$FX/stock.bin" bs=1k count=64 status=none
  printf 'ARM\144' | dd of="$FX/stock.bin" bs=1 seek=56 conv=notrunc status=none
  truncate -s 2M "$FX/stock.bin"
  out="$(run_recovery repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" 2>&1)"; rc=$?
  (( rc != 0 )) || fail "a bare arm64 Image was signed"
  grep -qi 'not the Tarkin FIT\|No FIT' <<<"$out" || fail "no FIT explanation: $out"
  grep -qi 'would boot without a display' <<<"$out" || grep -qi 'no display' <<<"$out" \
    || fail "the consequence was not stated: $out"
  return 0
}

test_fit_without_the_tarkin_dtb_is_refused() {
  setup_fixture
  write_real_futility
  python3 "$HERE/tools/make-fit.py" "$FX/stock.bin" --no-board-dtb \
    --overlay tarkin-touchscreen >/dev/null
  truncate -s 2M "$FX/stock.bin"
  out="$(run_recovery --real repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "a FIT with no Tarkin DTB was signed"; return 1; }
  grep -q 'does not carry everything this board needs\|not the Tarkin FIT\|board DTB' <<<"$out" \
    || fail "the missing DTB was not reported: $(tail -6 <<<"$out")"
  return 0
}

test_fit_missing_one_overlay_is_refused() {
  setup_fixture
  python3 "$HERE/tools/make-fit.py" "$FX/stock.bin" \
    --dtb "google,tarkin,mt8189-skywalker-tarkin,mediatek,mt8189" \
    --overlay tarkin-touchscreen --overlay tarkin-kb-cm1406 \
    --overlay tarkin-kb-cm1406-backlight --overlay tarkin-ca-kb-cm1406 >/dev/null
  truncate -s 2M "$FX/stock.bin"
  out="$(run_recovery repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" 2>&1)"; rc=$?
  (( rc != 0 )) || fail "a FIT missing an overlay was signed"
  grep -q 'absent.*tarkin-ca-kb-cm1406-backlight' <<<"$out" || fail "the missing overlay was not named: $out"
  return 0
}

test_overlay_prefix_collision_is_not_mistaken_for_presence() {
  # "tarkin-ca-kb-cm1406" is a prefix of "tarkin-ca-kb-cm1406-backlight". A
  # substring match would report the former present when only the latter is.
  setup_fixture
  python3 "$HERE/tools/make-fit.py" "$FX/stock.bin" \
    --dtb "google,tarkin,mt8189-skywalker-tarkin" \
    --overlay tarkin-touchscreen --overlay tarkin-kb-cm1406 \
    --overlay tarkin-kb-cm1406-backlight --overlay tarkin-ca-kb-cm1406-backlight >/dev/null
  truncate -s 2M "$FX/stock.bin"
  out="$(bash "$RECOVERY/inspect-fit.sh" "$FX/stock.bin" 2>&1)"
  grep -q '\[absent\] tarkin-ca-kb-cm1406$' <<<"$out" \
    || fail "the base overlay was reported present because its -backlight variant is: $out"
  return 0
}

test_truncated_fit_is_refused() {
  setup_fixture
  python3 "$HERE/tools/make-fit.py" "$FX/stock.bin" --truncate-struct \
    --dtb "google,tarkin,mt8189-skywalker-tarkin" >/dev/null
  truncate -s 2M "$FX/stock.bin"
  out="$(bash "$RECOVERY/inspect-fit.sh" "$FX/stock.bin" 2>&1)"; rc=$?
  (( rc != 0 )) || fail "a truncated FIT passed"
  grep -qi 'does not carry\|absent' <<<"$out" || fail "no diagnosis: $out"
  return 0
}

test_empty_stock_file_is_refused() {
  setup_fixture
  : > "$FX/stock.bin"
  out="$(run_recovery repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" 2>&1)"; rc=$?
  (( rc != 0 )) || fail "an empty stock file was signed"
  return 0
}

# ---------------------------------------------------------------------------
# Test 5: the command line
# ---------------------------------------------------------------------------
test_cmdline_without_partnroff_pairing_is_refused() {
  setup_fixture
  out="$(run_recovery repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" \
    --cmdline 'console= loglevel=7 init=/sbin/init PARTNROFF=1 rootwait' 2>&1)"; rc=$?
  [[ -n "$out" ]] || { fail "the script produced no output at all"; return 1; }
  (( rc != 0 )) || fail "a cmdline with a bare PARTNROFF was accepted"
  grep -q 'PARTNROFF appears without' <<<"$out" || fail "no explanation: $out"
  return 0
}

test_cmdline_without_init_is_refused() {
  setup_fixture
  out="$(run_recovery repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" \
    --cmdline 'console= root=PARTUUID=%U/PARTNROFF=1 rw' 2>&1)"; rc=$?
  (( rc != 0 )) || fail "a cmdline with no init= was accepted"
  grep -q 'no init=' <<<"$out" || fail "no explanation: $out"
  return 0
}

# ---------------------------------------------------------------------------
# Test 6: the happy path
# ---------------------------------------------------------------------------
test_good_stock_is_repacked_verified_and_reported() {
  # A signed fixture, and the body-preserving futility: the repack must really
  # be built and really verify, not be answered by the recording mock.
  setup_signed_fixture || return 1
  write_real_futility
  ls "$TMP/realfut/futility" >/dev/null || { fail "the real futility was not created"; return 1; }
  run_recovery --real repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" > "$TMP/o" 2>&1 \
    || { fail "repack of a good fixture failed: $(cat "$TMP/o")"; }
  [[ -s "$TMP/rp/kernel.bin" ]] || fail "no kernel.bin produced"
  # The mock records what futility was asked for; the real one would sign these.
  [[ -f "$TMP/rp/kernel.bin.meta" ]] || fail "futility was never invoked"
  grep -qx 'flags=0x0' "$TMP/rp/kernel.bin.meta" \
    || fail "flags were not 0: $(head -1 "$TMP/rp/kernel.bin.meta")"
  grep -q 'root=PARTUUID=%U/PARTNROFF=1' "$TMP/rp/kernel.bin.meta" || fail "the cmdline did not carry PARTNROFF"
  grep -q 'init=/sbin/init' "$TMP/rp/kernel.bin.meta" || fail "the cmdline did not carry init="
  grep -q 'keyblock=.*kernel.keyblock' "$TMP/rp/kernel.bin.meta" || fail "the keyblock was not the devkey one"
  [[ -s "$TMP/rp/repack-report.txt" ]] || fail "no report written"
  grep -q 'Result: built and verified' "$TMP/o" || fail "the run did not report success: $(tail -5 "$TMP/o")"
  return 0
}

test_repack_failure_leaves_no_kernel() {
  setup_fixture
  write_real_futility
  # A fresh output directory: $TMP/rp is reused by the test above, and a
  # leftover kernel.bin from it would fail this test for the wrong reason.
  rm -rf "$TMP/rpF"
  out="$(MOCK_FUTILITY_REPACK_FAIL=1 run_recovery --real repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rpF" 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "a failed repack was reported as success"; return 1; }
  grep -q 'repack failed' <<<"$out" || { fail "no diagnosis: $(tail -4 <<<"$out")"; return 1; }
  # The message has to say WHY, or the reader has nothing to act on.
  grep -q 'futility vbutil_kernel --repack failed' <<<"$out" \
    || fail "the failure is not explained: $(grep 'repack failed' <<<"$out")"
  [[ ! -s "$TMP/rpF/kernel.bin" ]] || fail "a kernel file was left behind after a failure"
  return 0
}

test_repack_with_dropped_body_is_refused() {
  setup_fixture
  write_real_futility
  out="$(MOCK_FUTILITY_DROP_BODY=1 run_recovery --real repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "an empty repack output was accepted"; return 1; }
  # Two acceptable refusals: the repack refused to write an empty blob, or it
  # wrote one and the verifier rejected it. Both stop the install; what is not
  # acceptable is silence.
  grep -qiE 'repack failed|repack produced no output|too small|only .* bytes|does NOT verify' <<<"$out" \
    || fail "no diagnosis for a dropped body: $(tail -5 <<<"$out")"
  return 0
}

test_cmdline_that_did_not_land_is_detected() {
  # futility succeeded but wrote the old config: the blob would boot ChromeOS'
  # init. The read-back comparison is the only thing that catches this.
  setup_fixture
  out="$(MOCK_FUTILITY_IGNORE_CMD=1 run_recovery repack-kernel.sh --stock "$FX/stock.bin" --out "$TMP/rp" 2>&1)"; rc=$?
  (( rc != 0 )) || fail "a blob whose cmdline did not land was accepted"
  grep -q 'not the one that was asked for' <<<"$out" || fail "no cmdline mismatch reported: $out"
  return 0
}

# ---------------------------------------------------------------------------
# Test 7: extract-kernel end to end, against a block device
# ---------------------------------------------------------------------------
test_extract_reads_the_source_read_only() {
  # End to end: extract-kernel.sh must read the fixture and leave it byte for
  # byte identical, and its report must say so. The fixture is a regular file
  # aliased where the mock's p2 would be; TARKIN_TEST_ALLOW_REGULAR is the
  # injectable form of the -b test. Production never sets it.
  setup_signed_fixture || return 1
  # A device-shaped layout, sda style: rootdev says .../sda3, so the kernel is
  # .../sda2. Both are symlinks to fixture files here.
  ln -sf "$FX/stock.bin" "$TMP/sda2"
  ln -sf /dev/null "$TMP/sda3"
  local before after
  before="$(sha256sum "$FX/stock.bin" | awk '{print $1}')"
  rm -rf "$TMP/ex"; mkdir -p "$TMP/ex"
  out="$(env PATH="$TMP/realfut:$PATH" TARKIN_VBOOT_REPO="$ROOT" DEVKEYS_DIR="$FX/devkeys" DEVICETREE_DIR="$FX/device-tree" \
      ROOTDEV="$MOCK/rootdev" MOCK_ROOT="$TMP/sda3" MOCK_DISK="$TMP/sda" TARKIN_TEST_NO_ROOT=1 \
      TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 MOCK_GPT_TYPES="1:state,2:kernel,3:root" \
      bash "$RECOVERY/extract-kernel.sh" --out "$TMP/ex" 2>&1)"; rc=$?
  after="$(sha256sum "$FX/stock.bin" | awk '{print $1}')"
  [[ "$before" == "$after" ]] || { fail "the source changed: the read was not read-only"; return 1; }
  (( rc == 0 )) || { fail "extraction of a good fixture failed: $(tail -8 <<<"$out")"; return 1; }
  grep -q 'read-only' <<<"$out" || { fail "the run did not say it was read-only"; return 1; }
  [[ -s "$TMP/ex/stock.bin" ]] || { fail "no recovery copy was kept"; return 1; }
  # RECOVERY.txt is the note that ships with the saved bytes; check what it
  # actually promises, not a phrase from the console log.
  grep -q 'Recovery copy of the ChromeOS kernel' "$TMP/ex/RECOVERY.txt" \
    || { fail "no RECOVERY.txt"; return 1; }
  grep -q "SHA-256    : $before" "$TMP/ex/RECOVERY.txt" \
    || { fail "RECOVERY.txt does not record the hash of what was saved"; return 1; }
  grep -q "sha256 : $before" <<<"$out" || { fail "the report's hash is not the source's"; return 1; }
  grep -q 'Result: recovered' <<<"$out" || { fail "the run did not report recovery: $(tail -4 <<<"$out")"; return 1; }
  return 0
}

test_extract_refuses_a_body_that_is_not_the_fit() {
  setup_fixture
  dd if=/dev/zero of="$FX/stock.bin" bs=1M count=2 status=none
  ln -sf "$FX/stock.bin" "$TMP/sda2"
  ln -sf /dev/null "$TMP/sda3"
  rm -rf "$TMP/ex"; mkdir -p "$TMP/ex"
  out="$(env PATH="$MOCK:$PATH" DEVKEYS_DIR="$FX/devkeys" DEVICETREE_DIR="$FX/device-tree" \
    ROOTDEV="$MOCK/rootdev" MOCK_ROOT="$TMP/sda3" MOCK_DISK="$TMP/sda" TARKIN_TEST_NO_ROOT=1 \
    TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 MOCK_GPT_TYPES="1:state,2:kernel,3:root" \
    bash "$RECOVERY/extract-kernel.sh" --out "$TMP/ex" 2>&1)"; rc=$?
  [[ -n "$out" ]] || { fail "the script did not run"; return 1; }
  (( rc != 0 )) || { fail "extraction succeeded on a blob with no FIT"; return 1; }
  grep -q 'BLOCKED' <<<"$out" || { fail "no blocker reported: $(tail -6 <<<"$out")"; return 1; }
  return 0
}

test_extract_keeps_the_recovery_copy_on_failure() {
  # The recovery copy is written before the repack precisely so that a later
  # failure leaves the original bytes available: it is what puts ChromeOS back.
  #
  # So the run here must really fail, for a reason that happens AFTER the copy
  # -- a missing signing key. An earlier version of this test pointed the script
  # at a kernel path that did not exist, which failed before anything was
  # written, and then the copy it was asserting on was a leftover from the
  # previous test. Deleting the directory first is what makes that impossible.
  setup_signed_fixture || return 1
  ln -sf "$FX/stock.bin" "$TMP/sda2"
  ln -sf /dev/null "$TMP/sda3"
  rm -rf "$TMP/exf"; mkdir -p "$TMP/exf"
  # The keyblock is gone; everything else is in place.
  rm -f "$FX/devkeys/kernel.keyblock"
  local out rc
  out="$(env PATH="$TMP/realfut:$PATH" TARKIN_VBOOT_REPO="$ROOT" DEVKEYS_DIR="$FX/devkeys" \
      DEVICETREE_DIR="$FX/device-tree" ROOTDEV="$MOCK/rootdev" MOCK_ROOT="$TMP/sda3" MOCK_DISK="$TMP/sda" TARKIN_TEST_NO_ROOT=1 \
      TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 MOCK_GPT_TYPES="1:state,2:kernel,3:root" \
      bash "$RECOVERY/extract-kernel.sh" --out "$TMP/exf" 2>&1)"; rc=$?
  # A refusal that never ran is not a refusal.
  [[ -n "$out" ]] || { fail "the script produced no output at all"; return 1; }
  # Exit 2 is "read, but not signable" -- distinct from 1, "could not even find
  # or read the source". Missing keys must not prevent keeping the bytes.
  (( rc == 2 )) || { fail "expected exit 2 (read but unsignable), got $rc: $(tail -4 <<<"$out")"; return 1; }
  grep -q 'keyblock' <<<"$out" || { fail "the refusal does not name the keyblock: $(tail -6 <<<"$out")"; return 1; }
  grep -q 'NOT signable' <<<"$out" || { fail "the run does not say it is unsignable"; return 1; }
  grep -q 'Result: recovered' <<<"$out" && { fail "an unsignable run claimed full success"; return 1; }
  # The bytes are on disk, identical to the source, even though the run failed.
  [[ -s "$TMP/exf/stock.bin" ]] || { fail "no stock.bin was kept: $(tail -6 <<<"$out")"; return 1; }
  if ! cmp -s "$TMP/exf/stock.bin" "$FX/stock.bin"; then
    fail "the recovery copy differs from the source"
    return 1
  fi
  # ...and readable by the user who will copy it off, not just by root. The
  # script ran unprivileged here, so a -r test with the same identity is the
  # honest check; asserting it through sudo would prove nothing.
  [[ -r "$TMP/exf/stock.bin" ]] \
    || { fail "the recovery copy is not readable by the invoking user"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Test 8: the scripts are what the docs say they are
# ---------------------------------------------------------------------------
test_no_allow_unsigned_anywhere_in_the_production_path() {
  # --allow-unsigned exists for local experiments in the image assembler. It
  # must never appear in the on-device scripts.
  if grep -rn -- '--allow-unsigned' "$RECOVERY" "$ROOT/install/install-usb.sh" 2>/dev/null \
       | grep -v '^[^:]*:[0-9]*: *#' >/dev/null; then
    fail "--allow-unsigned appears in the on-device path"
  fi
  return 0
}

# Strip heredocs. The recovery scripts print instructions that contain
# `sudo dd if=stock.bin of=$stock`, and that text is advice for a human, not a
# write. But a check that only skips echo lines can be defeated by an
# instruction living inside a heredoc on a line of its own -- and a real `dd`
# hidden in a heredoc would be invisible either way. So: remove the heredoc
# bodies entirely, then look at what is left, which is only code.
recovery_code() {
  # stdin: a shell script. stdout: the script with heredoc bodies removed.
  awk '
    state == 0 && match($0, /<<-?[ ]*[\047"\]?[A-Za-z_][A-Za-z0-9_]*/) {
      tag = substr($0, RSTART, RLENGTH)
      sub(/^<<-?[ ]*/, "", tag); gsub(/[\047"\\]/, "", tag)
      print "  # [heredoc " tag " elided]"
      state = 1; next
    }
    state == 1 { if ($0 ~ ("^[ \t]*" tag "[ \t]*$")) state = 0; next }
    # Printing an instruction is not performing it: "sudo dd if=stock.bin
    # of=/dev/mmcblk0p2" inside an echo tells a human what to type.
    /^[ \t]*(echo|printf|log|say|warn)[ \t]/ { next }
    { print }
  '
}

test_recovery_scripts_never_write_to_chromeos_partitions() {
  # The invariant, in one sentence: in the on-device path, `dd` reads from a
  # partition and writes to a file. Never the reverse, and never to a device.
  #
  # This is the audit the user asked for (priority 4), so it is also given its
  # own negative test below: a script that DOES write must be caught. A grep
  # that never fires proves nothing.
  local f code bad=0
  for f in "$RECOVERY"/*.sh; do
    code="$(recovery_code < "$f")"
    # 1. No dd whose destination is a device path.
    if grep -nE 'dd[^|]*of="?/dev/' <<<"$code" >/dev/null; then
      fail "${f##*/} writes dd output to a device: $(grep -nE 'dd[^|]*of="?/dev/' <<<"$code" | head -2)"
      bad=1
    fi
    # 2. No redirect or tee into a device, other than /dev/null and /dev/std*.
    if grep -nE '>>?[[:space:]]*/dev/(mmcblk|nvme|sd|loop)' <<<"$code" >/dev/null; then
      fail "${f##*/} redirects into a device"
      bad=1
    fi
    if grep -nE 'tee[^|]*[[:space:]]/dev/(mmcblk|nvme|sd|loop)' <<<"$code" >/dev/null; then
      fail "${f##*/} tees into a device"
      bad=1
    fi
    # 3. Every dd destination is a variable or a temp path, never a literal.
    local dest
    dest="$(grep -hoE 'of=[^ ]+' <<<"$code" | sed 's/^of=//' | grep -vE '^"?\$|^"?/tmp/|^"?\$\(mktemp' || true)"
    [[ -z "$dest" ]] || { fail "${f##*/} has a literal dd destination: $dest"; bad=1; }
  done
  # The library and the installer share the invariant; test them the same way.
  for f in "$ROOT/scripts/lib-kernel-recovery.sh" "$ROOT/install/install-usb.sh" \
           "$ROOT/scripts/check-usb.sh"; do
    code="$(recovery_code < "$f")"
    if grep -nE 'dd[^|]*of="?/dev/(mmcblk|nvme)' <<<"$code" >/dev/null; then
      fail "${f##*/} writes dd output to the internal disk"
      bad=1
    fi
  done
  return $bad
}

test_the_write_audit_itself_catches_a_write() {
  # If the audit above cannot fail, it is decoration. Run the same predicates
  # over a script that does the forbidden thing.
  local bad
  bad="$(mktemp)"
  cat > "$bad" <<'EOS'
#!/bin/sh
dd if=stock.bin of="$part" bs=1M
dd if=kernel.bin of=/dev/mmcblk0p2 bs=1M conv=fsync
cat payload > /dev/mmcblk0
EOS
  local code hits=0
  code="$(recovery_code < "$bad")"
  grep -qE 'dd[^|]*of="?/dev/' <<<"$code" && hits=$((hits+1))
  grep -qE '>>?[[:space:]]*/dev/(mmcblk|nvme|sd|loop)' <<<"$code" && hits=$((hits+1))
  local dest
  dest="$(grep -hoE 'of=[^ ]+' <<<"$code" | sed 's/^of=//' | grep -vE '^"?\$' || true)"
  [[ -n "$dest" ]] && hits=$((hits+1))
  rm -f "$bad"
  [[ $hits -ge 2 ]] || fail "the write audit does not catch a real write ($hits of 3 predicates fired)"
  return 0
}

test_devkeys_are_checked_and_the_caveat_is_stated() {
  # Priority 5 of the phase-12 brief: the devkeys must be genuinely checked,
  # and a test fixture must never be confused with a signature the firmware
  # trusts. Two separate claims, asserted separately:
  #
  #   A. the scripts read the keys from the ChromeOS path and refuse when one
  #      is missing or unreadable -- i.e. the check is a real access(), not a
  #      string compare;
  #   B. nothing in the tree claims that a signature made here proves anything
  #      to depthcharge. "It verifies" (the blob is well formed and signed by
  #      the key we hold) is not "the firmware will accept it" (the GBB's
  #      recovery key list contains that key's hash).
  local lib="$ROOT/scripts/lib-kernel-recovery.sh"
  grep -q '/usr/share/vboot/devkeys' "$lib" \
    || { fail "the keys are not looked for on the ChromeOS path"; return 1; }
  grep -qE '\[\[ -r "\$KB" \]\]' "$lib" \
    || { fail "the keyblock is not tested for readability"; return 1; }
  grep -qE '\[\[ -r "\$SK" \]\]' "$lib" \
    || { fail "the private key is not tested for readability"; return 1; }

  # A unreadable key must be a different message from a missing one, because
  # the fixes differ (permissions vs a build without devkeys).
  local fx="$TMP/permkeys"
  rm -rf "$fx"; mkdir -p "$fx"
  printf 'k' > "$fx/kernel.keyblock"
  printf 's' > "$fx/kernel_data_key.vbprivk"
  chmod 000 "$fx/kernel.keyblock"
  local out
  out="$(DEVKEYS_DIR="$fx" bash -c '. "$1"; tarkin_signing_keys_problem' _ "$lib" 2>&1)"
  chmod 600 "$fx/kernel.keyblock"
  [[ -n "$out" ]] || { fail "an unreadable keyblock produced no complaint"; return 1; }
  grep -q 'keyblock' <<<"$out" || { fail "the complaint does not name the keyblock"; return 1; }

  # B: the four-way claim must exist in the docs, in the right words, and no
  # file may assert that firmware acceptance was verified.
  local doc="$ROOT/docs/PHASE12-ON-DEVICE.md"
  grep -q 'cannot be checked here' "$doc" \
    || { fail "the docs do not state that firmware trust cannot be checked here"; return 1; }
  local lies
  lies="$(grep -rniE '(firmware|depthcharge)[^.]{0,40}(accept|trust)[^.]{0,20}(verified|confirmed|tested)' \
           "$ROOT/docs" "$ROOT/README.md" "$ROOT/scripts" "$ROOT/install" 2>/dev/null \
         | grep -viE 'never|cannot|not |no |unverif' || true)"
  [[ -z "$lies" ]] || { fail "a file claims firmware acceptance was verified: $(head -2 <<<"$lies")"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Test: the scripts run on what ChromeOS actually has
# ---------------------------------------------------------------------------
# This exists because of a defect it now prevents: inspect-fit.sh located the
# FIT with `grep -abo`, which GNU grep supports and busybox grep does NOT.
# ChromeOS ships busybox grep, so on the real machine the search failed and
# every genuine kernel was reported as "No FIT found". Nothing in the test suite
# could have caught that by reading the code.
#
# So the check runs the scripts with a PATH containing busybox applets only --
# no python3, no git, no GNU grep -- and asserts they still work.
busybox_only_run() {
  # busybox_only_run <script> args...
  local bb="$TMP/bbpath"
  if [[ ! -x "$bb/grep" ]]; then
    local a
    command -v busybox >/dev/null 2>&1 || return 77   # no busybox here
    mkdir -p "$bb"
    for a in awk sed grep dd od cut tr head tail sort cat ls stat mktemp \
             printf test chmod mkdir rm ln id date uname basename dirname wc \
             tee env cmp sha256sum; do
      busybox --list 2>/dev/null | grep -qx "$a" && ln -sf "$(command -v busybox)" "$bb/$a"
    done
    ln -sf "$(command -v bash)" "$bb/bash"
  fi
  [[ -x "$bb/grep" ]] || return 77
  env -i PATH="$bb" HOME=/root TMPDIR="$TMP" "$bb/bash" --noprofile --norc "$@"
}

test_scripts_run_with_busybox_tools_only() {
  local bb; bb="$(command -v busybox)" || { echo "no busybox installed; cannot check"; return 77; }
  # The scripts must not need any command that busybox does not provide. Grep
  # for the ones that have bitten us or would: GNU-only grep flags, and the
  # programs ChromeOS does not ship at all.
  local hit
  hit="$(grep -nE '(grep|sed)[[:space:]]+-[a-zA-Z]*(-abo|ab|-b[[:space:]])' \
           "$RECOVERY"/*.sh "$ROOT/scripts/lib-kernel-recovery.sh" 2>/dev/null \
         | grep -v '^\S*:[0-9]*: *#' | grep -v 'used to be' || true)"
  [[ -z "$hit" ]] || { fail "a GNU-only grep flag is used: $hit"; return 1; }
  # And the positive proof: the FIT walker finds the FIT with busybox od+awk.
  setup_fixture
  local out
  out="$(busybox_only_run "$RECOVERY/inspect-fit.sh" "$FX/stock.bin" 2>&1)" || true
  [[ -n "$out" ]] || { fail "inspect-fit.sh produced nothing under busybox only"; return 1; }
  grep -q 'kind        : FIT' <<<"$out" \
    || { fail "the FIT is not found with busybox tools: $(head -4 <<<"$out")"; return 1; }
  grep -q 'board DTB   : present' <<<"$out" \
    || { fail "the board DTB is not recognised with busybox tools"; return 1; }
  local n; n="$(grep -c '\[ok\]     ' <<<"$out")"
  (( n == 5 )) || { fail "expected 5 overlays, got $n, under busybox tools"; return 1; }
  return 0
}

test_scripts_do_not_touch_firmware_or_write_protection() {
  if grep -rn 'flashrom\|wp_screen\|disable_wp\|gbb\|crossystem dev_boot' "$RECOVERY"/*.sh >/dev/null; then
    fail "a recovery script touches firmware, GBB or write protection"
  fi
  return 0
}

echo "== phase 12: on-device kernel recovery"
t_run "board detection accepts google,tarkin"            test_board_detection_accepts_tarkin
t_run "board detection rejects another board"            test_board_detection_rejects_other_boards
t_run "board detection rejects a missing device tree"    test_board_detection_rejects_missing_devicetree
t_run "kernel partition derived from root, not p1"       test_kernel_partition_derived_from_root_not_p1
t_run "root on p5 gives kernel p4"                       test_kernel_partition_for_the_b_slot
t_run "an unexpected root partition is refused"          test_unexpected_root_partition_is_refused
t_run "a non-kernel p2 type GUID is refused"             test_kernel_partition_with_wrong_type_guid_is_refused
t_run "a missing kernel block device is refused"         test_missing_kernel_block_device_is_refused
t_run "a missing private key is named and blocks"        test_missing_signing_key_is_named_and_blocks
t_run "a missing keyblock is named"                      test_missing_keyblock_is_named
t_run "a missing futility is named and blocks"           test_missing_futility_is_named_and_blocks
t_run "repack without keys refuses before signing"       test_repack_without_keys_refuses_before_signing
t_run "a bare arm64 Image is refused"                    test_bare_image_is_refused
t_run "a FIT without the Tarkin DTB is refused"          test_fit_without_the_tarkin_dtb_is_refused
t_run "a FIT missing one overlay is refused"             test_fit_missing_one_overlay_is_refused
t_run "an overlay prefix collision is not presence"      test_overlay_prefix_collision_is_not_mistaken_for_presence
t_run "a truncated FIT is refused"                       test_truncated_fit_is_refused
t_run "an empty stock file is refused"                   test_empty_stock_file_is_refused
t_run "a bare PARTNROFF in the cmdline is refused"       test_cmdline_without_partnroff_pairing_is_refused
t_run "a cmdline without init= is refused"               test_cmdline_without_init_is_refused
t_run "a good stock is repacked, verified and reported"  test_good_stock_is_repacked_verified_and_reported
t_run "a failed repack leaves no kernel behind"          test_repack_failure_leaves_no_kernel
t_run "a repack with the body dropped is refused"        test_repack_with_dropped_body_is_refused
t_run "a cmdline that did not land is detected"          test_cmdline_that_did_not_land_is_detected
t_run "extract reads the source read-only"               test_extract_reads_the_source_read_only
t_run "extract refuses a body that is not the FIT"       test_extract_refuses_a_body_that_is_not_the_fit
t_run "extract keeps the recovery copy"                  test_extract_keeps_the_recovery_copy_on_failure
t_run "no --allow-unsigned in the on-device path"        test_no_allow_unsigned_anywhere_in_the_production_path
t_run "no writes to ChromeOS partitions"                 test_recovery_scripts_never_write_to_chromeos_partitions
t_run "that write audit catches a real write"            test_the_write_audit_itself_catches_a_write
t_run "no firmware, GBB or write-protect access"         test_scripts_do_not_touch_firmware_or_write_protection
t_run "devkeys are checked; firmware trust is not claimed" test_devkeys_are_checked_and_the_caveat_is_stated
t_run "the on-device scripts run on busybox tools only"   test_scripts_run_with_busybox_tools_only

echo
echo "== $((PASS+FAIL)) test(s): $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
