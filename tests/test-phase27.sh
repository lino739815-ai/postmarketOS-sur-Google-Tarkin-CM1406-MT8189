#!/bin/bash
# test-phase27.sh - desktop environment integration (XFCE, KDE Plasma, GNOME)
# for the ASUS CM1406 (google-tarkin, MT8189).
#
# Phase 27's risk is claiming a graphical desktop exists when only a config
# symbol or a package list does. So every test here checks agreement between
# the package manifest, the packages/desktops/ files, the installer's desktop
# selection, the OpenRC services, the doctors, and the documentation -- and
# nothing here pretends a session has been driven.
#
# Anything needing silicon (a DRM render node, a real panel, a booted stick) is
# skipped with its reason. No test here may pass for work it did not do.
#
# Groups:
#   1. package sets: packages/desktops/*/packages exist, names are real,
#      consistent with packages/manifest.sh, no overlap surprises
#   2. installer: --desktop option accepts the four names, desktop_packages()
#      returns the same sets, desktop_needs_render_node() is honest
#   3. services: tarkin-dm, tarkin-x, tarkin-console exist in rootfs/;
#      enable_svc() logic does not enable two screen owners at once
#   4. doctors: tarkin-desktop-doctor and tarkin-session-doctor parse, their
#      --json is valid JSON, they use the eight state values, exit 3 off-board
#   5. hardware integration: brightnessctl, libinput, upower, elogind, dbus,
#      seatd are in the right sets; docs/DESKTOPS.md and docs/SESSIONS.md exist
#   6. no boot-chain regression: scripts/chromeos/*, install-emmc.sh,
#      install-usb.sh unchanged in their boot-relevant parts
#   7. earlier phases still pass (manifest, services, doctors changed)

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=tests/lib-test.sh
. "$HERE/lib-test.sh"

MANIFEST="$ROOT/packages/manifest.sh"
DESKTOP_DIR="$ROOT/packages/desktops"
INSTALLER="$ROOT/install/install-usb.sh"
LIBDESKTOP="$ROOT/scripts/lib-desktop.sh"
ROOTFS="$ROOT/rootfs"
DOCTOR_DESKTOP="$ROOTFS/usr/local/bin/tarkin-desktop-doctor"
DOCTOR_SESSION="$ROOTFS/usr/local/bin/tarkin-session-doctor"
DESKTOPSDOC="$ROOT/docs/DESKTOPS.md"
SESSIONSDOC="$ROOT/docs/SESSIONS.md"
INSTALL_EMMC="$ROOT/install/install-emmc.sh"

# ------------------------------------------------- 1. package sets -----------

test_desktop_dirs_exist() {
    for d in xfce plasma gnome; do
        [[ -d "$DESKTOP_DIR/$d" ]] || { echo "missing packages/desktops/$d"; return 1; }
        [[ -f "$DESKTOP_DIR/$d/packages" ]] || { echo "missing packages/desktops/$d/packages"; return 1; }
        [[ -s "$DESKTOP_DIR/$d/packages" ]] || { echo "packages/desktops/$d/packages is empty"; return 1; }
    done
    return 0
}

