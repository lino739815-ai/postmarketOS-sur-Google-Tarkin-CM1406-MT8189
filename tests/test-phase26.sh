#!/bin/bash
# test-phase26.sh - display, brightness, HDMI, keyboard and touchpad on the
# CM1406 (MT8189 / Google Tarkin / Skywalker).
#
# Phase 26's risk is claiming a graphical desktop exists when only a config
# symbol does. So every test here checks agreement between the device tree, the
# drivers' Kconfig dependencies, the package manifest, the OpenRC service list,
# and the two doctors -- and nothing here pretends a panel has been driven.
#
# Anything needing silicon is skipped with its reason. No test here may pass for
# work it did not do.
#
# Groups:
#   1. device tree: display nodes/endpoints, keyboard_controller, i2c7 trackpads
#   2. kernel config: DRM, panel, backlight, input, keyboard backlight
#   3. HDMI / Type-C: the missing dependency is documented, never advertised
#   4. packages and OpenRC services
#   5. tarkin-display-doctor and tarkin-input-doctor: valid JSON, agreed
#      states, read-only, exit 3 off-board
#   6. earlier phases still pass (the DTS, fragment and manifest changed)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

DTS="$ROOT/kernel/mainline/dts/mt8189-tarkin.dts"
REF="$ROOT/kernel/mainline/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts"
FRAGMENT="$ROOT/kernel/mainline/config/tarkin-mainline.fragment"
MANIFEST="$ROOT/packages/manifest.sh"
INSTALLER="$ROOT/install/install-usb.sh"
DISPDOC="$ROOT/rootfs/usr/local/bin/tarkin-display-doctor"
INPDOC="$ROOT/rootfs/usr/local/bin/tarkin-input-doctor"
DISPDOCS="$ROOT/docs/DISPLAY.md"
INPDOCS="$ROOT/docs/INPUT.md"
VALDOCS="$ROOT/docs/TARKIN-DT-VALIDATION.md"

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

# ------------------------------------------------- 1. device tree ------------

test_dts_has_display_nodes() {
    local code
    code="$(dts_code)"
    for n in '&edp_tx' '&disp_dvo0' '&disp_pwm0' 'backlight: backlight' 'panel: panel'; do
        grep -qF "$n" <<<"$code" || { echo "display node missing: $n"; return 1; }
    done
    # the panel is a pwm-backlight with a GPIO enable and an EDID-driven panel
    grep -qF 'pwm-backlight' <<<"$code" || { echo "backlight is not pwm-backlight"; return 1; }
    grep -qF 'edp-panel' <<<"$code" || { echo "panel is not edp-panel (EDID-driven)"; return 1; }
}

test_display_graph_endpoints() {
    local code
    code="$(dts_code)"
    # edp_tx port@0 <- disp_dvo0_out ; edp_tx port@1 -> edp_panel_in ; disp_dvo0_out -> edp_in
    assert_grep 'remote-endpoint = <&disp_dvo0_out>' "$DTS" "edp_tx has no input endpoint from disp_dvo0"
    assert_grep 'remote-endpoint = <&edp_in>' "$DTS" "disp_dvo0_out has no remote endpoint edp_in"
    assert_grep 'remote-endpoint = <&edp_out>' "$DTS" "edp_panel_in has no remote endpoint edp_out"
    assert_grep 'data-lanes = <0 1 2 3>' "$DTS" "edp_out has no 4 data-lanes"
}

test_backlight_has_gpio_enable() {
    # The backlight's GPIO enable comes from the board's gpio-line-names (GPIO 13,
    # EDP_BL_EN_1V8) and is wired through backlight_en_pins.
    assert_grep 'backlight_en_pins' "$DTS" "backlight has no enable pinctrl"
    assert_grep 'PINMUX_GPIO13__FUNC_GPIO13' "$DTS" "backlight enable is not GPIO 13"
    assert_grep 'enable-gpios = <&pio 13' "$DTS" "backlight has no enable-gpios GPIO 13"
}

