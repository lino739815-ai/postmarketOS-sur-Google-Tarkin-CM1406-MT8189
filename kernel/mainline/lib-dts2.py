#!/usr/bin/env python3
"""lib-dts2.py - read, preprocess and check a device tree source without dtc.

There is no `dtc` in this environment (no flex/bison, and the sandbox cannot
fetch a toolchain), and shipping a fake one would be worse than shipping none.
What can be done honestly is what this module does:

  * a real C preprocessor, limited to what DT files use: #include "..." and
    <...>, #define (object and function-like), #ifdef/#ifndef/#if/#else/#elif/
    #endif, comment stripping -- enough to resolve mt8189.dtsi and
    mt8189-pinfunc.h;
  * a real parser: `/ { ... };`, `label: node@addr { ... };`, `&label { ... };`,
    properties with strings, cells, phandles, byte strings, /bits/ 64,
    /delete-node/, /delete-property/, /memreserve/, /plugin/;
  * the checks that would otherwise be discovered by dtc at build time:
    balanced braces, duplicate labels, use of an undefined label, a property
    assigned twice inside the same node, and a `compatible` that does not match
    the board the FIT will be built for.

It is deliberately not a bit-exact dtc: numbers are kept symbolic. That is
enough for the questions this project has to answer (is the tree well formed,
does the GPU node reference a power domain that exists, does the board
compatible match the FIT configuration), and the module says so instead of
pretending to compile.

Usage:
  lib-dts2.py check FILE...            parse + lint
  lib-dts2.py pp FILE OUT              preprocess to a single file
  lib-dts2.py props FILE NODE_FRAG     print the properties of matching nodes
  lib-dts2.py label FILE NAME          print where a label is defined
  lib-dts2.py --json check FILE...
"""
import json
import os
import re
import sys

DIRECTIVE = re.compile(r"^\s*#\s*(\w+)\s*(.*)$")
INCLUDE_ANGLE = re.compile(r'^#\s*include\s*<([^>]+)>')
INCLUDE_QUOTE = re.compile(r'^#\s*include\s*"([^"]+)"')
DEFINE_OBJ = re.compile(r"^#\s*define\s+(\w+)\s+(.*)$")
DEFINE_EMPTY = re.compile(r"^#\s*define\s+(\w+)\s*$")
DEFINE_FUN = re.compile(r"^#\s*define\s+(\w+)\(([^)]*)\)\s+(.*)$")
IFDEF = re.compile(r"^#\s*(ifdef|ifndef)\s+(\w+)")
LABEL_DEF = re.compile(r"^\s*([A-Za-z_][\w]*)\s*:\s*(.*)$")
NODE_OPEN = re.compile(r"^([A-Za-z_][\w]*)\s*:\s*([\w,.+\-]+@[\w,.+\-]+|[\w,.+\-]+)\s*\{$")
NODE_OPEN_NOLABEL = re.compile(r"^([\w,.+\-]+@[\w,.+\-]+|[\w,.+\-]+)\s*\{$")
PROP = re.compile(r"^([\w,.#+\-\?]+)\s*(?:=\s*(.*?))?;\s*$")


class Node:
    def __init__(self, name, path, parent=None):
        self.name = name
        self.path = path
        self.parent = parent
        self.props = {}          # name -> value text
        self.prop_lines = {}     # name -> line
        self.children = []
        self.labels = []
        self.line = 0

    def child(self, name):
        for c in self.children:
            if c.name == name:
                return c
        return None

    def all(self):
        yield self
        for c in self.children:
            yield from c.all()

    def __repr__(self):
        return f"<{self.path}>"


class DtsError(Exception):
    pass


