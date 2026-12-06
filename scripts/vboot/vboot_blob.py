#!/usr/bin/env python3
"""Read, verify and build ChromeOS vboot2 kernel partitions.

Why this file exists
--------------------
The CM1406 runs depthcharge, which loads a kernel only from a ChromeOS kernel
partition: a *vblock* (vboot2 keyblock + kernel preamble) followed by a *kernel
blob* (kernel, config, params, bootloader).  `futility vbutil_kernel --verify`
is the reference implementation, but futility is not installable in the
development sandbox (it needs libcrypto headers and pkg-config, and no apt
network is reachable) and it is in no Ubuntu package.  Without it the pipeline
could only *assert* that a kernel partition is valid; it could not check.

So this module implements the part of vboot2 that matters for a kernel
partition, from the struct definitions in
`firmware/2lib/include/2struct.h` of coreboot/vboot (`host/` and `futility/`):

  - parse a keyblock, its packed data key and RSA signature
  - verify that signature with RSA PKCS#1 v1.5 + SHA-256/512
  - parse a kernel preamble, verify its signature over the body signature
  - verify the kernel body digest against the body signature
  - unpack the kernel blob: kernel | config (4096) | params (4096) |
    bootloader (rounded up to 4096)

  - build the same structures, signing with a PEM or .vbprivk key, so that a
    partition can be produced without futility (see vboot_sign.py).

What it deliberately does NOT do: it does not know which *root* key the
firmware trusts.  That is a property of the device's GBB, not of the blob, so
no tool can check it from here.  It only proves that the blob is internally
consistent and signed by the key whose public half it carries.

Verified against coreboot/vboot's own test data: tests/futility/data/
kernel_vblock.bin (a real signed kernel vblock, RSA-2048/SHA-256) and
bios_*.bin keyblocks (RSA-4096/SHA-512).  If this module ever disagrees with
them it is wrong, not they.
"""

import hashlib
import struct
import sys

# --- constants from firmware/2lib/include/2crypto.h -------------------------

ALG_RSA1024_SHA1 = 0
ALG_RSA1024_SHA256 = 1
ALG_RSA1024_SHA512 = 2
ALG_RSA2048_SHA1 = 3
ALG_RSA2048_SHA256 = 4
ALG_RSA2048_SHA512 = 5
ALG_RSA4096_SHA1 = 6
ALG_RSA4096_SHA256 = 7
ALG_RSA4096_SHA512 = 8

# algorithm -> (key bits, hash, exponent)
ALGORITHMS = {
    ALG_RSA1024_SHA1: (1024, "sha1", 65537),
    ALG_RSA1024_SHA256: (1024, "sha256", 65537),
    ALG_RSA1024_SHA512: (1024, "sha512", 65537),
    ALG_RSA2048_SHA1: (2048, "sha1", 65537),
    ALG_RSA2048_SHA256: (2048, "sha256", 65537),
    ALG_RSA2048_SHA512: (2048, "sha512", 65537),
    ALG_RSA4096_SHA1: (4096, "sha1", 65537),
    ALG_RSA4096_SHA256: (4096, "sha256", 65537),
    ALG_RSA4096_SHA512: (4096, "sha512", 65537),
}

DIGEST_SIZE = {"sha1": 20, "sha256": 32, "sha512": 64}

# SHA-256 of the ASN.1 DigestInfo prefix (RFC 8017, 9.2 note 1)
DIGESTINFO = {
    "sha1": bytes.fromhex("3021300906052b0e03021a05000414"),
    "sha256": bytes.fromhex("3031300d060960864801650304020105000420"),
    "sha512": bytes.fromhex("3051300d060960864801650304020305000440"),
}

KEYBLOCK_MAGIC = b"CHROMEOS"
# struct vb2_keyblock: 8 magic, maj, min, size, reserved0,
# keyblock_signature (24), keyblock_hash (24), flags, reserved1, data_key (32)
KEYBLOCK_HEADER_SIZE = 112
KEYBLOCK_VERSION_MAJOR = 2
KEYBLOCK_VERSION_MINOR = 1

PREAMBLE_MAGIC = b"CHROMEOS"  # kernel preambles share the magic
# struct vb2_kernel_preamble, header 2.2 = 116 bytes
PREAMBLE_2_0_SIZE = 96
PREAMBLE_2_1_SIZE = 112
PREAMBLE_2_2_SIZE = 116

# futility/kernel_blob.h
CROS_CONFIG_SIZE = 4096
CROS_PARAMS_SIZE = 4096
CROS_ALIGN = 4096

# ChromeOS kernel type GUID, fe3a2a5d-... (kept here so callers share one copy)
KERNEL_TYPE_GUID = "fe3a2a5d-4f32-41a7-b725-accc3285a309"

KERNEL_FLAG_FROZEN = 0x1


class VbootError(Exception):
    """A blob is not a valid vboot kernel partition. Message says why."""


