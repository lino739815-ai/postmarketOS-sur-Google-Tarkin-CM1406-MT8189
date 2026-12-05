#!/bin/bash
# test-phase24.sh - Wi-Fi and Bluetooth on the CM1406, checked offline.
#
# Phase 24's whole risk is a specific class of false positive: a machine that
# reports it has Wi-Fi (because wlan0 exists) or Bluetooth (because hci0 exists)
# when in fact the driver never bound or the firmware never loaded. So these
# tests are not "does the file mention MT7925" -- they check that the pieces
# agree with each other and with upstream, and that the two diagnostic tools
# refuse to claim more than they measured.
#
# Four groups:
#   1. hardware identity is stated once and matches upstream source (IDs,
#      firmware names, Kconfig symbols) -- the facts the code depends on;
#   2. the device tree describes the pins that actually enable the module,
#      and claims nothing it does not have;
#   3. the kernel config, firmware integration and package sets are coherent,
#      including the two traps (BT_HCIBTUSB_MTK default n, bluez-openrc);
#   4. the doctors are honest: valid JSON, distinct states, no config writes,
#      exit code 0 only when the hardware was really seen.
#
# Anything needing silicon is skipped with its reason. No test here may pass
# for work it did not do.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

DTS="$ROOT/kernel/mainline/dts/mt8189-tarkin.dts"
PINFUNC="$ROOT/kernel/mainline/dts/mt8189-pinfunc.h"
FRAGMENT="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
FWSCRIPT="$ROOT/kernel/mainline/scripts/mainline-firmware.sh"
MANIFEST="$ROOT/packages/manifest.sh"
INSTALLER="$ROOT/install/install-usb.sh"
WIFIDOC="$ROOT/rootfs/usr/local/bin/tarkin-wifi-doctor"
BTDOC="$ROOT/rootfs/usr/local/bin/tarkin-bluetooth-doctor"
FWTOOL="$ROOT/rootfs/usr/local/bin/tarkin-firmware"
DOC="$ROOT/docs/WIRELESS.md"
NETDOC="$ROOT/docs/NETWORK.md"
REPORT="$ROOT/docs/PHASE24-REPORT.md"

# strip comments so a string that only appears in prose is not "a reference"
dts_code() { python3 - "$DTS" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
s = re.sub(r'/\*.*?\*/', '', s, flags=re.S)
s = re.sub(r'//[^\n]*', '', s)
print(s)
PY
}

cfg_val() {  # symbol -> the value the fragment sets, or empty
	grep -E "^CONFIG_$1=" "$FRAGMENT" | tail -1 | cut -d= -f2-
}

cfg_is_set() {  # symbol -> 0 if CONFIG_<sym> is assigned "y" or "m"
	local v
	v="$(cfg_val "$1")"
	[[ "$v" == y || "$v" == m ]]
}

cfg_is_off() {  # symbol -> 0 if the fragment explicitly disables it
	grep -qxE "# CONFIG_$1 is not set" "$FRAGMENT"
}

# --------------------------------------------------- 1. hardware identity ----

test_the_chipset_is_named_once_and_matches_upstream() {
	# The failure this prevents is "MT7925" being a nickname carried forward
	# from a notes file. Every string below comes from a driver source file,
	# and the same strings must be in the three places the kit uses them.
	assert_grep '14c3:7925' "$DOC" "the doc does not name the Wi-Fi PCI id"
	assert_grep '13d3:3602' "$DOC" "the doc does not name the Bluetooth USB id"
	assert_grep 'MT7925' "$DOC" "the doc does not name the chipset"
	# the DTS must claim the same PCI id in its own words
	assert_grep '14c3:7925' "$DTS" "the DTS does not record the PCI id"
	assert_grep '13d3:3602' "$DTS" "the DTS does not record the USB id"
	# and the doctors look for exactly those ids, not a guess
	assert_grep '14c3:7925' "$WIFIDOC" "the Wi-Fi doctor looks for another id"
	assert_grep '113d3:3602\|13d3:3602' "$BTDOC" "the Bluetooth doctor looks for another id"
}

