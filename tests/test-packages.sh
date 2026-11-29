#!/bin/bash
# test-packages.sh - the package lists and what depends on them.
#
# Offline: checks that the manifest is well-formed, that the two repositories
# (main + community) are always configured, that no pinned kernel package can be
# installed, and that the installer and the session script use the same lists.
# Name existence is checked separately by tests/check-packages.sh (network).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=../packages/manifest.sh
. "$ROOT/packages/manifest.sh"

INSTALLER="$ROOT/install/install-usb.sh"
SESSION="$ROOT/scripts/install-session.sh"

list_of() { printf '%s\n' ${!1} | grep -v '^$'; }

test_manifest_parses() {
  bash -n "$ROOT/packages/manifest.sh" || { echo "syntax error"; return 1; }
}

test_lists_not_empty() {
  local v rc=0
  for v in TARKIN_PKGS_MANDATORY TARKIN_PKGS_PMOS; do
    list_of "$v" | grep -q . || { echo "$v is empty"; rc=1; }
  done
  return $rc
}

test_no_duplicates() {
  local v dups rc=0
  for v in TARKIN_PKGS_MANDATORY TARKIN_PKGS_OPTIONAL TARKIN_PKGS_SESSION_SWAY TARKIN_PKGS_SESSION_XFCE \
           TARKIN_PKGS_NETWORK_NM TARKIN_PKGS_AUDIO_PIPEWIRE TARKIN_PKGS_GPU_EXPERIMENTAL; do
    dups="$(list_of "$v" | sort | uniq -d | tr '\n' ' ')"
    [[ -z "${dups// /}" ]] || { echo "$v has duplicates: $dups"; rc=1; }
  done
  return $rc
}

test_no_kernel_in_lists() {
  local p v rc=0
  for p in $TARKIN_PKGS_PINNED; do
    for v in TARKIN_PKGS_MANDATORY TARKIN_PKGS_OPTIONAL TARKIN_PKGS_SESSION_SWAY TARKIN_PKGS_SESSION_XFCE \
             TARKIN_PKGS_NETWORK_NM TARKIN_PKGS_AUDIO_PIPEWIRE TARKIN_PKGS_GPU_EXPERIMENTAL; do
      list_of "$v" | grep -qx -- "$p" && { echo "$p (kernel) is in $v"; rc=1; }
    done
  done
  return $rc
}

test_mandatory_content() {
  # what the machine cannot boot into a usable state without
  local want
  for want in openrc eudev cage foot seatd wpa_supplicant dhcpcd shadow util-linux; do
    list_of TARKIN_PKGS_MANDATORY | grep -qx -- "$want" \
      || { echo "$want is missing from the mandatory list"; return 1; }
  done
}

test_graphics_are_software_only() {
  # no proprietary blob, no compositor pulled in by the mandatory set
  local p
  for p in sway hyprland gnome kde-plasma xorg-server; do
    list_of TARKIN_PKGS_MANDATORY | grep -qx -- "$p" \
      && { echo "$p must not be in the mandatory list (sessions are a separate step)"; return 1; }
  done
  list_of TARKIN_PKGS_MANDATORY | grep -qx mesa-dri-gallium \
    || { echo "the Mesa software rasteriser (mesa-dri-gallium) is required"; return 1; }
  return 0
}

test_installer_uses_manifest() {
  assert_grep 'packages/manifest.sh' "$INSTALLER" "the installer must read the manifest"
  assert_grep 'TARKIN_PKGS_MANDATORY' "$INSTALLER" "the installer must install the mandatory list"
  assert_grep 'TARKIN_PKGS_PMOS' "$INSTALLER" "the installer must install the postmarketOS layer"
  assert_grep 'TARKIN_PKGS_OPTIONAL' "$INSTALLER" "the installer must install the optional list"
  # and must not carry a second, diverging list of its own
  if grep -qE '^(ESSENTIAL|PMOS)_PKGS=' "$INSTALLER"; then
    echo "the installer still hardcodes a package list"; return 1
  fi
  return 0
}

test_repositories_include_community() {
  # cage, foot, seatd, sway, xfce and lightdm all live in community/
  assert_grep '/community' "$INSTALLER" "community must be configured in /etc/apk/repositories"
  assert_grep '/main' "$INSTALLER" "main must be configured in /etc/apk/repositories"
}

test_mirrors_consistent() {
  # the mirror list lives in scripts/lib-tarkin.sh; the installer must use it
  assert_grep 'TARKIN_ALPINE_MIRRORS' "$INSTALLER" "the installer must use the mirror list"
  assert_grep 'TARKIN_PMOS_MIRRORS' "$INSTALLER" "the installer must use the pmOS mirror list"
}

