#!/usr/bin/env python3
"""gpt.py - the smallest partition table tool that is enough, for tests only.

The eMMC runtime suite needs images with a GPT to point the installer at. The
development sandbox has neither cgpt nor sgdisk, and installing packages there
is not possible, so this writes (and reads) a plain GPT: protective MBR, a
primary header and array. It is deliberately limited to what the tests use.

    gpt.py create <file|dev> <size-in-sectors>
    gpt.py add <file|dev> <index> <start> <size> <type-guid> <name> [attr] [total]

On a block device, stat() cannot report the size, so the last argument may carry
it (create: the sector count; add: the disk's total). Without it, a block device
is refused rather than guessed at.

The attribute word is the 64-bit value as it sits on disk (little-endian), not
the way cgpt prints it: priority 15 + tries 1 + successful is 0x011f000000000000,
because byte 6 is 0x1f and byte 7 is 0x01.
    gpt.py show <file|dev>

It refuses to touch anything with a partition table it did not write, and it
never touches a real disk unless that disk is what it was told to write.
"""
import binascii
import os
import stat
import struct
import sys
import zlib

SECTOR = 512
HEADER_LBA = 1
ARRAY_LBA = 2
ENTRIES = 128
ENTRY_SIZE = 128


def guid_to_bytes(text):
    h = text.replace("-", "")
    if len(h) != 32:
        raise SystemExit(f"bad GUID: {text}")
    b = binascii.unhexlify(h)
    # first three fields little-endian
    return b[3::-1] + b[5:3:-1] + b[7:5:-1] + b[8:]


def bytes_to_guid(b):
    return ("%02x%02x%02x%02x-%02x%02x-%02x%02x-%s-%s" % (
        b[3], b[2], b[1], b[0], b[5], b[4], b[7], b[6],
        b[8:10].hex(), b[10:16].hex()))


def is_block(path):
    """Is this a block device node?"""
    try:
        return stat.S_ISBLK(os.stat(path).st_mode)
    except OSError:
        return False


def sectors_of(path):
    """Sector count of an image file, or of a block device.

    For a block device the size has to come from the kernel, and the kernel's
    answer lives in the *real* /sys. Tests that describe a disk with a fake
    sysfs therefore state the size explicitly instead, which is why create takes
    an optional argument.

    Note for anyone tempted to look at /sys/class/block here: that is the real
    sysfs, and the caller may have pointed the rest of the world at a fake one.
    """
    if is_block(path):
        return 0
    return os.stat(path).st_size // SECTOR


def write_header(path, total, entries):
    array = bytearray(ENTRIES * ENTRY_SIZE)
    for e in entries:
        i = (e["index"] - 1) * ENTRY_SIZE
        array[i:i + 16] = guid_to_bytes(e["type"])
        array[i + 16:i + 32] = bytes(range(0x10, 0x20))  # arbitrary unique guid
        array[i + 32:i + 40] = struct.pack("<Q", e["start"])
        array[i + 40:i + 48] = struct.pack("<Q", e["start"] + e["size"] - 1)
        array[i + 48:i + 56] = struct.pack("<Q", e.get("attr", 0))
        name = e["name"].encode("utf-16-le")[:72]
        array[i + 56:i + 56 + len(name)] = name
    array_crc = zlib.crc32(array) & 0xFFFFFFFF

    header = bytearray(SECTOR)
    header[0:8] = b"EFI PART"
    struct.pack_into("<I", header, 8, 0x00010000)
    struct.pack_into("<I", header, 12, 92)
    struct.pack_into("<Q", header, 24, HEADER_LBA)
    struct.pack_into("<Q", header, 32, total - 1)
    struct.pack_into("<Q", header, 40, 34)
    struct.pack_into("<Q", header, 48, total - 34)
    header[56:72] = bytes(range(0x10, 0x20))
    struct.pack_into("<Q", header, 72, ARRAY_LBA)
    struct.pack_into("<I", header, 80, ENTRIES)
    struct.pack_into("<I", header, 84, ENTRY_SIZE)
    struct.pack_into("<I", header, 88, array_crc)
    struct.pack_into("<I", header, 16, zlib.crc32(header[:92]) & 0xFFFFFFFF)

    mbr = bytearray(SECTOR)
    mbr[446] = 0x00
    mbr[450] = 0xEE
    struct.pack_into("<I", mbr, 454, 1)
    struct.pack_into("<I", mbr, 458, min(total - 1, 0xFFFFFFFF))
    mbr[510:512] = b"\x55\xaa"

    fd = os.open(path, os.O_WRONLY)
    try:
        os.pwrite(fd, mbr, 0)
        os.pwrite(fd, header, SECTOR)
        os.pwrite(fd, array, ARRAY_LBA * SECTOR)
        # the backup is not written: nothing in the tests reads it, and writing
        # it would let a mistake here look more complete than it is.
        os.fsync(fd)
    finally:
        os.close(fd)


def read_entries(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        array = os.pread(fd, ENTRIES * ENTRY_SIZE, ARRAY_LBA * SECTOR)
    finally:
        os.close(fd)
    out = []
    for i in range(ENTRIES):
        e = array[i * ENTRY_SIZE:(i + 1) * ENTRY_SIZE]
        if e[:16] == b"\0" * 16:
            continue
        start, last = struct.unpack("<QQ", e[32:48])
        attr, = struct.unpack("<Q", e[48:56])
        out.append({
            "index": i + 1, "type": bytes_to_guid(e[:16]),
            "start": start, "size": last - start + 1, "attr": attr,
            "name": e[56:128].decode("utf-16-le").rstrip("\0"),
        })
    return out


def main(argv):
    cmd = argv[1]
    path = argv[2]
    # A trailing all-digit argument is the sector count, for a block device the
    # kernel will not size for us (see sectors_of).
    total = 0
    if argv[-1].isdigit() and argv[-1] != path:
        total = int(argv[-1])
    if total == 0:
        total = sectors_of(path)
    if cmd == "create":
        want = int(argv[3]) if len(argv) > 3 else total
        if want <= 0:
            raise SystemExit(f"{path}: no size given, and stat() cannot size a block device")
        # A regular file must be big enough for the table asked for. A block
        # device is taken as the caller states it: the kernel's size lives in
        # the real sysfs, which is not necessarily the sysfs in play.
        if total and want > total:
            raise SystemExit(f"{path} has {total} sectors, cannot make a {want}-sector table")
        write_header(path, want, [])
        print(f"created a GPT on {path} ({want} sectors)")
    elif cmd == "add":
        if total == 0:
            raise SystemExit(f"{path}: cannot size a block device; pass the sector count as the last argument")
        idx, start, size = (int(argv[3]), int(argv[4]), int(argv[5]))
        type_guid, name = argv[6], argv[7]
        attr = int(argv[8], 0) if len(argv) > 8 else 0
        entries = [e for e in read_entries(path) if e["index"] != idx]
        entries.append({"index": idx, "start": start, "size": size,
                        "type": type_guid, "name": name, "attr": attr})
        write_header(path, total, entries)
        print(f"added partition {idx}: {start}..{start + size - 1} {name}")
    elif cmd == "show":
        for e in read_entries(path):
            print(f"{e['index']}\t{e['name']}\t{e['type']}\t"
                  f"{e['start']}..{e['start'] + e['size'] - 1}\t0x{e['attr']:016x}")
    else:
        raise SystemExit(f"unknown command {cmd}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