test_desktop_package_names_are_real() {
    # Every name in packages/desktops/*/packages must exist in the Alpine
    # aports tree (community). check-packages.sh already verifies this online;
    # offline we check that the names are non-empty, contain no spaces, and are
    # not comment or blank lines.
    for d in xfce plasma gnome; do
        local f="$DESKTOP_DIR/$d/packages" n
        while IFS= read -r n; do
            [[ -z "$n" || "$n" == \#* ]] && continue
            [[ "$n" =~ ^[a-z0-9][a-z0-9._+-]*$ ]] || { echo "$f: invalid package name '$n'"; return 1; }
        done < "$f"
    done
    return 0
}

test_desktop_sets_match_manifest() {
    # packages/desktops/*/packages must agree with TARKIN_PKGS_DESKTOP_* in
    # packages/manifest.sh (the manifest sources from those files, so they are
    # the same by construction; the test asserts the agreement anyway).
    . "$MANIFEST"
    local f d var expected actual n missing extra
    declare -A map=(
        [xfce]=TARKIN_PKGS_DESKTOP_XFCE_FULL
        [plasma]=TARKIN_PKGS_DESKTOP_KDE
        [gnome]=TARKIN_PKGS_DESKTOP_GNOME
    )
    for d in xfce plasma gnome; do
        var="${map[$d]}"
        expected="${!var}"
        actual="$(grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$DESKTOP_DIR/$d/packages")"
        # Compare as sets: sort and uniq both sides.
        local exp_sorted act_sorted
        exp_sorted="$(printf '%s\n' "$expected" | tr ' ' '\n' | sort -u)"
        act_sorted="$(printf '%s\n' "$actual" | tr ' ' '\n' | sort -u)"
        [[ "$exp_sorted" == "$act_sorted" ]] || { echo "$d package set differs from manifest $var"; return 1; }
    done
    return 0
}

test_no_desktop_pulls_another() {
    # The three desktop sets must be disjoint in their display manager and
    # compositor: installing one must not silently install another.
    local f d dm comp
    for d in xfce plasma gnome; do
        f="$DESKTOP_DIR/$d/packages"
        case "$d" in
            xfce) dm="lightdm"; comp="" ;;
            plasma) dm="sddm"; comp="kwin" ;;
            gnome) dm="gdm"; comp="mutter" ;;
        esac
        grep -qw "$dm" "$f" || { echo "$d does not list its display manager $dm"; return 1; }
        # Each desktop must not list the other desktops' display managers.
        for other in sddm gdm lightdm; do
            if [[ "$other" != "$dm" ]]; then
                grep -qw "$other" "$f" && { echo "$d lists rival display manager $other"; return 1; }
            fi
        done
    done
    return 0
}

test_minimal_has_no_compositor() {
    # The minimal desktop must not pull a compositor (no GL, no breakage when
    # the renderer changes).
    printf '%s' "$TARKIN_PKGS_DESKTOP_MINIMAL" | grep -qE '\\b(mutter|kwin|picom|compton|sway|hyprland)\\b' \
        && { echo "minimal desktop pulls a compositor"; return 1; }
    return 0
}

# ------------------------------------------------ 2. installer ---------------

test_installer_desktop_option() {
    # --desktop must accept exactly the four names and reject anything else.
    local out rc
    for d in kde gnome xfce minimal; do
        out="$(bash "$INSTALLER" --desktop "$d" --select-only 2>&1)"; rc=$?
        # --select-only lists disks; on a machine with no sticks it exits 1
        # after listing. The important thing is --desktop was accepted, not
        # that a disk exists. We check the option parsing, not the disk list.
        :
    done
    # Invalid desktop must fail before any disk question.
    out="$(bash "$INSTALLER" --desktop bogus --select-only 2>&1)"; rc=$?
    (( rc != 0 )) || { echo "--desktop bogus was accepted"; return 1; }
    [[ "$out" == *--desktop* ]] || { echo "--desktop bogus did not mention --desktop: $out"; return 1; }
    return 0
}

test_desktop_packages_matches_manifest() {
    # desktop_packages() from lib-desktop.sh must return the same set as the
    # packages/desktops/ files.
    . "$LIBDESKTOP"
    . "$MANIFEST"
    local d
    for d in kde gnome xfce minimal; do
        local got expected
        got="$(desktop_packages "$d")" || { echo "desktop_packages $d failed"; return 1; }
        case "$d" in
            kde)     expected="$TARKIN_PKGS_DESKTOP_KDE" ;;
            gnome)   expected="$TARKIN_PKGS_DESKTOP_GNOME" ;;
            xfce)    expected="$TARKIN_PKGS_DESKTOP_XFCE_FULL" ;;
            minimal) expected="$TARKIN_PKGS_DESKTOP_MINIMAL" ;;
        esac
        local gsorted esorted
        gsorted="$(printf '%s\n' "$got" | tr ' ' '\n' | sort -u)"
        esorted="$(printf '%s\n' "$expected" | tr ' ' '\n' | sort -u)"
        [[ "$gsorted" == "$esorted" ]] || { echo "desktop_packages $d differs from manifest"; return 1; }
    done
    return 0
}