test_the_firmware_names_match_the_driver_headers() {
	# These four strings are the whole contract between kernel and firmware.
	# They appear in linux upstream as MT7925_ROM_PATCH / MT7925_FIRMWARE_WM
	# (mt792x.h) and FIRMWARE_MT7925 (btmtk.h). A typo here is a module that
	# loads and a radio that never comes up.
	local f
	for f in WIFI_MT7925_PATCH_MCU_1_1_hdr.bin WIFI_RAM_CODE_MT7925_1_1.bin \
		 BT_RAM_CODE_MT7925_1_1_hdr.bin; do
		assert_grep "$f" "$DOC" "docs/WIRELESS.md does not name $f"
		assert_grep "$f" "$FWSCRIPT" "mainline-firmware.sh does not fetch $f"
	done
	assert_grep 'mediatek/mt7925/' "$DOC" "the firmware directory is not stated"
}

test_the_combo_module_question_is_answered() {
	# "Is it one part or two?" decides whether the kill lines are shared and
	# whether turning on Wi-Fi implies Bluetooth. The answer (one MT7925, two
	# transports) has to be written down, not left to the reader.
	assert_grep 'combo' "$DOC" "docs/WIRELESS.md does not address the combo question"
	assert_grep 'PCIe' "$DOC" "the Wi-Fi transport is not stated"
	assert_grep 'USB' "$DOC" "the Bluetooth transport is not stated"
}

# ------------------------------------------------------- 2. device tree ----

test_the_kill_lines_are_driven_by_a_node() {
	# The MT8189 has both radios behind active-low kill lines that the EC
	# leaves asserted. A pin group that is DEFINED but never referenced in a
	# pinctrl-0 is applied by nothing: the module stays in reset and the only
	# symptom is a missing device. This test is that regression.
	local code refs
	code="$(dts_code)"
	for grp in wifi_pins bt_pins wifi_pmu_pins; do
		grep -qE "^\s*$grp:" <<<"$code" \
			|| { echo "pin group $grp is not defined"; return 1; }
		refs="$(grep -cE "pinctrl-0\s*=.*<&$grp>" <<<"$code")"
		(( refs > 0 )) || { echo "pin group $grp is defined but never applied"; return 1; }
	done
}

test_the_kill_line_gpios_are_the_board_ones() {
	# GPIO numbers are the one thing that must not drift: 146/145 are
	# WIFI_KILL_1V8_L / BT_KILL_1V8_L from the board's own gpio map, and 1 is
	# PCIE_WLAN_PMU_EN_L. Pinning them to the wrong pads kills the wrong rail.
	grep -A6 'wifi_pins: wifi-pins' "$DTS" | grep -q 'PINMUX_GPIO146__FUNC_GPIO146' \
		|| { echo "wifi_pins does not drive GPIO146"; return 1; }
	grep -A6 'bt_pins: bt-pins' "$DTS" | grep -q 'PINMUX_GPIO145__FUNC_GPIO145' \
		|| { echo "bt_pins does not drive GPIO145"; return 1; }
	grep -A6 'wifi_pmu_pins: wifi-pmu-pins' "$DTS" | grep -q 'PINMUX_GPIO1__FUNC_GPIO1' \
		|| { echo "wifi_pmu_pins does not drive GPIO1"; return 1; }
	# every pinmux symbol used must exist in the pinfunc header, or the DTS
	# does not compile at all
	local sym
	for sym in PINMUX_GPIO146__FUNC_GPIO146 PINMUX_GPIO145__FUNC_GPIO145 \
		   PINMUX_GPIO1__FUNC_GPIO1; do
		grep -q "$sym" "$PINFUNC" || { echo "$sym is not in the pinfunc header"; return 1; }
	done
}

test_the_wifi_node_is_on_the_pcie_slot() {
	local code
	code="$(dts_code)"
	# bus 0, device 0, function 0: the module is on a direct slot, not behind
	# a bridge. A non-zero here would describe hardware that is not there.
	grep -qE 'compatible\s*=\s*"mediatek,mt76"' <<<"$code" \
		|| { echo "no mediatek,mt76 node"; return 1; }
	grep -qE 'reg\s*=\s*<0 0 0 0 0>' <<<"$code" \
		|| { echo "the mt76 node does not describe bus0/dev0/fn0"; return 1; }
}