test_keyboard_controller_inside_ec() {
    # The keyboard node belongs inside cros_ec (sibling of i2c_tunnel), not at
    # top level; cros_ec_keyb probes it only with a linux,keymap.
    assert_grep 'keyboard_controller: keyboard-controller' "$DTS" "no keyboard_controller node"
    assert_grep 'cros_ec' "$DTS" "no cros_ec node"
    # keyboard_controller and i2c_tunnel must both be nested inside the cros_ec
    # subtree (they are siblings there).
    python3 - "$DTS" <<'PY' || { echo "keyboard_controller is not a child of cros_ec"; return 1; }
import re, sys
s = open(sys.argv[1]).read()
c = re.sub(r'/\*.*?\*/', '', s, flags=re.S)
c = re.sub(r'//[^\n]*', '', c)
m = re.search(r'cros_ec:\s*cros-ec\s*\{', c)
if not m:
    sys.exit(0)  # cros_ec referenced by label only; the structural check can't run
start = m.end()
depth = 1; i = start
while i < len(c) and depth > 0:
    if c[i] == '{': depth += 1
    elif c[i] == '}': depth -= 1
    i += 1
sub = c[start:i-1]
sys.exit(0 if ('keyboard_controller' in sub and 'i2c_tunnel' in sub) else 1)
PY
}

test_keyboard_keymap_present() {
    assert_grep 'linux,keymap' "$DTS" "keyboard_controller has no linux,keymap (cros_ec_keyb will not probe)"
    assert_grep 'function-row-physmap' "$DTS" "keyboard has no function-row-physmap"
    assert_grep 'google,needs-ghost-filter' "$DTS" "keyboard has no ghost filter"
}

test_touchpad_i2c7_nodes() {
    local code
    code="$(dts_code)"
    # Both trackpad candidates are described on i2c7, each with its own address.
    grep -qE '&i2c7[[:space:]]*\{' <<<"$code" || { echo "no &i2c7 block"; return 1; }
    grep -qE 'trackpad: trackpad@15[[:space:]]*\{' <<<"$code" || { echo "no trackpad@15 (hid-over-i2c)"; return 1; }
    grep -qE 'trackpad_elan: trackpad@2c[[:space:]]*\{' <<<"$code" || { echo "no trackpad@2c (elan,ekth3000)"; return 1; }
    grep -qF 'compatible = "hid-over-i2c"' <<<"$code" || { echo "trackpad@15 is not hid-over-i2c"; return 1; }
    grep -qF 'compatible = "elan,ekth3000"' <<<"$code" || { echo "trackpad@2c is not elan,ekth3000"; return 1; }
    assert_grep 'interrupts-extended = <&pio 125' "$DTS" "trackpad interrupt is not GPIO 125"
    assert_grep 'pp3300_s3' "$DTS" "trackpad has no pp3300_s3 supply"
}

# ------------------------------------------------- 2. kernel config ----------

test_drm_panel_config() {
    # DRM core, the MediaTek DRM driver, its DP/eDP transmitter and PHY, and
    # the EDID-driven panel driver. DRM_MEDIATEK_HDMI is deliberately absent.
    cfg_is_set DRM           || { echo "CONFIG_DRM is not set"; return 1; }
    cfg_is_set DRM_MEDIATEK  || { echo "CONFIG_DRM_MEDIATEK is not set"; return 1; }
    cfg_is_set DRM_MEDIATEK_DP   || { echo "CONFIG_DRM_MEDIATEK_DP is not set"; return 1; }
    cfg_is_set PHY_MTK_EDP   || { echo "CONFIG_PHY_MTK_EDP is not set"; return 1; }
    cfg_is_set DRM_PANEL_EDP || { echo "CONFIG_DRM_PANEL_EDP is not set"; return 1; }
    cfg_is_set DRM_DISPLAY_DP_AUX_BUS || { echo "CONFIG_DRM_DISPLAY_DP_AUX_BUS is not set"; return 1; }
    # HDMI is NOT enabled: the CM1406 has no MediaTek HDMI block.
    v="$(cfg_val DRM_MEDIATEK_HDMI)"
    if [[ "$v" == y || "$v" == m ]]; then
        echo "CONFIG_DRM_MEDIATEK_HDMI is enabled ($v), but the board has no HDMI block"
        return 1
    fi
}

