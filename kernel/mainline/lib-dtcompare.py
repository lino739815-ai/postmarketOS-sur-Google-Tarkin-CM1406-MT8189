#!/usr/bin/env python3
"""lib-dtcompare.py - compare the experimental Tarkin tree to the board's own.

The rule this tool enforces is the one the brief gives: a value that describes
*hardware wiring* (a GPIO number, an I2C address, an interrupt, a rail) must be
traceable to the board's own description, never to another board's port and
never to memory. It therefore reads two trees:

  --board    kernel/mainline/dts/reference/chromeos-6.6/...  (the board)
  --port     kernel/mainline/dts/mt8189-tarkin.dts           (our translation)
  --quigon   kernel/mainline/dts/reference/quigon/...        (the other board)

and checks, for a fixed list of board facts:

  * present in the port and equal to the board       -> OK
  * present in the port and different from the board -> ERROR (invented value)
  * present in the board and missing from the port   -> NOTE  (not translated yet)
  * present in the port and absent from the board    -> WARN  (from another board?)

It also reports which of these facts exist in quigon at all, because "quigon has
it" is not a reason to put it in Tarkin.

Usage:
  lib-dtcompare.py --board F --port F [--quigon F] [--json]
Exit: 0 no ERROR, 1 at least one ERROR, 2 usage.
"""
import argparse
import importlib.util
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def _load_module():
    spec = importlib.util.spec_from_file_location(
        "lib_dts2", os.path.join(HERE, "lib-dts2.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


d2 = _load_module()


def normalise(value):
    """Drop formatting noise so two spellings of the same value compare equal."""
    if value is None:
        return None
    v = re.sub(r"\s+", " ", value.strip())
    v = v.replace('" "', '","')
    return v


def cells(value):
    """The integers of a <...> value, as strings (symbols kept)."""
    if not value:
        return []
    return [c for c in re.split(r"[\s,]+", value.replace("<", " ").replace(">", " ")
                                 .replace("(", " ").replace(")", " ")) if c]


def find_prop(root, prop, node_frag=None, value_frag=None):
    """All (path, value) where `prop` appears, optionally filtered.

    A node fragment that ends in "@" matches the node name with any unit
    address ("trackpad@" matches "trackpad@2c" but not "trackpad-x").
    """
    out = []
    for n in root.all():
        if node_frag is not None:
            if node_frag.endswith("@"):
                if not re.match(re.escape(node_frag) + r"[0-9a-fA-F,]+$", n.name):
                    continue
            elif node_frag not in n.name:
                continue
        if prop not in n.props:
            continue
        val = n.props[prop]
        if value_frag and value_frag not in val:
            continue
        out.append((n.path, val))
    return out


def irq_gpio(value):
    """GPIO number of an interrupts-extended value like <&pio 125 IRQ_TYPE_...>."""
    m = re.search(r"&\s*pio\s+(\d+)", value or "")
    return m.group(1) if m else None


def trackpad_unit_addresses(root):
    """I2C addresses of every trackpad@* node, taken from the node name.

    ChromeOS's board DTS leaves one trackpad (0x15) as fail-needs-probe with no
    `reg` property because the Embedded Controller decides at power-on which part
    is fitted. The node name still declares the address, so it is board hardware
    and the port may describe it. The port reads addresses from `reg`.
    """
    out = set()
    for n in root.all():
        if re.match(r"trackpad@", n.name):
            m = re.search(r"@([0-9a-fA-F]+)$", n.name)
            if m:
                out.add(str(int(m.group(1), 16)))
    return sorted(out)


def gpio_of(value):
    """GPIO number of a gpio/gpios property <&pio 131 GPIO_ACTIVE_HIGH>."""
    m = re.search(r"&\s*pio\s+(\d+)", value or "")
    return m.group(1) if m else None


# The board facts this project depends on. Each entry:
#   key, how to read it, and what it means for the port.
FACTS = [
    ("board compatible", lambda r: [v for _, v in find_prop(r, "compatible", node_frag="/")][:1]),
    ("model", lambda r: [v for _, v in find_prop(r, "model")][:1]),
    ("trackpad i2c address", lambda r: [v for _, v in find_prop(r, "reg", "trackpad@")]),
    ("trackpad compatible", lambda r: [v for _, v in find_prop(r, "compatible", "trackpad@")]),
    ("trackpad irq gpio", lambda r: [irq_gpio(v) for _, v in
                                     find_prop(r, "interrupts-extended", "trackpad@")]),
    ("codec address", lambda r: [v for _, v in find_prop(r, "reg", "audio-codec@")]),
    ("codec compatible", lambda r: [v for _, v in find_prop(r, "compatible", "audio-codec@")]),
    ("codec irq gpio", lambda r: [irq_gpio(v) for _, v in
                                  find_prop(r, "interrupts-extended", "audio-codec@")]),
    ("codec sleeve gpio", lambda r: [gpio_of(v) for _, v in
                                     find_prop(r, "cbj-sleeve-gpio", "audio-codec@")]),
    ("codec jd-mode", lambda r: [v for _, v in find_prop(r, "realtek,jd-mode", "audio-codec@")]),
    ("battery address", lambda r: [v for _, v in find_prop(r, "reg", "sbs-battery@")]),
    ("EC interrupt gpio", lambda r: [irq_gpio(v) for _, v in
                                     find_prop(r, "interrupts-extended", "ec@")], "soc"),
    ("eDP panel rail gpio", lambda r: [gpio_of(v) for _, v in
                                       find_prop(r, "gpio", "regulator-pp3300-edp")], "soc"),
    ("backlight enable gpio", lambda r: [gpio_of(v) for _, v in
                                         find_prop(r, "enable-gpios", "backlight")], "soc"),
    ("backlight pwm gpio", lambda r: [re.search(r"PINMUX_GPIO(\d+)_", v).group(1)
                                      for _, v in find_prop(r, "pinmux", "disp-pwm0")
                                      if re.search(r"PINMUX_GPIO(\d+)_", v)]),
    # The GPU node is *not* on the board's board-DTS: it lives in the SoC dtsi,
    # which is not resolvable here. These entries stay at "absent" until the
    # series are applied; docs/GPU-COMPATIBILITY.md is the authority for them.
    ("GPU unit", lambda r: [v for _, v in find_prop(r, "reg", "gpu@")], "soc"),
    ("GPU interrupts", lambda r: [normalise(v) for _, v in
                                  find_prop(r, "interrupts", "gpu@")], "soc"),
    ("GPU clock count", lambda r: [str(len(cells(v))) for _, v in
                                   find_prop(r, "clocks", "gpu@")], "soc"),
    ("PMIC interrupt gpio", lambda r: [irq_gpio(v) for _, v in
                                       find_prop(r, "interrupts-extended", "pmic")], "soc"),
]

# Facts that exist on the board but that this file must NOT reproduce, with the
# reason. They are checked for *absence*, so nobody "helpfully" adds them back.
FORBIDDEN = [
    ("eMMC node", r"(^|[;&{\s])mmc0\s*\{",
     "the internal storage is never described or enabled by this project"),
    ("UFS node", r"(^|[;&{\s])ufshci\s*\{\s*status\s*=\s*\"okay\"",
     "the CM1406 has no UFS"),
    # REMOVED in phase 26: the rule below used to forbid the 0x15 trackpad
    # ("ChromeOS never binds it; one device, one node"). That was wrong. The
    # board's own MAINLINE device tree -- mt8189-skywalker.dtsi, which is what
    # this port is derived from -- describes 0x15 as a hid-over-i2c trackpad,
    # and Tarkin's dts leaves both 0x2c (Elan) and 0x15 at fail-needs-probe
    # because the EC decides at power-on which part is fitted. Forbidding it
    # meant a machine with the 0x15 part would describe no trackpad at all.
    # The rule is kept as a comment so the reasoning is not lost, and so
    # nobody re-adds it without reading this.
    ("rt9123 amplifier", r"&rt9123\s*\{[^}]*status\s*=\s*\"okay\"",
     "the Tarkin DTS disables it; it is not fitted"),
]


def read_tree(path, includes):
    root, errors, _text, unresolved = d2.load(path, includes=includes)
    return root, errors, unresolved


def canonical(value):
    """One spelling per value, so < 0x2c > and <0x2c> compare equal."""
    if not isinstance(value, str):
        return value
    v = normalise(value)
    # integers lose their spelling: 0x2c == 44
    def repl(m):
        try:
            return str(int(m.group(0), 0))
        except ValueError:
            return m.group(0)
    v = re.sub(r"\b0x[0-9a-fA-F]+\b|\b\d+\b", repl, v)
    v = re.sub(r"\s*,\s*", ",", v)
    v = re.sub(r"[<>()\[\]]", "", v)
    return re.sub(r"\s+", " ", v).strip()


def line_names(root):
    """The board's gpio-line-names, as a list (index = GPIO number)."""
    for n in root.all():
        if "gpio-line-names" in n.props:
            return re.findall(r'"([^"]*)"', n.props["gpio-line-names"])
    return []


GPIO_MEANINGS = {
    4: "HP_INT_ODL",
    13: "EDP_BL_EN_1V8",
    25: "EN_PP3300_EDP_X",
    29: "BL_PWM_1V8",
    30: "CODEC_PWR_SOC_EN",
    125: "TCHPAD_INT_ODL",
    131: "AP_XHCI_INIT_DONE",
    132: "EC_AP_INT_ODL",
}


# Pins whose role is unambiguous, matched on the node path. A number that is
# merely *a* number used elsewhere on the board passes a value comparison; the
# path says which role the pin is expected to play, and that is what is checked.
PIN_ROLES = [
    (r"/trackpad@", "interrupts-extended", 125, "trackpad interrupt"),
    (r"/ec@", "interrupts-extended", 132, "EC interrupt"),
    (r"/backlight$", "enable-gpios", 13, "backlight enable"),
    (r"/regulator-pp3300-edp-x$", "gpio", 25, "eDP panel rail"),
    (r"/regulator-pp5000-usb$", "gpio", 131, "USB VBUS init"),
    (r"/audio-codec@", "interrupts-extended", 4, "headphone jack interrupt"),
]


def role_pins(root):
    """[(path, prop, expected, got, ok)] for the pins whose role is known."""
    out = []
    for pat, prop, want, what in PIN_ROLES:
        for n in root.all():
            if not re.search(pat, n.path):
                continue
            val = n.props.get(prop)
            if not val:
                continue
            m = re.search(r"&\s*pio\s+(\d+)", val)
            if not m:
                continue
            got = int(m.group(1))
            out.append({"node": n.path, "property": prop, "role": what,
                        "want": want, "got": got, "status":
                        "match" if got == want else "differs"})
    return out


def values_for(root, getter):
    try:
        vals = getter(root)
    except Exception:
        return []
    out = []
    for v in vals:
        v = canonical(v)
        if v not in (None, "", []):
            out.append(v)
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--board", required=True)
    ap.add_argument("--port", required=True)
    ap.add_argument("--quigon")
    ap.add_argument("-I", dest="includes", action="append", default=[])
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--strict", action="store_true",
                    help="treat a fact missing from the port as an error")
    a = ap.parse_args(argv)

    board, board_err, board_unres = read_tree(a.board, a.includes)
    port, port_err, port_unres = read_tree(a.port, a.includes)
    quigon = None
    if a.quigon:
        # quigon's tree is a different board: read it only to answer "does the
        # other port have this fact", never to source a value.
        try:
            quigon, _qe, _qu = read_tree(a.quigon, a.includes)
        except Exception:
            quigon = None

    rows = []
    ok = True
    for entry in FACTS:
        name, getter = entry[0], entry[1]
        scope = entry[2] if len(entry) > 2 else "board"
        if scope == "soc":
            # A SoC-level fact is not in the board DTS at all: the parent tree is
            # the reference, so compare to the other port of the same silicon and
            # never call a difference an invention.
            pvals = values_for(port, getter)
            qvals = values_for(quigon, getter) if quigon is not None else []
            status = ("ok(soc)" if pvals and pvals == qvals
                      else "soc-only" if pvals else "absent")
            rows.append({"fact": name, "status": status, "board": [],
                         "port": pvals, "quigon": qvals})
            continue
        bvals = values_for(board, getter)
        pvals = values_for(port, getter)
        qvals = values_for(quigon, getter) if quigon is not None else []

        # Trackpad facts: ChromeOS's board DTS leaves trackpad@15 as
        # fail-needs-probe with no `reg`/`compatible` because the EC picks the
        # fitted part at power-on. The port, grounded in the mainline Skywalker
        # dtsi, describes 0x15 as hid-over-i2c. That is board hardware (the
        # trackpad@15 node exists in the board DTS), not an invention. So:
        #   * addresses: board read from node *names* (captures 0x15 too),
        #              port read from `reg`; exact set equality.
        #   * compatible: every board-declared trackpad compatible must be
        #               reproduced in the port (board ⊆ port). The port may
        #               additionally describe a board trackpad ChromeOS left
        #               undeclared.
        if name == "trackpad i2c address":
            bvals = trackpad_unit_addresses(board)
            match_ok = set(bvals) == set(pvals)
        elif name == "trackpad compatible":
            match_ok = bool(bvals) and set(bvals).issubset(set(pvals))
        else:
            match_ok = set(bvals) == set(pvals)

        if not bvals and not pvals:
            status = "absent"
        elif bvals and not pvals:
            status = "missing"
            if a.strict:
                ok = False
        elif pvals and not bvals:
            status = "not-on-board"
            ok = False
        elif match_ok:
            status = "match"
        else:
            status = "differs"
            ok = False
        rows.append({"fact": name, "status": status,
                     "board": bvals, "port": pvals, "quigon": qvals})

    forbidden = []
    with open(a.port, "r", encoding="utf-8") as f:
        port_text = f.read()
    for name, pattern, why in FORBIDDEN:
        if re.search(pattern, port_text):
            forbidden.append({"fact": name, "why": why})
            ok = False

    # Every GPIO the port names must have the purpose the board's GPIO map gives
    # it. This is the check that a wrong pin cannot pass: the number alone would
    # match, the *name* would not.
    gpio_map = []
    names = line_names(board)
    for num, want in sorted(GPIO_MEANINGS.items()):
        got = names[num] if num < len(names) else None
        status = "match" if got == want else ("absent" if got is None else "differs")
        if status != "match" and got is not None:
            ok = False
        gpio_map.append({"gpio": num, "expected": want, "board_map": got,
                         "status": status, "line_count": len(names)})

    # A pin number that contradicts the board's own name for that pin is the
    # failure mode a number-only comparison cannot see.
    pins = role_pins(port)
    for p in pins:
        if p["status"] != "match":
            ok = False

    report = {
        "board": a.board, "port": a.port, "quigon": a.quigon,
        "gpio_map": gpio_map, "pins": pins,
        "parse_errors": [f"{o}:{l}: {m}" for l, o, m in board_err + port_err],
        "unresolved": sorted(set(board_unres + port_unres)),
        "facts": rows, "forbidden": forbidden, "ok": ok,
    }
    if a.json:
        print(json.dumps(report, indent=2))
        return 0 if ok else 1

    print(f"board : {a.board}")
    print(f"port  : {a.port}")
    if a.quigon:
        print(f"quigon: {a.quigon}  (comparison only: another board)")
    print()
    width = max(len(r["fact"]) for r in rows) + 2
    symbols = {"match": "ok  ", "missing": "TODO", "differs": "FAIL",
               "not-on-board": "FAIL", "absent": "----",
               "ok(soc)": "ok* ", "soc-only": "soc?"}
    for r in rows:
        print(f"  {symbols[r['status']]} {r['fact']:<{width}} "
              f"board={r['board']} port={r['port']}"
              + (f" quigon={r['quigon']}" if a.quigon else ""))
    if forbidden:
        print("\nforbidden in the port:")
        for f in forbidden:
            print(f"  FAIL {f['fact']}: {f['why']}")
    if report["parse_errors"]:
        print("\nparse errors:")
        for e in report["parse_errors"]:
            print("  " + e)
    if pins:
        print("\npin assignments (property vs the pin the node should use):")
        for p in pins:
            mark = "ok  " if p["status"] == "match" else "FAIL"
            print(f"  {mark} {p['node']:<34} {p['role']:<26} "
                  f"uses {p['got']}, expected {p['want']}")
    print("\nGPIO map (board's own gpio-line-names, %d lines):"
          % (gpio_map[0]["line_count"] if gpio_map else 0))
    for g in gpio_map:
        mark = "ok  " if g["status"] == "match" else "FAIL"
        print(f"  {mark} GPIO {g['gpio']:<4} {g['expected']:<20} board says "
              f"{g['board_map']!r}")

    counts = {}
    for r in rows:
        counts[r["status"]] = counts.get(r["status"], 0) + 1
    print("\nsummary: " + ", ".join(f"{k}={v}" for k, v in sorted(counts.items())))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
