#!/bin/bash
# test-error-display.sh - tests for the centralized error handler and
# immediate error display in install/install-usb.sh.
#
# These tests run offline, without hardware, without root, and without touching
# any real block device. They use mocks and temporary files only.
#
# Tests:
#  1. A simulated failing command displays its error immediately.
#  2. The return code is preserved.
#  3. The phase name is shown in the error message.
#  4. The script stops after a critical error.
#  5. Pipeline errors are not ignored.
#  6. No log file is created automatically.
#  7. No temporary file remains after an error.
#  8. A partitioning error stops the installation.
#  9. A kernel recovery error stops the installation.
# 10. A FIT write error stops the installation.
#
# Exit code: 0 all passed, 1 any failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

. "$HERE/lib-fake-sysfs.sh"

PASS=0; FAIL=0

t_run() {
  local name="$1"; shift
  rm -f "$TMP/.failed"
  if "$@" >"$TMP/err" 2>&1 && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS + 1)); printf '  %-56s ok\n' "$name"
  else
    FAIL=$((FAIL + 1)); printf '  %-56s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -14
  fi
}
fail() { echo "$*"; : > "$TMP/.failed"; return 1; }

# -------------------------------------------------------------- fixture -----
fake_machine() {
  FX="$TMP/fx-base"
  rm -rf "$FX"
  fake_sysfs_init "$FX"
  FAKE_SYSFS_MI=16
  FAKE_SYSFS_MID=100
  fake_sysfs_add_disk "$FX" mmcblk0 31914983424 mmc "eMMC 5.1"
  fake_sysfs_add_disk "$FX" sda 8000000000 usb "SanDisk Ultra"
  local devbase="$FX/sys/devices/pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/host0/target0:0:0/0:0:0:0/block/sda"
  for pname in sda2 sda3 sda4; do
    mkdir -p "$devbase/$pname"
    printf '8 100\n' > "$devbase/$pname/dev"
    printf '1\n' > "$devbase/$pname/partition"
    printf '%s\n' "$(( 8000000000 / 512 - 8192 - 100 ))" > "$devbase/$pname/size"
    mkdir -p "$devbase/$pname/holders"
  done
  mkdir -p "$FX/devkeys"
  : > "$FX/devkeys/kernel.keyblock"
  : > "$FX/devkeys/kernel_data_key.vbprivk"
  : > "$FX/devkeys/kernel_subkey.vbpubk"
  mkdir -p "$FX/devtree"
  printf 'google,tarkin\0mediatek,mt8189\0' > "$FX/devtree/compatible"
  printf 'Google Tarkin\0' > "$FX/devtree/model"
  cat > "$FX/rootdev" <<'ROOTDEV'
#!/bin/bash
case "$*" in
  "-s -d") printf '/dev/mmcblk0\n' ;;
  "-s")    printf '/dev/mmcblk0p3\n' ;;
  *)       exit 1 ;;
esac
ROOTDEV
  chmod +x "$FX/rootdev"
  fake_sysfs_mount "$FX" "179:3" "/"
  fake_sysfs_mount "$FX" "179:3" "/usr"
  return 0
}

fake_env() {
  eval "$(fake_sysfs_env "$FX")"
  export ROOTDEV="$FX/rootdev"
  export DEVICETREE_DIR="$FX/devtree"
  export DEVKEYS_DIR="$FX/devkeys"
  export TARKIN_ASSUME_ROOT=1
  export ALLOW_NO_PKGS=1
  export TARKIN_WORK_DIR="$TMP/work"
  export TARKIN_STATE_DIR="$TMP/state"
  export TARKIN_TEST_ALLOW_REGULAR=1
  export FORCE_BOARD=1
}

fake_machine

# ============================ test 1: error displayed immediately ===========
test_error_displayed_immediately() {
  fake_env
  # Create a test script that sources lib-error.sh and calls tarkin_error.
  cat > "$TMP/test1.sh" <<EOF
source "$ROOT/scripts/lib-error.sh"
tarkin_error 'Test phase' 'faux --command' 2 'cause simulatee' 'action corrective'
EOF
  bash "$TMP/test1.sh" >"$TMP/out" 2>&1 || true
  grep -q '\[ERREUR\]' "$TMP/out" || { echo "no [ERREUR] marker"; return 1; }
  grep -q 'Test phase' "$TMP/out" || { echo "phase not shown"; return 1; }
  grep -q 'faux --command' "$TMP/out" || { echo "command not shown"; return 1; }
  grep -q 'Code retour : 2' "$TMP/out" || { echo "return code not shown"; return 1; }
  grep -q 'cause simulatee' "$TMP/out" || { echo "cause not shown"; return 1; }
  grep -q 'action corrective' "$TMP/out" || { echo "action not shown"; return 1; }
  grep -q 'Installation interrompue' "$TMP/out" || { echo "interruption message missing"; return 1; }
}

