#!/bin/bash
# Negative tests for scripts/vboot/vboot_blob.py and vboot_kernel.py.
#
# The point of this suite is that every one of these cases must be REJECTED,
# with a message naming the specific problem. A verifier that accepts everything
# passes all the positive tests in the world; these are the tests that would
# fail if it ever started doing that.
#
# Nothing here needs root, a device, vboot's source tree, or network: what it
# needs, it builds -- either a synthetic signed partition with its own throwaway
# RSA key, or (when they happen to be present) coreboot/vboot's own test data.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VK="$ROOT/scripts/vboot/vboot_kernel.py"
VB="$ROOT/scripts/vboot/vboot_blob.py"
TMP="$(mktemp -d /tmp/vboot-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0 skip=0
t_run() {
  local name="$1" fn="$2" rc
  local out; out="$("$fn" 2>&1)"; rc=$?
  if (( rc == 77 )); then
    printf '  %-58s skipped (%s)\n' "$name" "$out"; (( skip++ )); return 0
  fi
  if (( rc == 0 )); then
    printf '  %-58s ok\n' "$name"; (( pass++ ))
  else
    printf '  %-58s FAILED\n' "$name"
    printf '%s\n' "$out" | sed 's/^/      /'
    (( fail++ ))
  fi
}

command -v python3 >/dev/null 2>&1 || { echo "python3 is required"; exit 1; }
command -v openssl >/dev/null 2>&1 || { echo "openssl is required to make test keys"; exit 1; }

DATA_KEY="$TMP/data.pem"
SIGN_KEY="$TMP/sign.pem"
openssl genrsa -out "$DATA_KEY" 2048 2>/dev/null || { echo "cannot make a key"; exit 1; }
openssl genrsa -out "$SIGN_KEY" 2048 2>/dev/null || { echo "cannot make a key"; exit 1; }
OTHER_KEY="$TMP/other.pem"
openssl genrsa -out "$OTHER_KEY" 2048 2>/dev/null

# A kernel-shaped payload: arm64 Image magic at 56, 1 MiB long.
make_kernel() {
  python3 - "$1" <<'PY'
import sys
d = bytearray(1024 * 1024)
d[56:60] = b"ARM\x64"
d[16:24] = (0x80080000).to_bytes(8, "little")
d[32:40] = (0x200000).to_bytes(8, "little")
open(sys.argv[1], "wb").write(d)
PY
}
CMDLINE="$TMP/cmdline"
printf 'console= loglevel=7 init=/sbin/init root=PARTUUID=%%U/PARTNROFF=1 rootwait rw\n' > "$CMDLINE"
make_kernel "$TMP/kernel.bin"

# A genuine, signed partition built with the throwaway key.
make_good() {
  python3 - "$DATA_KEY" "$SIGN_KEY" "$TMP/kernel.bin" "$CMDLINE" "$1" <<'PY'
import sys
sys.path.insert(0, __import__("os").path.join(
    __import__("os").path.dirname(__import__("os").path.abspath(sys.argv[0])), ""))
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ.get("REPO_ROOT", "."))
import vboot_blob as V
dk, sk, kernel_path, cmd_path, out = sys.argv[1:6]
part = V.sign_kernel_partition(open(kernel_path, "rb").read(),
                               open(cmd_path, "rb").read().rstrip(b"\0"),
                               dk, sk, flags=0)
open(out, "wb").write(part)
PY
}
export REPO_ROOT="$ROOT"

GOOD="$TMP/good.part"
if ! REPO_ROOT="$ROOT" python3 - "$DATA_KEY" "$SIGN_KEY" "$TMP/kernel.bin" "$CMDLINE" "$GOOD" <<'PY'
import sys
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ["REPO_ROOT"])
import vboot_blob as V
dk, sk, kp, cp, out = sys.argv[1:6]
part = V.sign_kernel_partition(open(kp, "rb").read(),
                               open(cp, "rb").read().rstrip(b"\0"), dk, sk, flags=0)
open(out, "wb").write(part)
PY
then
  echo "could not build the reference partition"; exit 1