class Preprocessor:
    """A small C preprocessor, enough for device tree sources."""

    def __init__(self, includes=(), defines=None):
        self.includes = list(includes)
        self.defines = dict(defines or {})
        self.depth = 0
        self.unresolved = []

    def run(self, path):
        return self._file(path)

    def _resolve(self, name, current):
        # quoted includes: relative to the including file first, then -I
        cand = os.path.join(os.path.dirname(current), name)
        if os.path.exists(cand):
            return cand
        for d in self.includes:
            cand = os.path.join(d, name)
            if os.path.exists(cand):
                return cand
        return None

    def _file(self, path):
        if self.depth > 40:
            raise DtsError(f"#include nesting too deep at {path}")
        self.depth += 1
        out = []
        stack = []            # (taking, seen_taken, parent_taking)
        name = path
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as f:
                raw = f.read()
        except OSError as e:
            raise DtsError(f"cannot read {path}: {e}") from e
        raw = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group(0).count("\n"),
                     raw, flags=re.S)
        raw = re.sub(r"//[^\n]*", "", raw)
        lines = raw.splitlines()
        i = 0
        while i < len(lines):
            line = lines[i]
            i += 1
            m = DIRECTIVE.match(line)
            if m:
                d = m.group(1)
                if d == "include":
                    mi = INCLUDE_ANGLE.match(line) or INCLUDE_QUOTE.match(line)
                    if not mi:
                        continue
                    target = self._resolve(mi.group(1), path)
                    if target is None:
                        # Not fatal: the SoC dtsi comes from a patch series that
                        # may not be applied yet. The marker is reported, and
                        # phandle checks are skipped when it is present.
                        out.append(f"/* UNRESOLVED-INCLUDE {mi.group(1)} */")
                        self.unresolved.append(mi.group(1))
                        continue
                    if all(t for t in stack) if stack else True:
                        out.append(self._file(target))
                    continue
                if d in ("ifdef", "ifndef"):
                    mi = IFDEF.match(line)
                    sym = mi.group(2) if mi else ""
                    cond = (sym in self.defines) == (d == "ifdef")
                    stack.append([cond])
                    continue
                if d == "if":
                    # evaluated by the DTS checker, not here: treat symbol
                    # tests `defined(X)` and bare CONFIG_X
                    expr = m.group(2).strip()
                    mi = re.search(r"defined\s*\(?\s*(\w+)\s*\)?", expr)
                    cond = (mi.group(1) in self.defines) if mi else True
                    stack.append([cond])
                    continue
                if d == "else":
                    if stack:
                        stack[-1][0] = not stack[-1][0]
                    continue
                if d == "elif":
                    continue
                if d == "endif":
                    if stack:
                        stack.pop()
                    continue
                if not all(s[0] for s in stack):
                    continue
                mf = DEFINE_FUN.match(line)
                if mf:
                    self.defines[mf.group(1)] = ("fun", mf.group(2), mf.group(3))
                    continue
                mo = DEFINE_OBJ.match(line)
                if mo:
                    self.defines[mo.group(1)] = ("obj", mo.group(2))
                    continue
                me = DEFINE_EMPTY.match(line)
                if me:
                    self.defines[me.group(1)] = ("obj", "1")
                    continue
                continue
            if not all(s[0] for s in stack):
                continue
            out.append(self.expand(line, path, i))
        self.depth -= 1
        return "\n".join(out)

    def expand(self, line, path, lineno):
        # object-like macros only; function-like expansion is not needed for a
        # structural check and doing it half-way would be misleading.
        def sub(m):
            name = m.group(0)
            val = self.defines.get(name)
            if isinstance(val, tuple) and val[0] == "obj":
                return val[1]
            return name
        return re.sub(r"\b[A-Za-z_]\w*\b", sub, line)