# --- small helpers ---------------------------------------------------------

def _u32(buf, off):
    return struct.unpack_from("<I", buf, off)[0]


def _u64(buf, off):
    return struct.unpack_from("<Q", buf, off)[0]


def _packed_key(buf, off):
    """struct vb2_packed_key at off -> (algorithm, key_version, key_bytes).

    key_offset is relative to the start of the packed key struct, so the
    modulus lives at off + key_offset. (An earlier version of this module
    read key_size bytes from there; vboot's own test data proved it wrong.)
    """
    key_offset = _u32(buf, off)
    key_size = _u32(buf, off + 8)
    algorithm = _u32(buf, off + 16)
    key_version = _u32(buf, off + 24)
    start = off + key_offset
    end = start + key_size
    if key_offset < 32 or end > len(buf):
        raise VbootError(
            "packed key at %d has key_offset=%d key_size=%d, outside the blob"
            % (off, key_offset, key_size))
    return algorithm, key_version, buf[start:end]


def unpack_rsa_key(key_bytes, algorithm):
    """vb2 packed key data -> modulus.

    The data is NOT a bare big-endian modulus: it is vboot's rsapublickey
    struct, `uint32 arrsize; uint32 n0inv; uint32 n[arrsize]; uint32 rr[arrsize]`
    (firmware/2lib/2rsa.c, vb2_unpack_key_buffer), with each limb little-endian.
    arrsize counts 32-bit words, so arrsize*4 is the key length in bytes.
    Both n0inv and rr are checked: they are derived from n, so a wrong reading
    of the layout cannot produce a key that passes.
    """
    if len(key_bytes) < 8:
        raise VbootError("packed key is %d bytes: too short" % len(key_bytes))
    arrsize, n0inv = struct.unpack_from("<II", key_bytes, 0)
    nbytes = arrsize * 4
    if arrsize == 0 or len(key_bytes) < 8 + 2 * nbytes:
        raise VbootError(
            "packed key arrsize=%d does not fit in %d bytes"
            % (arrsize, len(key_bytes)))
    n = int.from_bytes(key_bytes[8:8 + nbytes], "little")
    rr = int.from_bytes(key_bytes[8 + nbytes:8 + 2 * nbytes], "little")
    if n == 0:
        raise VbootError("packed key has a zero modulus")
    if (n * n0inv + 1) % (1 << 32) != 0:
        raise VbootError(
            "packed key n0inv=0x%08x is not -1/n mod 2^32: the key structure "
            "is corrupt" % n0inv)
    big_r = 1 << (nbytes * 8)
    if rr != pow(big_r, 2, n):
        raise VbootError("packed key rr is not R^2 mod n: the key structure "
                         "is corrupt")
    if algorithm in ALGORITHMS:
        bits = ALGORITHMS[algorithm][0]
        if n.bit_length() != bits:
            raise VbootError(
                "algorithm %d is RSA-%d but the key is %d bits"
                % (algorithm, bits, n.bit_length()))
    return n


def _follow_packed_key(buf, off, within):
    """Follow a packed key that may be stored outside the caller's copy.

    In a real vblock the modulus sits in *free space* elsewhere in the block and
    key_offset points at it; key_size is the length (>= the RSA key length).
    Both must lie inside the signed region [0, within).
    """
    key_offset = _u32(buf, off)
    key_size = _u32(buf, off + 8)
    algorithm = _u32(buf, off + 16)
    key_version = _u32(buf, off + 24)
    start = off + key_offset
    end = start + key_size
    if key_offset < 32 or start + 0 > within or end > within:
        raise VbootError(
            "the data key (offset %d, %d bytes) is not inside the %d signed "
            "bytes: the key the signature vouches for is outside the data it "
            "signs" % (key_offset, key_size, within))
    if algorithm not in ALGORITHMS:
        raise VbootError("unknown vboot crypto algorithm %d" % algorithm)
    need = ALGORITHMS[algorithm][0] // 8
    if key_size < 8 + 2 * need:
        raise VbootError(
            "the data key is %d bytes but algorithm %d needs %d (arrsize, "
            "n0inv, n and rr)" % (key_size, algorithm, 8 + 2 * need))
    return algorithm, key_version, unpack_rsa_key(buf[start:end], algorithm)


def _signature(buf, off):
    """struct vb2_signature at off -> (sig_bytes, signed_data_size)."""
    sig_offset = _u32(buf, off)
    sig_size = _u32(buf, off + 8)
    data_size = _u32(buf, off + 16)
    start = off + sig_offset
    end = start + sig_size
    if sig_offset < 24 or end > len(buf):
        raise VbootError(
            "signature at %d has sig_offset=%d sig_size=%d, outside the blob"
            % (off, sig_offset, sig_size))
    return buf[start:end], data_size