fi

PUB="$TMP/sign.pub"
REPO_ROOT="$ROOT" python3 - "$SIGN_KEY" "$PUB" <<'PY'
import sys
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ["REPO_ROOT"])
import vboot_blob as V
n, _d = V.load_private_key(sys.argv[1])
open(sys.argv[2], "wb").write(V.packed_key_bytes(n, V.algorithm_for_modulus(n)))
PY

# apply <src> <dst> <python-expr on bytearray b>: a mutated copy
mutate() {
  REPO_ROOT="$ROOT" python3 - "$1" "$2" "$3" <<'PY'
import sys
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ["REPO_ROOT"])
import vboot_blob as V
src, dst, expr = sys.argv[1:4]
b = bytearray(open(src, "rb").read())
kb = V.parse_keyblock(bytes(b))
preamble_off = kb.size
exec(expr, {"b": b, "kb": kb, "po": preamble_off, "V": V})
open(dst, "wb").write(bytes(b))
PY
}

expect_fail() {
  local blob="$1" want="$2" out rc
  local args=(verify "$blob")
  [[ -n "${3:-}" ]] && args+=(--key "$3")
  [[ -n "${4:-}" ]] && args+=("$4")
  out="$(python3 "$VK" "${args[@]}" 2>&1)"; rc=$?
  if (( rc == 0 )); then
    echo "ACCEPTED a blob it should have refused"
    printf '%s\n' "$out" | head -6
    return 1
  fi
  if ! grep -qi -- "$want" <<<"$out"; then
    echo "refused, but without saying '$want':"
    printf '%s\n' "$out" | head -6
    return 1
  fi
  return 0
}

# --- 1. the good case must pass, or every test below proves nothing ---------

test_valid_partition_is_accepted() {
  local out rc
  out="$(python3 "$VK" verify "$GOOD" --key "$PUB" --min-size 1048576 2>&1)"; rc=$?
  (( rc == 0 )) || { echo "the verifier rejected a partition it just built:"; \
                     printf '%s\n' "$out" | sed 's/^/    /'; return 1; }
  grep -q 'signature verified against' <<<"$out" || { echo "it did not report the key check"; return 1; }
  grep -q 'PARTNROFF' <<<"$out" || { echo "it did not report the command line"; return 1; }
  return 0
}

# --- 2. a bare kernel is not a kernel partition ----------------------------

test_bare_image_is_refused() {
  expect_fail "$TMP/kernel.bin" "not a vboot kernel partition"
}

test_fit_without_vblock_is_refused() {
  # A FIT starts with d00dfeed; the firmware wants the vblock in front of it.
  printf '\xd0\x0d\xfe\xed' > "$TMP/fit.bin"
  head -c 1048576 /dev/zero >> "$TMP/fit.bin"
  expect_fail "$TMP/fit.bin" "not a vboot kernel partition"
}

test_wrong_architecture_is_refused() {
  # An x86 bzImage: no arm64 magic at 56 inside the blob.
  REPO_ROOT="$ROOT" python3 - "$DATA_KEY" "$SIGN_KEY" "$TMP/x86.part" <<'PY'
import sys
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ["REPO_ROOT"])
import vboot_blob as V
dk, sk, out = sys.argv[1:4]
kernel = bytearray(1024 * 1024)          # still signed, but not an arm64 Image
part = V.sign_kernel_partition(bytes(kernel),
                               b"console= root=PARTUUID=%U/PARTNROFF=1", dk, sk)
open(out, "wb").write(part)
PY
  expect_fail "$TMP/x86.part" "arm64 Image magic"
}

# --- 3. truncation --------------------------------------------------------

test_truncated_partition_is_refused() {
  head -c 900 "$GOOD" > "$TMP/short.part"
  expect_fail "$TMP/short.part" "truncate"
}

test_partition_cut_inside_the_body_is_refused() {
  local size
  size="$(stat -c %s "$GOOD")"
  head -c $(( size - 4096 )) "$GOOD" > "$TMP/cut.part"
  expect_fail "$TMP/cut.part" "truncated"
}