test_the_bluetooth_pin_is_on_the_usb_controller() {
	# The BT half is soldered to xhci0, so xhci0 is the node that must release
	# the kill line. If bt_pins ends up only on a node that never probes, the
	# controller is never enabled.
	python3 - "$DTS" <<'PY' || return 1
import re, sys
s = open(sys.argv[1]).read()
s = re.sub(r'/\*.*?\*/', '', s, flags=re.S)
m = re.search(r'xhci0: usb@[0-9a-f]+ \{(.*?)\n\t\};', s, re.S)
if not m:
    print("no xhci0 node"); sys.exit(1)
if 'bt_pins' not in m.group(1):
    print("xhci0 does not claim bt_pins"); sys.exit(1)
PY
}

# ------------------------------------ 3. config, firmware, packages ----

test_the_load_bearing_kconfig_is_set() {
	# MT7925E is the driver; if it is dropped the card is simply unknown. It
	# is checked by name because a missing parent (MAC80211) removes it from
	# the build silently.
	cfg_is_set MT76_CORE   || { echo "MT76_CORE is not m/y"; return 1; }
	cfg_is_set MT7925_COMMON || { echo "MT7925_COMMON is not m/y"; return 1; }
	cfg_is_set MT7925E     || { echo "MT7925E is not m/y"; return 1; }
	cfg_is_set CFG80211    || { echo "CFG80211 is not m/y"; return 1; }
	cfg_is_set MAC80211    || { echo "MAC80211 is not m/y"; return 1; }
}

test_the_bluetooth_mediatek_trap_is_closed() {
	# BT_HCIBTUSB_MTK defaults to n. Without it btusb still binds the device,
	# reports a MAC, and never downloads BT_RAM_CODE_MT7925_1_1_hdr.bin: hci0
	# exists and cannot scan. This is the exact false positive Phase 24 is
	# about, so the symbol is required by name.
	cfg_is_set BT_HCIBTUSB_MTK || { echo "BT_HCIBTUSB_MTK is not set (default is n)"; return 1; }
	cfg_is_set BT_HCIBTUSB     || { echo "BT_HCIBTUSB is not m/y"; return 1; }
	assert_grep 'BT_HCIBTUSB_MTK' "$FRAGMENT" "the trap is not explained in the fragment"
	# and the doctor has to be able to notice it at runtime
	assert_grep 'btmtk' "$BTDOC" "the Bluetooth doctor cannot detect the missing MTK protocol"
}

test_the_silent_dependency_parents_are_stated() {
	# These are all `default y`, so leaving them out usually works -- and then
	# an EXPERT build or a defconfig change drops the child without a warning.
	# BT_RFCOMM and BT_BNEP need BT_BREDR; BT_HIDP needs HID.
	cfg_is_set BT_BREDR || { echo "BT_BREDR is not set (gates RFCOMM and BNEP)"; return 1; }
	cfg_is_set HID      || { echo "HID is not set (BT_HIDP depends on it)"; return 1; }
	cfg_is_set RFKILL   || { echo "RFKILL is not set"; return 1; }
	cfg_is_set INPUT    || { echo "INPUT is not set (RFKILL_INPUT needs it)"; return 1; }
}

test_the_packages_carry_the_service_and_the_evidence() {
	# bluez ships no /etc/init.d/bluetooth; the -openrc subpackage does. The
	# installer enables a service it cannot see otherwise, and reports success.
	assert_grep '^bluez-openrc$' "$MANIFEST" "bluez-openrc is not installed (no bluetooth service)"
	assert_grep 'bluez-openrc:main/bluez' "$MANIFEST" "bluez-openrc is not listed as a subpackage"
	assert_grep '^wireless-regdb$' "$MANIFEST" "the regulatory database is not installed"
	assert_grep '^iw$' "$MANIFEST" "iw is not installed"
	# the doctors need these to name the part at all
	assert_grep '^pciutils$' "$MANIFEST" "pciutils is missing (lspci)"
	assert_grep '^usbutils$' "$MANIFEST" "usbutils is missing (lsusb)"
	# linux-firmware-mediatek is deliberately NOT a userland package: the
	# kernel loads those blobs and they come through the firmware channel
	assert_grep 'linux-firmware-mediatek' "$FWSCRIPT" "the firmware script does not use the mediatek package"
}

test_the_firmware_script_downloads_all_three_blobs() {
	local f n
	n=0
	for f in WIFI_MT7925_PATCH_MCU_1_1_hdr.bin WIFI_RAM_CODE_MT7925_1_1.bin \
		 BT_RAM_CODE_MT7925_1_1_hdr.bin; do
		grep -q "$f" "$FWSCRIPT" || { echo "$f is not fetched"; return 1; }
		n=$((n + 1))
	done
	(( n == 3 ))
}

