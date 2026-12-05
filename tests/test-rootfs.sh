#!/bin/bash
# test-rootfs.sh - the payload copied onto the stick.
#
# Every service must point at a tool that exists in rootfs/, every tool the
# installer enables must exist, and the hardware-specific files (UCM, quirks,
# module lists) must be present and consistent. Offline.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

RF="$ROOT/rootfs"
INSTALLER="$ROOT/install/install-usb.sh"

test_services_have_tools() {
  local svc rc=0 tool
  for svc in "$RF"/etc/init.d/*; do
    [[ -f "$svc" ]] || continue
    # any /usr/local/bin/<name> referenced must exist in the payload
    while IFS= read -r tool; do
      [[ -n "$tool" ]] || continue
      [[ -f "$RF/usr/local/bin/$tool" || -f "$RF/usr/local/sbin/$tool" ]] \
        || { echo "${svc##*/} references /usr/local/bin/$tool, which is not shipped"; rc=1; }
    done < <(grep -o '/usr/local/bin/[a-z0-9_-]*' "$svc" | sed 's|.*/||' | sort -u)
  done
  return $rc
}

test_enabled_services_exist() {
  local rc=0 svc
  # services the installer puts in the default runlevel must exist in rootfs/
  for svc in seatd tarkin-touchpad tarkin-audio tarkin-audio-jack tarkin-audio-tools \
             tarkin-bootcheck tarkin-firstboot tarkin-console; do
    grep -q "enable_svc \"$svc\" default" "$INSTALLER" || continue
    [[ -f "$RF/etc/init.d/$svc" ]] || { echo "the installer enables $svc but it is not shipped"; rc=1; }
  done
  return $rc
}

test_console_chain() {
  # tarkin-console runs as user, needs seatd and the DRM node, and starts cage+foot
  assert_grep 'command_user="user:user"' "$RF/etc/init.d/tarkin-console" "console must run as user"
  assert_grep 'need seatd' "$RF/etc/init.d/tarkin-console" "console must depend on seatd"
  assert_grep 'SEATD_VTBOUND=0' "$RF/usr/local/bin/tarkin-console" "seatd must not use a VT on this kernel"
  assert_grep 'LIBSEAT_BACKEND=seatd' "$RF/usr/local/bin/tarkin-console" "libseat backend"
  assert_grep 'exec cage -- foot' "$RF/usr/local/bin/tarkin-console" "the terminal is cage + foot"
  assert_grep 'WLR_RENDERER:-pixman' "$RF/usr/local/bin/tarkin-console" \
    "rendering must be software (no DRM render node for Mali here)"
}

test_console_waits_for_drm() {
  # the panel can appear late; the tool must wait instead of exiting once
  assert_grep 'card\[0-9\]' "$RF/usr/local/bin/tarkin-console" "console must look for a DRM node"
  grep -q 'mediatek' "$RF/usr/local/bin/tarkin-console" \
    || { echo "console should prefer the mediatek DRM node"; return 1; }
}

test_no_suspend() {
  # suspend was never verified on this board: nothing here must trigger it
  if [[ -f "$RF/etc/systemd/logind.conf.d/10-tarkin-no-suspend.conf" ]]; then
    echo "a systemd logind file is shipped on an OpenRC system"; return 1
  fi
  # for OpenRC/elogind users, keep the lid from suspending
  [[ -f "$RF/etc/elogind/logind.conf.d/10-tarkin-no-suspend.conf" ]] \
    || { echo "missing the elogind no-suspend drop-in"; return 1; }
  assert_grep 'HandleLidSwitch=ignore' "$RF/etc/elogind/logind.conf.d/10-tarkin-no-suspend.conf" \
    "the lid must not suspend (unverified on this board)"
}

