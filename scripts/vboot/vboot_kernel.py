#!/usr/bin/env python3
"""Verify or build a ChromeOS vboot kernel partition.

Usage:
  vboot_kernel.py verify  <blob> [--key SUBKEY.vbpubk] [--expect-flags 0]
                                 [--min-size N] [--json]
  vboot_kernel.py inspect <blob> [--json]
  vboot_kernel.py pack    <out> --kernel-image FILE --config FILE
                          [--data-key PRIVKEY --signing-key PRIVKEY]
  vboot_kernel.py selftest

`verify` exit codes:
  0  the blob is a valid vboot kernel partition
  1  it is not, and stderr says exactly which check failed
  2  usage error

With --key, the keyblock signature is checked against that key (on a Chromebook
that is /usr/share/vboot/devkeys/kernel_subkey.vbpubk). Without it only the
internal chain is checked -- preamble and body signatures against the data key
-- plus the keyblock's own SHA-512, and the report says so rather than implying
a hardware-backed check.

The signature this CANNOT check is the one the firmware cares about most: that
the root key in the device's GBB trusts the kernel subkey. That is a property of
the Chromebook, not of the blob. See docs/PHASE11-VBOOT.md.
"""

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import vboot_blob as V  # noqa: E402


def _fail(msg):
    print("[-] %s" % msg, file=sys.stderr)
    return 1


def report(kp, path, verified_with, expect_flags, min_size):
    """Check the things that make a blob usable on this board, then print."""
    problems = []

    if min_size and kp.size < min_size:
        problems.append("the blob is %d bytes, smaller than the %d a ChromeOS "
                        "kernel partition holds: it is truncated or is not a "
                        "whole partition" % (kp.size, min_size))

    # Keyblock flags are NOT the boot flags. Real ChromeOS kernel keyblocks
    # carry bits such as 0x4 (dev-key only) and 0x17; the reference project's
    # working stick has them. Refusing a non-zero value here would have
    # rejected vboot's own test data -- which is how this was caught. The flag
    # that froze the board is the *preamble* flag, checked below.

    if expect_flags is not None and kp.preamble.flags != expect_flags:
        problems.append(
            "kernel preamble flags are 0x%x, expected 0x%x (0x1 froze the "
            "board)" % (kp.preamble.flags, expect_flags))

    if kp.preamble.flags != 0:
        problems.append(
            "kernel preamble flags are 0x%x; on this board only 0 is known to "
            "boot (--flags 0x1 froze it at 'jumping to kernel')"
            % kp.preamble.flags)

    cmdline = kp.blob.config.split(b"\0")[0].decode("utf-8", "replace")
    if not kp.blob.config.strip(b"\0"):
        problems.append("the kernel command line is empty: the kernel would "
                        "not know which root to mount")
    if "PARTUUID" not in cmdline and "root=" not in cmdline:
        problems.append("the kernel command line names no root= (the stick "
                        "layout relies on root=PARTUUID=.../PARTNROFF=1)")
    if "PARTNROFF" in cmdline and "PARTUUID" not in cmdline:
        problems.append("the command line uses PARTNROFF without a PARTUUID "
                        "to be relative to")

    # The payload the firmware hands over is one of two things, and depthcharge
    # accepts both:
    #
    #   a bare arm64 Image   -- the magic at offset 56 identifies it;
    #   a FIT (device tree)  -- the magic 0xd00dfeed at offset 0 identifies it,
    #                           and the kernel Image is one of its image nodes.
    #
    # The FIT case is the one that matters on a CM1406: the stock ChromeOS
    # kernel partition carries the kernel AND the board device tree AND the
    # overlays inside a FIT. An earlier version of this check demanded the
    # offset-56 magic unconditionally, which rejected every real ChromeOS kernel
    # partition. That was found by running the check against a FIT with the
    # Tarkin DTB in it (tests/test-phase12-recovery.sh), not by reading the code.
    kernel = kp.blob.kernel
    is_fit = len(kernel) >= 4 and kernel[0:4] == b"\xd0\x0d\xfe\xed"
    if len(kernel) < 64:
        problems.append("the kernel in the blob is %d bytes" % len(kernel))
    elif is_fit:
        pass
    else:
        if kernel[56:60] != b"ARM\x64":
            problems.append(
                "the blob's kernel does not start with the arm64 Image magic "
                "at offset 56 (found %r); depthcharge loads an arm64 Image, and "
                "an x86 or garbage payload would be a wrong claim about what "
                "is being delivered" % kernel[56:60])

    if kp.preamble.body_load_address == 0:
        problems.append("the preamble's body_load_address is 0")

    return problems, cmdline