test_the_installer_enables_bluetooth_honestly() {
	assert_grep 'enable_svc bluetooth default' "$INSTALLER" "Bluetooth is not enabled"
	# the enable must not be reported as a proven result
	grep -qiE 'only knowable on the board|unverified|tolerated' "$INSTALLER" \
		|| { echo "the installer claims Bluetooth works without checking"; return 1; }
}

# ------------------------------------------------------- 4. the doctors ----

test_both_doctors_emit_valid_json() {
	local t
	for t in "$WIFIDOC" "$BTDOC"; do
		sh -n "$t" || { echo "$(basename "$t") does not parse"; return 1; }
		[[ -x "$t" ]] || { echo "$(basename "$t") is not executable"; return 1; }
		{ sh "$t" --json 2>/dev/null || true; } | python3 -c 'import json,sys; json.load(sys.stdin)' \
			|| { echo "$(basename "$t") --json is not valid JSON"; return 1; }
	done
}

test_the_wifi_doctor_covers_all_eight_levels() {
	# The task names eight questions; each one has to be answerable from the
	# output, in both the human and the JSON form.
	local k
	for k in chipset driver firmware firmware_loaded interface network_manager connection validation; do
		{ sh "$WIFIDOC" --json 2>/dev/null || true; } | python3 -c "
import json,sys
d=json.load(sys.stdin)
sys.exit(0 if '$k' in d else 1)" || { echo "the Wi-Fi doctor does not report $k"; return 1; }
	done
}

test_the_bluetooth_doctor_covers_its_levels() {
	local k
	for k in controller driver firmware hci service powered validation; do
		{ sh "$BTDOC" --json 2>/dev/null || true; } | python3 -c "
import json,sys
d=json.load(sys.stdin)
sys.exit(0 if '$k' in d else 1)" || { echo "the Bluetooth doctor does not report $k"; return 1; }
	done
}

test_the_doctors_distinguish_unknown_from_missing() {
	# "unknown" is not a polite "missing": it means the tool could not look
	# (no lspci, no sysfs). Collapsing the two is how a diagnostic tells the
	# user to install something that is already installed.
	local t
	for t in "$WIFIDOC" "$BTDOC"; do
		{ sh "$t" --json 2>/dev/null || true; } | python3 -c '
import json,sys
VALID = {"ok","unknown","missing","available","n/a","not performed","incomplete","validated","blocked","absent"}
d = json.load(sys.stdin)
states = set()
def collect(o):
    if isinstance(o, dict):
        for k, v in o.items():
            if k in ("state", "status"): states.add(str(v))
            collect(v)
    elif isinstance(o, list):
        for v in o: collect(v)
collect(d)
if not states:
    print("no state fields at all"); sys.exit(1)
bad = {s for s in states if s not in VALID}
if bad:
    print("unexpected state(s): %s" % sorted(bad)); sys.exit(1)
' || { echo "$(basename "$t") does not use the agreed states"; return 1; }
	done
}

test_neither_doctor_claims_connectivity_without_validating() {
	# The rule the task states in so many words: an interface is not a
	# connection. Without --validate the last level must say so.
	{ sh "$WIFIDOC" --json 2>/dev/null || true; } | python3 -c '
import json,sys
d=json.load(sys.stdin)
v=d.get("validation") or {}
s=str(v.get("state", v) if isinstance(v,dict) else v)
if s == "ok":
    print("the Wi-Fi doctor claims connectivity with no --validate"); sys.exit(1)
' || return 1
	{ sh "$BTDOC" --json 2>/dev/null || true; } | python3 -c '
import json,sys
d=json.load(sys.stdin)
v=d.get("validation") or {}
s=str(v.get("state", v) if isinstance(v,dict) else v)
if s == "ok":
    print("the Bluetooth doctor claims a scan with no --validate"); sys.exit(1)
' || return 1
	return 0
}