def _rsa_pubkey(algorithm, modulus):
    """A vboot algorithm plus an unpacked modulus; e is 65537 (or 3)."""
    if algorithm not in ALGORITHMS:
        raise VbootError("unknown vboot crypto algorithm %d" % algorithm)
    bits, hash_name, exponent = ALGORITHMS[algorithm]
    if isinstance(modulus, (bytes, bytearray)):
        modulus = unpack_rsa_key(modulus, algorithm)
    if modulus.bit_length() != bits:
        raise VbootError(
            "algorithm %d is RSA-%d but the key is %d bits"
            % (algorithm, bits, modulus.bit_length()))
    return modulus, exponent, hash_name


def rsa_verify(algorithm, key_bytes, signature, data):
    """RSA PKCS#1 v1.5 verification, the way vb2_rsa_verify does it."""
    n, e, hash_name = _rsa_pubkey(algorithm, key_bytes)
    k = (n.bit_length() + 7) // 8
    if len(signature) != k:
        raise VbootError(
            "signature is %d bytes, the key is %d: not a signature of this key"
            % (len(signature), k))
    s = int.from_bytes(signature, "big")
    if s >= n:
        raise VbootError("signature value is not smaller than the modulus")
    em = pow(s, e, n).to_bytes(k, "big")
    digest = hashlib.new(hash_name, data).digest()
    t = DIGESTINFO[hash_name] + digest
    # EM = 0x00 || 0x01 || 0xFF...FF || 0x00 || T
    if em[0:2] != b"\x00\x01":
        raise VbootError("signature does not start with 00 01 (not PKCS#1 v1.5)")
    pad_len = k - len(t) - 3
    if pad_len < 8:
        raise VbootError("key too small for the %s digest" % hash_name)
    expected = b"\x00\x01" + b"\xff" * pad_len + b"\x00" + t
    if em != expected:
        # Say whether it is a digest mismatch rather than a padding mismatch:
        # that is the difference between "wrong key" and "tampered data".
        if em[:2] == expected[:2] and em[-len(t):] != t and \
                em[2:2 + pad_len] == b"\xff" * pad_len:
            raise VbootError("signature is well formed but the %s digest does "
                             "not match: the data was modified after signing"
                             % hash_name)
        raise VbootError("RSA signature does not verify with this key "
                         "(%s/PKCS#1 v1.5)" % hash_name)


def rsa_sign(algorithm, key_pem_or_vbprivk, data, rng=None):
    """Sign data -> signature bytes. Accepts a PEM, a .vbprivk, or (n, d)."""
    if isinstance(key_pem_or_vbprivk, tuple):
        n, d = key_pem_or_vbprivk
    else:
        n, d = load_private_key(key_pem_or_vbprivk)
    k = (n.bit_length() + 7) // 8
    hash_name = ALGORITHMS[algorithm][1]
    digest = hashlib.new(hash_name, data).digest()
    t = DIGESTINFO[hash_name] + digest
    pad_len = k - len(t) - 3
    if pad_len < 8:
        raise VbootError("key too small for the %s digest" % hash_name)
    em = b"\x00\x01" + b"\xff" * pad_len + b"\x00" + t
    m = int.from_bytes(em, "big")
    s = pow(m, d, n)
    return s.to_bytes(k, "big")


# --- minimal DER / key loading --------------------------------------------

def _der_read(buf, off, want_tag=None):
    """Read one DER TLV -> (tag, value, next_offset)."""
    if off + 2 > len(buf):
        raise VbootError("truncated DER")
    tag = buf[off]
    if want_tag is not None and tag != want_tag:
        raise VbootError("expected DER tag 0x%02x, found 0x%02x"
                         % (want_tag, tag))
    off += 1
    length = buf[off]
    off += 1
    if length & 0x80:
        nbytes = length & 0x7F
        if nbytes == 0 or nbytes > 4:
            raise VbootError("unsupported DER length")
        length = int.from_bytes(buf[off:off + nbytes], "big")
        off += nbytes
    if off + length > len(buf):
        raise VbootError("DER element runs past the end of the buffer")
    return tag, buf[off:off + length], off + length


def _der_int(value):
    return int.from_bytes(value, "big")


def parse_rsa_private_der(der):
    """PKCS#1 RSAPrivateKey -> (n, d)."""
    _, body, _ = _der_read(der, 0, 0x30)
    off = 0
    _, _version, off = _der_read(body, off, 0x02)
    _, n, off = _der_read(body, off, 0x02)
    _, e, off = _der_read(body, off, 0x02)
    _, d, off = _der_read(body, off, 0x02)
    return _der_int(n), _der_int(d)


def parse_rsa_public_der(der):
    """PKCS#1 RSAPublicKey -> (n, e)."""
    _, body, _ = _der_read(der, 0, 0x30)
    _, n, off = _der_read(body, 0, 0x02)
    _, e, off = _der_read(body, off, 0x02)
    return _der_int(n), _der_int(e)