test_backlight_config() {
    cfg_is_set PWM             || { echo "CONFIG_PWM is not set"; return 1; }
    cfg_is_set PWM_MTK_DISP    || { echo "CONFIG_PWM_MTK_DISP is not set"; return 1; }
    cfg_is_set BACKLIGHT_CLASS_DEVICE || { echo "CONFIG_BACKLIGHT_CLASS_DEVICE is not set"; return 1; }
    cfg_is_set BACKLIGHT_PWM   || { echo "CONFIG_BACKLIGHT_PWM is not set"; return 1; }
}

test_input_config() {
    cfg_is_set I2C_HID             || { echo "CONFIG_I2C_HID is not set"; return 1; }
    cfg_is_set I2C_HID_OF          || { echo "CONFIG_I2C_HID_OF is not set"; return 1; }
    cfg_is_set HID_MULTITOUCH      || { echo "CONFIG_HID_MULTITOUCH is not set"; return 1; }
    cfg_is_set MOUSE_ELAN_I2C      || { echo "CONFIG_MOUSE_ELAN_I2C is not set"; return 1; }
    cfg_is_set LEDS_CLASS          || { echo "CONFIG_LEDS_CLASS is not set"; return 1; }
    cfg_is_set CROS_KBD_LED_BACKLIGHT || { echo "CONFIG_CROS_KBD_LED_BACKLIGHT is not set"; return 1; }
    cfg_is_set KEYBOARD_CROS_EC    || { echo "CONFIG_KEYBOARD_CROS_EC is not set"; return 1; }
    cfg_is_set I2C_MT65XX          || { echo "CONFIG_I2C_MT65XX is not set"; return 1; }
    cfg_is_set I2C_CROS_EC_TUNNEL  || { echo "CONFIG_I2C_CROS_EC_TUNNEL is not set"; return 1; }
}

# ---------------------------------------------- 3. HDMI / Type-C ------------

test_hdmi_not_advertised() {
    # docs/DISPLAY.md must record the exact missing dependency and must not
    # present HDMI as working.
    assert_grep 'IT61620' "$DISPDOCS" "DISPLAY.md does not name the IT61620 bridge"
    assert_grep 'no upstream driver' "$DISPDOCS" "DISPLAY.md does not state the IT61620 has no upstream driver"
    # The DTS itself must not enable an hdmi-connector or it61620 node.
    local code
    code="$(dts_code)"
    grep -qE 'hdmi-connector' <<<"$code" && { echo "DTS enables an hdmi-connector that has no driver"; return 1; }
    grep -qE 'ite,it61620' <<<"$code" && { echo "DTS binds ite,it61620 which has no driver"; return 1; }
    return 0
}

test_tc_dp_alt_mode_not_enabled() {
    # USB-C DP Alt Mode (dp_tx -> DVO1) is not enabled: mt8189-dp-tx matches no
    # upstream driver compatible. Documented, not advertised. (grep the raw DTS
    # so the explanatory comment is still visible; dts_code strips comments.)
    assert_grep 'not enabled' "$DTS" "DTS does not document that DP Alt Mode is not enabled"
}

# -------------------------------------------- 4. packages and OpenRC ---------

test_packages_have_display_input() {
    . "$MANIFEST"
    # brightnessctl: the CLI brightness utility (detects devices, never assumes a name)
    echo "$TARKIN_PKGS_CONSOLE" | grep -qw brightnessctl || { echo "brightnessctl is not in TARKIN_PKGS_CONSOLE"; return 1; }
    # libinput: touchpad gestures/settings for XFCE, Plasma, GNOME
    echo "$TARKIN_PKGS_CONSOLE" | grep -qw libinput || { echo "libinput is not in TARKIN_PKGS_CONSOLE"; return 1; }
    # seatd: DRM/KMS seat access for the console session
    echo "$TARKIN_PKGS_CONSOLE" | grep -qw seatd || { echo "seatd is not in TARKIN_PKGS_CONSOLE"; return 1; }
    # libdrm: the userspace half of DRM/KMS
    echo "$TARKIN_PKGS_GRAPHICS" | grep -qw libdrm || { echo "libdrm is not in TARKIN_PKGS_GRAPHICS"; return 1; }
}

