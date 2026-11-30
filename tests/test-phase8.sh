#!/bin/bash
# test-phase8.sh - the kernel set is installed where the booted system reads it.
#
# Phase 7 found that the installer copied modules to /usr/lib/modules and
# firmware to /usr/lib/firmware/updates, while Linux 6.6's firmware loader reads
# /lib/firmware only and Alpine's modprobe reads /lib/modules only (Alpine is
# not usr-merged). Phase 8 fixes it and this suite holds the fix in place.
#
# The fixtures are built to resemble a REAL Alpine rootfs (tests/lib-alpine-fixture.sh):
# a real /lib directory, a separate /usr/lib, and the module set of this board
# with its dependency chain and its firmware references.
#
# Nothing here needs root, a block device or a board.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=lib-test.sh
. "$HERE/lib-test.sh"
# shellcheck source=lib-alpine-fixture.sh
. "$HERE/lib-alpine-fixture.sh"
# shellcheck source=../scripts/lib-modules.sh
. "$ROOT/scripts/lib-modules.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/tarkin-phase8-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

INSTALLER="$ROOT/install/install-usb.sh"
SYNC="$ROOT/scripts/kernel-sync.sh"
CHECKER="$ROOT/scripts/check-usb.sh"
VAL="$ROOT/scripts/validate/boot-architecture.sh"
REL="6.6.147"

# helper: a fresh rootfs fixture with the kernel set installed correctly
good_root() {
  local d="$1"
  alpine_fixture_root "$d"
  alpine_fixture_kernel_set "$d" "$REL"
}

# --- 1. the installer writes under /lib ------------------------------------

test_installer_uses_lib_modules() {
  assert_grep 'tarkin_install_kernel_set' "$INSTALLER" \
    "the installer does not use the shared kernel-set installer"
  assert_grep '\$MNT\$TARKIN_FIRMWARE_DIR' "$INSTALLER" \
    "the installer does not use the firmware constant"
  # The old, broken form must be gone. It is matched as a full path expression
  # so that the comment explaining the defect does not trip it.
  if grep -qE 'mkdir -p "\$MNT/usr/lib/(modules|firmware)' "$INSTALLER"; then
    echo "the installer still creates a /usr/lib payload directory"; return 1
  fi
  if grep -qE 'cp -a "/lib/modules/\$KVER" "\$MNT/usr/lib/modules/"' "$INSTALLER"; then
    echo "the installer still copies modules into /usr/lib/modules"; return 1
  fi
  return 0
}

test_sync_uses_lib_modules() {
  if grep -qE 'cp -a "/lib/modules/\$ver" "\$target/usr/lib/modules/"' "$SYNC"; then
    echo "kernel-sync still copies modules into /usr/lib/modules"; return 1
  fi
  assert_grep 'tarkin_install_kernel_set' "$SYNC" \
    "kernel-sync does not use the shared kernel-set installer"
  return 0
}

test_constants_point_at_lib() {
  [[ "$TARKIN_MODULES_DIR" == "/lib/modules" ]] \
    || { echo "TARKIN_MODULES_DIR is $TARKIN_MODULES_DIR, expected /lib/modules"; return 1; }
  [[ "$TARKIN_FIRMWARE_DIR" == "/lib/firmware/updates" ]] \
    || { echo "TARKIN_FIRMWARE_DIR is $TARKIN_FIRMWARE_DIR, expected /lib/firmware/updates"; return 1; }
  # defined once: lib-kernel must not redefine them
  if grep -qE '^TARKIN_MODULES_DIR=' "$ROOT/scripts/lib-kernel.sh"; then
    echo "lib-kernel.sh redefines TARKIN_MODULES_DIR (two sources of truth)"; return 1
  fi
  return 0
}

# --- 2. a correct Alpine tree passes --------------------------------------

test_correct_tree_passes() {
  local r="$TMP/good1" out
  good_root "$r"
  out="$(tarkin_verify_kernel_set "$r" "$REL" 2>&1)" || { echo "a correct tree was rejected: $out"; return 1; }
  grep -q '/lib is a real directory' <<<"$out" || { echo "the tree was not detected as non-usr-merged"; return 1; }
  grep -q 'module trees under /lib/modules' <<<"$out" || { echo "modules were not found under /lib"; return 1; }
  grep -q '/lib/firmware/updates exists' <<<"$out" || { echo "firmware was not found under /lib"; return 1; }
  return 0
}

