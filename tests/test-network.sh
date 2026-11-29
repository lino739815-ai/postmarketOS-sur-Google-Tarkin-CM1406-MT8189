#!/bin/bash
# test-network.sh - Wi-Fi and Bluetooth configuration, offline.
#
# Verifies the things that are wrong in 90% of Chromebook ports: the interface
# name assumed by the service, the firmware path, the PSK handling, and the two
# network stacks not being enabled at the same time.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shell-test source
. "$HERE/lib-test.sh"

WIFI="$ROOT/rootfs/usr/local/bin/tarkin-wifi"
INSTALLER="$ROOT/install/install-usb.sh"
DOC="$ROOT/docs/NETWORK.md"

test_interface_name_is_consistent() {
  # net.ifnames=0 gives wlan0; anything else here breaks the wpa_supplicant file name.
  local f
  for f in "$WIFI" "$INSTALLER" "$ROOT/rootfs/etc/init.d/wpa_supplicant"; do
    grep -q 'wlan0' "$f" || { echo "${f#"$ROOT"/} does not mention wlan0"; return 1; }
  done
  assert_grep 'net.ifnames=0' "$ROOT/scripts/lib-tarkin.sh" "the kernel command line does not pin interface names"
}

test_psk_is_hashed_and_protected() {
  assert_grep 'wpa_passphrase' "$WIFI" "the PSK is not hashed"
  assert_grep 'umask 077' "$WIFI" "the config is not written with restrictive permissions"
  assert_grep 'chmod 600' "$WIFI" "the config is not forced to 600"
  # no plaintext psk= line with a quoted variable
  if grep -nE 'psk="?\$PSK' "$WIFI" >/dev/null; then
    echo "tarkin-wifi writes the plaintext passphrase"; return 1
  fi
}

test_installer_writes_valid_config() {
  # ssid= is written as hex, psk as a quoted string; both are accepted by wpa_supplicant.
  assert_grep 'od -An -tx1' "$INSTALLER" "the SSID is not written as hex"
  assert_grep 'key_mgmt=WPA-PSK' "$INSTALLER" "the key management is not set"
  assert_grep 'chmod 600 "$WPA_CONF"' "$INSTALLER" "the installer does not protect the Wi-Fi config"
}

test_firmware_path_precedence() {
  # /lib/firmware/updates is searched before the plain /lib/firmware copy: that is
  # why the ChromeOS blobs win over the Alpine linux-firmware package's copies.
  # The path is /lib, not /usr/lib: the kernel's firmware loader (v6.6
  # drivers/base/firmware_loader/main.c, fw_path[]) does not read /usr/lib.
  assert_grep '\$TARKIN_FIRMWARE_DIR' "$INSTALLER" "the installer does not use the update path"
  assert_grep 'WIFI_MT7925_PATCH_MCU_1_1_hdr.bin' "$INSTALLER" "the Wi-Fi MCU patch is not copied"
  assert_grep 'WIFI_RAM_CODE_MT7925_1_1.bin' "$INSTALLER" "the Wi-Fi RAM code is not copied"
  assert_grep 'BT_RAM_CODE_MT7925_1_1_hdr.bin' "$INSTALLER" "the Bluetooth firmware is not copied"
}

test_one_network_stack_only() {
  # NetworkManager and wpa_supplicant+dhcpcd must never be enabled together.
  assert_grep 'NET_MODE' "$INSTALLER" "the installer has no network mode switch"
  assert_grep 'networkmanager' "$INSTALLER" "NetworkManager cannot be enabled"
  assert_grep 'rm -f "$MNT"/etc/runlevels/*/"$svc"' "$INSTALLER" "nothing removes the competing services"
  # the default must be the wpa stack
  assert_grep 'NET_MODE="${TARKIN_NET_MODE:-wpa}"' "$INSTALLER" "the default network mode is not wpa"
}

test_bluetooth_is_enabled_but_honest() {
  assert_grep 'enable_svc bluetooth default' "$INSTALLER" "Bluetooth is not enabled"
  assert_grep 'unverified\|unconfirmed\|not been' "$DOC" "the doc does not admit Bluetooth is unverified"
  assert_grep 'BT_KILL_1V8_L' "$DOC" "the kill switch is not documented"
}

test_wifi_status_covers_the_failure_causes() {
  local k
  for k in driver rfkill firmware modules address; do
    assert_grep "$k" "$WIFI" "tarkin-wifi --status does not report $k"
  done
  assert_grep 'wpa_state' "$WIFI" "the association state is not reported"
  # --status must not modify anything
  awk '/--status\)/,/;;/' "$WIFI" | grep -qE '>\s*/etc|wpa_passphrase|rc-service .* (start|restart)' \
    && { echo "tarkin-wifi --status changes the system"; return 1; }
  return 0
}

test_network_doc_matches_the_kit() {
  assert_grep 'MT7925' "$DOC" "the doc does not name the chipset"
  assert_grep 'mt7925e' "$DOC" "the doc does not name the driver"
  assert_grep 'NetworkManager' "$DOC" "the doc does not cover NetworkManager"
  assert_grep '13d3:3602' "$DOC" "the doc does not name the Bluetooth USB id"
}

echo "== Wi-Fi and Bluetooth (offline)"
t_run "interface name is wlan0 everywhere" test_interface_name_is_consistent
t_run "the passphrase is hashed and the file is 600" test_psk_is_hashed_and_protected
t_run "the installer writes a valid wpa_supplicant config" test_installer_writes_valid_config
t_run "MT7925 firmware goes to the updates path" test_firmware_path_precedence
t_run "only one network stack is ever enabled" test_one_network_stack_only
t_run "Bluetooth is enabled and documented as unverified" test_bluetooth_is_enabled_but_honest
t_run "tarkin-wifi --status covers the real failure causes" test_wifi_status_covers_the_failure_causes
t_run "docs/NETWORK.md matches the kit" test_network_doc_matches_the_kit

echo
t_summary