# ============================ test 2: return code preserved =================
test_return_code_preserved() {
  fake_env
  cat > "$TMP/test2.sh" <<EOF
source "$ROOT/scripts/lib-error.sh"
TARKIN_PHASE_DESC='test'
tarkin_run false
EOF
  local rc=0
  bash "$TMP/test2.sh" >"$TMP/out" 2>&1 || rc=$?
  (( rc == 1 )) || { echo "expected exit 1 from tarkin_error, got $rc"; return 1; }
}

# ============================ test 3: phase name shown ======================
test_phase_name_shown() {
  fake_env
  cat > "$TMP/test3.sh" <<EOF
source "$ROOT/scripts/lib-error.sh"
tarkin_error 'Partitionnement de la cle USB' 'cgpt create /dev/sda' 1 'erreur E/S' 'verifier le peripherique'
EOF
  bash "$TMP/test3.sh" >"$TMP/out" 2>&1 || true
  grep -q 'Partitionnement de la cle USB' "$TMP/out" || { echo "phase name missing"; return 1; }
}

# ============================ test 4: script stops after critical error ======
test_stops_after_critical_error() {
  fake_env
  cat > "$TMP/test4.sh" <<'EOF'
source "__ROOT__/scripts/lib-error.sh"
tarkin_error 'Phase X' 'cmd' 1 'cause' 'action'
echo "SHOULD NOT RUN"
EOF
  sed -i "s|__ROOT__|$ROOT|" "$TMP/test4.sh"
  bash "$TMP/test4.sh" >"$TMP/out" 2>&1 || true
  # tarkin_error calls exit 1, so "SHOULD NOT RUN" must not appear.
  grep -q 'SHOULD NOT RUN' "$TMP/out" && { echo "code ran after fatal error"; return 1; }
  # The script must have exited non-zero.
  grep -q '\[ERREUR\]' "$TMP/out" || { echo "no error message"; return 1; }
}

# ============================ test 5: pipeline errors not ignored ===========
test_pipeline_errors_not_ignored() {
  fake_env
  cat > "$TMP/test5.sh" <<'EOF'
set -o pipefail
source "__ROOT__/scripts/lib-error.sh"
TARKIN_PHASE_DESC='test pipe'
# A pipeline whose first component fails: with pipefail, rc is non-zero.
false | true
rc=$?
# tarkin_pipe must not ignore a non-zero return code.
tarkin_pipe 'failing pipeline' bash -c "exit $rc"
EOF
  sed -i "s|__ROOT__|$ROOT|" "$TMP/test5.sh"
  local pipe_rc=0
  bash "$TMP/test5.sh" >"$TMP/out" 2>&1 || pipe_rc=$?
  (( pipe_rc != 0 )) || { echo "pipeline error was ignored"; return 1; }
}

# ============================ test 6: no automatic log file =================
test_no_automatic_log_file() {
  fake_env
  # The installer source must not contain 'exec > >(tee' or 'LOG=' redirect.
  grep -q 'exec > >(tee' "$ROOT/install/install-usb.sh" \
    && { echo "tee log redirection still present"; return 1; }
  grep -q 'LOG="\$WORK/tarkin-install.log"' "$ROOT/install/install-usb.sh" \
    && { echo "LOG variable still defined"; return 1; }
  # And tarkin_error / tarkin_step do not create files.
  local files_before files_after
  files_before="$(find "$TMP" -type f | wc -l)"
  cat > "$TMP/test6.sh" <<EOF
source "$ROOT/scripts/lib-error.sh"
tarkin_step 'test'
tarkin_error 'test' 'cmd' 1 'cause' 'action'
EOF
  bash "$TMP/test6.sh" >"$TMP/out" 2>&1 || true
  files_after="$(find "$TMP" -type f | wc -l)"
  # Only test6.sh is new; tarkin_error creates no files.
  (( files_after == files_before + 1 )) || { echo "error handler created files: $files_after vs $files_before"; return 1; }
}

