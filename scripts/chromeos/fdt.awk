# fdt.awk - walk the structure block of a flat device tree (FIT) in plain awk.
#
# Invoked as:
#   awk -v off=<fit offset> -v blob=<file> -f fdt.awk <blob>
#
# Output is tab separated, one record per line:
#   NODE<TAB>/images/kernel-1
#   COMPAT<TAB>/images/fdt-tarkin<TAB>google,tarkin...
#   PROP<TAB>/images/kernel-1<TAB>description<TAB>stock chromeos kernel
#   DATA<TAB>/images/kernel-1<TAB>4194304
#   ARMMAGIC<TAB>/images/kernel-1
#   ERROR<TAB>...
#
# Why awk and not python: the reference project records python3 as absent on
# this board's ChromeOS, so a diagnostic that imports it would be useless at the
# one moment it is needed. awk, od and dd are always there.
#
# Why a page cache: a ChromeOS kernel partition is 32 MiB and the structure
# block contains the kernel Image itself as one property. Reading byte by byte
# with one `od` per byte is correct but takes minutes; reading the whole thing
# into an array costs 32 MiB of awk strings. Instead, 64 KiB pages are read with
# a single `od` when the walker first touches them, and properties whose data is
# not interesting (the kernel) are skipped by advancing the cursor, so their
# pages are never loaded at all.

BEGIN {
    PAGE = 65536
    loaded_page = -1
    npage = 0
    errors = 0
    if (off == "") { print "ERROR\tno FIT offset given"; exit 1 }

    # The header itself is at most 40 bytes; read it directly.
    split(read_raw(off, 40), h, " ")
    if ((h[1] + 0) != 208 || (h[2] + 0) != 13 || (h[3] + 0) != 254 || (h[4] + 0) != 237) {
        print "ERROR\tbad FDT magic at offset " off
        exit 1
    }
    totalsize    = be32(off + 4)
    off_struct   = be32(off + 8)
    off_strings  = be32(off + 12)
    size_strings = be32(off + 32)
    if (totalsize < 40 || totalsize > 134217728) {
        print "ERROR\timplausible FIT total size " totalsize
        exit 1
    }
    if (off_struct < 40 || off_struct >= totalsize) {
        print "ERROR\timplausible structure offset " off_struct
        exit 1
    }
    base      = off
    struct_at = off + off_struct
    limit     = off + totalsize
    strings_at = off + off_strings

    pos = struct_at
    depth = 0
    path[0] = ""
    walk()
    exit (errors ? 1 : 0)
}

# read_raw(p, n): n bytes at absolute offset p as a space separated decimal list.
function read_raw(p, n,    cmd, out, line) {
    cmd = sprintf("od -An -v -tu1 -j %d -N %d %s 2>/dev/null", int(p), int(n), blob)
    out = ""
    while ((cmd | getline line) > 0) out = out " " line
    close(cmd)
    sub(/^ +/, "", out)
    return out
}

# byte_at(p): one byte, via the page cache.
function byte_at(p,    page, cmd, out, line, i, idx) {
    p = int(p)
    page = int(p / PAGE)
    if (page != loaded_page) {
        # Load the page that contains p. Pages before struct_at are never
        # needed; pages past the end simply come back short.
        split(read_raw(page * PAGE, PAGE), buf, " ")
        loaded_page = page
        npage++
    }
    idx = p - page * PAGE
    return (buf[idx + 1] + 0)
}

function be32(p,    b, r) {
    p = int(p)
    r = byte_at(p) * 16777216 + byte_at(p + 1) * 65536 + \
        byte_at(p + 2) * 256 + byte_at(p + 3)
    return r
}

# cstr(p): the NUL terminated string at p, as characters.
function cstr(p,    s, b, n) {
    s = ""
    n = 0
    while (n < 8192) {
        b = byte_at(p)
        if (b == 0) break
        s = s sprintf("%c", b)
        p++
        n++
    }
    if (n >= 8192) { print "ERROR\tunterminated string at " p; errors++ }
    return s
}

function walk(    tok, name, len, nameoff, pname, pstart, p, e, s, q, nb, n) {
    while (pos < limit) {
        tok = be32(pos)
        pos += 4
        if (tok == 1) {                        # FDT_BEGIN_NODE
            name = cstr(pos)
            pos += length(name) + 1
            pos = pos + ((4 - (pos % 4)) % 4)
            depth++
            if (depth == 1) path[depth] = "/"
            else if (path[depth - 1] == "/") path[depth] = "/" name
            else path[depth] = path[depth - 1] "/" name
            print "NODE\t" path[depth]
        } else if (tok == 2) {                 # FDT_END_NODE
            depth--
            if (depth < 0) { print "ERROR\tunbalanced FDT_END_NODE"; errors++; return }
        } else if (tok == 3) {                 # FDT_PROP
            len = be32(pos); pos += 4
            nameoff = be32(pos); pos += 4
            if (len > 134217728) { print "ERROR\timplausible property length " len; errors++; return }
            pname = cstr(strings_at + nameoff)
            pstart = pos
            if (pname == "compatible") {
                s = ""
                p = pstart
                e = pstart + len
                while (p < e) {
                    while (p < e && byte_at(p) == 0) p++
                    if (p >= e) break
                    q = cstr(p)
                    s = (s == "") ? q : s ", " q
                    p += length(q) + 1
                }
                print "COMPAT\t" path[depth] "\t" s
            } else if (pname == "model" || pname == "description" ||
                       pname == "type" || pname == "arch" || pname == "os" ||
                       pname == "kernel" || pname == "fdt" || pname == "load" ||
                       pname == "entry") {
                print "PROP\t" path[depth] "\t" pname "\t" cstr(pstart)
            } else if (pname == "data") {
                print "DATA\t" path[depth] "\t" len
                # The arm64 Image magic at offset 56 of the payload is what
                # tells a real kernel node from an empty one.
                if (len > 60) {
                    nb = byte_at(pstart + 56) " " byte_at(pstart + 57) " " \
                         byte_at(pstart + 58) " " byte_at(pstart + 59)
                    if (nb == "65 82 77 100") print "ARMMAGIC\t" path[depth]
                }
            } else {
                print "OTHER\t" path[depth] "\t" pname "\t" len
            }
            pos = pstart + len
            pos = pos + ((4 - (pos % 4)) % 4)
        } else if (tok == 4) {                 # FDT_NOP
            continue
        } else if (tok == 9) {                 # FDT_END
            return
        } else {
            print "ERROR\tunknown FDT token " tok " at offset " (pos - 4)
            errors++
            return
        }
    }
}