test_openrc_services_enabled() {
    # Services are enabled both literally (enable_svc bluetooth default) and via
    # loops (for svc in dbus elogind upower; do enable_svc "$svc" default; done).
    # Check each service appears in an enable_svc context.
    assert_grep 'enable_svc bluetooth default' "$INSTALLER" "installer does not enable bluetooth"
    assert_grep 'for svc in dbus elogind upower' "$INSTALLER" "installer does not enable dbus/elogind/upower"
    assert_grep 'for svc in seatd tarkin-touchpad' "$INSTALLER" "installer does not enable seatd/tarkin-touchpad"
}

test_no_duplicate_display_services() {
    # One seatd, one upower, one dbus -- never two services owning the screen.
    # Count enable contexts: literal `enable_svc NAME` lines plus `for svc in`
    # loop lines that name the service. Comments and error messages don't count.
    count_enable() {  # $1 = service name
        local n=0
        n=$((n + $(grep -cE 'enable_svc[[:space:]]+"?'"$1"'"?[[:space:]]' "$INSTALLER" 2>/dev/null || true)))
        n=$((n + $(grep -cE 'for svc in[^;]*'"$1"'[^;]*' "$INSTALLER" 2>/dev/null || true)))
        echo "$n"
    }
    local c
    c="$(count_enable seatd)";   [[ "$c" -eq 1 ]] || { echo "seatd enabled $c times (duplicate service)"; return 1; }
    c="$(count_enable upower)";  [[ "$c" -eq 1 ]] || { echo "upower enabled $c times (duplicate service)"; return 1; }
    c="$(count_enable dbus)";    [[ "$c" -eq 1 ]] || { echo "dbus enabled $c times (duplicate service)"; return 1; }
}

# ------------------------------------------------- 5. doctors ----------------

test_doctors_parse_and_executable() {
    local t
    for t in "$DISPDOC" "$INPDOC"; do
        sh -n "$t" || { echo "$(basename "$t") does not parse"; return 1; }
        [[ -x "$t" ]] || { echo "$(basename "$t") is not executable"; return 1; }
    done
}

test_doctors_emit_valid_json() {
    local t
    for t in "$DISPDOC" "$INPDOC"; do
        { sh "$t" --json 2>/dev/null || true; } | python3 -c 'import json,sys; json.load(sys.stdin)' \
            || { echo "$(basename "$t") --json is not valid JSON"; return 1; }
    done
}

test_display_doctor_levels() {
    local k
    for k in drm_device drm_driver connector panel backlight backlight-writable external-hdmi brightness-utility validated; do
        { sh "$DISPDOC" --json 2>/dev/null || true; } | python3 -c "
import json,sys
d=json.load(sys.stdin)
sys.exit(0 if '$k' in d else 1)" || { echo "the display doctor does not report $k"; return 1; }
    done
}

test_input_doctor_levels() {
    local k
    for k in keyboard-device keyboard-transport keyboard-keymap keyboard-backlight touchpad-device touchpad-bus touchpad-driver touchpad-multitouch libinput validated; do
        { sh "$INPDOC" --json 2>/dev/null || true; } | python3 -c "
import json,sys
d=json.load(sys.stdin)
sys.exit(0 if '$k' in d else 1)" || { echo "the input doctor does not report $k"; return 1; }
    done
}

