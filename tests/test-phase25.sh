#!/bin/bash
# test-phase25.sh - battery, cpufreq, thermal and suspend on the CM1406.
#
# Phase 25's risk is not "did the file get written". It is three specific ways
# to lie about a power stack:
#
#   1. claiming a battery when only a device node exists (the gauge is behind
#      the EC's I2C tunnel; a node that binds and reads nothing is not a
#      battery);
#   2. claiming thermal protection when the cooling maps point at devices that
#      cannot throttle (a passive trip whose cooling-device does nothing is
#      worse than no trip: it looks safe);
#   3. claiming suspend because /sys/power/state lists a state. On MT8189 there
#      is no PSCI SYSTEM_SUSPEND, so "mem is absent" is NORMAL, and the only
#      honest evidence is a recorded successful cycle.
#
# So the tests check agreement between the device tree, the drivers' actual
# of_match tables and Kconfig dependencies, plus the two doctors' refusal to
# overclaim.
#
# Five groups:
#   1. the battery/charger topology matches the board and upstream drivers;
#   2. the thermal and cpufreq wiring is internally consistent and every
#      cooling device is a real one;
#   3. suspend is described the way the firmware actually supports it;
#   4. kernel config and package dependencies;
#   5. the doctors are honest, read-only, and the earlier phases still pass.
#
# Anything needing silicon is skipped with its reason. No test here may pass for
# work it did not do.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

DTS="$ROOT/kernel/mainline/dts/mt8189-tarkin.dts"
REF="$ROOT/kernel/mainline/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts"
QTHERM="$ROOT/kernel/mainline/dts/reference/quigon/mt8189-quigon-thermal.dtsi"
QSUSP="$ROOT/kernel/mainline/dts/reference/quigon/mt8189-quigon-suspend.dtsi"
FRAGMENT="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
MANIFEST="$ROOT/packages/manifest.sh"
INSTALLER="$ROOT/install/install-usb.sh"
PWRDOC="$ROOT/rootfs/usr/local/bin/tarkin-power-doctor"
SUSPDOC="$ROOT/rootfs/usr/local/bin/tarkin-suspend-doctor"
UPOWER="$ROOT/rootfs/etc/init.d/upower"
DOC="$ROOT/docs/POWER.md"
REPORT="$ROOT/docs/PHASE25-REPORT.md"

dts_code() { python3 - "$DTS" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
s = re.sub(r'/\*.*?\*/', '', s, flags=re.S)
s = re.sub(r'//[^\n]*', '', s)
print(s)
PY
}

cfg_val() { grep -E "^CONFIG_$1=" "$FRAGMENT" | tail -1 | cut -d= -f2-; }
cfg_is_set() { local v; v="$(cfg_val "$1")"; [[ "$v" == y || "$v" == m ]]; }
cfg_is_off() { grep -qxE "# CONFIG_$1 is not set" "$FRAGMENT"; }

# ------------------------------------------------- 1. battery and charging ----

test_the_battery_is_where_the_board_puts_it() {
	# ChromeOS deletes the 0x0b node and keeps 0x0f on the EC's I2C tunnel.
	# Both facts are in the verbatim reference DTS, so the board file can be
	# checked against it rather than against memory.
	assert_grep '/delete-node/ sbs-battery@b' "$REF" "the reference no longer deletes the 0x0b node"
	assert_grep 'reg = <0xf>' "$REF" "the reference battery is not at 0x0f"
	# and our own tree must agree on the address
	python3 - "$DTS" <<'PY' || return 1
import re, sys
s = re.sub(r'/\*.*?\*/', '', open(sys.argv[1]).read(), flags=re.S)
m = re.search(r'battery: sbs-battery@f \{(.*?)\};', s, re.S)
if not m:
    print("no battery: sbs-battery@f node"); sys.exit(1)
if 'sbs,sbs-battery' not in m.group(1):
    print("the node is not sbs,sbs-battery"); sys.exit(1)
if not re.search(r'reg = <0xf>', m.group(1)):
    print("the node is not at 0x0f"); sys.exit(1)
PY
}

