#!/bin/bash
# test-phase7.sh - offline checks for the phase-7 boot-architecture deliverables.
#
# Everything here is offline: no block device, no root, no network, no board.
# It checks that the documents say what phase 7 claims, that the read-only
# validator enforces the depthcharge and kernel-set contracts, and that neither
# the documents nor the code have quietly acquired a destructive step.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"

VAL="$ROOT/scripts/validate/boot-architecture.sh"
DOCS=(
  "$ROOT/docs/PHASE7-BOOT-ARCHITECTURE.md"
  "$ROOT/docs/PHASE7-KERNEL-COMPATIBILITY.md"
  "$ROOT/docs/PHASE7-USB-LAYOUT.md"
  "$ROOT/docs/PHASE7-IMPLEMENTATION-PLAN.md"
)

test_deliverables_exist() {
  local d
  for d in "${DOCS[@]}"; do
    [[ -s "$d" ]] || { echo "missing or empty: $(basename "$d")"; return 1; }
  done
  [[ -x "$VAL" ]] || [[ -f "$VAL" ]] || { echo "missing validator"; return 1; }
  return 0
}

test_documents_are_substantial() {
  local d n
  for d in "${DOCS[@]}"; do
    n="$(wc -l < "$d")"
    (( n >= 60 )) || { echo "$(basename "$d") is only $n lines"; return 1; }
  done
  return 0
}

test_validator_self_test_passes() {
  local out rc
  out="$(bash "$VAL" --self-test 2>&1)"; rc=$?
  (( rc == 0 )) || { echo "self-test failed: $out"; return 1; }
  grep -q '0 failed' <<<"$out" || { echo "self-test did not report 0 failed"; return 1; }
  return 0
}

test_validator_refuses_gzip() {
  # depthcharge supports none/lzma/lz4 only; a gzip FIT must be refused.
  local t
  t="$(mktemp -d)"
  cat > "$t/gz.its" <<'ITS'
/dts-v1/;
/ {
  images { kernel { data = "x"; compression = "gzip"; }; fdt { data = "y"; compression = "none"; }; };
  configurations { c { kernel = "kernel"; fdt = "fdt"; compatible = "google,tarkin"; }; };
};
ITS
  if bash "$VAL" --fit "$t/gz.its" >/dev/null 2>&1; then
    rm -rf "$t"; echo "gzip FIT was accepted"; return 1
  fi
  rm -rf "$t"
  return 0
}

test_validator_refuses_config_without_fdt() {
  local t
  t="$(mktemp -d)"
  cat > "$t/nofdt.its" <<'ITS'
/dts-v1/;
/ {
  images { kernel { data = "x"; compression = "none"; }; };
  configurations { c { kernel = "kernel"; compatible = "google,tarkin"; }; };
};
ITS
  if bash "$VAL" --fit "$t/nofdt.its" >/dev/null 2>&1; then
    rm -rf "$t"; echo "a FIT config without an fdt was accepted"; return 1
  fi
  rm -rf "$t"
  return 0
}

test_validator_accepts_correct_layout() {
  local t
  t="$(mktemp -d)"
  mkdir -p "$t/root/lib/modules/6.6.147" "$t/root/lib/firmware/updates/mediatek" \
           "$t/root/usr/lib" "$t/root/etc/tarkin"
  printf '6.6.147\n' > "$t/root/etc/tarkin/kernel-release"
  if ! bash "$VAL" --tree "$t/root" >/dev/null 2>&1; then
    rm -rf "$t"; echo "a correct /lib layout was rejected"; return 1
  fi
  rm -rf "$t"
  return 0
}

test_validator_rejects_usr_lib_only_layout() {
  # This is the phase-7 defect: Alpine is not usr-merged, so /usr/lib/modules
  # is invisible to modprobe and /usr/lib/firmware to the 6.6 firmware loader.
  local t
  t="$(mktemp -d)"
  mkdir -p "$t/root/usr/lib/modules/6.6.147" "$t/root/usr/lib/firmware/updates" \
           "$t/root/lib" "$t/root/etc/tarkin"
  printf '6.6.147\n' > "$t/root/etc/tarkin/kernel-release"
  if bash "$VAL" --tree "$t/root" >/dev/null 2>&1; then
    rm -rf "$t"; echo "a payload only under /usr/lib was accepted"; return 1
  fi
  rm -rf "$t"
  return 0
}

test_architecture_choice_is_stated() {
  local d="$ROOT/docs/PHASE7-BOOT-ARCHITECTURE.md"
  assert_grep 'Architecture A is implemented first' "$d" "the decision is not stated"
  assert_grep 'Architecture B' "$d" "Architecture B is not discussed"
  return 0
}

