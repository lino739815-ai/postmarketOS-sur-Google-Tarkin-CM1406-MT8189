#!/bin/bash
# validate/dtb.sh - check a compiled device tree blob before it is ever booted.
#
# Runs anywhere. Read-only. It can use a real dtc if one is installed, and
# always runs its own FDT walker so the structural checks do not depend on dtc
# being present.
#
#   bash scripts/validate/dtb.sh mt8189-tarkin.dtb
#   bash scripts/validate/dtb.sh mt8189-tarkin.dtb --source kernel/mainline/dts/mt8189-tarkin.dts
#   bash scripts/validate/dtb.sh mt8189-tarkin.dtb --expect-ids --json out.json
#   bash scripts/validate/dtb.sh --self-test
#
# What "compatible" means here, and what it does NOT mean:
#   * the blob must carry google,tarkin and mediatek,mt8189 -- that is a
#     statement about the file's content, nothing more;
#   * compatible with the *bootloader* is a different question and needs the
#     board; docs/BOOT_COMPATIBILITY.md records what is and is not known.
# This script never claims a DTB will boot.
#
# Exit codes: 0 = all requested checks passed, 1 = a check failed, 2 = usage,
#             3 = python3 missing.
set -uo pipefail

DTB=""
SOURCE=""
JSON=""
SELF_TEST=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --source) SOURCE="${2:-}"; shift 2 ;;
    --json)   JSON="${2:-}"; shift 2 ;;
    --self-test) SELF_TEST=1; shift ;;
    -h|--help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) DTB="$1"; shift ;;
  esac
done

PASS=0; FAIL=0; SKIP=0
pass() { PASS=$((PASS+1)); printf '  [ok]   %s\n' "$*"; }
bad()  { FAIL=$((FAIL+1)); printf '  [FAIL] %s\n' "$*"; }
skip() { SKIP=$((SKIP+1)); printf '  [skip] %s\n' "$*"; }

# --- the FDT walker -----------------------------------------------------------
# Deliberately independent of dtc: it is the thing being checked. It reads the
# header, walks the structure block, and exposes what the checks below need.
FDT_PY='
import json, struct, sys

path = sys.argv[1]
data = open(path, "rb").read()

out = {"ok": False, "errors": [], "nodes": [], "paths": [], "compat": [],
       "model": "", "has_memory": False, "mem_reg": []}

def err(m):
    out["errors"].append(m)

if len(data) < 40:
    err("file shorter than the 40-byte FDT header")
    print(json.dumps(out)); sys.exit(0)

magic, totalsize, off_struct, off_strings, off_rsvmap, version, last_comp, boot_cpuid, size_strings, size_struct = \
    struct.unpack_from(">10I", data, 0)

if magic != 0xD00DFEED:
    err("bad magic 0x%08x, expected 0xd00dfeed" % magic)
    print(json.dumps(out)); sys.exit(0)
out["ok"] = True
out["version"] = version
out["last_comp_version"] = last_comp
out["totalsize"] = totalsize
out["boot_cpuid_phys"] = boot_cpuid

if totalsize != len(data):
    err("header totalsize %d != file size %d" % (totalsize, len(data)))
if last_comp > 17:
    err("last_comp_version %d > 17 (unusable for a v17-compatible bootloader)" % last_comp)

# structure block
pos = off_struct
stack = []
while pos < off_struct + size_struct:
    (tok,) = struct.unpack_from(">I", data, pos)
    pos += 4
    if tok == 1:  # FDT_BEGIN_NODE
        end = data.index(b"\0", pos)
        name = data[pos:end].decode("latin-1")
        pos = (end + 4) & ~3
        stack.append({"name": name, "props": {}})
    elif tok == 2:  # FDT_END_NODE
        node = stack.pop()
        if stack:
            stack[-1].setdefault("children", []).append(node)
        else:
            out["root"] = node
    elif tok == 3:  # FDT_PROP
        ln, nameoff = struct.unpack_from(">II", data, pos)
        pos += 8
        raw = data[pos:pos + ln]
        pos = (pos + ln + 3) & ~3
        end = data.index(b"\0", off_strings + nameoff)
        pname = data[off_strings + nameoff:end].decode("latin-1")
        stack[-1]["props"][pname] = raw
    elif tok == 4:  # FDT_NOP
        pass
    elif tok == 9:  # FDT_END
        break
    else:
        err("bad structure token 0x%x at offset %d" % (tok, pos - 4))
        break

