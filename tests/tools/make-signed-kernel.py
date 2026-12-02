#!/usr/bin/env python3
"""Build a genuinely vboot-signed kernel partition whose body is a Tarkin FIT.

This is what the mock `futility` cannot produce: the mock only copies bytes, so
the Phase 11 verifier would (correctly) reject its output. Tests that need a
partition which really verifies use this, with a throwaway RSA key.

The body is built by make-fit.py, so the blob carries the same image nodes,
DTB compatible strings and overlays as the fixture FIT: the recovery scripts
inspect a body that looks like the stock one.

Usage:
  make-signed-kernel.py OUT [--keydir DIR] [--cmdline TEXT] [--flags N]
                            [--bare-image] [--no-board-dtb] [--overlay NAME]...
                            [--overlay-count N]

Writes:
  OUT                 the kernel partition
  DIR/kernel_data_key.vbprivk   private key (throwaway)
  DIR/kernel_subkey.vbpubk      the "subkey" the keyblock is signed by
  DIR/kernel.keyblock           the keyblock alone (what futility would take)
"""

import argparse
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(REPO, "scripts", "vboot"))

import vboot_blob as V  # noqa: E402

ALL_OVERLAYS = [
    "tarkin-touchscreen",
    "tarkin-kb-cm1406",
    "tarkin-kb-cm1406-backlight",
    "tarkin-ca-kb-cm1406",
    "tarkin-ca-kb-cm1406-backlight",
]


def main(argv):
    p = argparse.ArgumentParser()
    p.add_argument("out")
    p.add_argument("--keydir", default=None)
    p.add_argument("--cmdline",
                   default="console= loglevel=7 init=/sbin/init "
                           "root=PARTUUID=%U/PARTNROFF=1 rootwait rw noinitrd")
    p.add_argument("--flags", type=int, default=0)
    p.add_argument("--bare-image", action="store_true",
                   help="put a bare arm64 Image in the body instead of a FIT")
    p.add_argument("--no-board-dtb", action="store_true")
    p.add_argument("--overlay", action="append", default=None)
    p.add_argument("--no-overlays", action="store_true",
                   help="emit no overlay nodes (a FIT for some other board)")
    p.add_argument("--min-size", type=int, default=0,
                   help="pad the result to at least this many bytes")
    a = p.parse_args(argv[1:])

    keydir = a.keydir or tempfile.mkdtemp(prefix="tarkin-keys-")
    os.makedirs(keydir, exist_ok=True)
    dk = os.path.join(keydir, "kernel_data_key.vbprivk")
    sk = os.path.join(keydir, "kernel_subkey.vbprivk")
    if not os.path.exists(dk):
        for path in (dk, sk):
            subprocess.run(["openssl", "genrsa", "-out", path, "2048"],
                           check=True, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL)

    if a.no_overlays:
        overlays = []
    else:
        overlays = a.overlay if a.overlay is not None else ALL_OVERLAYS

    with tempfile.TemporaryDirectory() as td:
        if a.bare_image:
            kernel = bytearray(64 * 1024)
            kernel[56:60] = b"ARM\x64"
            kernel[16:24] = (0x80080000).to_bytes(8, "little")
            body = bytes(kernel)
        else:
            fit = os.path.join(td, "body.fit")
            cmd = [sys.executable, os.path.join(HERE, "make-fit.py"), fit,
                   "--kernel-bytes", str(64 * 1024),
                   "--dtb", "google,tarkin,mt8189-skywalker-tarkin,mediatek,mt8189"]
            if a.no_board_dtb:
                cmd.append("--no-board-dtb")
            for o in overlays:
                cmd += ["--overlay", o]
            subprocess.run(cmd, check=True)
            body = open(fit, "rb").read()

        # sign_kernel_partition(kernel, config, ...) builds the blob itself:
        # kernel | config (4096) | params (4096) | bootloader. So the payload
        # goes in as `kernel` and the command line as `config`; wrapping the
        # payload in a blob first would put the config in the wrong place and
        # the verifier would (correctly) read an empty command line.
        # pad_to must NOT be used here: it appends inside the blob, after the
        # params block, which moves the config out of the window the parser
        # derives from bootloader_address. Padding a partition is done by
        # extending the partition file, which is what a real one is: the vblock
        # sits at the front and the rest is zero.
        part = V.sign_kernel_partition(body, a.cmdline.encode(), dk, sk,
                                       flags=a.flags)
        if a.min_size and len(part) < a.min_size:
            part = part + b"\0" * (a.min_size - len(part))
        with open(a.out, "wb") as f:
            f.write(part)

    # The keyblock lives inside the partition; write it out too, so a test can
    # pass it as --key to the verifier and exercise the full chain including
    # the keyblock signature against the subkey.
    kb_len = len(part)  # placeholder, replaced below
    with open(a.out, "rb") as f:
        head = f.read(4)
    try:
        kp = V.parse_partition(part)
        kb_len = kp.keyblock.size
    except Exception:
        pass
    with open(os.path.join(keydir, "kernel.keyblock"), "wb") as f:
        f.write(part[:kb_len])
    print(keydir)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