test_the_battery_sits_on_the_ec_tunnel() {
	# The parent chain is the whole point: an SBS gauge on an AP I2C bus would
	# be a different board. cros_ec -> i2c-tunnel(remote bus 4) -> battery.
	python3 - "$DTS" <<'PY' || return 1
import re, sys
s = re.sub(r'/\*.*?\*/', '', open(sys.argv[1]).read(), flags=re.S)
for need in ('google,cros-ec-spi', 'google,cros-ec-i2c-tunnel', 'google,remote-bus = <4>'):
    if need not in s:
        print("missing %s" % need); sys.exit(1)
# the tunnel must be declared inside the cros_ec node, i.e. nested: check that
# the i2c-tunnel appears after the ec@0 opens and before the battery node.
ei = s.find('google,cros-ec-spi')
ti = s.find('google,cros-ec-i2c-tunnel')
bi = s.find('battery: sbs-battery@f')
if not (0 <= ei < ti < bi):
    print("the tunnel is not between the EC and the battery"); sys.exit(1)
PY
}

test_no_charger_node_is_invented() {
	# cros_ec_dev.c creates the charger platform device at runtime; there is no
	# compatible string for it in the device tree. A charger@ node here would
	# describe hardware that does not exist.
	local code
	code="$(dts_code)"
	if grep -qiE 'charger@|compatible = ".*(charger|sbs-charger|rt9[0-9]{3}|bq2[0-9]{3})"' <<<"$code"; then
		echo "a charger node was invented in the device tree"; return 1
	fi
	# ...and the tool must look for the names the driver actually creates
	assert_grep 'CROS_USBPD_CHARGER' "$PWRDOC" "the doctor does not look for the EC charger names"
}

test_the_supply_topology_is_not_faked() {
	# power-supplies/monitored-battery need a supply *node* to point at. This
	# board has none, so a phandle here would dangle. The absence has to be
	# deliberate and documented.
	local code
	code="$(dts_code)"
	if grep -qE 'power-supplies\s*=|monitored-battery\s*=' <<<"$code"; then
		echo "the DTS points a power-supplies/monitored-battery at a node that does not exist"
		return 1
	fi
	assert_grep 'monitored-battery' "$DOC" "docs/POWER.md does not explain why there is no supply wiring"
}

# ------------------------------------------------------- 2. thermal ----------

test_the_thermal_references_are_the_board_ones() {
	# The reference thermal DTSI is where the MT8189 numbers live. If it says
	# 85/115 and the docs say something else, one of them is wrong.
	assert_grep 'temperature = <85000>' "$QTHERM" "the reference passive trip is not 85 C"
	assert_grep 'temperature = <115000>' "$QTHERM" "the reference critical trip is not 115 C"
	assert_grep 'MT8189_MCU_BIG_CPU0' "$QTHERM" "the reference sensor ids changed"
	assert_grep 'MT8189_AP_GPU0' "$QTHERM" "the reference has no GPU sensor id"
	# our doc must carry the same numbers, not different ones
	assert_grep '85' "$DOC" "docs/POWER.md does not state the passive trip"
	assert_grep '115' "$DOC" "docs/POWER.md does not state the critical trip"
}

test_no_thermal_zone_is_invented() {
	# THE HARD RULE OF THIS PHASE. There is no MT8189 entry in lvts_thermal.c
	# and no MT8189_* sensor id in the upstream DT binding header, so a
	# thermal-zones block in our DTS would either not compile or would have to
	# invent sensor numbers. Neither is acceptable, so there must not be one --
	# and the absence must be explained.
	local code
	code="$(dts_code)"
	if grep -qE 'thermal-zones|thermal-sensors\s*=' <<<"$code"; then
		echo "the DTS declares a thermal zone for a sensor id that does not exist upstream"
		return 1
	fi
	if grep -qE 'MT8189_(MCU|AP)_' <<<"$code"; then
		echo "the DTS references an MT8189 LVTS sensor id that is not defined anywhere"
		return 1
	fi
	# the explanation has to be there, with the reason
	assert_grep 'no MT8189 entry' "$DOC" "docs/POWER.md does not explain why the thermal zones are absent"
	assert_grep 'lvts' "$DOC" "docs/POWER.md does not name the LVTS driver"
}