test_session_lists_used() {
  [[ -f "$SESSION" ]] || { echo "scripts/install-session.sh is missing"; return 1; }
  assert_grep 'TARKIN_PKGS_SESSION_SWAY' "$SESSION" "the session script must use the sway list"
  assert_grep 'TARKIN_PKGS_SESSION_XFCE' "$SESSION" "the session script must use the xfce list"
  # only one screen owner at a time: the function must cover tarkin-console
  assert_grep 'for svc in tarkin-console tarkin-session lightdm' "$SESSION" \
    "installing a session must disable the console service (one screen owner)"
  assert_grep 'rc-update quiet del \"\$svc\" default' "$SESSION" \
    "the screen owner must actually be removed from the default runlevel"
}

test_optional_degradation_is_reported() {
  # an optional package that fails must be reported, not silently skipped
  assert_grep 'optional package not installed' "$INSTALLER" \
    "the installer must report a skipped optional package"
}

test_pmos_failure_keeps_alpine() {
  assert_grep 'keeps the Alpine base' "$INSTALLER" \
    "the installer must state that a pmOS package failure keeps the Alpine base"
}

test_new_sets_are_coherent() {
  # The three phase-2 sets are alternatives/additions; each must be non-empty and
  # internally consistent (no session in a networking set, for example).
  local v
  for v in TARKIN_PKGS_NETWORK_NM TARKIN_PKGS_AUDIO_PIPEWIRE TARKIN_PKGS_GPU_EXPERIMENTAL; do
    list_of "$v" | grep -q . || { echo "$v is empty"; return 1; }
  done
  list_of TARKIN_PKGS_NETWORK_NM | grep -qx networkmanager \
    || { echo "TARKIN_PKGS_NETWORK_NM does not contain networkmanager"; return 1; }
  # the two network stacks must not be mixed: wpa tools belong to the default set
  if list_of TARKIN_PKGS_NETWORK_NM | grep -qx wpa_supplicant; then
    echo "TARKIN_PKGS_NETWORK_NM duplicates the wpa_supplicant stack"; return 1
  fi
  # PipeWire needs wireplumber and alsa-plugins' replacement, not alsa-plugins itself
  for p in pipewire wireplumber; do
    list_of TARKIN_PKGS_AUDIO_PIPEWIRE | grep -qx "$p" || { echo "$p missing from the PipeWire set"; return 1; }
  done
  # the GPU set must not contain a global software override: it is opt-in
  if list_of TARKIN_PKGS_GPU_EXPERIMENTAL | grep -qE '^(libmali|panfrost-driver)'; then
    echo "the GPU set pulls a vendor blob"; return 1
  fi
  return 0
}

test_alsa_plugins_is_gone() {
  # main/alsa-plugins does not exist in Alpine; it was removed from the manifest.
  local v
  for v in TARKIN_PKGS_MANDATORY TARKIN_PKGS_OPTIONAL TARKIN_PKGS_AUDIO_PIPEWIRE; do
    list_of "$v" | grep -qx alsa-plugins && { echo "alsa-plugins is back in $v (does not exist in Alpine)"; return 1; }
  done
  return 0
}

test_installer_uses_the_new_sets() {
  local v
  for v in TARKIN_PKGS_NETWORK_NM TARKIN_PKGS_AUDIO_PIPEWIRE TARKIN_PKGS_GPU_EXPERIMENTAL; do
    assert_grep "$v" "$INSTALLER" "the installer never uses $v"
  done
}

echo "== Packages"
t_run "packages/manifest.sh parses" test_manifest_parses
t_run "the mandatory and postmarketOS lists are not empty" test_lists_not_empty
t_run "no duplicate package names in a list" test_no_duplicates
t_run "no kernel package can be installed" test_no_kernel_in_lists
t_run "the mandatory set contains the boot-critical packages" test_mandatory_content
t_run "graphics stay software-only in the mandatory set" test_graphics_are_software_only
t_run "the installer reads the manifest and has no list of its own" test_installer_uses_manifest
t_run "both Alpine repositories (main + community) are configured" test_repositories_include_community
t_run "mirrors come from scripts/lib-tarkin.sh" test_mirrors_consistent
t_run "the session script uses the session lists" test_session_lists_used
t_run "a skipped optional package is reported" test_optional_degradation_is_reported
t_run "a postmarketOS package failure keeps a bootable Alpine base" test_pmos_failure_keeps_alpine
t_run "the phase-2 package sets are coherent" test_new_sets_are_coherent
t_run "alsa-plugins (absent from Alpine) is not referenced" test_alsa_plugins_is_gone
t_run "the installer activates the three new sets" test_installer_uses_the_new_sets

echo
t_summary