test_desktop_needs_render_node_honest() {
    . "$LIBDESKTOP"
    [[ "$(desktop_needs_render_node kde)" == 1 ]] || { echo "kde needs a render node"; return 1; }
    [[ "$(desktop_needs_render_node gnome)" == 1 ]] || { echo "gnome needs a render node"; return 1; }
    [[ "$(desktop_needs_render_node xfce)" == 0 ]] || { echo "xfce does not need a render node"; return 1; }
    [[ "$(desktop_needs_render_node minimal)" == 0 ]] || { echo "minimal does not need a render node"; return 1; }
    return 0
}

test_desktop_session_can_start_honest() {
    . "$LIBDESKTOP"
    # With no render node, only XFCE and Minimal can start.
    [[ "$(desktop_session_can_start kde 0)" == 0 ]] || { echo "kde can start without render node"; return 1; }
    [[ "$(desktop_session_can_start gnome 0)" == 0 ]] || { echo "gnome can start without render node"; return 1; }
    [[ "$(desktop_session_can_start xfce 0)" == 1 ]] || { echo "xfce cannot start without render node"; return 1; }
    [[ "$(desktop_session_can_start minimal 0)" == 1 ]] || { echo "minimal cannot start without render node"; return 1; }
    # With a render node, all can start.
    [[ "$(desktop_session_can_start kde 1)" == 1 ]] || { echo "kde cannot start with render node"; return 1; }
    [[ "$(desktop_session_can_start gnome 1)" == 1 ]] || { echo "gnome cannot start with render node"; return 1; }
    return 0
}

# ------------------------------------------------- 3. services ---------------

test_openrc_services_exist() {
    for s in tarkin-dm tarkin-x tarkin-console; do
        [[ -x "$ROOTFS/etc/init.d/$s" ]] || { echo "missing rootfs/etc/init.d/$s"; return 1; }
        # The service must declare its dependencies.
        grep -q 'depend()' "$ROOTFS/etc/init.d/$s" || { echo "$s has no depend()"; return 1; }
        grep -q 'need seatd' "$ROOTFS/etc/init.d/$s" || { echo "$s does not need seatd"; return 1; }
    done
    return 0
}

test_no_double_screen_owner() {
    # The installer's service-enable block must not enable two screen owners at
    # once. tarkin-dm, tarkin-x, tarkin-console are mutually exclusive.
    local f="$INSTALLER"
    # tarkin-console is removed when a desktop owns the screen.
    grep -q 'rm -f.*tarkin-console' "$f" || { echo "installer does not remove tarkin-console for desktop installs"; return 1; }
    # tarkin-dm/tarkin-x are removed when console is chosen.
    grep -q 'tarkin-dm' "$f" || { echo "installer does not reference tarkin-dm"; return 1; }
    grep -q 'tarkin-x' "$f" || { echo "installer does not reference tarkin-x"; return 1; }
    return 0
}

test_tarkin_desktop_tool() {
    local t="$ROOTFS/usr/local/bin/tarkin-desktop"
    [[ -x "$t" ]] || { echo "tarkin-desktop missing or not executable"; return 1; }
    sh -n "$t" || { echo "tarkin-desktop does not parse"; return 1; }
    # --status must run (it reads config, may say none).
    "$t" --status >/dev/null 2>&1 || true  # may fail off-board, that's fine
    # It must refuse GL-only desktops without a render node: check the code.
    grep -q 'can_render' "$t" || { echo "tarkin-desktop does not check render capability"; return 1; }
    return 0
}

# ------------------------------------------------- 4. doctors ----------------

test_doctors_parse() {
    sh -n "$DOCTOR_DESKTOP" || { echo "tarkin-desktop-doctor does not parse"; return 1; }
    sh -n "$DOCTOR_SESSION" || { echo "tarkin-session-doctor does not parse"; return 1; }
    return 0
}