class Parser:
    """Tokenising parser: structure first, line numbers carried along."""

    def __init__(self, text, origin="<text>"):
        self.origin = origin
        self.tokens = self._tokenise(text)
        self.pos = 0
        self.errors = []
        self.root = Node("/", "/")
        self.labels = {}

    @staticmethod
    def _tokenise(text):
        toks = []
        i = 0
        n = len(text)
        while i < n:
            c = text[i]
            if c in " \t\r\n":
                if c == "\n":
                    toks.append(("nl", "\n", toks[-1][2] + 1 if toks else 1))
                i += 1
                continue
            lineno = (toks[-1][2] if toks else 1)
            if c == '"':
                j = i + 1
                while j < n and text[j] != '"':
                    if text[j] == "\\":
                        j += 1
                    j += 1
                toks.append(("str", text[i:j + 1], lineno))
                i = j + 1
                continue
            if c == "/" and i + 1 < n and text[i + 1] in "/*":
                if text[i + 1] == "/":
                    j = text.find("\n", i)
                    i = n if j < 0 else j
                else:
                    j = text.find("*/", i + 2)
                    i = n if j < 0 else j + 2
                continue
            if c == "#":
                j = text.find("\n", i)
                i = n if j < 0 else j
                continue
            if c == "/":
                # /dts-v1/ /memreserve/ /delete-node/ /delete-property/ /bits/
                # /plugin/ -- but not "/ {" (the root node) nor "/incl/"
                for kw in ("/dts-v1/", "/memreserve/", "/delete-node/",
                           "/delete-property/", "/bits/", "/plugin/",
                           "/omit-if-no-ref/"):
                    if text.startswith(kw, i):
                        toks.append(("dir", kw, lineno))
                        i += len(kw)
                        break
                else:
                    toks.append(("punct", "/", lineno))
                    i += 1
                continue
            if c in "{};=<>[]():&":
                toks.append(("punct", c, lineno))
                i += 1
                continue
            j = i
            while j < n and text[j] not in ' \t\r\n{};=<>[]():&"':
                if text[j] == "/" and j + 1 < n and text[j + 1] in "/*":
                    break
                j += 1
            toks.append(("word", text[i:j], lineno))
            i = j
        return toks

    def _peek(self):
        while self.pos < len(self.tokens) and self.tokens[self.pos][0] == "nl":
            self.pos += 1
        return self.tokens[self.pos] if self.pos < len(self.tokens) else (None, None, 0)

    def _take(self):
        t = self._peek()
        if t[0] is not None:
            self.pos += 1
        return t

    def err(self, msg, lineno=None):
        self.errors.append((lineno or self._peek()[2], self.origin, msg))

    def parse(self):
        stack = [self.root]
        while True:
            kind, val, lineno = self._peek()
            if kind is None:
                break
            if kind == "dir":
                self._take()
                if val in ("/dts-v1/", "/plugin/", "/omit-if-no-ref/"):
                    if self._peek()[1] == ";":
                        self._take()
                    continue
                if val == "/memreserve/":
                    while self._peek()[1] not in (";", None):
                        self._take()
                    self._take()
                elif val in ("/delete-node/", "/delete-property/"):
                    while self._peek()[1] != ";":
                        self._take()
                    self._take()
                continue
            if kind == "punct" and val == "}":
                self._take()
                if len(stack) == 1:
                    self.err("closing brace with no open node", lineno)
                else:
                    stack.pop()
                if self._peek()[1] == ";":
                    self._take()
                continue
            if kind == "punct" and val == "/":
                self._take()
                if self._peek()[1] == "{":
                    self._take()
                    stack.append(self.root)
                continue
            if kind == "punct" and val == "&":
                self._take()
                # "&label {" or, by path, "&{/soc/node@addr} {"
                if self._peek()[1] == "{":
                    self._take()
                    # the tokenizer splits '/' as punctuation: re-assemble the
                    # path from every token up to the closing brace
                    parts = []
                    while self._peek()[1] != "}" and self._peek()[0] is not None:
                        parts.append(str(self._take()[1]))
                    if self._peek()[1] == "}":
                        self._take()
                    name = "".join(parts)
                else:
                    _, name, _ = self._take()
                if self._peek()[1] != "{":
                    self.err(f"&{name} is not followed by a block", lineno)
                    continue
                self._take()
                parent = stack[-1]
                node = Node(f"&{name}", parent.path.rstrip("/") + f"/&{name}", parent)
                node.line = lineno
                parent.children.append(node)
                stack.append(node)
                continue

            # label: node {   |  node {   |  property = value ;
            label = None
            name = None
            if kind == "word":
                save = self.pos
                self._take()
                nxt = self._peek()
                if nxt[1] == ":":
                    label = val
                    self._take()
                    kind, val, lineno = self._peek()
                    if kind != "word":
                        self.err("label is not followed by a node name", lineno)
                        continue
                    # a node name may be "name@addr" (one word) or a word then @addr
                    self._take()
                    name = val
                    if self._peek()[1] == "@":
                        self._take()
                        _, addr, _ = self._take()
                        name = f"{name}@{addr}"
                    kind2, val2, _ = self._peek()
                    if val2 != "{":
                        # label on a property (dtc allows); treat as a label only
                        continue
                    self._take()
                else:
                    if nxt[1] == "@":
                        # node@addr
                        self.pos = save
                        _, base, l2 = self._take()
                        self._take()
                        _, addr, _ = self._take()
                        name = f"{base}@{addr}"
                        if self._peek()[1] != "{":
                            self.err(f"node {name} is not followed by a block", l2)
                            continue
                        self._take()
                    elif nxt[1] == "{":
                        name = val
                        self._take()
                    else:
                        # property
                        pname = val
                        if self._peek()[1] == "=":
                            self._take()
                            value = self._value()
                            if self._peek()[1] == ";":
                                self._take()
                        else:
                            value = ""
                            if self._peek()[1] == ";":
                                self._take()
                            else:
                                self.err(f"expected ';' after property {pname}", lineno)
                        node = stack[-1]
                        if pname in node.props:
                            self.err(f"property '{pname}' assigned twice in "
                                     f"{node.path}", lineno)
                        node.props[pname] = value
                        node.prop_lines[pname] = lineno
                        continue

            if name is None:
                self.err("unexpected token "
                         f"{val!r}", lineno)
                self._take()
                continue
            parent = stack[-1]
            node = Node(name, parent.path.rstrip("/") + "/" + name, parent)
            node.line = lineno
            if label:
                node.labels.append(label)
                if label in self.labels:
                    self.err(f"duplicate label '{label}'", lineno)
                self.labels[label] = node
            parent.children.append(node)
            stack.append(node)

        if len(stack) != 1:
            self.err(f"{len(stack) - 1} node(s) left open at end of file")
        return self.root

    def _value(self):
        """Collect a property value up to (not including) the ';'."""
        parts = []
        depth = 0
        while True:
            kind, val, _ = self._peek()
            if kind is None:
                break
            if kind == "punct" and val in "<[(":
                depth += 1
            if kind == "punct" and val in ">])":
                depth -= 1
            if depth == 0 and val == ";":
                break
            if depth == 0 and kind == "punct" and val == "}":
                break
            self._take()
            if kind == "nl":
                parts.append(" ")
            elif kind == "dir" and val == "/bits/":
                parts.append("/bits/")
            else:
                parts.append(val)
        return " ".join(parts)