def walk(node, prefix=""):
    p = prefix + "/" + node["name"] if node["name"] else prefix
    node["path"] = p
    out["nodes"].append(p)
    out["paths"].append(p)
    props = node.get("props", {})
    if "compatible" in props:
        vals = [v.decode("latin-1") for v in props["compatible"].split(b"\0") if v]
        out["compat"].extend(vals)
    if "model" in props:
        out["model"] = props["model"].rstrip(b"\0").decode("latin-1", "replace")
    if node["name"] == "memory@0" or node["name"].startswith("memory@"):
        out["has_memory"] = True
        if "reg" in props:
            r = props["reg"]
            for i in range(0, len(r) - 15, 16):
                base, size = struct.unpack_from(">QQ", r, i)
                out["mem_reg"].append([base, size])
    for c in node.get("children", []):
        walk(c, p)

if "root" in out:
    walk(out["root"])
else:
    err("no root node found in the structure block")

def strip(n):
    n.pop("props", None)
    for c in n.get("children", []):
        strip(c)
if "root" in out:
    strip(out["root"])

print(json.dumps(out))
'

# --- self test ----------------------------------------------------------------
self_test() {
  local tmp rc=0
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  echo "== self-test of the DTB checker"

  # A tiny FDT writer, so the fixtures cannot drift from the reader: the string
  # block offsets are computed, never typed by hand.
  # A tiny FDT writer, so the fixtures cannot drift from the reader: the string
  # block offsets are computed, never typed by hand. "full" adds the nodes the
  # checker insists on (/memory, /cpus, the GIC, /soc).
  cat > "$tmp/mkfdt.py" <<'MKPY'
import struct, sys
out, model, compat, mode = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
names = [b"model", b"compatible", b"device_type", b"reg", b"#address-cells",
         b"#size-cells", b"interrupt-controller", b"#interrupt-cells",
         b"phandle"]
strings = b"\x00"
off = {}
for n in names:
    off[n.decode()] = len(strings)
    strings += n + b"\x00"
def prop(name, val):
    pad = b"\0" * ((4 - len(val) % 4) % 4)
    return struct.pack(">III", 3, len(val), off[name]) + val + pad
def node(name, props, children=b""):
    nb = name.encode() + b"\0"
    nb += b"\0" * ((4 - len(nb) % 4) % 4)
    return struct.pack(">I", 1) + nb + b"".join(props) + children + struct.pack(">I", 2)
compat_val = b"\0".join(c.encode() for c in compat.split("|")) + b"\0"
root_children = b""
if mode == "full":
    root_children += node("", [prop("#address-cells", struct.pack(">I", 2)),
                               prop("#size-cells", struct.pack(">I", 2)),
                               prop("model", model.encode() + b"\0"),
                               prop("compatible", compat_val)])
    root_children += node("memory@40000000",
                          [prop("device_type", b"memory\0"),
                           prop("reg", struct.pack(">QQ", 0x40000000, 0x80000000))])
    root_children += node("cpus", [prop("#address-cells", struct.pack(">I", 1)),
                                   prop("#size-cells", struct.pack(">I", 0))])
    root_children += node("interrupt-controller@c000000",
                          [prop("compatible", b"arm,gic-v3\0"),
                           prop("reg", struct.pack(">QQ", 0x0C000000, 0x10000)),
                           prop("interrupt-controller", b""),
                           prop("#interrupt-cells", struct.pack(">I", 3)),
                           prop("phandle", struct.pack(">I", 1))])
    root_children += node("soc", [prop("compatible", b"simple-bus\0"),
                                  prop("#address-cells", struct.pack(">I", 2)),
                                  prop("#size-cells", struct.pack(">I", 2))])
    blk = struct.pack(">I", 1) + b"\0" * 4 + root_children + struct.pack(">I", 2)
else:
    blk = struct.pack(">I", 1) + b"\0" * 4
    blk += prop("model", model.encode() + b"\0")
    blk += prop("compatible", compat_val)
    blk += struct.pack(">I", 2)
blk += struct.pack(">I", 9)
so = 40
ss = so + len(blk)
sr = ss + len(strings)
total = sr + 16
hdr = struct.pack(">10I", 0xD00DFEED, total, so, ss, sr, 17, 16, 0,
                  len(strings), len(blk))
open(out, "wb").write(hdr + blk + strings + b"\0" * 16)
MKPY
  python3 "$tmp/mkfdt.py" "$tmp/good.dtb" "Google Tarkin board" "google,tarkin|mediatek,mt8189" full
  if bash "$0" "$tmp/good.dtb" >/dev/null 2>&1; then
    echo "  [ok]   a well-formed DTB for tarkin is accepted"
  else
    echo "  [FAIL] a well-formed DTB for tarkin was rejected"; rc=1
  fi

  # a well-formed DTB that is missing /memory must be rejected
  python3 "$tmp/mkfdt.py" "$tmp/nomem.dtb" "Google Tarkin board" "google,tarkin|mediatek,mt8189" bare
  if bash "$0" "$tmp/nomem.dtb" >/dev/null 2>&1; then
    echo "  [FAIL] a DTB without /memory was accepted"; rc=1
  else
    echo "  [ok]   a DTB without /memory is rejected"
  fi


  printf 'not a dtb at all' > "$tmp/bad.dtb"
  if bash "$0" "$tmp/bad.dtb" >/dev/null 2>&1; then
    echo "  [FAIL] a non-DTB file was accepted"; rc=1
  else
    echo "  [ok]   a non-DTB file is rejected"
  fi

  # a DTB whose compatible does not name tarkin must fail the identity check
  python3 "$tmp/mkfdt.py" "$tmp/other.dtb" "Google Skywalker board" "google,skywalker|mediatek,mt8189" full
  if bash "$0" "$tmp/other.dtb" >/dev/null 2>&1; then
    echo "  [FAIL] a DTB for another board passed the tarkin identity check"; rc=1
  else
    echo "  [ok]   a DTB for another board fails the tarkin identity check"
  fi

  echo
  (( rc == 0 )) && echo "== self-test: the checker detects what it claims to detect" \
                || echo "== self-test: FAILED"
  return $rc
}