test_the_doctors_never_write_configuration() {
	# A diagnostic that repairs things is not a diagnostic. The verbs below are
	# exactly the ones a "helpful" doctor grows: a service start, an rfkill
	# unblock, a modprobe, an apk add. They are matched in COMMAND position
	# (start of line, after ; | or &&, or inside $(...)), so the remedy
	# strings the tool prints -- "modprobe mt7925e", "apk add pciutils" -- are
	# not mistaken for something it runs. A redirect INTO /etc or /var is
	# checked the same way.
	local t bad
	for t in "$WIFIDOC" "$BTDOC"; do
		bad="$(grep -nE '(^|[;&|]|\$\()[[:space:]]*(rc-service [a-z0-9-]+ (start|restart|stop)|rc-update add|rfkill unblock|modprobe|insmod|apk add|bluetoothctl power|wpa_passphrase|ip link set)|>>?[[:space:]]*/(etc|var)/' "$t" \
			| grep -vE ':[[:space:]]*#' || true)"
		[[ -z "$bad" ]] || { echo "$(basename "$t") modifies the system: $bad"; return 1; }
	done
	return 0
}

test_the_wifi_doctor_does_not_treat_an_interface_as_connectivity() {
	# Same rule, stated where a maintainer will see it: the tool must say, in
	# its own output, that wlan0 is not a connection.
	grep -qiE 'NOT proof|not a connection|interface .* is not|does not mean' "$WIFIDOC" \
		|| { echo "the Wi-Fi doctor does not warn that an interface is not a connection"; return 1; }
	grep -qiE 'NOT proof|not proof|is not a pairing|does not mean' "$BTDOC" \
		|| { echo "the Bluetooth doctor does not warn that hci0 is not a loaded firmware"; return 1; }
}

test_the_doctors_report_off_board_without_failing() {
	# On a machine that is not the CM1406 the answer is "not here", exit 3.
	# Anything else (0 = success) would be a lie, and a crash would be noise.
	local t rc
	for t in "$WIFIDOC" "$BTDOC"; do
		sh "$t" >/dev/null 2>&1
		rc=$?
		(( rc == 3 )) || { echo "$(basename "$t") exited $rc off-board, expected 3"; return 1; }
	done
}

test_the_firmware_tool_reports_the_wireless_blobs() {
	sh -n "$FWTOOL" || { echo "tarkin-firmware does not parse"; return 1; }
	{ sh "$FWTOOL" --json 2>/dev/null || true; } | python3 -c '
import json,sys
d=json.load(sys.stdin)
w=d.get("wireless")
if w is None:
    print("tarkin-firmware has no wireless section"); sys.exit(1)
for k in ("wifi_patch","wifi_ram","bt_ram"):
    if k not in w:
        print("wireless section is missing %s" % k); sys.exit(1)
' && return 0
	return 1
}

# -------------------------------------------------------- 5. docs / backlog ----

test_the_docs_no_longer_claim_a_bridge() {
	# notes/tarkin-findings.md said the Wi-Fi sat behind a 14c3:8189 bridge.
	# Upstream mt7925/pci.c claims 14c3:7925 directly and the board has one
	# PCIe consumer, so the bridge claim contradicts the evidence. It may be
	# MENTIONED (to say it was wrong), never asserted.
	# Every mention of the old id must sit in a passage that refutes it. The
	# check is per paragraph, not per line: a correction wraps, and the word
	# "withdrawn" lands two lines below the id it withdraws.
	python3 - "$NETDOC" <<'PY' || return 1
import re, sys
s = open(sys.argv[1]).read()
# split on blank lines: a wrapped correction is one paragraph
for para in re.split(r'\n\s*\n', s):
    if '14c3:8189' not in para:
        continue
    if not re.search(r'unverified|wrong|withdrawn|contradict|correction|superseded|refuted|not .*(supported|present)',
                     para, re.I):
        print("asserts the 14c3:8189 bridge: %s" % ' '.join(para.split())[:160])
        sys.exit(1)
PY
	# and the new doc must exist and be the reference the tools point at
	[[ -s "$DOC" ]] || { echo "docs/WIRELESS.md is missing"; return 1; }
	assert_grep 'WIRELESS.md' "$WIFIDOC" "the Wi-Fi doctor does not point at its doc"
	assert_grep 'WIRELESS.md' "$BTDOC" "the Bluetooth doctor does not point at its doc"
}