test_the_gpu_can_be_a_cooling_device() {
	# A cooling-map that names &gpu needs two things in the GPU node:
	# #cooling-cells, and an energy model -- which Panfrost builds from
	# dynamic-power-coefficient. Without the coefficient the cooling device
	# exists and throttles nothing measurable.
	local gpu
	gpu="$(dts_code | sed -n '/gpu: gpu@/,/^\t};/p')"
	grep -q '#cooling-cells = <2>' <<<"$gpu" || { echo "the GPU is not a cooling device"; return 1; }
	grep -q 'dynamic-power-coefficient' <<<"$gpu" \
		|| { echo "the GPU has no dynamic-power-coefficient, so its cooling device has no energy model"; return 1; }
	# and the value must be the one the reference port uses, not a guess
	assert_grep 'dynamic-power-coefficient = <1427>' "$QTHERM" "the reference coefficient changed"
	assert_grep 'dynamic-power-coefficient = <1427>' "$DTS" "our GPU coefficient differs from the reference"
}

test_the_cpufreq_driver_needs_no_invented_opp_table() {
	# mediatek-cpufreq-hw reads the frequency table out of the SoC's LUT
	# registers (mtk_cpu_create_freq_table -> readl on REG_FREQ_LUT_TABLE), so
	# there is no CPU OPP table to write and inventing one would be wrong.
	local code
	code="$(dts_code)"
	if grep -qE 'opp-table-cpu|cpu_opp_table' <<<"$code"; then
		echo "a CPU OPP table was invented; the MT8189 DVFS table lives in hardware"
		return 1
	fi
	assert_grep 'LUT' "$DOC" "docs/POWER.md does not explain where the CPU frequency table comes from"
}

# ------------------------------------------------------- 3. suspend ---------

test_suspend_is_s2idle_and_says_so() {
	# The DT value must be the one ChromeOS uses, character for character.
	assert_grep 'arm,psci-suspend-param = <0x020180ff>' "$QSUSP" "the reference s2idle param changed"
	assert_grep 'arm,psci-suspend-param = <0x020180ff>' "$DTS" "our s2idle param differs from the reference"
	assert_grep 'min-residency-us = <0xffffffff>' "$DTS" \
		"the s2idle state has a finite min-residency, so the idle governor would enter it at runtime"
	# and the tool must know that a missing "mem" is not a fault
	assert_grep 'no PSCI SYSTEM_SUSPEND' "$SUSPDOC" "the suspend doctor does not record why there is no mem state"
}

test_every_cpu_gets_the_sleep_state() {
	# A state defined but attached to no CPU is entered by nobody.
	local n
	n="$(dts_code | grep -cE 'cpu-idle-states = <&cpu_off_[lb] &cpu_s2idle>')"
	[[ "$n" == 8 ]] || { echo "$n of 8 CPUs carry the s2idle state"; return 1; }
}

test_suspend_is_never_advertised_beyond_the_evidence() {
	# The doctor must separate "armed" from "validated", and must not treat the
	# presence of a state string as proof.
	assert_grep 'not a suspend that completed\|NOT a completed\|does not mean a cycle' "$SUSPDOC" \
		"the suspend doctor does not warn that a listed state is not a completed cycle"
	assert_grep 'success' "$SUSPDOC" "the suspend doctor does not read the success counter"
	# No document may CLAIM suspend works. The check has to allow a sentence
	# that says the opposite ("no document claims verified suspend"), so it
	# looks for an assertion, not for the words.
	local bad
	bad="$(grep -niE 'suspend (works|is verified|is proven|has been validated)|suspend +verified|validated suspend' "$DOC" "$REPORT" 2>/dev/null \
		| grep -viE 'no document|never|not |nothing|nor ' || true)"
	[[ -z "$bad" ]] || { echo "a document asserts suspend works: $bad"; return 1; }
}

# ------------------------------------------------- 4. config and packages ----