test_input_modules() {
  assert_grep 'i2c-hid' "$RF/etc/modules-load.d/tarkin-input.conf" "i2c-hid is needed for the touchpad"
  assert_grep 'hid-multitouch' "$RF/etc/modules-load.d/tarkin-input.conf" \
    "hid-multitouch must be loaded (it owns the Elan device after rebinding)"
  assert_grep '04F3:31C6' "$RF/usr/local/bin/tarkin-touchpad" "the touchpad id must be the CM1406 one"
  assert_grep '04F3:31C6' "$RF/etc/libinput/local-overrides.quirks" "the pressure quirk targets the touchpad"
  assert_grep 'AttrPressureRange=15:10' "$RF/etc/libinput/local-overrides.quirks" "pressure range from the device"
}

test_audio_payload() {
  # PHASE 23: the profile is one redirect file, not a hand-written HiFi.conf.
  # The device names now live in upstream alsa-ucm-conf's MediaTek/mtk-rt5650,
  # which is a runtime package and therefore cannot be grepped here -- so what
  # this test checks is what the image must contain: the discovery file, the
  # fact that it points at upstream, and no stale second copy that could shadow
  # it after install-usb.sh copies all of rootfs/.
  local d="$RF/usr/share/alsa/ucm2"
  [[ -f "$d/conf.d/mt8189_rt5650/mt8189_rt5650.conf" ]] \
    || { echo "UCM conf.d file for the CM1406 card missing"; return 1; }
  assert_grep 'Include.mtk.File "/MediaTek/mtk-rt5650/mtk-rt5650.conf"' \
    "$d/conf.d/mt8189_rt5650/mt8189_rt5650.conf" \
    "the profile must include upstream's maintained mtk-rt5650 (the DPCM BootSequence lives there)"
  [[ ! -e "$d/mt8189_rt5650/HiFi.conf" ]] \
    || { echo "the retired hand-written profile is still in the rootfs"; return 1; }
  # the tool and the service that use it
  assert_grep 'mt8189_rt5650' "$RF/usr/local/bin/tarkin-audio" "tarkin-audio must target the CM1406 card"
  assert_grep 'mt8189_rt5650' "$RF/etc/init.d/tarkin-audio" "the audio service must load the CM1406 profile"
  # and the diagnostic tool must actually ship
  [[ -x "$RF/usr/local/bin/tarkin-audio-doctor" ]] \
    || { echo "tarkin-audio-doctor is not installed"; return 1; }
}

test_wifi_files() {
  assert_grep 'wlan0' "$RF/etc/init.d/wpa_supplicant" "the interface is wlan0 (net.ifnames=0)"
  assert_grep 'nl80211' "$RF/etc/init.d/wpa_supplicant" "the MT7925 uses nl80211"
  assert_grep 'wlan0' "$RF/etc/init.d/dhcpcd" "dhcpcd must run on wlan0"
  assert_grep 'psk=' "$RF/usr/local/bin/tarkin-wifi" "tarkin-wifi must write a hashed PSK"
  # the installer must write the same file name the service reads
  local conf
  conf="$(grep -o 'wpa_supplicant-wlan0.conf' "$RF/etc/init.d/wpa_supplicant" | head -1)"
  grep -q "$conf" "$INSTALLER" || { echo "the installer does not write $conf"; return 1; }
}

test_keyboard_layout() {
  # the layout is written once at install time and read once at boot
  assert_grep 'XKB_DEFAULT_LAYOUT' "$RF/usr/local/bin/tarkin-console" "the console reads XKB_DEFAULT_LAYOUT"
  assert_grep 'XKB_DEFAULT_LAYOUT' "$INSTALLER" "the installer writes XKB_DEFAULT_LAYOUT"
  assert_grep 'XKB_DEFAULT_LAYOUT' "$RF/etc/tarkin/console.env" "the default file defines the layout"
}

test_bootcheck_content() {
  local f="$RF/usr/local/bin/tarkin-bootcheck"
  assert_grep 'lib/modules' "$f" "the boot check must look for the kernel modules"
  assert_grep 'mt7925' "$f" "the boot check must look for the MT7925 firmware"
  assert_grep 'mediatek' "$f" "the boot check must report the DRM driver"
}

