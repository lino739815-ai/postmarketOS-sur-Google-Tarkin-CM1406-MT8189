# shellcheck shell=bash
# lib-alpine-fixture.sh - build a rootfs tree that looks like a real Alpine one.
#
# WHY THIS FILE EXISTS
#
# Phase 7 found that tests/test-kernel.sh built its fixture with
#   mkdir -p "$r/usr/lib/modules/$ver"
# and then asserted that the manifest mentions usr/lib/modules. The fixture was
# derived from the implementation, so the test could only ever agree with it,
# and a real defect (modules installed where modprobe does not look) stayed
# green.
#
# The rule this file enforces is the opposite one: the fixture is built from the
# EXTERNAL layout, i.e. from what alpinelinux/aports actually installs:
#
#   main/alpine-baselayout 3.8.0, package():
#       install -d ... lib lib/firmware lib/modules-load.d lib/sysctl.d ...
#                     usr usr/lib usr/lib/modules-load.d usr/lib/sysctl.d ...
#       ln -s ../run var/run ; ln -s ../run/lock var/lock
#   -> /lib is a REAL directory. Alpine is not usr-merged.
#
#   kmod 34.4, meson.build: MODULE_DIRECTORY = /lib/modules
#   v6.6 firmware_loader/main.c, fw_path[]: /lib/firmware/updates, /lib/firmware
#
# So a faithful fixture has a real lib/, a separate usr/lib/, and NO symlink
# between them. A tree where /lib is a symlink is the *usr-merged* case, which
# is tested separately and on purpose.

# alpine_fixture_root <dir>: create the directory skeleton of an Alpine rootfs.
alpine_fixture_root() {
  local r="$1"
  local d
  for d in dev dev/pts dev/shm etc etc/apk etc/modprobe.d etc/modules-load.d \
           etc/network etc/profile.d etc/sysctl.d \
           home lib lib/firmware lib/modules lib/modules-load.d lib/sysctl.d \
           media media/cdrom media/floppy media/usb mnt opt proc root run run/lock \
           sbin srv sys tmp usr usr/bin usr/lib usr/lib/modules-load.d \
           usr/lib/sysctl.d usr/local usr/local/bin usr/local/lib usr/local/share \
           usr/sbin usr/share usr/share/man var var/cache var/lib var/local \
           var/log var/spool var/tmp; do
    mkdir -p "$r/$d"
  done
  # The only symlinks alpine-baselayout makes, in this area.
  ln -sfn ../run "$r/var/run"
  ln -sfn ../run/lock "$r/var/lock"
  chmod 1777 "$r/tmp" "$r/var/tmp" 2>/dev/null || true
  printf 'localhost\n' > "$r/etc/hostname"
  printf 'root:x:0:0:root:/root:/bin/ash\n' > "$r/etc/passwd"
  printf 'root:!:0:0:::::\n' > "$r/etc/shadow"
  return 0
}

# _fixture_ko <path> <vermagic-release> <arch> <depends> <firmware...>
# A synthetic .ko: enough ELF to carry a machine, enough .modinfo to carry a
# vermagic, a depends= line and firmware= lines. It is not loadable and does not
# pretend to be: the checks below read metadata, never execute it.
_fixture_ko() {
  local path="$1" rel="$2" arch="$3" depends="${4:-}" firmware="${5:-}"
  local machine
  case "$arch" in
    aarch64) machine=183 ;;
    x86_64)  machine=62 ;;
    *)       machine="$arch" ;;
  esac
  mkdir -p "$(dirname "$path")"
  {
    printf '\177ELF'
    printf '\002\001\001\000\000\000\000\000\000\000\000\000'
    printf '\001\000'                       # e_type = ET_REL
    printf "\\$(printf '%03o' $(( machine & 255 )))\\$(printf '%03o' $(( machine >> 8 )))"
    printf '\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000'
    printf '\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000'
    printf '\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000'
    printf '\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000'
    printf '.modinfo\000'
    printf 'vermagic=%s SMP preempt mod_unload modversions aarch64\000' "$rel"
    printf 'depends=%s\000' "$depends"
    local fw
    for fw in $firmware; do printf 'firmware=%s\000' "$fw"; done
  } > "$path"
}