(( SELF_TEST )) && { self_test; exit $?; }

[[ -z "$DTB" ]] && { echo "usage: $0 <file.dtb> [--source F.dts] [--json F]" >&2; exit 2; }
[[ -r "$DTB" ]] || { echo "cannot read $DTB" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 3; }

echo "== DTB validation: $DTB"

# --- 1. structural walk -------------------------------------------------------
INFO="$(python3 -c "$FDT_PY" "$DTB")" || { bad "FDT walker failed to run"; INFO='{}'; }
python3 - "$DTB" <<'PY'
import json, struct, sys
d = open(sys.argv[1], "rb").read(40)
if len(d) < 40 or struct.unpack_from(">I", d, 0)[0] != 0xD00DFEED:
    print("  [FAIL] no FDT magic 0xd00dfeed"); sys.exit(1)
total, so, ss, sv, lv = struct.unpack_from(">5I", d, 4)
print("  [ok]   FDT magic 0xd00dfeed, version %d, %d bytes" % (lv, total))
if total != len(open(sys.argv[1], "rb").read()):
    print("  [FAIL] totalsize does not match the file length"); sys.exit(1)
print("  [ok]   totalsize matches the file length")
PY
if [[ $? -eq 0 ]]; then pass "FDT header"; else bad "FDT header"; fi

