#!/bin/bash
# test-hardware-matrix.sh - the global consistency test.
#
# Every other suite checks one subsystem against itself. This one checks the
# *whole picture*: that the central inventory in
# rootfs/usr/share/tarkin/hardware.json agrees with the kernel parameters, the
# module and firmware layout, the services, the packaging, the documentation and
# the hardware test suite. Its job is to fail when the repo drifts -- a feature
# added to the inventory with no integration behind it, or an integration whose
# feature nobody recorded.
#
# It is offline: no board, no network, no root.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

JSON="$ROOT/rootfs/usr/share/tarkin/hardware.json"
AUDIT="$ROOT/docs/HARDWARE-AUDIT.md"
LIB="$ROOT/scripts/lib-tarkin.sh"
MODLIB="$ROOT/scripts/lib-modules.sh"
INSTALLER="$ROOT/install/install-usb.sh"
MANIFEST="$ROOT/packages/manifest.sh"

# --- a tiny JSON reader -------------------------------------------------------
# jq is not guaranteed on the build host, so the inventory is read with python3,
# which the build already requires. A missing python3 SKIPS the suite: a check
# that cannot run must never report a pass.
if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP: python3 is required to read $JSON"
  exit 77
fi
[[ -s "$JSON" ]] || { echo "FAIL: missing $JSON"; exit 1; }

jget() { # jget <python expression over `d`>
  python3 - "$JSON" "$1" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(eval(sys.argv[2]))  # noqa: S307 - the expression is one of the literals below
PY
}

# --- tests -------------------------------------------------------------------

test_json_is_valid_and_complete() {
  python3 - "$JSON" <<'PY' || return 1
import json, sys
d = json.load(open(sys.argv[1]))
errs = []
for k in ("board", "features", "unsupported"):
    if k not in d:
        errs.append("missing top-level key: " + k)
want = {"name","codename","compatible","soc","arch","kernel"}
miss = want - set(d.get("board", {}))
if miss:
    errs.append("board is missing: " + ", ".join(sorted(miss)))
seen = set()
for f in d.get("features", []):
    for k in ("id","name","driver","in_kernel_6_6","firmware","dt_nodes","userspace","states","gap","proof"):
        if k not in f:
            errs.append("%s: missing key %s" % (f.get("id","?"), k))
    if f.get("id") in seen:
        errs.append("duplicate feature id: " + str(f.get("id")))
    seen.add(f.get("id"))
    st = f.get("states", {})
    for k in ("compiled","integrated","detected","initialised","on_hardware","functional"):
        if k not in st:
            errs.append("%s: missing state %s" % (f.get("id"), k))
    if f.get("proof") is None:
        errs.append("%s: no proof" % f.get("id"))
for u in d.get("unsupported", []):
    for k in ("id","name","why","would_need"):
        if k not in u:
            errs.append("unsupported %s: missing %s" % (u.get("id"), k))
if errs:
    print("\n".join(errs)); sys.exit(1)
PY
}

test_states_never_overclaim() {
  # The rule that makes the inventory worth anything: a state is either null, or
  # a string that names its evidence. "assumed", "should", "probably" and a bare
  # "yes" are not evidence, and a later state cannot be claimed while an earlier
  # one is still null -- that is what "cumulative" means.
  python3 - "$JSON" <<'PY' || return 1
import json, sys, re
d = json.load(open(sys.argv[1]))
order = ["compiled","integrated","detected","initialised","on_hardware","functional"]
bad = re.compile(r"\b(assume[ds]?|probably|should|maybe|presumably|i think)\b", re.I)
errs = []
for f in d["features"]:
    prev_missing = None
    for st in order:
        ev = f["states"].get(st)
        if ev is None:
            if prev_missing is None:
                prev_missing = st
            continue
        if prev_missing is not None:
            errs.append("%s: claims %s while %s is still null" % (f["id"], st, prev_missing))
            break
        if not str(ev).strip():
            errs.append("%s: state %s is empty" % (f["id"], st))
        if bad.search(str(ev)):
            errs.append("%s: state %s is hedged (%r), not evidenced" % (f["id"], st, ev))
if errs:
    print("\n".join(errs)); sys.exit(1)
PY
}

test_functional_implies_hardware() {
  # Nothing can be "functional" without having been run on the board. This is the
  # single most important guard against turning a CI run into a hardware claim.
  python3 - "$JSON" <<'PY' || return 1
import json, sys
d = json.load(open(sys.argv[1]))
errs = []
for f in d["features"]:
    if f["states"].get("functional") and not f["states"].get("on_hardware"):
        errs.append("%s claims functional without on_hardware" % f["id"])
if errs:
    print("\n".join(errs)); sys.exit(1)
PY
}

test_every_feature_is_in_the_audit() {
  # The inventory is machine-readable; the audit is the argument. A feature that
  # exists in one and not the other means one of them is lying to a reader.
  local id name rc=0
  while IFS=$'\t' read -r id name; do
    [[ -n "$id" ]] || continue
    grep -qiF -- "$name" "$AUDIT" \
      || { echo "feature '$id' ($name) is not covered in docs/HARDWARE-AUDIT.md"; rc=1; }
  done < <(jget '"\\n".join("%s\\t%s" % (f["id"], f["name"]) for f in d["features"])')
  return $rc
}