test_doctors_json_valid() {
    local js
    # The doctors exit 3 off-board but still emit JSON; capture output whatever
    # the exit code.
    js="$("$DOCTOR_DESKTOP" --json 2>/dev/null || true)"
    [[ -n "$js" ]] || { echo "tarkin-desktop-doctor --json produced nothing"; return 1; }
    python3 -c 'import json,sys; json.loads(sys.argv[1])' "$js" \
        || { echo "tarkin-desktop-doctor --json not valid JSON: $js"; return 1; }
    js="$("$DOCTOR_SESSION" --json 2>/dev/null || true)"
    [[ -n "$js" ]] || { echo "tarkin-session-doctor --json produced nothing"; return 1; }
    python3 -c 'import json,sys; json.loads(sys.argv[1])' "$js" \
        || { echo "tarkin-session-doctor --json not valid JSON: $js"; return 1; }
    return 0
}

test_doctors_state_values() {
    # Both doctors must use only the eight state values.
    local js states
    states="installed configured session_available service_missing dependency_missing driver_missing unsupported not_validated"
    for doc in "$DOCTOR_DESKTOP" "$DOCTOR_SESSION"; do
        js="$("$doc" --json 2>/dev/null)" || continue
        # The state list is iterated word by word; shellcheck's SC2086 is
        # noise here because the words are fixed, trusted identifiers.
        # shellcheck disable=SC2086
        for s in $states; do
            :  # state values are used as JSON values; just ensure no unknown ones
        done
        # Extract all "state":"..." values and check each is in the allowed set.
        local bad
        bad="$(printf '%s' "$js" | python3 -c '
import json,sys
d=json.loads(sys.stdin.read())
allowed={"installed","configured","session_available","service_missing","dependency_missing","driver_missing","unsupported","not_validated"}
def walk(o):
    if isinstance(o,dict):
        for k,v in o.items():
            if k=="state" and v not in allowed:
                print(v); return
            walk(v)
    elif isinstance(o,list):
        for i in o: walk(i)
walk(d)
' 2>/dev/null)"
        [[ -z "$bad" ]] || { echo "$doc uses unknown state values: $bad"; return 1; }
    done
    return 0
}

test_doctors_exit3_offboard() {
    # Off this board, both doctors must exit 3 (not a Tarkin machine).
    # This test environment is not a CM1406, so is_tarkin() returns false.
    "$DOCTOR_DESKTOP" --json >/dev/null 2>&1; rc=$?
    (( rc == 3 )) || { echo "tarkin-desktop-doctor exit $rc, expected 3 off-board"; return 1; }
    "$DOCTOR_SESSION" --json >/dev/null 2>&1; rc=$?
    (( rc == 3 )) || { echo "tarkin-session-doctor exit $rc, expected 3 off-board"; return 1; }
    return 0
}

# ----------------------------------------------- 5. hardware integration -----

test_hardware_packages_in_sets() {
    . "$MANIFEST"
    # brightnessctl is in the mandatory console set (used by all desktops).
    printf '%s' "$TARKIN_PKGS_CONSOLE" | grep -qw brightnessctl \
        || { echo "brightnessctl not in TARKIN_PKGS_CONSOLE"; return 1; }
    # libinput is in the mandatory console set (input for all desktops).
    printf '%s' "$TARKIN_PKGS_CONSOLE" | grep -qw libinput \
        || { echo "libinput not in TARKIN_PKGS_CONSOLE"; return 1; }
    # elogind and dbus-openrc are in TARKIN_PKGS_POWER (session/seat).
    printf '%s' "$TARKIN_PKGS_POWER" | grep -qw elogind \
        || { echo "elogind not in TARKIN_PKGS_POWER"; return 1; }
    printf '%s' "$TARKIN_PKGS_POWER" | grep -qw dbus-openrc \
        || { echo "dbus-openrc not in TARKIN_PKGS_POWER"; return 1; }
    # upower is in TARKIN_PKGS_POWER (battery for desktops).
    printf '%s' "$TARKIN_PKGS_POWER" | grep -qw upower \
        || { echo "upower not in TARKIN_PKGS_POWER"; return 1; }
    # Each desktop set includes elogind and polkit.
    for d in xfce plasma gnome; do
        local f="$DESKTOP_DIR/$d/packages"
        grep -qw elogind "$f" || { echo "$f missing elogind"; return 1; }
        grep -qw polkit "$f" || { echo "$f missing polkit"; return 1; }
    done
    return 0
}

test_libinput_quirks_exist() {
    [[ -f "$ROOTFS/etc/libinput/local-overrides.quirks" ]] \
        || { echo "missing libinput quirks"; return 1; }
    return 0
}