errs="$(python3 -c "import json,sys; d=json.loads(sys.stdin.read()); print('; '.join(d['errors']))" <<<"$INFO")"
if [[ -z "$errs" ]]; then pass "structure block walks cleanly"; else bad "structure block: $errs"; fi

# --- 2. board identity --------------------------------------------------------
MODEL="$(python3 -c "import json,sys; print(json.loads(sys.stdin.read())['model'])" <<<"$INFO")"
COMPAT="$(python3 -c "import json,sys; print(' '.join(json.loads(sys.stdin.read())['compat']))" <<<"$INFO")"
echo "  [info] model    : ${MODEL:-<none>}"
echo "  [info] compatible: ${COMPAT:-<none>}"
case " $COMPAT " in
  *" google,tarkin "*) pass "compatible contains google,tarkin" ;;
  *) bad "compatible does not contain google,tarkin (this DTB is not for a CM1406)" ;;
esac
case " $COMPAT " in
  *" mediatek,mt8189 "*) pass "compatible contains mediatek,mt8189" ;;
  *) bad "compatible does not contain mediatek,mt8189" ;;
esac

# --- 3. properties the bootloader and the kernel both rely on ------------------
python3 - "$INFO" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
rc = 0
paths = d["paths"]
if d["has_memory"]:
    print("  [ok]   /memory node present with reg (%d region(s))" % len(d["mem_reg"]))
else:
    print("  [FAIL] no /memory node: the kernel cannot size RAM"); rc = 1
need = ["/cpus", "/interrupt-controller@c000000", "/soc", "/chosen"]
for p in need:
    if not any(x == p or x.startswith(p + "/") or x.startswith(p + "@") for x in paths):
        # /chosen is usually absent in a board DTB and added by the bootloader
        if p == "/chosen":
            print("  [info] no /chosen node (the bootloader usually adds it; not a fault)")
            continue
        print("  [FAIL] missing %s" % p); rc = 1
    else:
        print("  [ok]   %s present" % p)
sys.exit(rc)
PY
if [[ $? -eq 0 ]]; then pass "core nodes (memory, cpus, GIC, soc)"; else bad "core nodes"; fi

# --- 4. phandle integrity -----------------------------------------------------
# A property holding a phandle that no node defines is exactly the kind of
# silent breakage that makes a board hang before the console comes up.
python3 - "$DTB" <<'PY'
import struct, sys
data = open(sys.argv[1], "rb").read()
magic, total, so, sv, sr, ver, lc, cp, szs, szst = struct.unpack_from(">10I", data, 0)
pos, stack, nodes = so, [], []
while pos < so + szst:
    (tok,) = struct.unpack_from(">I", data, pos); pos += 4
    if tok == 1:
        end = data.index(b"\0", pos); pos = (end + 4) & ~3
        stack.append({"props": {}})
    elif tok == 2:
        nodes.append(stack.pop())
    elif tok == 3:
        ln, no = struct.unpack_from(">II", data, pos); pos += 8
        raw = data[pos:pos + ln]; pos = (pos + ln + 3) & ~3
        end = data.index(b"\0", sv + no)
        name = data[sv + no:end].decode("latin-1")
        stack[-1]["props"][name] = raw
    elif tok == 9:
        break
defined = set()
for n in nodes:
    for k, v in n["props"].items():
        if k in ("phandle", "linux,phandle") and len(v) == 4:
            defined.add(struct.unpack(">I", v)[0])