test_the_power_kconfig_is_complete() {
	cfg_is_set BATTERY_SBS        || { echo "BATTERY_SBS is not m/y (no battery)"; return 1; }
	cfg_is_set CHARGER_CROS_USBPD || { echo "CHARGER_CROS_USBPD is not m/y (no AC reading)"; return 1; }
	# the `depends on` chain that silently drops the charger
	cfg_is_set CROS_USBPD_NOTIFY  || { echo "CROS_USBPD_NOTIFY is not set; CHARGER_CROS_USBPD depends on it"; return 1; }
	cfg_is_set MFD_CROS_EC_DEV    || { echo "MFD_CROS_EC_DEV is not set; CROS_USBPD_NOTIFY depends on it"; return 1; }
	assert_grep 'CHARGER_CROS_USBPD' "$FRAGMENT" "the charger dependency chain is not explained"
}

test_the_thermal_config_is_complete() {
	cfg_is_set THERMAL     || { echo "THERMAL is not set"; return 1; }
	cfg_is_set THERMAL_OF  || { echo "THERMAL_OF is not set (every zone depends on it)"; return 1; }
	cfg_is_set CPU_THERMAL || { echo "CPU_THERMAL is not set: trips would fire and throttle nothing"; return 1; }
	cfg_is_set MTK_LVTS_THERMAL || { echo "MTK_LVTS_THERMAL is not set"; return 1; }
	cfg_is_set DEVFREQ_THERMAL  || { echo "DEVFREQ_THERMAL is not set: the GPU cannot cool"; return 1; }
	cfg_is_set CPU_IDLE || { echo "CPU_IDLE is not set: the DT idle states are parsed by nothing"; return 1; }
}

test_no_kconfig_symbol_is_stated_twice() {
	# Two entries with different values is a configuration whose result depends
	# on which line the merge helper saw last. This was a real duplicate
	# (MTK_SCPSYS_PM_DOMAINS) until this phase removed it.
	local d
	d="$(grep -oE '^CONFIG_[A-Z0-9_]+' "$FRAGMENT" | sort | uniq -d)"
	[[ -z "$d" ]] || { echo "duplicate symbols in the fragment: $d"; return 1; }
}

test_nothing_forbids_thermal_protection() {
	# The system must never disable kernel thermal protection. A cmdline that
	# asks for it, or a config that turns the core off, is the failure.
	local code
	code="$(dts_code)"
	if grep -qE 'thermal\.force_power_on|thermal\.disable_thermal' <<<"$code"; then
		echo "the device tree disables thermal protection"; return 1
	fi
	assert_grep 'CONFIG_CMDLINE=""' "$FRAGMENT" "the command line is not empty; a thermalopt could slip in"
	grep -qE 'thermal\.(disable_thermal|force_power_on)' <<<"$(grep -E '^CONFIG_CMDLINE=' "$FRAGMENT")" \
		&& { echo "the command line disables thermal protection"; return 1; }
	cfg_is_off THERMAL || true   # not set to anything odd
	[[ -z "$(cfg_val THERMAL)" || "$(cfg_val THERMAL)" != n ]] || { echo "THERMAL is explicitly off"; return 1; }
}

test_the_power_packages_are_declared() {
	assert_grep '^upower$' "$MANIFEST" "upower is not installed"
	assert_grep '^dbus-openrc$' "$MANIFEST" "dbus-openrc is not installed (upowerd needs the bus)"
	assert_grep '^lm-sensors$' "$MANIFEST" "lm-sensors is not installed"
	assert_grep 'dbus-openrc:main/dbus' "$MANIFEST" "dbus-openrc is not declared as a subpackage"
	assert_grep 'elogind-openrc:community/elogind' "$MANIFEST" "elogind-openrc is not declared as a subpackage"
	# the four daemons that must NOT be installed, and the reason
	assert_grep 'power-profiles-daemon' "$MANIFEST" "the manifest does not record why ppd is excluded"
	assert_grep 'thermald' "$MANIFEST" "the manifest does not record why thermald is excluded"
}

test_upower_has_a_service_because_alpine_ships_none() {
	# community/upower builds a systemd unit only: no -openrc subpackage, no
	# /etc/init.d/upower. Without this file the daemon installs and never runs.
	[[ -x "$UPOWER" ]] || { echo "rootfs/etc/init.d/upower is missing or not executable"; return 1; }
	sh -n "$UPOWER" || { echo "the upower service does not parse"; return 1; }
	assert_grep 'need dbus' "$UPOWER" "the upower service does not wait for the system bus"
	assert_grep 'systemd' "$UPOWER" "the upower service does not record why it exists"
	# the installer must enable it, and dbus before it
	assert_grep 'for svc in dbus elogind upower' "$INSTALLER" "the installer does not enable the power services"
}