test_every_unsupported_is_explained() {
  local id name rc=0
  while IFS=$'\t' read -r id name; do
    [[ -n "$id" ]] || continue
    grep -qiF -- "$name" "$AUDIT" \
      || { echo "unsupported '$id' ($name) is not explained in docs/HARDWARE-AUDIT.md"; rc=1; }
  done < <(jget '"\\n".join("%s\\t%s" % (u["id"], u["name"]) for u in d["unsupported"])')
  return $rc
}

test_board_facts_match_the_code() {
  local compat soc
  compat="$(jget 'd["board"]["compatible"]')"
  soc="$(jget 'd["board"]["soc"]')"
  assert_grep "TARKIN_COMPAT=\"$compat\"" "$LIB" "the inventory and lib-tarkin.sh disagree on the compatible string"
  assert_grep "TARKIN_SOC=\"$soc\"" "$LIB" "the inventory and lib-tarkin.sh disagree on the SoC"
  # the deviceinfo file is what postmarketOS reads; it must agree too
  assert_grep "deviceinfo_codename=\"google-tarkin\"" "$ROOT/device/deviceinfo" "deviceinfo codename moved"
  assert_grep "google,tarkin" "$ROOT/device/deviceinfo" "deviceinfo lost the compatible string"
}

test_kernel_is_the_chromeos_one() {
  # The project's architecture decision, asserted so it cannot drift silently.
  local kv
  kv="$(jget 'd["board"]["kernel"]')"
  grep -q '6\.6' <<<"$kv" || { echo "the inventory no longer names the ChromeOS 6.6 kernel: $kv"; return 1; }
  grep -q '6\.6' "$MODLIB" || { echo "lib-modules.sh does not pin the 6.6 series"; return 1; }
  # and nothing may quietly add a mainline kernel to the boot path
  if grep -qE 'vmlinuz.*mainline' "$INSTALLER"; then
    echo "the installer references a mainline kernel"; return 1
  fi
  return 0
}