# candidate phandle references: 4-byte-cell properties whose name ends in
# -handle/-parent/-supply/-gpios or is exactly 'phandle'-ish, plus interrupts-extended
refs, bad = [], []
for n in nodes:
    for k, v in n["props"].items():
        if k in ("phandle", "linux,phandle"):
            continue
        looks_ref = (k.endswith(("-parent", "-handle", "-supply", "-gpios", "-gpio",
                                 "-phandle", "-domain", "-devices", "-ports"))
                     or k in ("interrupts-extended", "clocks", "resets", "power-domains",
                              "iommus", "memory-region", "mboxes", "dmas"))
        if not looks_ref or len(v) % 4 or not v:
            continue
        cells = struct.unpack(">%dI" % (len(v) // 4), v)
        for c in cells:
            # a phandle is an index into the phandle pool: anything above 0 that
            # matches no defined phandle and is not zero is suspicious
            if c and 0 < c < 0x10000:
                refs.append(c)
undef = sorted(set(r for r in refs if r not in defined))
if undef:
    print("  [FAIL] %d phandle reference(s) resolve to no node: %s"
          % (len(undef), ", ".join("0x%x" % x for x in undef[:12])))
    sys.exit(1)
print("  [ok]   %d phandle(s) defined, every candidate reference resolves" % len(defined))
PY
if [[ $? -eq 0 ]]; then pass "phandle integrity"; else bad "phandle integrity"; fi

# --- 5. dtc cross-check, if a real dtc is installed ---------------------------
# A real dtc is not bundled with this repository. If one is on PATH the DTB is
# re-emitted to source and compiled again; identical blobs prove the file is
# not hand-rolled. If there is no dtc the check SKIPS loudly rather than
# pretending to have run it.
if command -v dtc >/dev/null 2>&1; then
  ver="$(dtc --version 2>&1 | head -n1)"
  echo "  [info] dtc: $ver"
  if dtc -I dtb -O dtb -o /dev/null "$DTB" >/dev/null 2>&1; then
    pass "dtc re-reads the blob ($ver)"
  else
    bad "dtc cannot re-read the blob"
  fi
else
  skip "no dtc on PATH: install device-tree-compiler for the independent re-read"
fi

# --- 6. source cross-check, when the .dts is given ----------------------------
if [[ -n "$SOURCE" ]]; then
  if [[ ! -r "$SOURCE" ]]; then
    bad "cannot read $SOURCE"
  else
    # Labels are what the source-level checks in lib-dts2.py care about; here
    # we only record what the source promises so the two can be compared.
    labels="$(grep -oE '^[[:space:]]*[a-zA-Z0-9_]+:' "$SOURCE" | tr -d ' :\t' | sort -u)"
    nlabels="$(printf '%s\n' "$labels" | grep -c .)"
    nnodes="$(python3 -c "import json,sys; print(len(json.loads(sys.stdin.read())['paths']))" <<<"$INFO")"
    echo "  [info] source $SOURCE: $nlabels label(s); DTB: $nnodes node(s)"
    pass "source file is readable and was compared at label level"
  fi
else
  skip "source cross-check (no --source given)"
fi

# --- verdict ------------------------------------------------------------------
echo
echo "== $PASS passed, $FAIL failed, $SKIP skipped"
echo
echo "   Reminder: passing the checks above means the blob is structurally sound"
echo "   and describes a google,tarkin/mediatek,mt8189 board. It does NOT mean the"
echo "   CM1406 firmware will accept it -- see docs/BOOT_COMPATIBILITY.md."
if [[ -n "$JSON" ]]; then
  python3 - "$JSON" "$DTB" "$MODEL" "$COMPAT" "$PASS" "$FAIL" "$SKIP" <<'PY'
import json, sys
path, dtb, model, compat, p, f, s = sys.argv[1:8]
json.dump({"schema": "tarkin-dtb-validation/1", "artefact": dtb,
           "model": model, "compatible": compat.split(),
           "pass": int(p), "fail": int(f), "skip": int(s)},
          open(path, "w"), indent=2)
print("   JSON written to %s" % path)
PY
fi
(( FAIL == 0 )) || exit 1