test_installer_function_places_files_under_lib() {
  # Run the installer's own function against an empty Alpine root and a fake
  # ChromeOS source: the result must be readable the way the kernel reads it.
  local r="$TMP/target" src="$TMP/chromeos"
  alpine_fixture_root "$r"
  alpine_fixture_chromeos_source "$src" "$REL"

  tarkin_install_kernel_set "$r" "$REL" "$src/lib/modules" "$src/lib/firmware" >/dev/null 2>&1 \
    || { echo "tarkin_install_kernel_set failed on a valid source"; return 1; }

  [[ -d "$r/lib/modules/$REL" ]] || { echo "modules are not under /lib/modules"; return 1; }
  [[ -s "$r/lib/firmware/updates/mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin" ]] \
    || { echo "firmware is not under /lib/firmware/updates"; return 1; }
  # and nothing was parked in the path modprobe does not read
  [[ ! -d "$r/usr/lib/modules" ]] || { echo "a /usr/lib/modules directory was created"; return 1; }
  [[ "$(cat "$r/etc/tarkin/kernel-release")" == "$REL" ]] \
    || { echo "kernel-release was not written"; return 1; }
  return 0
}

# --- 3. the pre-phase-8 layout is rejected --------------------------------

test_usr_lib_only_layout_rejected() {
  local r="$TMP/bad1" out
  alpine_fixture_root "$r"
  alpine_fixture_wrong_layout "$r" "$REL"
  if out="$(tarkin_layout_report "$r" 2>&1)"; then
    echo "a /usr/lib-only payload was accepted: $out"; return 1
  fi
  grep -q 'stale pre-phase-8 layout' <<<"$out" \
    || { echo "the report does not name the stale layout"; return 1; }
  return 0
}

test_installer_removes_stale_usr_lib_tree() {
  local r="$TMP/bad2" src="$TMP/chromeos2"
  alpine_fixture_root "$r"
  mkdir -p "$r/usr/lib/modules/$REL"
  alpine_fixture_chromeos_source "$src" "$REL"
  tarkin_install_kernel_set "$r" "$REL" "$src/lib/modules" "$src/lib/firmware" >/dev/null 2>&1 \
    || { echo "install failed"; return 1; }
  [[ ! -d "$r/usr/lib/modules" ]] \
    || { echo "the stale /usr/lib/modules tree survived the install"; return 1; }
  return 0
}

# --- 4. kernel release matching -------------------------------------------

test_kernel_release_mismatch_detected() {
  local r="$TMP/rel1" out
  good_root "$r"
  printf '6.6.148\n' > "$r/etc/tarkin/kernel-release"
  if tarkin_layout_report "$r" >/dev/null 2>&1; then
    echo "a release with no module tree was accepted"; return 1
  fi
  out="$(tarkin_layout_report "$r" 2>&1)"
  grep -q 'does not exist' <<<"$out" || { echo "the mismatch is not named"; return 1; }
  return 0
}

test_vermagic_of_another_release_detected() {
  local r="$TMP/vm1" out
  good_root "$r"
  # One module built for a different kernel: the classic "copied the wrong
  # tree" case. The set must be rejected, and the module named.
  sed -i "s/vermagic=$REL/vermagic=6.6.30/" \
    "$r/lib/modules/$REL/kernel/drivers/platform/chrome/cros-ec-spi.ko"
  if tarkin_module_ident_report "$r" "$REL" >/dev/null 2>&1; then
    echo "a module with a foreign vermagic was accepted"; return 1
  fi
  out="$(tarkin_module_ident_report "$r" "$REL" 2>&1)"
  grep -q 'cros-ec-spi.ko' <<<"$out" || { echo "the offending module is not named"; return 1; }
  grep -q 'not for release' <<<"$out" || { echo "the reason is not stated"; return 1; }
  return 0
}

test_wrong_architecture_detected() {
  local r="$TMP/arch1" out
  alpine_fixture_root "$r"
  alpine_fixture_kernel_set "$r" "$REL" x86_64
  if tarkin_module_ident_report "$r" "$REL" >/dev/null 2>&1; then
    echo "x86_64 modules were accepted on an aarch64 board"; return 1
  fi
  out="$(tarkin_module_ident_report "$r" "$REL" 2>&1)"
  grep -q 'ELF machine x86_64, expected aarch64' <<<"$out" \
    || { echo "the architecture mismatch is not reported"; return 1; }
  return 0
}