test_the_phase22_backlog_is_carried_forward() {
	# Phase 24 must not quietly mark Phase 22 as solved. The three issues are
	# still open and the report has to say so.
	[[ -s "$REPORT" ]] || { echo "docs/PHASE24-REPORT.md is missing"; return 1; }
	assert_grep 'video_decoder@16000000' "$REPORT" "the missing decoder node is not carried forward"
	assert_grep 'scp.img' "$REPORT" "the unconfirmed SCP firmware is not carried forward"
	assert_grep 'libva-v4l2_request' "$REPORT" "the unbuilt VA-API patch is not carried forward"
}

test_the_earlier_phases_still_pass() {
	# A Phase 24 change that breaks the audio card or the panel is not a
	# feature. This runs the neighbours whose inputs Phase 24 touched (the
	# fragment and the DTS) and nothing else: the full suite is
	# tests/run-all.sh.
	#
	# test-phase23.sh has one test that reaches api.github.com. Exit 77 means
	# "this machine cannot host the test" (no network, or a rate limit), and
	# t_summary still returns 0 for a run whose only non-pass is a skip -- but
	# that is not something to assume, so the exit code is checked explicitly:
	# 0 passes, 77 is a skip that says so, anything else fails.
	local rc
	bash "$ROOT/tests/test-phase23.sh" >/dev/null 2>&1
	rc=$?
	if (( rc != 0 && rc != 77 )); then
		echo "test-phase23.sh now fails (exit $rc)"
		return 1
	fi
	(( rc == 77 )) && echo "phase23 skipped its upstream probe (no network or rate limited)"
	bash "$ROOT/tests/test-network.sh" >/dev/null 2>&1 \
		|| { echo "test-network.sh now fails"; return 1; }
	bash "$ROOT/tests/test-packages.sh" >/dev/null 2>&1 \
		|| { echo "test-packages.sh now fails"; return 1; }
}

echo "== Wi-Fi and Bluetooth (Phase 24, offline)"
t_run "the chipset is named once and matches upstream" test_the_chipset_is_named_once_and_matches_upstream
t_run "the firmware names match the driver headers" test_the_firmware_names_match_the_driver_headers
t_run "the combo-module question is answered" test_the_combo_module_question_is_answered
t_run "the kill lines are driven by a node" test_the_kill_lines_are_driven_by_a_node
t_run "the kill line GPIOs are the board ones" test_the_kill_line_gpios_are_the_board_ones
t_run "the Wi-Fi node is on the PCIe slot" test_the_wifi_node_is_on_the_pcie_slot
t_run "the Bluetooth pin is on the USB controller" test_the_bluetooth_pin_is_on_the_usb_controller
t_run "the load-bearing Kconfig is set" test_the_load_bearing_kconfig_is_set
t_run "the Bluetooth MediaTek trap is closed" test_the_bluetooth_mediatek_trap_is_closed
t_run "the silent dependency parents are stated" test_the_silent_dependency_parents_are_stated
t_run "the packages carry the service and the evidence" test_the_packages_carry_the_service_and_the_evidence
t_run "the firmware script downloads all three blobs" test_the_firmware_script_downloads_all_three_blobs
t_run "the installer enables Bluetooth honestly" test_the_installer_enables_bluetooth_honestly
t_run "both doctors emit valid JSON" test_both_doctors_emit_valid_json
t_run "the Wi-Fi doctor covers all eight levels" test_the_wifi_doctor_covers_all_eight_levels
t_run "the Bluetooth doctor covers its levels" test_the_bluetooth_doctor_covers_its_levels
t_run "the doctors distinguish unknown from missing" test_the_doctors_distinguish_unknown_from_missing
t_run "neither doctor claims connectivity unvalidated" test_neither_doctor_claims_connectivity_without_validating
t_run "the doctors never write configuration" test_the_doctors_never_write_configuration
t_run "the Wi-Fi doctor does not equate an interface with a link" test_the_wifi_doctor_does_not_treat_an_interface_as_connectivity
t_run "the doctors report off-board without failing" test_the_doctors_report_off_board_without_failing
t_run "the firmware tool reports the wireless blobs" test_the_firmware_tool_reports_the_wireless_blobs
t_run "the docs no longer claim a bridge" test_the_docs_no_longer_claim_a_bridge
t_run "the Phase 22 backlog is carried forward" test_the_phase22_backlog_is_carried_forward
t_run "the earlier phases still pass" test_the_earlier_phases_still_pass

echo
t_summary