test_no_claim_that_b_boots() {
  local d="$ROOT/docs/PHASE7-BOOT-ARCHITECTURE.md"
  assert_grep 'does not boot today' "$d" "the doc does not say Architecture B does not boot"
  return 0
}

test_evidence_is_cited_from_source() {
  # The compatibility doc must name its sources, not assert from memory.
  local d="$ROOT/docs/PHASE7-KERNEL-COMPATIBILITY.md"
  assert_grep 'firmware_loader/main.c' "$d" "the 6.6 firmware loader is not cited"
  assert_grep '/lib/firmware/updates' "$d" "the firmware search path is not quoted"
  assert_grep 'meson.build' "$d" "kmod's module directory is not cited"
  assert_grep 'alpine-baselayout' "$d" "Alpine's filesystem layout is not cited"
  return 0
}

test_depthcharge_contract_documented() {
  local d="$ROOT/docs/PHASE7-BOOT-ARCHITECTURE.md"
  assert_grep 'fit.c' "$d" "depthcharge source is not cited"
  assert_grep 'linux,initrd-start' "$d" "the ramdisk mechanism is not documented"
  assert_grep 'lzma' "$d" "the supported compressions are not listed"
  return 0
}

test_signing_flag_documented() {
  local d="$ROOT/docs/PHASE7-USB-LAYOUT.md"
  assert_grep 'flags 0' "$d" "the --flags 0 requirement is not recorded"
  assert_grep 'dev_boot_signed_only' "$d" "the firmware flag is not recorded"
  assert_grep 'Ctrl+U' "$d" "the boot key is not recorded"
  return 0
}

test_no_flash_or_install_script_created() {
  # Phase 7 must not ship a new flash/install script.
  local f bad=0
  for f in flash.sh install-usb-phase7.sh flash-usb.sh; do
    [[ -e "$ROOT/scripts/$f" ]] && { echo "a new script appeared: scripts/$f"; bad=1; }
    [[ -e "$ROOT/install/$f" ]] && { echo "a new script appeared: install/$f"; bad=1; }
  done
  return $bad
}

test_validator_is_read_only() {
  # No write verb may appear in the validator: it inspects, it never modifies.
  local f="$VAL" bad=0
  if grep -qE '(^|[^|&>])>[[:space:]]*"[^"]*/dev/' "$f"; then bad=1; echo "writes to /dev"; fi
  if grep -qE '[^2]>>[[:space:]]*/dev/' "$f"; then bad=1; echo "appends to /dev"; fi
  if grep -qE '\b(mkfs|fdisk|sgdisk|cgpt (add|create|boot|repair)|dd if=[^ ]* of=/dev|wipefs)\b' "$f"; then
    bad=1; echo "contains a destructive device verb"
  fi
  return $bad
}

test_docs_never_claim_hardware_tested() {
  local d bad=0
  for d in "${DOCS[@]}"; do
    if grep -qiE 'we (have )?tested on (the )?(chromebook|cm1406)|booted on the (cm1406|chromebook)' "$d"; then
      echo "$(basename "$d") claims a hardware test"; bad=1
    fi
  done
  return $bad
}

test_plan_names_the_path_defect() {
  local d="$ROOT/docs/PHASE7-IMPLEMENTATION-PLAN.md"
  assert_grep 'usr/lib' "$d" "the plan does not mention the payload path"
  assert_grep '/lib' "$d" "the plan does not name the correct path"
  return 0
}

t_run "phase-7 deliverables exist"                    test_deliverables_exist
t_run "phase-7 documents are substantial"             test_documents_are_substantial
t_run "validator self-test passes"                    test_validator_self_test_passes
t_run "validator refuses a gzip FIT"                  test_validator_refuses_gzip
t_run "validator refuses a config without an fdt"     test_validator_refuses_config_without_fdt
t_run "validator accepts a correct /lib layout"       test_validator_accepts_correct_layout
t_run "validator rejects a /usr/lib-only layout"      test_validator_rejects_usr_lib_only_layout
t_run "the architecture choice is stated"             test_architecture_choice_is_stated
t_run "no claim that Architecture B boots"            test_no_claim_that_b_boots
t_run "evidence is cited from source"                 test_evidence_is_cited_from_source
t_run "depthcharge contract is documented"            test_depthcharge_contract_documented
t_run "signing flag and boot key are documented"      test_signing_flag_documented
t_run "no flash/install script was created"           test_no_flash_or_install_script_created
t_run "the validator is read-only"                    test_validator_is_read_only
t_run "docs never claim a hardware test"              test_docs_never_claim_hardware_tested
t_run "the plan names the payload path defect"        test_plan_names_the_path_defect

t_summary