test_installer_refuses_foreign_vermagic() {
  local r="$TMP/ref1" src="$TMP/chromeos3"
  alpine_fixture_root "$r"
  alpine_fixture_chromeos_source "$src" "$REL"
  sed -i "s/vermagic=$REL/vermagic=6.6.30/" \
    "$src/lib/modules/$REL/kernel/drivers/platform/chrome/cros-ec-spi.ko"
  if tarkin_install_kernel_set "$r" "$REL" "$src/lib/modules" "$src/lib/firmware" >/dev/null 2>&1; then
    echo "the installer copied a module set built for another kernel"; return 1
  fi
  [[ ! -d "$r/lib/modules/$REL" ]] \
    || { echo "a partial module tree was left behind after the refusal"; return 1; }
  return 0
}

# --- 5. missing modules and missing firmware are detected -----------------

test_missing_module_detected() {
  local r="$TMP/miss1" out
  good_root "$r"
  rm -f "$r/lib/modules/$REL/kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925-common.ko"
  if tarkin_module_ident_report "$r" "$REL" >/dev/null 2>&1; then
    echo "a dependency that is not in the tree was accepted"; return 1
  fi
  out="$(tarkin_module_ident_report "$r" "$REL" 2>&1)"
  grep -q 'mt7925-common.ko, which is not in the tree' <<<"$out" \
    || { echo "the missing dependency is not named"; return 1; }
  return 0
}

test_empty_module_tree_detected() {
  local r="$TMP/miss2" out
  alpine_fixture_root "$r"
  mkdir -p "$r/lib/modules/$REL"
  out="$(tarkin_module_ident_report "$r" "$REL" 2>&1)" && { echo "an empty tree was accepted"; return 1; }
  grep -q 'no \*.ko files' <<<"$out" || { echo "the empty tree is not reported"; return 1; }
  return 0
}

test_missing_firmware_detected() {
  local r="$TMP/fw1" out
  good_root "$r"
  rm -f "$r/lib/firmware/updates/mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin"
  out="$(tarkin_firmware_refs_report "$r" "$REL" 2>&1)" && { echo "missing firmware was accepted"; return 1; }
  grep -q 'WIFI_RAM_CODE_MT7925_1_1.bin is requested by a module' <<<"$out" \
    || { echo "the missing firmware file is not named"; return 1; }
  return 0
}

test_firmware_at_distro_path_is_accepted() {
  # /lib/firmware/<file> is a valid location: the loader reads it after
  # /lib/firmware/updates. The check must not demand the updates path alone.
  local r="$TMP/fw2"
  good_root "$r"
  mkdir -p "$r/lib/firmware/mediatek/mt7925"
  mv "$r/lib/firmware/updates/mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin" \
     "$r/lib/firmware/mediatek/mt7925/"
  tarkin_firmware_refs_report "$r" "$REL" >/dev/null 2>&1 \
    || { echo "firmware at /lib/firmware was rejected"; return 1; }
  return 0
}

test_firmware_under_usr_lib_is_not_found() {
  local r="$TMP/fw3" out
  good_root "$r"
  mkdir -p "$r/usr/lib/firmware/updates/mediatek/mt7925"
  cp -a "$r/lib/firmware/updates/mediatek/mt7925/." "$r/usr/lib/firmware/updates/mediatek/mt7925/"
  rm -rf "$r/lib/firmware/updates"
  # The report must FAIL (return non-zero) and say why. Written as a test of
  # the failure, not of the success: this assertion was inverted once, which is
  # exactly the kind of mistake a fixture-derived test cannot catch.
  if out="$(tarkin_firmware_refs_report "$r" "$REL" 2>&1)"; then
    echo "firmware under /usr/lib was accepted (the kernel does not read it): $out"
    return 1
  fi
  grep -q 'is on none of the kernel search paths' <<<"$out" || { echo "the reason is not stated"; return 1; }
  return 0
}

# --- 6. depmod indexes ----------------------------------------------------

test_missing_depmod_index_detected() {
  local r="$TMP/dep1" out
  good_root "$r"
  rm -f "$r/lib/modules/$REL/modules.dep"
  out="$(tarkin_module_ident_report "$r" "$REL" 2>&1)" && { echo "a tree without modules.dep was accepted"; return 1; }
  grep -q 'depmod was not run' <<<"$out" || { echo "the missing index is not reported"; return 1; }
  return 0
}

# --- 7. FIT integration ---------------------------------------------------

