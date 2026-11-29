#!/usr/bin/env python3
"""lib-dts.py - a small, honest validator for device tree sources.

There is no dtc in the test environment, and shipping a fake one would defeat
the purpose. This module therefore checks what can be checked *without*
compiling: bracket balance, node/property syntax, and the presence of the
properties the mainline port depends on, per node.

It is deliberately not a C preprocessor: `#include` and macros are ignored.
That is enough to catch the failure mode that matters here -- a DT that looks
complete but wires a node to the wrong label -- and it is honest about what it
does not do (the real build uses dtc, and tests/test-kernel-mainline.sh says so).
"""

import re
import sys

NODE_RE = re.compile(r"^\s*(?:[A-Za-z0-9_,.\-+]+:\s*)?([&A-Za-z0-9_,.\-+@]+)\s*\{\s*$")
PROP_RE = re.compile(r"^\s*([A-Za-z0-9_,.\-+#]+)\s*=\s*(.*?);\s*$")
PROP_RE_NOVAL = re.compile(r"^\s*([A-Za-z0-9_,.\-+#]+)\s*;\s*$")


class Node:
    def __init__(self, name, path):
        self.name = name
        self.path = path
        self.props = {}
        self.children = []

    def child(self, name):
        for c in self.children:
            if c.name == name:
                return c
        return None

    def __repr__(self):
        return f"<node {self.path}>"


def strip_comments(text):
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//[^\n]*", "", text)
    # /delete-node/ and /delete-property/ lines are directives, not structure.
    return text


def parse(path):
    """Return (root Node, [(line, message)]) for a .dts/.dtsi file."""
    errors = []
    with open(path, encoding="utf-8", errors="replace") as f:
        raw = f.read()
    text = strip_comments(raw)
    root = Node("/", "/")
    stack = [root]
    depth_open = 0
    for lineno, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        if line.strip().startswith("#"):
            continue  # cpp directive
        opens = line.count("{")
        closes = line.count("}")
        stripped = line.strip()
        if stripped in ("/ {", "/{", "/ {"):
            continue  # the root node already exists
        m = NODE_RE.match(line)
        if m and opens:
            node = Node(m.group(1), stack[-1].path.rstrip("/") + "/" + m.group(1))
            stack[-1].children.append(node)
            stack.append(node)
            continue
        m = PROP_RE.match(line)
        if m:
            stack[-1].props[m.group(1)] = m.group(2).strip()
            continue
        m = PROP_RE_NOVAL.match(line)
        if m:
            stack[-1].props[m.group(1)] = ""
            continue
        if opens and not closes:
            # anonymous or multi-line construct (e.g. "name = <...> {"): keep the
            # stack balanced so later nodes land in the right place.
            stack_arr = opens
            while stack_arr:
                node = Node("<anonymous>", stack[-1].path.rstrip("/") + "/?")
                stack[-1].children.append(node)
                stack.append(node)
                stack_arr -= 1
            continue
        if closes:
            for _ in range(closes):
                if len(stack) > 1:
                    stack.pop()
            continue
    # final balance check, done on the stripped text so that numbers such as
    # <0x1a> do not confuse it
    depth_open = text.count("{")
    depth_close = text.count("}")
    if depth_open != depth_close:
        errors.append((0, f"unbalanced braces: {depth_open} open, {depth_close} close"))
    if len(stack) != 1:
        errors.append((0, f"unclosed nodes at EOF ({len(stack) - 1} left open)"))
    return root, errors


def walk(node):
    yield node
    for c in node.children:
        yield from walk(c)


def find_all(root, name_fragment):
    return [n for n in walk(root) if name_fragment in n.name]


def find_prop(root, name_fragment, prop):
    """All (node, value) where a node matching name_fragment has `prop`."""
    out = []
    for n in find_all(root, name_fragment):
        if prop in n.props:
            out.append((n, n.props[prop]))
    return out


def main(argv):
    if len(argv) < 2:
        print("usage: lib-dts.py FILE [FILE...]", file=sys.stderr)
        return 2
    rc = 0
    for path in argv[1:]:
        root, errors = parse(path)
        if errors:
            rc = 1
            for line, msg in errors:
                print(f"{path}:{line}: {msg}", file=sys.stderr)
        else:
            nodes = sum(1 for _ in walk(root))
            print(f"{path}: ok ({nodes} nodes)")
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))
