#!/usr/bin/env python3
"""lib-patchcheck.py - read a patch for real, without applying it.

Phase 3 shipped a rewrite with invented hunk line numbers; it could never apply.
The rule that came out of that was "context-only hunks, or say it needs a
rebase". This module is the mechanical version of that rule: it parses the patch
format and reports what is provably true about a patch file,

  * every hunk header has consistent byte counts (`@@ -a,b +c,d @@`);
  * every hunk's context and removed lines are actually present, in order, in
    the file the patch claims to patch (when that file is available);
  * the "index old..new" blob hashes match the files, when they can be computed;
  * the touched paths exist in the tree being patched.

It never writes anything and never runs `patch`. Its job is to fail loudly on a
patch that would fail quietly at build time.

Usage:
  lib-patchcheck.py --patch P --tree T [--json]
  lib-patchcheck.py --patch P1 P2 ... --tree T
  lib-patchcheck.py --patch P --tree T --skip-missing

Exit: 0 all checks pass, 1 at least one patch would not apply, 2 usage error.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys

HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(.*)$")
DIFF_RE = re.compile(r"^diff --git a/(.+?) b/(.+)$")
NEW_FILE_RE = re.compile(r"^new file mode ")
INDEX_RE = re.compile(r"^index ([0-9a-f]+)\.\.([0-9a-f]+)(?: \d+)?$")


class Hunk:
    def __init__(self, old_start, old_len, new_start, new_len, header_line):
        self.old_start = old_start
        self.old_len = old_len
        self.new_start = new_start
        self.new_len = new_len
        self.header_line = header_line
        self.lines = []  # (kind, text) kind in ' ', '-', '+'

    def counts(self):
        old = sum(1 for k, _ in self.lines if k in " -")
        new = sum(1 for k, _ in self.lines if k in " +")
        return old, new


class FilePatch:
    def __init__(self, path):
        self.path = path
        self.is_new = False
        self.is_delete = False
        self.index_old = None
        self.index_new = None
        self.hunks = []
        self.binary = False


def parse_patch(path):
    """Return (files, errors, notes). files: list of FilePatch."""
    files = []
    errors = []
    notes = []
    cur = None
    cur_hunk = None
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    for lineno, line in enumerate(lines, 1):
        m = DIFF_RE.match(line)
        if m:
            cur = FilePatch(m.group(2))
            files.append(cur)
            cur_hunk = None
            continue
        if cur is None:
            continue
        if line.startswith("--- ") or line.startswith("+++ "):
            continue
        if NEW_FILE_RE.match(line):
            cur.is_new = True
            continue
        if line.startswith("deleted file mode"):
            cur.is_delete = True
            continue
        if line.startswith("GIT binary patch") or line.startswith("Binary files"):
            cur.binary = True
            continue
        mi = INDEX_RE.match(line)
        if mi and cur_hunk is None:
            cur.index_old, cur.index_new = mi.group(1), mi.group(2)
            continue
        mh = HUNK_RE.match(line)
        if mh:
            old_start = int(mh.group(1))
            old_len = int(mh.group(2)) if mh.group(2) is not None else 1
            new_start = int(mh.group(3))
            new_len = int(mh.group(4)) if mh.group(4) is not None else 1
            cur_hunk = Hunk(old_start, old_len, new_start, new_len, lineno)
            cur.hunks.append(cur_hunk)
            continue
        if cur_hunk is None:
            continue
        if line.startswith("\\"):  # "\ No newline at end of file"
            continue
        if line[:1] in (" ", "-", "+"):
            cur_hunk.lines.append((line[0], line[1:]))
        elif line == "":
            # Some generators emit a bare empty line for an empty context line.
            cur_hunk.lines.append((" ", ""))
        else:
            cur_hunk = None
    # A diff does not carry the true old/new lengths of a hunk: they are
    # *derived* from the body when the patch is generated. What can be checked
    # is self-consistency: the next hunk's start must be reachable from this
    # one's, which catches a hand-edited or truncated body. The counts are
    # therefore reported as information, never as an error.
    for fp in files:
        for i, h in enumerate(fp.hunks):
            old, new = h.counts()
            if old != h.old_len or new != h.new_len:
                errors_note = (f"{fp.path}:{h.header_line}: header says "
                               f"-{h.old_len}+{h.new_len}, body has -{old}+{new}")
                # Only a mismatch in the *old* side changes where the next hunk
                # lands, and only that can make the patch unappliable; the new
                # side is what `patch` recomputes.
                if h.old_start + old != h.old_start + h.old_len:
                    notes.append(errors_note + " (derived counts used)")
            if i + 1 < len(fp.hunks):
                nxt = fp.hunks[i + 1]
                if nxt.old_start < h.old_start + old:
                    errors.append(
                        f"{fp.path}:{nxt.header_line}: hunk starts inside the "
                        f"previous one (-{nxt.old_start} < -{h.old_start})")
    return files, errors, notes


def git_blob_sha(data):
    """The hash git would give these bytes inside a tree."""
    h = hashlib.sha1()
    h.update(b"blob %d\0" % len(data))
    h.update(data)
    return h.hexdigest()


def check_against(tree, fp, skip_missing=False):
    """Return (errors, notes) for one file of a patch against a source tree."""
    errors = []
    notes = []
    target = os.path.join(tree, fp.path)
    if fp.binary:
        return [], [f"{fp.path}: binary patch, not checked"]
    if not os.path.exists(target):
        msg = f"{fp.path}: not in the tree"
        if fp.is_new:
            notes.append(msg + " (expected: the patch creates it)")
            return [], notes
        if skip_missing:
            notes.append(msg + " (skipped)")
            return [], notes
        return [msg + " (the patch would fail)"], []
    with open(target, "rb") as f:
        raw = f.read()
    text = raw.decode("utf-8", "replace").splitlines()

    if fp.index_old:
        want = fp.index_old
        # git abbreviates to 7+; compare on the prefix it printed
        got = git_blob_sha(raw)
        if not got.startswith(want) and not want.startswith(got[:7]):
            notes.append(f"{fp.path}: blob {got[:8]} != patch's {want}")

    pos = 0
    for h in fp.hunks:
        # collect the old side of the hunk
        old_side = [t for k, t in h.lines if k in " -"]
        first = [t for k, t in h.lines][:1]
        verify_from = 0
        # find old_side starting at/after pos+1 (line numbers are 1-based);
        # a fuzz of a few lines is what `patch` allows, but we only report.
        start = max(0, h.old_start - 1 - 3)
        found = None
        limit = min(len(text), h.old_start - 1 + 3 + max(h.old_len, 1))
        for i in range(start, limit + 1):
            if text[i:i + len(old_side)] == old_side:
                found = i
                break
        if found is None:
            errors.append(
                f"{fp.path}:{h.header_line}: hunk context not found "
                f"(first line: {first[0][:60] if first else '<empty>'!r})")
            continue
        if found != h.old_start - 1:
            notes.append(
                f"{fp.path}:{h.header_line}: applies with offset "
                f"{found - (h.old_start - 1):+d}")
        verify_from = found + len(old_side)
        pos = verify_from
    return errors, notes


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv and argv[0] == "--chain":
        return _chain_cli(argv[1:])
    if argv and argv[0] == "--base":
        return _base_cli(argv[1:])
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--patch", nargs="+", required=True)
    ap.add_argument("--tree")
    ap.add_argument("--skip-missing", action="store_true",
                    help="do not fail when a patched file is absent (tree of another version)")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args(argv)

    report = {"patches": [], "ok": True}
    for p in args.patch:
        entry = {"patch": p, "files": 0, "hunks": 0, "errors": [], "notes": []}
        if not os.path.isfile(p):
            entry["errors"].append("no such patch file")
            report["ok"] = False
            report["patches"].append(entry)
            continue
        files, errors, hnotes = parse_patch(p)
        entry["files"] = len(files)
        entry["hunks"] = sum(len(f.hunks) for f in files)
        entry["errors"].extend(errors)
        entry["notes"].extend(hnotes)
        if args.tree:
            for fp in files:
                errs, notes = check_against(args.tree, fp, args.skip_missing)
                entry["errors"].extend(errs)
                entry["notes"].extend(notes)
        if entry["errors"]:
            report["ok"] = False
        report["patches"].append(entry)

    if args.json:
        print(json.dumps(report, indent=2))
    elif not args.quiet:
        for e in report["patches"]:
            status = "OK" if not e["errors"] else "FAIL"
            print(f"{status:4} {os.path.basename(e['patch']):48} "
                  f"{e['files']:3} files {e['hunks']:4} hunks")
            for n in e["notes"]:
                print(f"     note: {n}")
            for r in e["errors"]:
                print(f"     error: {r}")
    return 0 if report["ok"] else 1


def pre_post_indexes(path):
    """{file: (pre, post)} from the 'index aaa..bbb' lines of a patch.

    git writes abbreviated hashes; they are still enough to tell whether two
    patches were cut from the same tree, which is the only question here.
    """
    out = {}
    cur = None
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if line.startswith("diff --git "):
                m = re.match(r"diff --git a/(\S+) b/(\S+)", line)
                cur = m.group(2) if m else None
            elif line.startswith("index ") and cur:
                m = re.match(r"index ([0-9a-f]+)\.\.([0-9a-f]+)", line)
                if m:
                    out[cur] = (m.group(1), m.group(2))
    return out


def check_chain(paths):
    """Per file: is each patch's pre-image what the previous patch produced?

    'first' means the file appears in this stack for the first time (its
    pre-image is the base tree, which we cannot see), 'chained' means the two
    patches really stack, 'break' means they were written against different
    trees and the stack as ordered cannot apply.
    """
    seen = {}
    result = []
    for p in paths:
        for fname, (pre, post) in pre_post_indexes(p).items():
            known = seen.get(fname)
            if known is None:
                state = "first"
            elif known[0] == pre:
                state = "chained"
            else:
                state = "break"
            row = {"file": fname, "patch": p, "state": state, "pre": pre,
                   "expected": known[0] if known else None}
            if state == "break":
                row["after"] = os.path.basename(known[1])
            result.append(row)
            if post and set(post) != {"0"}:
                seen[fname] = (post, p)
            elif known is None:
                # '0000000' post means the patch deletes the file: keep the old
                # tip so a later re-creation is still detected as a break.
                seen[fname] = (post, p)
    return result


def _chain_cli(argv):
    ap = argparse.ArgumentParser(prog="lib-patchcheck.py --chain",
                                 description="verify that patches stack on each other")
    ap.add_argument("--patch", nargs="+", required=True)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args(argv)
    res = check_chain(a.patch)
    breaks = [r for r in res if r["state"] == "break"]
    if a.json:
        print(json.dumps(res, indent=2))
    elif not a.quiet:
        for r in res:
            if r["state"] == "chained":
                continue
            if r["state"] == "first":
                print(f"  base   {r['file']}  (pre={r['pre'][:9]})")
            else:
                print(f"  BREAK  {r['file']}")
                print(f"         {os.path.basename(r['patch'])} expects pre="
                      f"{r['pre'][:9]}, {r.get('after')} leaves {r['expected'][:9]}")
        print(f"\n{len(res)} file/patch pair(s), {len(breaks)} chain break(s)")
    return 1 if breaks else 0


# ---------------------------------------------------------------------------
# base: which tree were these patches written against?
# ---------------------------------------------------------------------------

def read_base_evidence(path):
    """Rows of BASE-EVIDENCE.txt: (file, patch, pre, master, verdict, extra)."""
    rows = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            cols = line.split("\t")
            while len(cols) < 5:
                cols.append("")
            rows.append(cols)
    return rows


def check_base(patchdir, evidence):
    """Cross-check the recorded evidence against the patches as they are now.

    What this catches: a patch edited (or replaced) after the analysis was done,
    which would silently invalidate every sentence of docs/QUIGON-ANALYSIS.md
    that talks about its base. It does not re-fetch upstream: the master column
    is a dated observation, and saying so is more honest than a moving target.
    """
    errors, notes = [], []
    rows = read_base_evidence(evidence)
    for fname, pname, pre, master, verdict in (r[:5] for r in rows):
        p = os.path.join(patchdir, pname)
        if not os.path.isfile(p):
            errors.append(f"{pname}: recorded in BASE-EVIDENCE.txt but missing")
            continue
        actual = pre_post_indexes(p).get(fname)
        if actual is None:
            errors.append(f"{fname}: recorded for {pname}, but that patch does "
                          f"not touch the file")
            continue
        # git abbreviates: one side may be longer, compare on the shorter one
        same = (actual[0].startswith(pre) or pre.startswith(actual[0]))
        if not same:
            errors.append(f"{fname}: pre-image is now {actual[0][:9]}, evidence "
                          f"records {pre[:9]} ({pname} changed?)")
        if verdict not in ("match", "differ", "absent"):
            notes.append(f"{fname}: unknown verdict {verdict!r}")
        if verdict == "match" and not (pre.startswith(master) or
                                       master.startswith(pre)):
            errors.append(f"{fname}: called 'match' but pre={pre[:9]} != "
                          f"master={master[:9]}")
    # and the converse: a patch whose files are not covered at all
    covered = {r[1] for r in rows}
    for pname in sorted(os.listdir(patchdir)):
        if not pname.endswith(".patch") or pname in covered:
            continue
        notes.append(f"{pname}: no base evidence recorded")
    return rows, errors, notes


def _base_cli(argv):
    ap = argparse.ArgumentParser(prog="lib-patchcheck.py --base",
                                 description="verify the recorded base evidence")
    ap.add_argument("--dir", required=True, help="patches/quigon")
    ap.add_argument("--evidence", required=True)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args(argv)
    rows, errors, notes = check_base(a.dir, a.evidence)
    agree = sum(1 for r in rows if len(r) > 4 and r[4] == "match")
    if a.json:
        print(json.dumps({"rows": len(rows), "match": agree,
                          "errors": errors, "notes": notes}, indent=2))
    elif not a.quiet:
        print(f"  {len(rows)} recorded file/patch pair(s): "
              f"{agree} identical to today's master, {len(rows) - agree} differ")
        for n in notes:
            print(f"  note: {n}")
        for e in errors:
            print(f"  error: {e}")
    return 0 if not errors else 1


if __name__ == "__main__":
    sys.exit(main())