def _pem_to_der(text, want):
    lines = [l.strip() for l in text.splitlines()]
    begin = "-----BEGIN %s-----" % want
    end = "-----END %s-----" % want
    try:
        i = lines.index(begin) + 1
        j = lines.index(end)
    except ValueError:
        raise VbootError("no %s block in the PEM data" % want)
    import base64
    return base64.b64decode("".join(lines[i:j]))


def load_private_key(source):
    """.vbprivk file or a PEM key -> (n, d)."""
    data = source if isinstance(source, (bytes, bytearray)) else open(source, "rb").read()
    if data[:8] == KEYBLOCK_MAGIC:
        raise VbootError("this is a keyblock, not a key")
    if data[:1] == b"\x30":
        # could be a .vbprivk (8-byte header) or raw DER
        return parse_rsa_private_der(data)
    # .vbprivk: uint32 algorithm at 0, reserved at 4, then DER RSAPrivateKey at 8
    if len(data) > 8 and data[8] == 0x30:
        return parse_rsa_private_der(data[8:])
    if b"BEGIN RSA PRIVATE KEY" in data:
        return parse_rsa_private_der(_pem_to_der(data.decode("ascii", "replace"),
                                                 "RSA PRIVATE KEY"))
    if b"BEGIN PRIVATE KEY" in data:
        _, body, _ = _der_read(_pem_to_der(data.decode("ascii", "replace"),
                                           "PRIVATE KEY"), 0, 0x30)
        # PKCS#8: version, algorithm, privateKey OCTET STRING
        off = 0
        _, _v, off = _der_read(body, off, 0x02)
        _, _alg, off = _der_read(body, off, 0x30)
        _, inner, off = _der_read(body, off, 0x04)
        return parse_rsa_private_der(inner)
    raise VbootError("cannot read a private key from this data")


def load_public_key(source):
    """A .vbpubk, a PEM public key, or a PEM certificate -> (n, e, algorithm)."""
    data = source if isinstance(source, (bytes, bytearray)) else open(source, "rb").read()
    if data[:1] == b"\x30" and b"BEGIN" not in data:
        n, e = parse_rsa_public_der(data)
        bits = n.bit_length()
        alg = {1024: ALG_RSA1024_SHA256, 2048: ALG_RSA2048_SHA256,
               4096: ALG_RSA4096_SHA256}.get(bits)
        if alg is None:
            raise VbootError("RSA-%d is not a vboot key size" % bits)
        return n, e, alg
    text = data.decode("ascii", "replace")
    if "BEGIN RSA PUBLIC KEY" in text:
        n, e = parse_rsa_public_der(_pem_to_der(text, "RSA PUBLIC KEY"))
        return n, e, ALG_RSA2048_SHA256
    if "BEGIN PUBLIC KEY" in text:
        _, body, _ = _der_read(_pem_to_der(text, "PUBLIC KEY"), 0, 0x30)
        off = 0
        _, _alg, off = _der_read(body, off, 0x30)
        _, bits, off = _der_read(body, off, 0x03)
        n, e = parse_rsa_public_der(bits[1:])  # drop the unused-bits byte
        return n, e, ALG_RSA2048_SHA256
    # .vbpubk: packed_key header (32 bytes) + key
    if len(data) >= 32:
        algorithm, _version, modulus = _follow_packed_key(
            data, 0, len(data))
        return modulus, 65537, algorithm
    raise VbootError("cannot read a public key from this data")


