#!/usr/bin/env python3
"""Build a FIT (flat device tree) fixture for the tests.

There is no dtc or mkimage in this environment, and the tests need a blob whose
structure is real enough that a parser either walks it correctly or fails.
This writes the actual FDT binary format: header, structure block, strings
block. It is ~60 lines and has no dependencies beyond the standard library.

Usage:
  make-fit.py OUT --dtb NAME[,NAME...] [--kernel-bytes N] [--overlay NAME]...
              [--no-board-dtb] [--truncate-struct] [--bad-magic]
"""

import argparse
import struct
import sys

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE = 1
FDT_END_NODE = 2
FDT_PROP = 3
FDT_NOP = 4
FDT_END = 9
HEADER_SIZE = 40


class Strings:
    def __init__(self):
        self.buf = b""
        self.offsets = {}

    def add(self, name):
        if name not in self.offsets:
            self.offsets[name] = len(self.buf)
            self.buf += name.encode() + b"\0"
        return self.offsets[name]


class Writer:
    """Collects a structure block, tracking the strings it needs."""

    def __init__(self):
        self.st = b""
        self.strings = Strings()

    def _pad(self):
        while len(self.st) % 4:
            self.st += b"\0"

    def begin(self, name):
        self.st += struct.pack(">I", FDT_BEGIN_NODE) + name.encode() + b"\0"
        self._pad()

    def end(self):
        self.st += struct.pack(">I", FDT_END_NODE)

    def prop(self, name, data):
        off = self.strings.add(name)
        self.st += struct.pack(">III", FDT_PROP, len(data), off) + data
        self._pad()

    def prop_str(self, name, value):
        self.prop(name, value.encode() + b"\0")

    def prop_strlist(self, name, values):
        self.prop(name, b"".join(v.encode() + b"\0" for v in values))

    def finish(self):
        self.st += struct.pack(">I", FDT_END)
        return self.st


def build(args):
    w = Writer()
    kernel = b"K" * args.kernel_bytes
    # arm64 Image magic at offset 56 of the kernel payload
    kernel = kernel[:56] + b"ARM\x64" + kernel[60:]

    w.begin("")
    w.prop("description", b"tarkin fixture\0")
    w.prop_str("model", "Google Tarkin (fixture)")

    w.begin("images")
    # the kernel image node
    w.begin("kernel-1")
    w.prop_str("description", "stock chromeos kernel")
    w.prop_str("type", "kernel_noload")
    w.prop_str("arch", "arm64")
    w.prop_str("os", "linux")
    w.prop("data", kernel)
    w.end()

    # the device tree, which carries the board compatible strings
    w.begin("fdt-tarkin")
    if not args.no_board_dtb:
        w.prop_strlist("compatible", args.dtb.split(","))
        w.prop_str("description", "mt8189 skywalker tarkin")
    else:
        # A FIT for some OTHER board: the node is there, but nothing in it names
        # Tarkin. An earlier version emptied only `compatible` and left the
        # description saying "mt8189 skywalker tarkin", so the blob still
        # advertised this board while claiming not to -- and the test that was
        # supposed to prove the payload gate works was proving it does not.
        # Every string that names the board has to go, or the fixture is a lie.
        w.prop_strlist("compatible", ["mediatek,mt8189"])
        w.prop_str("description", "mediatek mt8189 generic")
    w.prop("data", b"\xd0\x0d\xfe\xed" + b"\0" * 60)
    w.end()

    for ov in args.overlay:
        w.begin("fdt-" + ov)
        w.prop_strlist("compatible", ["google,tarkin-%s" % ov])
        w.prop_str("description", "overlay %s" % ov)
        w.prop("data", b"\xd0\x0d\xfe\xed" + b"\0" * 60)
        w.end()

    w.end()  # /images

    w.begin("configurations")
    w.prop("default", b"conf-1\0")
    w.begin("conf-1")
    w.prop_str("description", "tarkin config")
    w.prop_str("kernel", "kernel-1")
    w.prop_str("fdt", "fdt-tarkin")
    if args.overlay:
        w.prop_str("fdt", "fdt-tarkin")
    w.end()
    w.end()

    w.end()  # root
    struct_block = w.finish()
    strings = w.strings.buf

    if args.truncate_struct:
        # Cut the structure block mid-node so a parser must notice.
        struct_block = struct_block[:len(struct_block) // 2]

    hdr = struct.pack(">IIIIIIIIII",
                      FDT_MAGIC if not args.bad_magic else 0x12345678,
                      HEADER_SIZE + len(struct_block) + len(strings),
                      HEADER_SIZE,
                      HEADER_SIZE + len(struct_block),
                      0,  # off_mem_rsvmap
                      17,  # version
                      16,  # last_comp_version
                      0,  # boot_cpuid_phys
                      len(strings),
                      len(struct_block))
    return hdr + struct_block + strings


def main(argv):
    p = argparse.ArgumentParser()
    p.add_argument("out")
    p.add_argument("--dtb", default="google,tarkin,mt8189-skywalker-tarkin")
    p.add_argument("--kernel-bytes", type=int, default=4096)
    p.add_argument("--overlay", action="append", default=[])
    p.add_argument("--no-board-dtb", action="store_true")
    p.add_argument("--truncate-struct", action="store_true")
    p.add_argument("--bad-magic", action="store_true")
    p.add_argument("--prefix", type=int, default=0,
                   help="bytes of padding to put before the FIT")
    a = p.parse_args(argv[1:])
    data = build(a)
    with open(a.out, "wb") as f:
        f.write(b"\0" * a.prefix + data)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