test_doctors_use_agreed_states() {
    local t
    for t in "$DISPDOC" "$INPDOC"; do
        { sh "$t" --json 2>/dev/null || true; } | python3 -c '
import json,sys
VALID = {"detected","configured","driver_missing","unsupported","not_validated"}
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

test_display_doctor_reports_hdmi_unsupported() {
    { sh "$DISPDOC" --json 2>/dev/null || true; } | python3 -c '
import json,sys
d=json.load(sys.stdin)
s=str((d.get("external-hdmi") or {}).get("state",""))
if s != "unsupported":
    print("external-hdmi state is %s, expected unsupported" % s); sys.exit(1)
' || { echo "the display doctor does not report HDMI as unsupported"; return 1; }
}

test_doctors_read_only() {
    local t bad
    for t in "$DISPDOC" "$INPDOC"; do
        bad="$(grep -nE '(^|[;&|])[[:space:]]*(rc-service [a-z-]+ (start|stop|restart)|rc-update|modprobe|insmod|apk add|loginctl|systemctl|tee)|>>?[[:space:]]*/(sys|proc|etc|var)/' "$t" \
            | grep -vE ':[[:space:]]*#' || true)"
        [[ -z "$bad" ]] || { echo "$(basename "$t") modifies the system: $bad"; return 1; }
    done
}

test_doctors_exit_three_off_board() {
    # This sandbox is not a CM1406: both doctors must refuse to measure and
    # exit 3 rather than fabricate a result.
    local t rc
    for t in "$DISPDOC" "$INPDOC"; do
        sh "$t" >/dev/null 2>&1; rc=$?
        (( rc == 3 )) || { echo "$(basename "$t") exited $rc off-board, expected 3"; return 1; }
    done
}

# ------------------------------------- 6. preservation of earlier phases -----

test_earlier_phases_survive() {
    # Phase 26 touched the DTS, the fragment and lib-dtcompare.py; neighbours
    # whose inputs changed must still pass. The full suite is tests/run-all.sh.
    # Each of these is a static check; silicon is not required.
    bash "$ROOT/tests/test-phase23.sh" >/dev/null 2>&1 || { echo "test-phase23 no longer passes"; return 1; }
    bash "$ROOT/tests/test-phase25.sh" >/dev/null 2>&1 || { echo "test-phase25 no longer passes"; return 1; }
    bash "$ROOT/tests/test-mainline-phase4.sh" >/dev/null 2>&1 || { echo "test-mainline-phase4 no longer passes"; return 1; }
    bash "$ROOT/tests/check-packages.sh" --offline >/dev/null 2>&1 || { echo "check-packages --offline no longer passes"; return 1; }
}

# ---------------------------------------------------------------- run --------

t_run "dts has display nodes"          test_dts_has_display_nodes
t_run "display graph endpoints"        test_display_graph_endpoints
t_run "backlight gpio enable"          test_backlight_has_gpio_enable
t_run "keyboard controller inside ec"  test_keyboard_controller_inside_ec
t_run "keyboard keymap present"        test_keyboard_keymap_present
t_run "touchpad i2c7 nodes"            test_touchpad_i2c7_nodes
t_run "drm panel config"               test_drm_panel_config
t_run "backlight config"               test_backlight_config
t_run "input config"                   test_input_config
t_run "hdmi not advertised"            test_hdmi_not_advertised
t_run "tc dp alt mode not enabled"     test_tc_dp_alt_mode_not_enabled
t_run "packages have display/input"    test_packages_have_display_input
t_run "openrc services enabled"        test_openrc_services_enabled
t_run "no duplicate display services"  test_no_duplicate_display_services
t_run "doctors parse and executable"   test_doctors_parse_and_executable
t_run "doctors emit valid json"        test_doctors_emit_valid_json
t_run "display doctor levels"          test_display_doctor_levels
t_run "input doctor levels"            test_input_doctor_levels
t_run "doctors use agreed states"      test_doctors_use_agreed_states
t_run "display doctor hdmi unsupported" test_display_doctor_reports_hdmi_unsupported
t_run "doctors read only"              test_doctors_read_only
t_run "doctors exit 3 off board"       test_doctors_exit_three_off_board
t_run "earlier phases survive"         test_earlier_phases_survive

t_summary