def packed_key_bytes(modulus, algorithm, key_version=1):
    """A vb2_packed_key struct (32-byte header) plus rsapublickey data."""
    if algorithm not in ALGORITHMS:
        raise VbootError("unknown algorithm %d" % algorithm)
    bits = ALGORITHMS[algorithm][0]
    nbytes = bits // 8
    n0inv = (-pow(modulus, -1, 1 << 32)) % (1 << 32)
    big_r = 1 << (nbytes * 8)
    rr = pow(big_r, 2, modulus)
    data = struct.pack("<II", nbytes // 4, n0inv)
    data += modulus.to_bytes(nbytes, "little")
    data += rr.to_bytes(nbytes, "little")
    return struct.pack("<IIIIIIII", 32, 0, len(data), 0, algorithm, 0,
                       key_version, 0) + data


# --- keyblock --------------------------------------------------------------

class Keyblock:
    __slots__ = ("raw", "size", "algorithm", "key_version", "data_key",
                 "signature", "signed_size", "flags", "offset")

    def __repr__(self):
        return ("<keyblock alg=%d keyver=%d size=%d flags=0x%x>"
                % (self.algorithm, self.key_version, self.size, self.flags))


def parse_keyblock(buf, off=0):
    if len(buf) - off < KEYBLOCK_HEADER_SIZE:
        raise VbootError("only %d bytes: too short for a keyblock header"
                         % (len(buf) - off))
    if buf[off:off + 8] != KEYBLOCK_MAGIC:
        raise VbootError(
            "no 'CHROMEOS' magic at offset %d: this is not a vboot kernel "
            "partition (a bare arm64 Image starts %r, a FIT starts %r)"
            % (off, buf[off:off + 4], buf[off:off + 4]))
    major = _u32(buf, off + 8)
    minor = _u32(buf, off + 12)
    size = _u32(buf, off + 16)
    if major != KEYBLOCK_VERSION_MAJOR:
        raise VbootError("keyblock version %d.%d: only 2.x is supported"
                         % (major, minor))
    if size < KEYBLOCK_HEADER_SIZE or off + size > len(buf):
        raise VbootError(
            "keyblock_size=%d does not fit in the %d bytes present: the "
            "partition is truncated" % (size, len(buf) - off))
    kb = Keyblock()
    kb.offset = off
    kb.raw = bytes(buf)
    kb.size = size
    kb.flags = _u32(buf, off + 72)
    kb.signature, kb.signed_size = _signature(buf, off + 24)
    if kb.signed_size < KEYBLOCK_HEADER_SIZE:
        raise VbootError(
            "the keyblock signature covers only %d bytes, less than the %d-byte "
            "header: it does not vouch for the header"
            % (kb.signed_size, KEYBLOCK_HEADER_SIZE))
    if kb.signed_size > size:
        raise VbootError(
            "inconsistent metadata: the keyblock signature covers %d bytes but "
            "the keyblock is only %d" % (kb.signed_size, size))
    algorithm, key_version, data_key = _follow_packed_key(
        buf, off + 80, off + kb.signed_size)
    kb.algorithm = algorithm
    kb.key_version = key_version
    kb.data_key = data_key
    return kb


def verify_keyblock(kb, verify_key):
    """Verify a keyblock's signature with the key that signed it.

    The *signing* key is external to the keyblock: `vb2_verify_keyblock(block,
    size, &root_key, wb)` takes the public key from the caller (the firmware's
    root key or kernel subkey), and that key's algorithm decides the hash. The
    key the keyblock carries is the *data* key, which signs the preamble. So a
    keyblock cannot be checked against itself; an earlier version of this
    module tried to and failed on vboot's own test data, which is how the
    difference was found.

    verify_key: a path, .vbpubk bytes, or (modulus, algorithm).
    """
    if isinstance(verify_key, tuple):
        modulus, algorithm = verify_key
    else:
        modulus, _e, algorithm = load_public_key(verify_key)
    signed = kb.raw[kb.offset:kb.offset + kb.signed_size]
    rsa_verify(algorithm, modulus, kb.signature, signed)


def verify_keyblock_hash(kb):
    """Check the SHA-512 hash the keyblock carries over its own signed region.

    This is what vboot uses for unsigned (hash-only) keyblocks, and it is a
    useful self-consistency check even for signed ones.
    """
    start = kb.offset + 48
    hash_off = _u32(kb.raw, start)
    hash_size = _u32(kb.raw, start + 8)
    if hash_size != 64:
        raise VbootError("keyblock hash is %d bytes, expected a SHA-512 (64)"
                         % hash_size)
    stored = kb.raw[start + hash_off:start + hash_off + hash_size]
    actual = hashlib.sha512(kb.raw[kb.offset:kb.offset + kb.signed_size]).digest()
    if stored != actual:
        raise VbootError("the keyblock's own SHA-512 does not match its data")


# --- kernel preamble -------------------------------------------------------

class Preamble:
    def __repr__(self):
        return ("<preamble v%d.%d size=%d load=0x%x bootloader=0x%x+0x%x "
                "body=%d flags=0x%x>"
                % (self.ver_major, self.ver_minor, self.size,
                   self.body_load_address, self.bootloader_address,
                   self.bootloader_size, self.body_size, self.flags))


def parse_preamble(buf, off):
    if len(buf) - off < PREAMBLE_2_0_SIZE:
        raise VbootError("only %d bytes after the keyblock: too short for a "
                         "kernel preamble" % (len(buf) - off))
    p = Preamble()
    p.offset = off
    p.size = _u32(buf, off)
    if p.size < PREAMBLE_2_0_SIZE or off + p.size > len(buf):
        raise VbootError(
            "preamble_size=%d does not fit in the %d bytes available: the "
            "partition is truncated" % (p.size, len(buf) - off))
    # struct vb2_kernel_preamble, all fields 32-bit aligned:
    #   0 preamble_size, 4 reserved0, 8 preamble_signature (24),
    #   32 header_version_major, 36 minor, 40 kernel_version, 44 reserved1,
    #   48 body_load_address (u64), 56 bootloader_address (u64),
    #   64 bootloader_size, 68 reserved2, 72 body_signature (24),
    #   96 vmlinuz_header_address (u64), 104 vmlinuz_header_size,
    #   108 reserved3, 112 flags
    p.ver_major = _u32(buf, off + 32)
    p.ver_minor = _u32(buf, off + 36)
    p.kernel_version = _u32(buf, off + 40)
    p.body_load_address = _u64(buf, off + 48)
    p.bootloader_address = _u64(buf, off + 56)
    p.bootloader_size = _u32(buf, off + 64)
    body_sig, body_size = _signature(buf, off + 72)
    p.body_signature = body_sig
    p.body_size = body_size
    if p.ver_major != 2:
        raise VbootError("kernel preamble version %d.%d: only 2.x is supported"
                         % (p.ver_major, p.ver_minor))
    if p.ver_minor >= 2:
        if p.size < PREAMBLE_2_2_SIZE:
            raise VbootError("preamble claims version 2.%d but is only %d bytes"
                             % (p.ver_minor, p.size))
        p.flags = _u32(buf, off + 112)
    else:
        p.flags = 0
    p.raw = bytes(buf[off:off + p.size])
    return p


def verify_preamble(p, keyblock):
    """The preamble signature covers the first data_size bytes of the preamble.

    The body signature must itself lie inside that region, or the preamble
    would vouch for a body signature it does not cover.
    """
    sig, data_size = _signature(p.raw, 8)
    if data_size < PREAMBLE_2_0_SIZE:
        raise VbootError(
            "the preamble signature covers %d bytes, less than the %d-byte "
            "header" % (data_size, PREAMBLE_2_0_SIZE))
    if data_size > p.size:
        raise VbootError(
            "inconsistent metadata: the preamble signature covers %d bytes but "
            "the preamble is %d" % (data_size, p.size))
    body_sig_start = 72 + _u32(p.raw, 72)
    body_sig_end = body_sig_start + _u32(p.raw, 80)
    if body_sig_end > data_size:
        raise VbootError(
            "the body signature (up to byte %d) is outside the %d bytes the "
            "preamble signature covers" % (body_sig_end, data_size))
    rsa_verify(keyblock.algorithm, keyblock.data_key, sig, p.raw[:data_size])


# --- kernel blob -----------------------------------------------------------

class KernelBlob:
    """kernel | config(4096) | params(4096) | bootloader(rounded to 4096)."""

    def __repr__(self):
        return ("<kernel blob size=%d kernel=%d config=%d params=%d bootloader=%d>"
                % (self.size, len(self.kernel), len(self.config.strip(b'\0')),
                   CROS_PARAMS_SIZE, self.bootloader_size))


def unpack_kernel_blob(data, preamble):
    b = KernelBlob()
    b.size = len(data)
    boot_start = preamble.bootloader_address - preamble.body_load_address
    boot_size = preamble.bootloader_size
    if boot_start < 2 * CROS_ALIGN or boot_start > len(data):
        raise VbootError(
            "bootloader_address=0x%x with load address 0x%x puts the bootloader "
            "at offset %d, which is not inside the %d-byte blob"
            % (preamble.bootloader_address, preamble.body_load_address,
               boot_start, len(data)))
    if boot_start + boot_size > len(data):
        raise VbootError("bootloader (%d bytes at %d) runs past the end of the "
                         "blob (%d bytes)" % (boot_size, boot_start, len(data)))
    cfg_start = boot_start - CROS_PARAMS_SIZE - CROS_CONFIG_SIZE
    if cfg_start < 0:
        raise VbootError("config and params do not fit before the bootloader")
    b.kernel = data[:cfg_start]
    b.config = data[cfg_start:cfg_start + CROS_CONFIG_SIZE]
    b.params = data[cfg_start + CROS_CONFIG_SIZE:boot_start]
    b.bootloader = data[boot_start:boot_start + boot_size]
    b.bootloader_size = boot_size
    return b


# --- whole partition -------------------------------------------------------

class KernelPartition:
    __slots__ = ("keyblock", "preamble", "blob", "vblock_size", "size")

    def __repr__(self):
        return ("<kernel partition size=%d vblock=%d %r %r %r>"
                % (self.size, self.vblock_size, self.keyblock, self.preamble,
                   self.blob))


def parse_partition(data, verify=True, verify_key=None, sig_size_hint=None):
    """Parse and verify a whole vboot kernel partition.

    verify_key: the .vbpubk that signed the keyblock (kernel_subkey.vbpubk for
    a ChromeOS kernel partition). Without it only the internal chain is
    checked: preamble signature and body signature, both against the data key
    the keyblock carries.
    """
    kb = parse_keyblock(data, 0)
    if verify_key is not None:
        verify_keyblock(kb, verify_key)
    elif verify:
        verify_keyblock_hash(kb)
    p = parse_preamble(data, kb.size)
    if verify:
        verify_preamble(p, kb)
    body_start = kb.size + p.size
    if body_start + p.body_size > len(data):
        raise VbootError(
            "the preamble signs a %d-byte body but only %d bytes follow it: "
            "the partition is truncated" % (p.body_size, len(data) - body_start))
    body = data[body_start:body_start + p.body_size]
    if verify:
        # The body signature is an RSA signature over the whole kernel blob.
        rsa_verify(kb.algorithm, kb.data_key, p.body_signature, body)
    kp = KernelPartition()
    kp.keyblock = kb
    kp.preamble = p
    kp.vblock_size = body_start
    kp.size = len(data)
    kp.blob = unpack_kernel_blob(body, p)
    return kp


# --- building --------------------------------------------------------------

def build_kernel_blob(kernel, config, bootloader=b"", pad_to=None):
    """kernel | config(4096, NUL padded) | params(4096, zero) | bootloader."""
    if len(config) > CROS_CONFIG_SIZE - 1:
        raise VbootError("the kernel command line is %d bytes; the config "
                         "area holds %d" % (len(config), CROS_CONFIG_SIZE - 1))
    out = bytearray()
    out += kernel + b"\0" * (-len(kernel) % CROS_ALIGN)
    cfg = bytearray(CROS_CONFIG_SIZE)
    cfg[:len(config)] = config
    out += cfg
    out += b"\0" * CROS_PARAMS_SIZE
    out += bootloader + b"\0" * (-len(bootloader) % CROS_ALIGN)
    out += b"\0" * (-len(out) % CROS_ALIGN)
    if pad_to is not None:
        if len(out) > pad_to:
            raise VbootError("kernel blob is %d bytes, more than the %d "
                             "requested" % (len(out), pad_to))
        out += b"\0" * (pad_to - len(out))
    return bytes(out)


def build_keyblock(data_key_modulus, algorithm, signing_key_source,
                   data_key_version=1, flags=0):
    """A keyblock: keyblock || data key || SHA-512 || RSA signature.

    Reproduces host/lib/host_keyblock.c alloc_keyblock() exactly:

        signed_size = sizeof(keyblock) + data_key.key_size
        block_size  = signed_size + VB2_SHA512_DIGEST_SIZE + sig_data_size

    The data key is copied *outside* the 112-byte header, and the signature
    covers 112 + key_size bytes, so the data key is inside the signed region.
    The hash sits between the data key and the signature. Signature and hash
    both cover the same signed_size bytes.
    """
    full = packed_key_bytes(data_key_modulus, algorithm, data_key_version)
    key = full[32:]   # packed_key_bytes returns header + data; the keyblock
                      # stores only the data after the 112-byte header
    # key_size in the struct is the *data* length (arrsize, n0inv, n, rr);
    # keyblock_size adds it to the 112-byte header, as alloc_keyblock() does.
    key_size = len(key)
    signed_size = KEYBLOCK_HEADER_SIZE + key_size
    sign_n, sign_d = load_private_key(signing_key_source)
    sign_alg = algorithm_for_modulus(sign_n)
    sig_size = ALGORITHMS[sign_alg][0] // 8
    block_size = signed_size + 64 + sig_size
    raw = bytearray(block_size)
    raw[0:8] = KEYBLOCK_MAGIC
    struct.pack_into("<IIII", raw, 8, KEYBLOCK_VERSION_MAJOR,
                     KEYBLOCK_VERSION_MINOR, block_size, 0)
    # key_offset is relative to the packed_key struct itself, which sits at
    # offset 80 in the keyblock: 80 + 32 == KEYBLOCK_HEADER_SIZE.
    struct.pack_into("<IIIIII", raw, 80, KEYBLOCK_HEADER_SIZE - 80, 0, key_size,
                     0, algorithm, 0)
    # copy the data key last: it overlaps the struct fields written above
    raw[KEYBLOCK_HEADER_SIZE:KEYBLOCK_HEADER_SIZE + len(key)] = key
    # Layout inside vb2_keyblock: keyblock_flags at 72, reserved1 at 76, and
    # data_key (the 32-byte struct) at 80. So data_key.key_version is at 104
    # and data_key.algorithm at 96; writing flags at 96 would destroy the
    # algorithm, which is how this was found.
    struct.pack_into("<I", raw, 72, flags)
    struct.pack_into("<I", raw, 104, data_key_version)
    # offsets are relative to each signature struct: keyblock_hash starts at
    # 48, keyblock_signature at 24 (see the real vboot test data: 584 and 672).
    hash_off = signed_size
    sig_off = signed_size + 64
    # Both signature *structs* live inside the signed region, so they must be
    # filled in before anything is hashed or signed. (The hash and signature
    # themselves sit after it, at signed_size and signed_size+64.) Writing the
    # signature struct afterwards made the keyblock's own hash wrong, which is
    # how this was found.
    struct.pack_into("<IIIIII", raw, 48, hash_off - 48, 0, 64, 0, signed_size, 0)
    struct.pack_into("<IIIIII", raw, 24, sig_off - 24, 0, sig_size, 0, signed_size, 0)
    raw[hash_off:hash_off + 64] = hashlib.sha512(bytes(raw[:signed_size])).digest()
    sig = rsa_sign(sign_alg, (sign_n, sign_d), bytes(raw[:signed_size]))
    raw[sig_off:sig_off + sig_size] = sig
    return bytes(raw)


def algorithm_for_modulus(modulus, hash_name="sha256"):
    bits = modulus.bit_length()
    for alg, (b, h, _e) in ALGORITHMS.items():
        if b == bits and h == hash_name:
            return alg
    raise VbootError("no vboot algorithm for a %d-bit key" % bits)


def build_preamble_signed(data_key_source, algorithm, body_signature,
                          body_size, body_load_address, bootloader_address,
                          bootloader_size=0, kernel_version=1, flags=0,
                          pad_to=None):
    """Kernel preamble carrying `body_signature`, signed by the data key."""
    n, d = load_private_key(data_key_source)
    if n.bit_length() != ALGORITHMS[algorithm][0]:
        raise VbootError("the data key is %d bits, algorithm %d needs %d"
                         % (n.bit_length(), algorithm,
                            ALGORITHMS[algorithm][0]))
    sig_size = ALGORITHMS[algorithm][0] // 8
    # host/lib/host_common.c: signed_size = sizeof(preamble) + body_sig.sig_size
    # body signature immediately after the header, preamble signature after it.
    signed_size = PREAMBLE_2_2_SIZE + len(body_signature)
    total = pad_to or (signed_size + sig_size)
    if total < signed_size + sig_size:
        raise VbootError("preamble padding %d is smaller than the %d bytes the "
                         "preamble needs" % (total, signed_size + sig_size))
    raw = bytearray(total)
    struct.pack_into("<II", raw, 0, total, 0)
    body_sig_off = PREAMBLE_2_2_SIZE
    # relative to each struct: body sig at +72, preamble sig at +8
    struct.pack_into("<IIIIII", raw, 72, body_sig_off - 72, 0,
                     len(body_signature), 0, body_size, 0)
    struct.pack_into("<IIIIII", raw, 8,
                     body_sig_off + len(body_signature) - 8, 0,
                     sig_size, 0, signed_size, 0)
    struct.pack_into("<II", raw, 32, 2, 2)
    struct.pack_into("<II", raw, 40, kernel_version, 0)
    struct.pack_into("<Q", raw, 48, body_load_address)
    struct.pack_into("<Q", raw, 56, bootloader_address)
    struct.pack_into("<II", raw, 64, bootloader_size, 0)
    struct.pack_into("<I", raw, 112, flags)
    # The body signature must be in place *before* the preamble is signed:
    # the signature covers these bytes.
    raw[body_sig_off:body_sig_off + len(body_signature)] = body_signature
    sig = rsa_sign(algorithm, (n, d), bytes(raw[:signed_size]))
    sig_off = body_sig_off + len(body_signature)
    raw[sig_off:sig_off + sig_size] = sig
    return bytes(raw)


def sig_size_off(raw):
    return _u32(raw, 8)


def sign_kernel_partition(kernel, config, data_key_source, signing_key_source,
                          data_key_version=1, body_load_address=0x100000,
                          bootloader_address=None, kernel_version=1,
                          flags=0, pad_to=None):
    """Build a complete vboot kernel partition the way vbutil_kernel --pack does.

    layout: keyblock || preamble || kernel blob
    keyblock   signed by the kernel subkey (external), carrying the data key
    preamble   signed by the data key, carrying the body signature
    body       the kernel blob, signed by the data key
    """
    body = build_kernel_blob(kernel, config, pad_to=pad_to)
    # The bootloader sits at the end of the blob, so the preamble's
    # bootloader_address is what tells a reader where config and params end.
    # vboot keeps body_load_address + blob length; computing it here means a
    # caller cannot accidentally point the bootloader into the kernel.
    if bootloader_address is None:
        bootloader_address = body_load_address + len(body)
    if bootloader_address != body_load_address + len(body):
        raise VbootError(
            "bootloader_address=0x%x does not match the blob: with a load "
            "address of 0x%x and a %d-byte blob it must be 0x%x"
            % (bootloader_address, body_load_address, len(body),
               body_load_address + len(body)))
    n, d = load_private_key(data_key_source)
    algorithm = algorithm_for_modulus(n)
    body_sig = rsa_sign(algorithm, (n, d), body)
    kb = build_keyblock(n, algorithm, signing_key_source,
                        data_key_version=data_key_version, flags=0)
    pre = build_preamble_signed(data_key_source, algorithm, body_sig,
                                len(body), body_load_address,
                                bootloader_address, kernel_version=kernel_version,
                                flags=flags)
    return kb + pre + body


# --- self check ------------------------------------------------------------

def _selfcheck(paths):
    ok = True
    for path in paths:
        data = open(path, "rb").read()
        try:
            kp = parse_partition(data)
            print("%s: ok %r" % (path, kp))
        except VbootError as e:
            print("%s: FAIL %s" % (path, e))
            ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("usage: %s <kernel partition or vblock> ..." % sys.argv[0])
        raise SystemExit(2)
    raise SystemExit(_selfcheck(sys.argv[1:]))