test_fit_checker_rejects_bad_configs() {
  # Through the phase-7 validator, which phase 8 extends.
  local t="$TMP/fit"
  mkdir -p "$t"

  cat > "$t/ok.its" <<'ITS'
/dts-v1/;
/ {
  images {
    kernel-1 { data = "kernel"; type = "kernel"; compression = "none"; };
    fdt-main { data = "fdt"; type = "flat_dt"; compression = "none"; };
    overlay-1 { data = "ovl"; type = "flat_dt"; compression = "none"; };
  };
  configurations {
    conf-1 { kernel = "kernel-1"; fdt = "fdt-main", "overlay-1"; compatible = "google,tarkin"; };
  };
};
ITS
  bash "$VAL" --fit "$t/ok.its" >/dev/null 2>&1 \
    || { echo "a valid FIT description was rejected"; return 1; }

  # gzip: depthcharge has no gzip decoder
  sed 's/compression = "none"/compression = "gzip"/' "$t/ok.its" > "$t/gz.its"
  if bash "$VAL" --fit "$t/gz.its" >/dev/null 2>&1; then
    echo "a gzip image was accepted"; return 1
  fi

  # no fdt in the config: depthcharge skips the config entirely
  sed '/fdt = "fdt-main"/d' "$t/ok.its" > "$t/nofdt.its"
  if bash "$VAL" --fit "$t/nofdt.its" >/dev/null 2>&1; then
    echo "a config without an fdt was accepted"; return 1
  fi

  # an empty data property: names an image it does not carry
  sed 's/data = "ovl"/data = ""/' "$t/ok.its" > "$t/empty.its"
  if bash "$VAL" --fit "$t/empty.its" >/dev/null 2>&1; then
    echo "an image with empty data was accepted"; return 1
  fi
  return 0
}

test_kernel_image_checker() {
  local t="$TMP/img"
  mkdir -p "$t"

  # A synthetic arm64 Image: magic at 0x38, text_offset 0, flags 0x0a.
  {
    head -c 8 /dev/zero
    head -c 8 /dev/zero                       # text_offset = 0
    printf '\000\100\000\000\000\000\000\000'  # image_size = 16384
    printf '\012\000\000\000\000\000\000\000'  # flags = 0x0a
    head -c 24 /dev/zero                      # offsets 32..55, so the magic lands at 56
    printf 'ARM\144'                          # magic "ARM\x64"
    head -c 16324 /dev/zero                   # total 16384 = image_size
  } > "$t/Image"
  bash "$VAL" --image "$t/Image" >/dev/null 2>&1 \
    || { echo "a valid arm64 Image header was rejected"; return 1; }

  # A vmlinux (ELF), not an Image: depthcharge cannot jump into it.
  printf '\177ELF\002\001\001' > "$t/vmlinux"
  head -c 200 /dev/zero >> "$t/vmlinux"
  if bash "$VAL" --image "$t/vmlinux" >/dev/null 2>&1; then
    echo "an ELF file was accepted as an arm64 Image"; return 1
  fi
  return 0
}

test_fit_tools_available_for_used_compression() {
  # none needs nothing; lzma needs xz; lz4 needs lz4. The check must pass or
  # fail on facts, not on a wish.
  bash "$VAL" --tools none >/dev/null 2>&1 \
    || { echo "the 'none' case failed (it needs no tool)"; return 1; }
  if command -v xz >/dev/null 2>&1; then
    bash "$VAL" --tools lzma >/dev/null 2>&1 || { echo "lzma rejected although xz exists"; return 1; }
  else
    if bash "$VAL" --tools lzma >/dev/null 2>&1; then
      echo "lzma accepted although xz is missing"; return 1
    fi
  fi
  return 0
}

# --- 8. the checker reports the real paths --------------------------------

test_check_usb_uses_lib_paths() {
  if grep -qE 'ls "\$MNT/lib/modules"' "$CHECKER"; then
    echo "check-usb still reads a hard-coded /lib/modules path"; return 1
  fi
  assert_grep 'tarkin_verify_kernel_set' "$CHECKER" \
    "check-usb does not run the kernel-set verification"
  assert_grep '\$MNT\$TARKIN_MODULES_DIR' "$CHECKER" \
    "check-usb does not use the modules constant"
  return 0
}

# --- 9. no hardware claims, no destructive verbs --------------------------

test_no_new_flash_script() {
  local f
  for f in "$ROOT/scripts/flash.sh" "$ROOT/install/flash-usb.sh" "$ROOT/install/flash.sh"; do
    [[ -e "$f" ]] && { echo "a flash script appeared: ${f#"$ROOT"/}"; return 1; }
  done
  return 0
}