# ------------------------------------------------------- 5. the doctors ------

test_both_doctors_emit_valid_json() {
	local t
	for t in "$PWRDOC" "$SUSPDOC"; do
		sh -n "$t" || { echo "$(basename "$t") does not parse"; return 1; }
		[[ -x "$t" ]] || { echo "$(basename "$t") is not executable"; return 1; }
		{ sh "$t" --json 2>/dev/null || true; } | python3 -c 'import json,sys; json.load(sys.stdin)' \
			|| { echo "$(basename "$t") --json is not valid JSON"; return 1; }
	done
}

test_the_power_doctor_covers_every_required_level() {
	local k
	for k in battery charger ac_online capacity cpufreq cpu_frequencies thermal_zones cooling_devices gpu_pm suspend wakeup_sources; do
		{ sh "$PWRDOC" --json 2>/dev/null || true; } | python3 -c "
import json,sys
d=json.load(sys.stdin)
sys.exit(0 if '$k' in d else 1)" || { echo "the power doctor does not report $k"; return 1; }
	done
}

test_the_suspend_doctor_covers_every_required_level() {
	local k
	for k in sleep_states idle_states ec power_domains usb wakeup_sources known_blockers validation; do
		{ sh "$SUSPDOC" --json 2>/dev/null || true; } | python3 -c "
import json,sys
d=json.load(sys.stdin)
sys.exit(0 if '$k' in d else 1)" || { echo "the suspend doctor does not report $k"; return 1; }
	done
}

test_neither_doctor_claims_a_result_it_did_not_measure() {
	# A battery node is not a battery; a listed state is not a suspend.
	{ sh "$PWRDOC" --json 2>/dev/null || true; } | python3 -c '
import json,sys
d=json.load(sys.stdin)
s=str((d.get("suspend") or {}).get("state",""))
if s == "ok":
    print("the power doctor calls a listed sleep state ok"); sys.exit(1)
' || return 1
	{ sh "$SUSPDOC" --json 2>/dev/null || true; } | python3 -c '
import json,sys
d=json.load(sys.stdin)
v=d.get("validation") or {}
if str(v.get("state")) in ("ok","validated") and int(v.get("success") or 0) == 0:
    print("the suspend doctor claims validated without a successful cycle"); sys.exit(1)
' || return 1
	return 0
}

test_the_doctors_never_write_anything() {
	# A diagnostic that repairs is not a diagnostic. These verbs, in command
	# position, are the ones a "helpful" power tool grows -- above all
	# "echo s2idle > /sys/power/state", which would suspend the machine the
	# user is reading the report on.
	local t bad
	for t in "$PWRDOC" "$SUSPDOC"; do
		bad="$(grep -nE '(^|[;&|])[[:space:]]*(rc-service [a-z-]+ (start|stop|restart)|rc-update|modprobe|insmod|apk add|loginctl|systemctl|tee|cpupower|sensors-detect)|>>?[[:space:]]*/(sys|proc|etc|var)/' "$t" \
			| grep -vE ':[[:space:]]*#' || true)"
		[[ -z "$bad" ]] || { echo "$(basename "$t") modifies the system: $bad"; return 1; }
	done
	return 0
}