test_diag_readonly() {
  # the diagnosis script must not modify the system
  if grep -qE '^\s*(apk|rm|mkfs|dd|mount|umount|rc-update|chmod|chown)\b' "$RF/usr/local/bin/tarkin-diag"; then
    echo "tarkin-diag must stay read-only"
    return 1
  fi
  # and it must cover the hardware the project cares about
  local what
  for what in drm input network audio modules; do
    grep -qi "$what" "$RF/usr/local/bin/tarkin-diag" || { echo "tarkin-diag does not report $what"; return 1; }
  done
}

test_update_protects_kernel() {
  local f="$RF/usr/local/bin/tarkin-update"
  assert_grep 'kernel-release' "$f" "the update tool must check the kernel release"
  assert_grep 'lib/modules' "$f" "the update tool must verify the modules"
  assert_grep 'apk upgrade' "$f" "the update tool runs the upgrade"
  # it must refuse when a kernel package appeared
  assert_grep 'linux-lts' "$f" "the update tool must refuse kernel packages"
}

test_group_consistency() {
  # every group the console service expects must be created by the installer
  local g
  for g in video input render audio seat; do
    grep -q "$g" "$INSTALLER" || { echo "the installer does not add the user to $g"; return 1; }
  done
}

test_firstboot_idempotent() {
  local f="$RF/usr/local/bin/tarkin-firstboot"
  assert_grep 'firstboot.done' "$f" "the first-boot step must be marked done"
  assert_grep 'resize2fs' "$f" "the root filesystem is grown at first boot"
}

test_phase2_payload() {
  # Every file the phase-2 tools call by absolute path must exist in rootfs/.
  local rc=0 f
  for f in rootfs/usr/local/libexec/tarkin/audio-route \
           rootfs/usr/local/libexec/tarkin/audio-jack \
           rootfs/etc/init.d/tarkin-audio-jack \
           rootfs/etc/init.d/tarkin-audio-tools \
           rootfs/usr/local/bin/tarkin-gpu-check \
           rootfs/usr/local/bin/tarkin-gpu-mali \
           rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-egl-shim.c \
           rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-gpu-probe.c \
           rootfs/etc/conf.d/tarkin-console; do
    [[ -f "$ROOT/$f" ]] || { echo "missing $f"; rc=1; }
  done
  for f in rootfs/usr/local/libexec/tarkin/audio-route rootfs/usr/local/libexec/tarkin/audio-jack; do
    [[ -x "$ROOT/$f" ]] || { echo "$f is not executable"; rc=1; }
  done
  # the audio service must actually reference the route helper
  assert_grep 'audio-route' "$RF/etc/init.d/tarkin-audio-jack" "the jack service does not call audio-route"
  # and the console config file must document the overrides it defaults
  assert_grep 'WLR_RENDERER' "$RF/etc/conf.d/tarkin-console" "the renderer override is not documented"
  return $rc
}

echo "== Root filesystem payload"
t_run "services reference shipped tools only" test_services_have_tools
t_run "every service the installer enables is shipped" test_enabled_services_exist
t_run "console chain: user, seatd, DRM, cage+foot, pixman" test_console_chain
t_run "console waits for the DRM node and prefers mediatek" test_console_waits_for_drm
t_run "suspend is disabled (unverified on this board)" test_no_suspend
t_run "input modules and the pressure quirk" test_input_modules
t_run "audio payload: UCM, tool and service agree" test_audio_payload
t_run "the phase-2 helpers are shipped and executable" test_phase2_payload
t_run "Wi-Fi files agree with the installer" test_wifi_files
t_run "keyboard layout is written and read consistently" test_keyboard_layout
t_run "boot check looks at modules, firmware and DRM" test_bootcheck_content
t_run "tarkin-diag is read-only and covers the hardware" test_diag_readonly
t_run "tarkin-update protects the ChromeOS kernel" test_update_protects_kernel
t_run "console groups are created by the installer" test_group_consistency
t_run "first boot is idempotent and grows the root" test_firstboot_idempotent

echo
t_summary