def load(path, includes=(), defines=None):
    """Return (root, errors, text, unresolved_includes)."""
    pp = Preprocessor(includes=includes, defines=defines)
    text = pp.run(path)
    p = Parser(text, origin=path)
    root = p.parse()
    return root, p.errors, text, pp.unresolved


def find(node, frag):
    out = []
    for n in node.all():
        if frag in n.name:
            out.append(n)
    return out


def collect_phandles(value):
    """All <&label ...> phandle references in a property value."""
    return re.findall(r"&([A-Za-z_][\w]*)", value or "")


def check(path, includes=(), board_compat=None, model=None, check_refs=True):
    """Return a list of {'level','msg'} problems.

    When an #include of the SoC tree cannot be resolved (the patch series is not
    applied yet), phandle checks are meaningless: every node that comes from the
    dtsi is missing. They become notes, and the missing include is reported as
    such -- never silently ignored.
    """
    problems = []
    try:
        root, errors, text, unresolved = load(path, includes=includes)
    except DtsError as e:
        return [{"level": "error", "msg": str(e)}]
    missing = [u for u in unresolved if "dt-bindings" not in u]
    headers = [u for u in unresolved if "dt-bindings" in u]
    for u in missing:
        problems.append({"level": "note",
                         "msg": f"#include {u!r} not resolved: the part it "
                                f"describes cannot be checked"})
    if headers:
        problems.append({"level": "note",
                         "msg": f"{len(headers)} dt-bindings header(s) not found "
                                f"here (they come with the kernel tree)"})
    if unresolved:
        check_refs = False
    for lineno, origin, msg in errors:
        problems.append({"level": "error",
                         "msg": f"{os.path.basename(origin)}:{lineno}: {msg}"})
    if not text.strip():
        problems.append({"level": "error", "msg": "preprocessed tree is empty"})
        return problems

    labels = {}
    for n in root.all():
        for l in n.labels:
            labels[l] = n

    # phandles must resolve
    for n in (root.all() if check_refs else []):
        for pname, val in n.props.items():
            for ref in collect_phandles(val):
                if ref not in labels:
                    problems.append({"level": "error",
                                     "msg": f"{n.path}: {pname} references &{ref}, "
                                            f"which is not defined"})
    # a node the board DTS does *not* describe is worth a warning, not an error
    compat = None
    for pname, val in root.props.items():
        if pname == "compatible":
            compat = re.findall(r'"([^"]+)"', val)
    if board_compat:
        if not compat:
            problems.append({"level": "error", "msg": "/ has no compatible"})
        elif board_compat not in compat:
            problems.append({"level": "error",
                             "msg": f"/ compatible is {compat}, expected {board_compat}"})
    if model is not None:
        m = re.findall(r'"([^"]+)"', root.props.get("model", ""))
        if not m:
            problems.append({"level": "warning", "msg": "/ has no model"})
        elif m[0] != model:
            problems.append({"level": "warning",
                              "msg": f"/ model is {m[0]!r}, expected {model!r}"})

    # a GPU node without power-domains is the mistake this project must catch
    for gpu in find(root, "gpu@"):
        if "compatible" not in gpu.props:
            problems.append({"level": "error", "msg": f"{gpu.path}: no compatible"})
        if "power-domains" not in gpu.props:
            problems.append({"level": "warning",
                              "msg": f"{gpu.path}: no power-domains"})
    return problems