test_min_size_catches_a_stub_partition() {
  # Internally valid, but the caller says a real kernel partition is bigger.
  # 64 MiB is the CM1406 kernel partition size; the fixture is ~1 MiB.
  expect_fail "$GOOD" "smaller than" "" "--min-size=67108864"
}

# --- 4. signatures --------------------------------------------------------

test_flipped_body_byte_is_refused() {
  mutate "$GOOD" "$TMP/body.part" 'b[-100] ^= 0xff'
  expect_fail "$TMP/body.part" "modified after signing"
}

test_flipped_preamble_byte_is_refused() {
  mutate "$GOOD" "$TMP/pre.part" 'b[po + 40] ^= 0x01'
  expect_fail "$TMP/pre.part" "digest does not match"
}

test_flipped_signature_byte_is_refused() {
  # Inside the preamble's RSA signature value, past the signed region, so the
  # data still hashes correctly and only the signature itself is wrong.
  mutate "$GOOD" "$TMP/sig.part" 'b[po + 400] ^= 0xff'
  expect_fail "$TMP/sig.part" "does not start with 00 01"
}

test_flipped_signature_struct_is_refused() {
  # A tampered signature *struct* changes how much data is verified, which the
  # verifier must also notice rather than crash on.
  mutate "$GOOD" "$TMP/sigstruct.part" 'b[po + 30] ^= 0xff'
  expect_fail "$TMP/sigstruct.part" ""
}

test_wrong_signing_key_is_refused() {
  REPO_ROOT="$ROOT" python3 - "$OTHER_KEY" "$TMP/other.pub" <<'PY'
import sys
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ["REPO_ROOT"])
import vboot_blob as V
n, _d = V.load_private_key(sys.argv[1])
open(sys.argv[2], "wb").write(V.packed_key_bytes(n, V.algorithm_for_modulus(n)))
PY
  expect_fail "$GOOD" "" "$TMP/other.pub"
}

# --- 5. vboot metadata ----------------------------------------------------

test_preamble_flags_0x1_are_refused() {
  # This exact value froze the board right after "jumping to kernel".
  mutate "$GOOD" "$TMP/flags.part" 'b[po + 112] = 1'
  expect_fail "$TMP/flags.part" "flags" "$PUB"
}

test_empty_command_line_is_refused() {
  REPO_ROOT="$ROOT" python3 - "$DATA_KEY" "$SIGN_KEY" "$TMP/kernel.bin" "$TMP/nocmd.part" <<'PY'
import sys
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ["REPO_ROOT"])
import vboot_blob as V
dk, sk, kp, out = sys.argv[1:5]
part = V.sign_kernel_partition(open(kp, "rb").read(), b"", dk, sk)
open(out, "wb").write(part)
PY
  expect_fail "$TMP/nocmd.part" "command line is empty"
}

test_command_line_without_root_is_refused() {
  REPO_ROOT="$ROOT" python3 - "$DATA_KEY" "$SIGN_KEY" "$TMP/kernel.bin" "$TMP/noroot.part" <<'PY'
import sys
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ["REPO_ROOT"])
import vboot_blob as V
dk, sk, kp, out = sys.argv[1:5]
part = V.sign_kernel_partition(open(kp, "rb").read(), b"console= loglevel=7", dk, sk)
open(out, "wb").write(part)
PY
  expect_fail "$TMP/noroot.part" "names no root="
}

test_keyblock_size_past_the_end_is_refused() {
  mutate "$GOOD" "$TMP/kbsize.part" \
    'import struct; struct.pack_into("<I", b, 16, len(b) + 4096)'
  expect_fail "$TMP/kbsize.part" "truncated"
}

test_data_key_outside_signed_region_is_refused() {
  # Point the data key past the bytes the signature covers.
  mutate "$GOOD" "$TMP/keyoff.part" \
    'import struct; struct.pack_into("<I", b, 88, 10 * 1024 * 1024)'
  expect_fail "$TMP/keyoff.part" ""
}