def cmd_verify(args):
    try:
        data = open(args.blob, "rb").read()
    except OSError as e:
        return _fail("cannot read %s: %s" % (args.blob, e))
    try:
        kp = V.parse_partition(data, verify_key=args.key)
    except V.VbootError as e:
        return _fail("%s: %s" % (args.blob, e))

    problems, cmdline = report(kp, args.blob, args.key, args.expect_flags,
                               args.min_size)
    if args.json:
        print(json.dumps({
            "ok": not problems,
            "path": args.blob,
            "size": kp.size,
            "vblock_size": kp.vblock_size,
            "keyblock": {"size": kp.keyblock.size,
                         "algorithm": kp.keyblock.algorithm,
                         "key_version": kp.keyblock.key_version,
                         "flags": kp.keyblock.flags},
            "preamble": {"version": "%d.%d" % (kp.preamble.ver_major,
                                               kp.preamble.ver_minor),
                         "kernel_version": kp.preamble.kernel_version,
                         "body_load_address": kp.preamble.body_load_address,
                         "body_size": kp.preamble.body_size,
                         "flags": kp.preamble.flags},
            "blob": {"size": kp.blob.size,
                     "kernel": len(kp.blob.kernel),
                     "bootloader": kp.blob.bootloader_size},
            "kernel_magic": kp.blob.kernel[56:60].decode("latin-1"),
            "cmdline": cmdline,
            "verified_with": args.key or None,
            "problems": problems,
        }, indent=2))
        return 1 if problems else 0

    print("[ok]   vboot keyblock: %d bytes, algorithm %d, key version %d, "
          "flags 0x%x" % (kp.keyblock.size, kp.keyblock.algorithm,
                          kp.keyblock.key_version, kp.keyblock.flags))
    print("[ok]   vboot preamble: v%d.%d, kernel version %d, body 0x%x at "
          "0x%x, flags 0x%x"
          % (kp.preamble.ver_major, kp.preamble.ver_minor,
             kp.preamble.kernel_version, kp.preamble.body_size,
             kp.preamble.body_load_address, kp.preamble.flags))
    print("[ok]   kernel blob: %d bytes (kernel %d, bootloader %d)"
          % (kp.blob.size, len(kp.blob.kernel), kp.blob.bootloader_size))
    if kp.blob.kernel[0:4] == b"\xd0\x0d\xfe\xed":
        print("[ok]   kernel: FIT (device tree blob), %d bytes; the kernel Image "
              "is one of its image nodes" % len(kp.blob.kernel))
    else:
        print("[ok]   kernel: arm64 image magic at offset 56, %d bytes"
              % len(kp.blob.kernel))
    print("[ok]   command line: %s" % (cmdline or "(empty)"))
    if args.key:
        print("[ok]   keyblock signature verified against %s" % args.key)
    else:
        print("[ok]   internal chain verified (preamble + body). The keyblock "
              "signature was NOT checked against a signing key: pass --key to "
              "check it.")

    for p in problems:
        print("[FAIL] %s" % p, file=sys.stderr)
    return 1 if problems else 0


def cmd_inspect(args):
    data = open(args.blob, "rb").read()
    try:
        kp = V.parse_partition(data, verify=False)
    except V.VbootError as e:
        return _fail(str(e))
    print(kp)


def cmd_pack(args):
    kernel = open(args.kernel_image, "rb").read()
    config = open(args.config, "rb").read().rstrip(b"\0")
    if not args.data_key or not args.signing_key:
        return _fail("pack needs --data-key and --signing-key (the board's "
                     "devkeys live on the Chromebook, not in this repository)")
    try:
        part = V.sign_kernel_partition(kernel, config, args.data_key,
                                       args.signing_key, flags=0)
    except V.VbootError as e:
        return _fail(str(e))
    with open(args.out, "wb") as f:
        f.write(part)
    print("[ok]   wrote %s (%d bytes)" % (args.out, len(part)))
    return 0


def cmd_selftest(args):
    """Round-trip a synthetic partition through the signer and the verifier."""
    import subprocess
    import tempfile
    d = tempfile.mkdtemp(prefix="vboot-selftest.")
    data_key = os.path.join(d, "data.pem")
    sign_key = os.path.join(d, "sign.pem")
    for path in (data_key, sign_key):
        subprocess.run(["openssl", "genrsa", "-out", path, "2048"],
                       check=True, capture_output=True)
    kernel = bytearray(64 * 1024)
    kernel[56:60] = b"ARM\x64"
    kernel[16:24] = (0x80080000).to_bytes(8, "little")
    cmd = b"console= loglevel=7 root=PARTUUID=%U/PARTNROFF=1 rootwait rw"
    part = V.sign_kernel_partition(bytes(kernel), cmd, data_key, sign_key)

    n, _d = V.load_private_key(sign_key)
    pub = os.path.join(d, "sign.pub")
    open(pub, "wb").write(V.packed_key_bytes(n, V.algorithm_for_modulus(n)))
    kp = V.parse_partition(part, verify_key=pub)
    assert kp.blob.kernel[:len(kernel)] == bytes(kernel), "kernel not preserved"
    assert kp.blob.config.split(b"\0")[0] == cmd, "cmdline not preserved"
    assert kp.preamble.flags == 0, "flags not 0"
    print("[ok]   sign + verify round trip: %d bytes, cmdline preserved"
          % len(part))
    return 0


def main(argv):
    ap = argparse.ArgumentParser(add_help=True)
    sub = ap.add_subparsers(dest="cmd", required=True)

    v = sub.add_parser("verify")
    v.add_argument("blob")
    v.add_argument("--key", help=".vbpubk that signed the keyblock")
    v.add_argument("--expect-flags", type=lambda s: int(s, 0), default=0)
    v.add_argument("--min-size", type=int, default=0)
    v.add_argument("--json", action="store_true")
    v.set_defaults(func=cmd_verify)

    i = sub.add_parser("inspect")
    i.add_argument("blob")
    i.add_argument("--json", action="store_true")
    i.set_defaults(func=cmd_inspect)

    p = sub.add_parser("pack")
    p.add_argument("out")
    p.add_argument("--kernel-image", required=True)
    p.add_argument("--config", required=True)
    p.add_argument("--data-key")
    p.add_argument("--signing-key")
    p.set_defaults(func=cmd_pack)

    s = sub.add_parser("selftest")
    s.set_defaults(func=cmd_selftest)

    args = ap.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