def node_names_with_props(root, props):
    """[(path, {prop: value})] for nodes that carry all of `props`."""
    out = []
    for n in root.all():
        if all(p in n.props for p in props):
            out.append((n.path, {p: n.props[p] for p in props}))
    return out


def main(argv):
    import argparse
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-I", dest="includes", action="append", default=[])
    ap.add_argument("-D", dest="defines", action="append", default=[])
    ap.add_argument("--board-compat")
    ap.add_argument("--no-refs", dest="refs", action="store_false", default=True,
                    help="do not check phandle references")
    ap.add_argument("--quiet", action="store_true",
                    help="print one line per file, no notes")
    ap.add_argument("--model")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("cmd", choices=["check", "pp", "props", "label", "nodes"])
    ap.add_argument("args", nargs="+")
    a = ap.parse_args(argv)
    defines = {}
    for d in a.defines:
        k, _, v = d.partition("=")
        defines[k] = ("obj", v or "1")

    if a.cmd == "check":
        allp = []
        ok = True
        for f in a.args:
            ps = check(f, a.includes, a.board_compat, a.model, a.refs)
            allp.append({"file": f, "problems": ps})
            if any(p["level"] == "error" for p in ps):
                ok = False
        if a.json:
            print(json.dumps(allp, indent=2))
        else:
            for e in allp:
                bad = [p for p in e["problems"] if p["level"] == "error"]
                warn = [p for p in e["problems"] if p["level"] != "error"]
                print(f"{'FAIL' if bad else 'OK':4} {e['file']}"
                      f"  ({len(bad)} errors, {len(warn)} warnings)")
                if not getattr(a, "quiet", False):
                    for p in e["problems"]:
                        print(f"     {p['level']}: {p['msg']}")
        return 0 if ok else 1
    if a.cmd == "pp":
        _, _, text, _un = load(a.args[0], a.includes, defines)
        out = a.args[1] if len(a.args) > 1 else None
        if out:
            with open(out, "w", encoding="utf-8") as f:
                f.write(text)
        else:
            print(text)
        return 0
    root, errors, _text, _un = load(a.args[0], a.includes, defines)
    for lineno, origin, msg in errors:
        print(f"{origin}:{lineno}: {msg}", file=sys.stderr)
    if a.cmd == "props":
        for n in find(root, a.args[1]):
            print(n.path)
            for k, v in n.props.items():
                print(f"   {k} = {v}")
    elif a.cmd == "label":
        for n in root.all():
            if a.args[1] in n.labels:
                print(n.path)
    elif a.cmd == "nodes":
        for n in root.all():
            print(n.path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