# --- 6. against vboot's own data, when the tree happens to be there --------

test_coreboot_test_data_still_verifies() {
  local d="${VBOOT_TREE:-/tmp/vboot}/tests/futility/data"
  [[ -f "$d/kernel_part.bin" ]] || { echo "no vboot test data"; return 77; }
  local out rc
  out="$(python3 "$VK" verify "$d/kernel_part.bin" \
          --key "${VBOOT_TREE:-/tmp/vboot}/tests/devkeys/kernel_subkey.vbpubk" 2>&1)"; rc=$?
  # It must pass the *crypto*; it may still fail the arm64/command-line checks,
  # because that fixture is a synthetic x86-era test vector.
  grep -q 'keyblock signature verified' <<<"$out" \
    || { echo "it no longer verifies vboot's own signed keyblock:"; \
         printf '%s\n' "$out" | head -6; return 1; }
  return 0
}

test_our_packed_key_matches_vboots() {
  local k="${VBOOT_TREE:-/tmp/vboot}/tests/devkeys/kernel_data_key.vbpubk"
  [[ -f "$k" ]] || { echo "no vboot devkeys"; return 77; }
  local kp="${VBOOT_TREE:-/tmp/vboot}/tests/devkeys/kernel_data_key.vbprivk"
  REPO_ROOT="$ROOT" python3 - "$kp" "$k" <<'PY' || return 1
import sys
sys.path.insert(0, "%s/scripts/vboot" % __import__("os").environ["REPO_ROOT"])
import vboot_blob as V
n, _d = V.load_private_key(sys.argv[1])
mine = V.packed_key_bytes(n, V.ALG_RSA2048_SHA256)
ref = open(sys.argv[2], "rb").read()
if mine != ref:
    print("our packed-key encoding differs from vboot's own .vbpubk")
    raise SystemExit(1)
PY
}

test_selftest_round_trips() {
  python3 "$VK" selftest >/dev/null 2>&1 \
    || { echo "vboot_kernel.py selftest failed"; return 1; }
}

# --- run ------------------------------------------------------------------

echo "== vboot kernel partition checks"
t_run "a valid signed partition is accepted"            test_valid_partition_is_accepted
t_run "a bare arm64 Image is refused"                   test_bare_image_is_refused
t_run "a bare FIT with no vblock is refused"            test_fit_without_vblock_is_refused
t_run "a wrong-architecture payload is refused"         test_wrong_architecture_is_refused
t_run "a truncated partition is refused"                test_truncated_partition_is_refused
t_run "a partition cut inside the body is refused"      test_partition_cut_inside_the_body_is_refused
t_run "an implausibly small partition is refused"       test_min_size_catches_a_stub_partition
t_run "a flipped body byte is refused"                  test_flipped_body_byte_is_refused
t_run "a flipped preamble byte is refused"              test_flipped_preamble_byte_is_refused
t_run "a flipped signature byte is refused"             test_flipped_signature_byte_is_refused
t_run "a tampered signature struct is refused"          test_flipped_signature_struct_is_refused
t_run "the wrong signing key is refused"                test_wrong_signing_key_is_refused
t_run "preamble flags 0x1 are refused"                  test_preamble_flags_0x1_are_refused
t_run "an empty command line is refused"                test_empty_command_line_is_refused
t_run "a command line with no root= is refused"         test_command_line_without_root_is_refused
t_run "a keyblock size past the end is refused"         test_keyblock_size_past_the_end_is_refused
t_run "a data key outside the signed region is refused" test_data_key_outside_signed_region_is_refused
t_run "vboot's own signed test data still verifies"     test_coreboot_test_data_still_verifies
t_run "our packed key encoding matches vboot's"         test_our_packed_key_matches_vboots
t_run "the signer and verifier round trip"              test_selftest_round_trips

echo
printf '== %d test(s): %d passed, %d failed, %d skipped\n' \
  $(( pass + fail + skip )) "$pass" "$fail" "$skip"
(( fail == 0 )) || { printf '   failed: see above\n'; exit 1; }