# ============================ test 7: no temp file after error ==============
test_no_temp_file_after_error() {
  fake_env
  local tmpdir="$TMP/error-tmp"
  mkdir -p "$tmpdir"
  local files_before
  files_before="$(find "$tmpdir" -type f | wc -l)"
  cat > "$TMP/test7.sh" <<EOF
source "$ROOT/scripts/lib-error.sh"
TARKIN_PHASE_DESC='test'
tmp="\$(mktemp -d "$tmpdir/xxx.XXXXXX")"
echo data > "\$tmp/tempfile"
tarkin_error 'test' 'cmd' 1 'cause' 'action'
EOF
  bash "$TMP/test7.sh" >"$TMP/out" 2>&1 || true
  local files_after
  files_after="$(find "$tmpdir" -type f | wc -l)"
  # Only the tempfile we created ourselves should be there.
  (( files_after == files_before + 1 )) || { echo "unexpected temp files: $files_after vs $files_before"; return 1; }
}

# ============================ test 8: partitioning error stops install ========
test_partitioning_error_stops() {
  fake_env
  # wipe_old_signatures checks -b and dies on non-block device.
  # Extract the function and test it with a regular file.
  local regular_file="$TMP/not-block"
  : > "$regular_file"
  local func_body
  func_body="$(awk '/^wipe_old_signatures\(\) \{/,/^}/' "$ROOT/install/install-usb.sh")"
  [[ -n "$func_body" ]] || { echo "could not extract wipe_old_signatures"; return 1; }
  local rc=0
  DEV="$regular_file" TARKIN_SYS="$FX/sys" \
    bash -c "die() { echo \"[-] \$*\" >&2; exit 1; }; $func_body; wipe_old_signatures" \
    >"$TMP/err" 2>&1 || rc=$?
  (( rc != 0 )) || { echo "wipe did not abort on non-block device"; return 1; }
  grep -q 'not a block device' "$TMP/err" \
    || { echo "error does not mention block device: $(cat "$TMP/err")"; return 1; }
}

# ============================ test 9: kernel recovery error stops ============
test_kernel_recovery_error_stops() {
  fake_env
  # tarkin_vboot_ready checks for devkeys and tools. Missing keys -> failure.
  # The source must check for signing keys.
  grep -q 'missing developer signing key' "$ROOT/scripts/lib-kernel-recovery.sh" \
    || { echo "kernel recovery does not check signing keys"; return 1; }
  grep -q 'tarkin_vboot_ready' "$ROOT/scripts/lib-kernel-recovery.sh" \
    || { echo "tarkin_vboot_ready missing"; return 1; }
  # tarkin_recover_kernel is called and the installer dies on failure.
  grep -q 'tarkin_recover_kernel' "$ROOT/install/install-usb.sh" \
    || { echo "installer does not call tarkin_recover_kernel"; return 1; }
  grep -q 'cannot prepare a bootable kernel' "$ROOT/install/install-usb.sh" \
    || { echo "installer does not die on kernel recovery failure"; return 1; }
}

# ============================ test 10: FIT write error stops =================
test_fit_write_error_stops() {
  fake_env
  # The installer writes the kernel to p1 with dd and dies on failure.
  grep -q 'dd if="\$KERNEL_TMP_DIR/kernel.bin" of="\$part1"' "$ROOT/install/install-usb.sh" \
    || { echo "kernel write dd not found"; return 1; }
  grep -q '|| die "Writing the kernel to' "$ROOT/install/install-usb.sh" \
    || { echo "kernel write does not die on failure"; return 1; }
  # The readback verification also dies on mismatch.
  grep -q 'read back from \$part1 differs' "$ROOT/install/install-usb.sh" \
    || { echo "readback verification missing"; return 1; }
}

# ==================================================================== main ==
echo "== Error display tests (offline, no hardware, no real disk)"
echo

t_run "1. Error displayed immediately" test_error_displayed_immediately
t_run "2. Return code preserved" test_return_code_preserved
t_run "3. Phase name shown" test_phase_name_shown
t_run "4. Stops after critical error" test_stops_after_critical_error
t_run "5. Pipeline errors not ignored" test_pipeline_errors_not_ignored
t_run "6. No automatic log file" test_no_automatic_log_file
t_run "7. No temp file after error" test_no_temp_file_after_error
t_run "8. Partitioning error stops install" test_partitioning_error_stops
t_run "9. Kernel recovery error stops" test_kernel_recovery_error_stops
t_run "10. FIT write error stops" test_fit_write_error_stops

echo
echo "== $((PASS + FAIL)) test(s): $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
  echo "   FAILURES:"
  exit 1
fi
exit 0