test_lib_modules_is_read_only() {
  local f="$ROOT/scripts/lib-modules.sh" bad=0
  if grep -qE '\b(dd if=[^ ]* of=/dev|mkfs|fdisk|sgdisk|wipefs)\b' "$f"; then
    bad=1; echo "lib-modules.sh contains a destructive device verb"
  fi
  # It writes inside the root it is given, and never outside it: no absolute
  # path may appear on the left of a redirection or as a cp/mv target.
  if grep -qE '^\s*(cp|mv|rm -rf) +[^ ]+ +/lib/' "$f"; then
    bad=1; echo "lib-modules.sh writes to the host's /lib"
  fi
  return $bad
}

t_run "constants point at /lib (single definition)"        test_constants_point_at_lib
t_run "installer installs the kernel set under /lib"       test_installer_uses_lib_modules
t_run "kernel-sync installs under /lib"                    test_sync_uses_lib_modules
t_run "a correct Alpine tree passes every check"           test_correct_tree_passes
t_run "the installer function places files under /lib"     test_installer_function_places_files_under_lib
t_run "a /usr/lib-only payload is rejected"                test_usr_lib_only_layout_rejected
t_run "a stale /usr/lib tree is removed on install"        test_installer_removes_stale_usr_lib_tree
t_run "a kernel release without a tree is detected"        test_kernel_release_mismatch_detected
t_run "a foreign vermagic is detected"                     test_vermagic_of_another_release_detected
t_run "a wrong architecture is detected"                   test_wrong_architecture_detected
t_run "the installer refuses a foreign vermagic"           test_installer_refuses_foreign_vermagic
t_run "a missing dependency is detected"                   test_missing_module_detected
t_run "an empty module tree is detected"                   test_empty_module_tree_detected
t_run "missing firmware is detected"                       test_missing_firmware_detected
t_run "firmware at /lib/firmware is accepted"              test_firmware_at_distro_path_is_accepted
t_run "firmware under /usr/lib is NOT found"               test_firmware_under_usr_lib_is_not_found
t_run "a missing depmod index is detected"                 test_missing_depmod_index_detected
t_run "FIT: bad configs are rejected"                      test_fit_checker_rejects_bad_configs
t_run "kernel image: only an arm64 Image passes"           test_kernel_image_checker
t_run "FIT: the tool for the used compression must exist"   test_fit_tools_available_for_used_compression
test_a_usr_merged_root_is_not_called_stale() {
  # A root where /lib is a symlink to usr/lib puts the modules in
  # /usr/lib/modules because that is /lib/modules. Check 1 accepts that layout;
  # check 5 must not then call the very same directory a stale copy.
  local root out
  root="$(mktemp -d)"; trap 'rm -rf "$root"' RETURN
  mkdir -p "$root/usr/lib/modules/6.9.0" "$root/usr/lib/firmware"
  ln -s usr/lib "$root/lib"
  out="$(tarkin_layout_report "$root" 2>&1)"
  grep -q 'is a symlink -> usr/lib' <<<"$out" || { echo "the usr-merged layout was not recognised: $out"; return 1; }
  if grep -q 'stale pre-phase-8 layout' <<<"$out"; then
    echo "a usr-merged root was reported as carrying a stale copy: $out"
    return 1
  fi
  return 0
}

test_a_real_lib_with_a_usr_copy_is_still_stale() {
  # The defect phase 8 fixed: a real /lib/modules AND a copy under /usr/lib.
  # Alpine is not usr-merged, so here the second copy really is unreadable.
  local root out
  root="$(mktemp -d)"; trap 'rm -rf "$root"' RETURN
  mkdir -p "$root/lib/modules/6.9.0" "$root/lib/firmware" "$root/usr/lib/modules/6.9.0"
  out="$(tarkin_layout_report "$root" 2>&1)"
  grep -q 'is a real directory' <<<"$out" || { echo "the non-usr-merged layout was not recognised: $out"; return 1; }
  grep -q 'stale pre-phase-8 layout' <<<"$out" \
    || { echo "a stray /usr/lib/modules copy was not reported: $out"; return 1; }
  return 0
}

t_run "a usr-merged root is not called stale"              test_a_usr_merged_root_is_not_called_stale
t_run "a real /lib with a /usr copy is stale"              test_a_real_lib_with_a_usr_copy_is_still_stale
t_run "check-usb reports the real paths"                   test_check_usb_uses_lib_paths
t_run "no flash script was added"                          test_no_new_flash_script
t_run "lib-modules.sh is read-only for devices"            test_lib_modules_is_read_only

t_summary