test_the_doctors_distinguish_unknown_from_missing() {
	local t
	for t in "$PWRDOC" "$SUSPDOC"; do
		{ sh "$t" --json 2>/dev/null || true; } | python3 -c '
import json,sys
VALID = {"ok","available","missing","unknown","n/a","not performed","incomplete","validated"}
d = json.load(sys.stdin)
states = set()
def collect(o):
    if isinstance(o, dict):
        for k, v in o.items():
            if k == "state": states.add(str(v))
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

test_the_doctors_report_off_board_without_failing() {
	local t rc
	for t in "$PWRDOC" "$SUSPDOC"; do
		sh "$t" >/dev/null 2>&1
		rc=$?
		(( rc == 3 )) || { echo "$(basename "$t") exited $rc off-board, expected 3"; return 1; }
	done
}

test_the_backlog_and_earlier_phases_survive() {
	# Phase 24 and 23 are the neighbours whose inputs this phase touched (the
	# fragment, the DTS, the manifest). The full suite is tests/run-all.sh.
	# Exit 77 means "this machine could not host the test" -- no network, or a
	# GitHub rate limit on test-phase23's upstream probe. Phase 24's wrapper got
	# this right and this one did not: the very first run of the suite after
	# phase 25 was committed failed here on a throttled runner, reporting that
	# phase 23 "now fails" when it had simply skipped one test. A skip is not a
	# regression, and pretending otherwise is the same false red this project
	# spent four CI runs removing from the probe itself.
	local t rc
	for t in test-phase24.sh test-phase23.sh test-packages.sh test-install-phases.sh; do
		bash "$ROOT/tests/$t" >/dev/null 2>&1
		rc=$?
		case "$rc" in
			0) : ;;
			77) echo "$t skipped (this machine cannot host it)" ;;
			*) echo "$t now fails (exit $rc)"; return 1 ;;
		esac
	done
}

test_the_video_backlog_is_carried_forward() {
	[[ -s "$REPORT" ]] || { echo "docs/PHASE25-REPORT.md is missing"; return 1; }
	assert_grep 'video_decoder@16000000' "$REPORT" "the missing decoder node is not carried forward"
	assert_grep 'scp.img' "$REPORT" "the unconfirmed SCP firmware is not carried forward"
	assert_grep 'libva-v4l2_request' "$REPORT" "the unbuilt VA-API patch is not carried forward"
}

echo "== power management (Phase 25, offline)"
t_run "the battery is where the board puts it"          test_the_battery_is_where_the_board_puts_it
t_run "the battery sits on the EC tunnel"               test_the_battery_sits_on_the_ec_tunnel
t_run "no charger node is invented"                     test_no_charger_node_is_invented
t_run "the supply topology is not faked"                test_the_supply_topology_is_not_faked
t_run "the thermal references are the board ones"       test_the_thermal_references_are_the_board_ones
t_run "no thermal zone is invented"                     test_no_thermal_zone_is_invented
t_run "the GPU can be a cooling device"                 test_the_gpu_can_be_a_cooling_device
t_run "cpufreq needs no invented OPP table"             test_the_cpufreq_driver_needs_no_invented_opp_table
t_run "suspend is s2idle and says so"                   test_suspend_is_s2idle_and_says_so
t_run "every CPU gets the sleep state"                  test_every_cpu_gets_the_sleep_state
t_run "suspend is never advertised beyond the evidence" test_suspend_is_never_advertised_beyond_the_evidence
t_run "the power Kconfig is complete"                   test_the_power_kconfig_is_complete
t_run "the thermal config is complete"                  test_the_thermal_config_is_complete
t_run "no Kconfig symbol is stated twice"               test_no_kconfig_symbol_is_stated_twice
t_run "nothing forbids thermal protection"              test_nothing_forbids_thermal_protection
t_run "the power packages are declared"                 test_the_power_packages_are_declared
t_run "upower has a service because Alpine ships none"  test_upower_has_a_service_because_alpine_ships_none
t_run "both doctors emit valid JSON"                    test_both_doctors_emit_valid_json
t_run "the power doctor covers every level"             test_the_power_doctor_covers_every_required_level
t_run "the suspend doctor covers every level"           test_the_suspend_doctor_covers_every_required_level
t_run "neither doctor claims an unmeasured result"      test_neither_doctor_claims_a_result_it_did_not_measure
t_run "the doctors never write anything"                test_the_doctors_never_write_anything
t_run "the doctors distinguish unknown from missing"    test_the_doctors_distinguish_unknown_from_missing
t_run "the doctors report off-board without failing"    test_the_doctors_report_off_board_without_failing
t_run "the backlog and earlier phases survive"          test_the_backlog_and_earlier_phases_survive
t_run "the video backlog is carried forward"            test_the_video_backlog_is_carried_forward

echo
t_summary