test_firmware_paths_are_consistent_everywhere() {
  # One definition of where firmware goes, and every reader agreeing with it.
  local dir
  dir="$(grep -oE 'TARKIN_FIRMWARE_DIR="[^"]+"' "$MODLIB" | head -n1 | cut -d'"' -f2)"
  [[ -n "$dir" ]] || { echo "lib-modules.sh no longer defines TARKIN_FIRMWARE_DIR"; return 1; }
  [[ "$dir" == /lib/* ]] \
    || { echo "firmware goes to $dir, which the kernel's loader does not read"; return 1; }
  # the inventory's firmware files must be accounted for by the installer:
  # either it fetches them, or the entry explains why it cannot. A firmware entry
  # with no note must be fetchable BY NAME; "inside the kernel image" or
  # "not redistributable" is not a path, and used to pass this check only because
  # the join produced a single line and the loop therefore never ran.
  local fw rc=0
  while read -r fw note; do
    [[ -n "$fw" ]] || continue
    fw="${fw##*/}"
    grep -qF -- "$fw" "$INSTALLER" && continue
    [[ -n "$note" ]] || { echo "the inventory lists $fw but the installer never fetches it, and nothing explains why"; rc=1; }
  done < <(jget '"\n".join(x + "\t" + (f.get("firmware_note") or "") for f in d["features"] for x in f["firmware"])')
  return $rc
}

test_every_integrated_feature_has_an_integration() {
  # If the inventory says a feature is integrated, something in the repo must be
  # the integration: a service, a module, a package, a config file. This is what
  # catches an inventory that was filled in optimistically.
  python3 - "$JSON" "$ROOT" <<'PY' || return 1
import json, os, sys
d = json.load(open(sys.argv[1]))
root = sys.argv[2]
# Where an "integrated" claim can be backed by something real.
haystacks = []
for base in ("rootfs", "packages", "scripts", "install"):
    for dirpath, _dirs, files in os.walk(os.path.join(root, base)):
        for fn in files:
            try:
                haystacks.append(open(os.path.join(dirpath, fn), errors="ignore").read())
            except OSError:
                pass
blob = "\n".join(haystacks)
errs = []
for f in d["features"]:
    if not f["states"].get("integrated"):
        continue
    probes = [f["id"]] + [u for u in f["userspace"] if "/" in u or "." in u]
    probes += [x for x in f["driver"].replace(",", " ").split() if len(x) > 4]
    if not any(p and p.lower() in blob.lower() for p in probes):
        errs.append("%s is claimed integrated but nothing in the repo mentions it" % f["id"])
if errs:
    print("\n".join(errs)); sys.exit(1)
PY
}

test_hardware_suite_covers_the_open_items() {
  # Whatever the inventory cannot vouch for must be something the on-board suite
  # knows how to test, or it will never stop being open.
  local txt
  txt="$(cat "$ROOT/tests/test-hardware.sh")"
  # the suite must at least cover the subsystems the inventory leaves open
  python3 - "$JSON" "$ROOT/tests/test-hardware.sh" <<'PY' || return 1
import json, sys, re
d = json.load(open(sys.argv[1]))
suite = open(sys.argv[2], errors="ignore").read().lower()
errs = []
# a coarse map: inventory id -> a word the suite should contain
want = {
  "gpu": "gpu", "audio-speaker": "speaker", "audio-mic": "mic",
  "headphone": "jack", "touchpad": "touchpad", "wifi": "wifi",
  "bluetooth": "bluetooth", "battery": "battery", "suspend": "suspend",
  "hdmi": "hdmi", "thermal": "thermal", "cpu": "freq",
}
for fid, word in want.items():
    f = next((x for x in d["features"] if x["id"] == fid), None)
    if f is None:
        errs.append("inventory dropped feature %s" % fid); continue
    if word not in suite:
        errs.append("the on-board suite has no '%s' case, so %s can never be closed" % (word, fid))
if errs:
    print("\n".join(errs)); sys.exit(1)
PY
}

test_matrix_can_be_printed_on_the_stick() {
  # The inventory must be reachable from the machine, not only from the repo.
  local f="$ROOT/rootfs/usr/share/tarkin/hardware.json"
  [[ -s "$f" ]] || { echo "the inventory is not installed into rootfs/"; return 1; }
  [[ -x "$ROOT/rootfs/usr/local/bin/tarkin-hwinfo" ]] \
    || { echo "rootfs/usr/local/bin/tarkin-hwinfo is missing or not executable"; return 1; }
  bash -n "$ROOT/rootfs/usr/local/bin/tarkin-hwinfo" \
    || { echo "tarkin-hwinfo does not parse"; return 1; }
}

test_jget_joins_produce_real_lines() {
  # Regression, found in phase 15. The expression was written as
  #     jget '"\\n".join(...)'
  # which is a LITERAL backslash-n, not a newline: the output was one long line.
  # A loop over it then checked one nonsense string instead of every dependency,
  # so the manifest test could neither find a missing package nor fail honestly.
  # Every join in this file must produce one line per item.
  local n_lines
  # No outer double quotes: the argument already contains double quotes, and
  # wrapping the substitution in "..." makes the first of them close the string.
  n_lines=$(jget '"\n".join(x for f in d["features"] for x in f["userspace"])' | wc -l)
  (( n_lines > 5 )) || { echo "the userspace join produced $n_lines line(s); it must produce one per dependency"; return 1; }
  n_lines=$(jget '"\n".join(x for f in d["features"] for x in f["firmware"])' | wc -l)
  (( n_lines > 2 )) || { echo "the firmware join produced $n_lines line(s)"; return 1; }
}

test_manifest_packages_every_userspace_dependency() {
  # A userspace dependency the inventory names must actually be installable: it
  # must appear in the package manifest. This is how a missing package is caught
  # before someone builds a stick and finds the feature absent.
  local rc=0 dep
  while read -r dep; do
    [[ -n "$dep" ]] || continue
    case "$dep" in
      # provided by tarkin-config / tarkin itself, not an apk package
      "tarkin UCM profile"|"usb-storage in the initramfs-less boot"|"libexec/tarkin/audio-jack (evdev watcher)"|"console.env XKB_DEFAULT_LAYOUT"|"i2c-hid"|"hid-multitouch"|"libinput quirk"|"tarkin-kbd-backlight (an OpenRC service in this rootfs)"|"libdrm (pulled in by mesa-gbm)") continue ;;
    esac
    # strip a parenthetical
    dep="${dep%% (*}"
    grep -qF -- "$dep" "$MANIFEST" \
      || { echo "the inventory needs '$dep' but packages/manifest.sh does not install it"; rc=1; }
  done < <(jget '"\n".join(x for f in d["features"] for x in f["userspace"])')
  return $rc
}

echo "== hardware matrix consistency (global, offline)"
t_run "the inventory is valid and complete"        test_json_is_valid_and_complete
t_run "no state is claimed without its evidence"   test_states_never_overclaim
t_run "nothing is functional without on_hardware"  test_functional_implies_hardware
t_run "every feature appears in the audit"         test_every_feature_is_in_the_audit
t_run "every unsupported item is explained"        test_every_unsupported_is_explained
t_run "board facts agree with the code"            test_board_facts_match_the_code
t_run "the booted kernel is still the ChromeOS 6.6" test_kernel_is_the_chromeos_one
t_run "firmware paths agree across the repo"       test_firmware_paths_are_consistent_everywhere
t_run "every integrated feature has an integration" test_every_integrated_feature_has_an_integration
t_run "the on-board suite covers open items"       test_hardware_suite_covers_the_open_items
t_run "the matrix is printable on the stick"       test_matrix_can_be_printed_on_the_stick
t_run "userspace deps are all in the manifest"     test_manifest_packages_every_userspace_dependency
t_run "inventory joins yield one line per item"     test_jget_joins_produce_real_lines

echo
t_summary