# alpine_fixture_kernel_set <root> <release> [arch]
#
# Populate <root> the way the CORRECT installer must: modules under /lib/modules
# and firmware under /lib/firmware/updates, with a real depmod index.
# The set mirrors what the board actually needs: the MT7925 radio (which pulls
# mt7925_common + mt76_connac_lib, exactly the dependency chain ChromeOS has),
# the MediaTek DRM stack, the EC keyboard, and the audio codec.
alpine_fixture_kernel_set() {
  local r="$1" rel="$2" arch="${3:-aarch64}"
  local m="$r/lib/modules/$rel"
  local fw="$r/lib/firmware/updates"

  mkdir -p "$m/kernel/drivers/net/wireless/mediatek/mt76/mt7925" \
           "$m/kernel/drivers/net/wireless/mediatek/mt76" \
           "$m/kernel/drivers/gpu/drm/mediatek" \
           "$m/kernel/drivers/platform/chrome" \
           "$m/kernel/sound/soc/codecs" \
           "$fw/mediatek/mt7925" "$r/etc/tarkin"

  _fixture_ko "$m/kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925e.ko" \
    "$rel" "$arch" "mt7925_common,mt76_connac_lib" \
    "mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin"
  _fixture_ko "$m/kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925-common.ko" \
    "$rel" "$arch" "mt76_connac_lib" ""
  _fixture_ko "$m/kernel/drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko" \
    "$rel" "$arch" "" ""
  _fixture_ko "$m/kernel/drivers/gpu/drm/mediatek/mtk-drm.ko" "$rel" "$arch" "" ""
  _fixture_ko "$m/kernel/drivers/gpu/drm/mediatek/mtk-dsi.ko" "$rel" "$arch" "mtk-drm" ""
  _fixture_ko "$m/kernel/drivers/platform/chrome/cros-ec-spi.ko" "$rel" "$arch" "" ""
  _fixture_ko "$m/kernel/sound/soc/codecs/snd-soc-rt5650.ko" "$rel" "$arch" "" ""

  # Real blobs have content: a zero-byte file is not firmware, and the checks
  # below use -s on purpose.
  printf 'RAMCODE' > "$fw/mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin"
  printf 'MCUPATCH' > "$fw/mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin"
  printf 'BTRAMCODE' > "$fw/mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin"

  # A depmod index in depmod's own format: "path:" then the space-separated
  # dependencies, paths relative to the module tree.
  {
    printf 'kernel/drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko:\n'
    printf 'kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925-common.ko: '\
'kernel/drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko\n'
    printf 'kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925e.ko: '\
'kernel/drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925-common.ko\n'
    printf 'kernel/drivers/gpu/drm/mediatek/mtk-drm.ko:\n'
    printf 'kernel/drivers/gpu/drm/mediatek/mtk-dsi.ko: kernel/drivers/gpu/drm/mediatek/mtk-drm.ko\n'
    printf 'kernel/drivers/platform/chrome/cros-ec-spi.ko:\n'
    printf 'kernel/sound/soc/codecs/snd-soc-rt5650.ko:\n'
  } > "$m/modules.dep"
  # modules.alias may legitimately be empty (no module declares an alias);
  # modules.dep may not.
  : > "$m/modules.alias"
  find "$m" -type f -name '*.ko' -printf '%P\n' | LC_ALL=C sort > "$m/modules.order"

  printf '%s\n' "$rel" > "$r/etc/tarkin/kernel-release"
  printf '%s\n' "$rel" > "$r/etc/tarkin/mainline-releases" 2>/dev/null || true
  rm -f "$r/etc/tarkin/mainline-releases"
  return 0
}

# alpine_fixture_wrong_layout <root> <release>
# The layout the project shipped before phase 8: the payload under /usr/lib.
# Kept in the fixture set on purpose, so a test can prove it is rejected.
alpine_fixture_wrong_layout() {
  local r="$1" rel="$2"
  alpine_fixture_kernel_set "$r" "$rel"
  mkdir -p "$r/usr/lib/modules" "$r/usr/lib/firmware/updates"
  mv "$r/lib/modules/$rel" "$r/usr/lib/modules/"
  cp -a "$r/lib/firmware/updates/." "$r/usr/lib/firmware/updates/"
  rm -rf "$r/lib/firmware/updates"
  return 0
}

# alpine_fixture_chromeos_source <dir> <release>
#
# The OTHER side of an install: what ChromeOS itself provides on the host.
# On ChromeOS the firmware lives at /lib/firmware/<vendor>/... -- the installer
# copies it INTO /lib/firmware/updates/ on the stick, because the update path is
# searched first and therefore wins over linux-firmware's copy. Keeping the two
# layouts distinct in the fixtures is what catches a doubled "updates/updates"
# directory (which this fixture set did catch, once).
alpine_fixture_chromeos_source() {
  local r="$1" rel="$2"
  alpine_fixture_root "$r"
  # modules, at the host path the installer reads
  local m="$r/lib/modules/$rel"
  mkdir -p "$m/kernel/drivers/net/wireless/mediatek/mt76/mt7925" \
           "$m/kernel/drivers/gpu/drm/mediatek" \
           "$m/kernel/drivers/platform/chrome" \
           "$m/kernel/sound/soc/codecs"
  _fixture_ko "$m/kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925e.ko" \
    "$rel" aarch64 "mt7925_common,mt76_connac_lib" \
    "mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin"
  _fixture_ko "$m/kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925-common.ko" \
    "$rel" aarch64 "mt76_connac_lib" ""
  _fixture_ko "$m/kernel/drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko" \
    "$rel" aarch64 "" ""
  _fixture_ko "$m/kernel/drivers/gpu/drm/mediatek/mtk-drm.ko" "$rel" aarch64 "" ""
  _fixture_ko "$m/kernel/drivers/platform/chrome/cros-ec-spi.ko" "$rel" aarch64 "" ""
  _fixture_ko "$m/kernel/sound/soc/codecs/snd-soc-rt5650.ko" "$rel" aarch64 "" ""
  {
    printf 'kernel/drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko:\n'
    printf 'kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925-common.ko: kernel/drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko\n'
    printf 'kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925e.ko: kernel/drivers/net/wireless/mediatek/mt76/mt76-connac-lib.ko kernel/drivers/net/wireless/mediatek/mt76/mt7925/mt7925-common.ko\n'
    printf 'kernel/drivers/gpu/drm/mediatek/mtk-drm.ko:\n'
    printf 'kernel/drivers/platform/chrome/cros-ec-spi.ko:\n'
    printf 'kernel/sound/soc/codecs/snd-soc-rt5650.ko:\n'
  } > "$m/modules.dep"
  : > "$m/modules.alias"
  find "$m" -type f -name '*.ko' -printf '%P\n' | LC_ALL=C sort > "$m/modules.order"

  # firmware, at the VENDOR path (no updates/ here)
  mkdir -p "$r/lib/firmware/mediatek/mt7925"
  printf 'RAMCODE'    > "$r/lib/firmware/mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin"
  printf 'MCUPATCH'   > "$r/lib/firmware/mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin"
  printf 'BTRAMCODE'  > "$r/lib/firmware/mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin"
  return 0
}
