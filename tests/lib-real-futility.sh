#!/bin/bash
# lib-real-futility.sh - a futility that really builds a vboot kernel partition.
#
# The cheap mock in tests/tools/mockchrome/futility only records what it was
# asked for: it copies the old blob and writes a sidecar. That is enough to test
# control flow, and not enough to test the phase 13 end-to-end run, because the
# installer verifies the blob it produced -- and a copied FIT is not a vboot
# partition, so the run stops at "no CHROMEOS magic".
#
# This library provides what those tests need, and it is the same code phase 12
# uses (it used to live inside test-phase12-recovery.sh; it was moved here so
# the two suites cannot drift apart):
#
#   write_real_futility <dir>   a futility that repacks with the phase 11 signer
#   make_signed_stock <path> <keydir>   a signed vboot partition holding the
#                                       Tarkin FIT (DTB + five overlays)
#
# It is NOT vboot's own code. vboot_blob.py is this project's own writer, and its
# output is checked against vboot's fixture by test-phase11-vboot.sh. So a test
# that builds on this library tests the pipeline's logic and the format's
# self-consistency -- never that a Chromebook's firmware would accept the
# signature. See docs/REPORT-PHASE13.md.
# shellcheck shell=bash

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tools"

# A futility that really repacks: it keeps the body of the old blob and builds
# a fresh vblock and config with the Phase 11 signer, using the key files the
# caller names. This is not vboot's own code, so tests that depend on it are
# tests of the pipeline's logic; the format itself is checked by
# test-phase11-vboot.sh against vboot's fixture.
write_real_futility() {
  local dir="${1:-$TMP/realfut}"
  mkdir -p "$dir"
  cat > "$dir/futility" <<'REALFUT'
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
    # MOCK_FUTILITY_DROP_BODY: sign an EMPTY body, the way a futility that lost
    # the kernel payload would. The phase 12 "body dropped" test asks for this,
    # and until it was implemented here the knob did nothing: the repack
    # succeeded, the script reported "built and verified", and the test was
    # satisfied by a different refusal entirely. A knob nobody implements makes
    # a test that cannot fail.
    if os.environ.get("MOCK_FUTILITY_DROP_BODY") == "1":
        # Real futility refuses to pack an empty body ("Kernel blob is empty"),
        # and that refusal is the point of the phase 12 test. Signing an empty
        # body instead produced a blob whose config landed at a different offset,
        # so the script's read-back check failed with a confusing "command line
        # is not the one that was asked for" and the test passed or failed at
        # random depending on which check tripped first.
        print("vbutil_kernel: Kernel blob is empty", file=sys.stderr)
        sys.exit(1)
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
  chmod +x "$dir/futility"
  # The callers put this directory first on PATH, so everything else they need
  # has to be reachable from it too: a PATH of just this directory would lose
  # cgpt and run every script into "missing command(s): cgpt".
  if [[ -n "${MOCK:-}" ]]; then
    for t in rootdev cgpt crossystem; do [[ -e "$MOCK/$t" ]] && ln -sf "$MOCK/$t" "$dir/$t"; done
  fi
}

# A fixture whose stock.bin is a genuinely signed vboot partition carrying the
# Tarkin FIT, with real devkey files next to it.
# make_signed_stock <output> <keydir> [logfile]: a genuinely signed ChromeOS
# kernel partition carrying the Tarkin FIT, plus the devkeys that signed it.
make_signed_stock() {
  local out="$1" keydir="$2" log="${3:-/dev/null}"
  shift 3 2>/dev/null || shift $#
  mkdir -p "$keydir"
  python3 "$TOOLS/make-signed-kernel.py" "$out" \
    --keydir "$keydir" --min-size 2097152 "$@" > "$log" 2>&1 \
    || { echo "could not build the signed fixture: $(tail -3 "$log")"; return 1; }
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