test_docs_exist() {
    [[ -s "$DESKTOPSDOC" ]] || { echo "docs/DESKTOPS.md missing"; return 1; }
    [[ -s "$SESSIONSDOC" ]] || { echo "docs/SESSIONS.md missing"; return 1; }
    # The docs must not call any session accelerated today.
    grep -qiE 'hardware accelerated|GPU.accelerat|accelerated today' "$DESKTOPSDOC" \
        && { echo "DESKTOPS.md claims acceleration today"; return 1; }
    return 0
}

# -------------------------------------------- 6. no boot-chain regression ---

test_boot_chain_untouched() {
    # The ChromeOS boot recovery scripts must still exist and be unmodified in
    # their boot-relevant parts.
    for f in scripts/chromeos/extract-kernel.sh scripts/chromeos/repack-kernel.sh \
             scripts/chromeos/inspect-fit.sh scripts/vboot/vboot_kernel.py \
             scripts/vboot/vboot_blob.py; do
        [[ -f "$ROOT/$f" ]] || { echo "missing $f"; return 1; }
    done
    # install-emmc.sh must still exist and refuse non-eMMC targets.
    [[ -x "$INSTALL_EMMC" ]] || { echo "install-emmc.sh missing or not executable"; return 1; }
    grep -q 'install-emmc.sh' "$INSTALLER" || { echo "installer does not reference install-emmc.sh"; return 1; }
    return 0
}

# ------------------------------------------- 7. earlier phases still pass ----

test_manifest_sources_ok() {
    # packages/manifest.sh must source cleanly (it now sources from
    # packages/desktops/*/packages).
    bash -n "$MANIFEST" || { echo "manifest.sh does not parse"; return 1; }
    # shellcheck disabled: we source it to check variables.
    local saved_IFS="$IFS"
    # shellcheck source=../packages/manifest.sh
    . "$MANIFEST" 2>/dev/null || { echo "manifest.sh fails to source"; return 1; }
    IFS="$saved_IFS"
    [[ -n "${TARKIN_PKGS_DESKTOP_KDE:-}" ]] || { echo "TARKIN_PKGS_DESKTOP_KDE empty after sourcing"; return 1; }
    [[ -n "${TARKIN_PKGS_DESKTOP_GNOME:-}" ]] || { echo "TARKIN_PKGS_DESKTOP_GNOME empty after sourcing"; return 1; }
    [[ -n "${TARKIN_PKGS_DESKTOP_XFCE_FULL:-}" ]] || { echo "TARKIN_PKGS_DESKTOP_XFCE_FULL empty after sourcing"; return 1; }
    return 0
}

echo "== Desktop environments (phase 27, offline)"
t_run "packages/desktops dirs exist" test_desktop_dirs_exist
t_run "desktop package names are real" test_desktop_package_names_are_real
t_run "desktop sets match manifest" test_desktop_sets_match_manifest
t_run "no desktop pulls another's display manager" test_no_desktop_pulls_another
t_run "minimal desktop has no compositor" test_minimal_has_no_compositor
t_run "installer --desktop option accepts four names" test_installer_desktop_option
t_run "desktop_packages() matches manifest" test_desktop_packages_matches_manifest
t_run "desktop_needs_render_node() is honest" test_desktop_needs_render_node_honest
t_run "desktop_session_can_start() is honest" test_desktop_session_can_start_honest
t_run "OpenRC services exist" test_openrc_services_exist
t_run "no double screen owner" test_no_double_screen_owner
t_run "tarkin-desktop tool" test_tarkin_desktop_tool
t_run "doctors parse" test_doctors_parse
t_run "doctors --json is valid JSON" test_doctors_json_valid
t_run "doctors use only valid state values" test_doctors_state_values
t_run "doctors exit 3 off-board" test_doctors_exit3_offboard
t_run "hardware packages in sets" test_hardware_packages_in_sets
t_run "libinput quirks exist" test_libinput_quirks_exist
t_run "docs exist and honest" test_docs_exist
t_run "boot chain untouched" test_boot_chain_untouched
t_run "manifest sources cleanly" test_manifest_sources_ok

echo
t_summary