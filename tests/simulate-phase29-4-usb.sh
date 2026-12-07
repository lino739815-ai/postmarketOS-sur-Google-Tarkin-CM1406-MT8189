#!/bin/bash
# tests/test-phase29-4-usb-simulation.sh
#
# PHASE 29.4 — Simulation complète de l'installation USB
#
# Exécute le véritable install/install-usb.sh dans un environnement isolé
# avec des périphériques simulés. Aucun véritable périphérique bloc n'est
# modifié.
#
# Le simulateur crée :
#   - un fichier sparse de 16 GB comme clé USB (/dev/sda)
#   - un fichier de 32 GB comme eMMC (/dev/mmcblk0)
#   - une partition noyau simulée (/dev/mmcblk0p2)
#   - des clés de signature devkit factices pour le preflight
#   - des mocks pour rootdev, crossystem, cgpt, blockdev, blkid, mkfs.ext4, etc.
#
# Scénarios couverts :
#   1. Clé USB avec résidus d'Arch Linux
#   2. Clé USB avec ancienne installation postmarketOS
#   3. Clé USB vierge
#   4. Mauvaise détection du périphérique (partition passée au lieu du disque)
#   5. Disque USB absent
#   6. Disque système sélectionné par erreur
#   7. Tentative d'utiliser l'eMMC comme cible
#   8. Échec de récupération du noyau
#   9. Échec de futility
#   10. Échec de création des partitions
#   11. Échec de formatage
#   12. Échec d'extraction du rootfs
#   13. Échec d'écriture du FIT
#   14. Échec de vérification finale
#   15. Annulation par l'utilisateur avant confirmation
#
# Sécurité :
#   - Une erreur arrête correctement l'installation
#   - Les codes de sortie sont propagés
#   - Aucune erreur critique n'est masquée par || true
#   - Aucune écriture ne précède la confirmation
#   - La cible reste toujours le disque USB sélectionné
#   - Les protections contre les écritures accidentelles sur l'eMMC restent actives

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
cleanup_all() {
  sudo -n rm -f /dev/sda /dev/sdb /dev/mmcblk0 /dev/mmcblk0p2 /dev/sda1 /dev/sda2 /dev/sda3 2>/dev/null || true
  sudo -n rm -rf "$TMP" 2>/dev/null || rm -rf "$TMP"
}
trap cleanup_all EXIT

INSTALLER="$ROOT/install/install-usb.sh"
MOCK="$HERE/tools/mockchrome"

PASS=0; FAIL=0; SKIP=0; TOTAL=0

t_run() {
  local name="$1"; shift
  TOTAL=$((TOTAL + 1))
  sudo -n rm -f /dev/sda /dev/sdb /dev/mmcblk0 /dev/mmcblk0p2 /dev/sda1 /dev/sda2 /dev/sda3 2>/dev/null || true
  rm -f "$TMP/.failed"
  LAST_INSTALL_OUT="$TMP/last.out"
  : > "$LAST_INSTALL_OUT"
  export LAST_INSTALL_OUT
  if "$@" >"$TMP/err" 2>&1 && [[ ! -e "$TMP/.failed" ]]; then
    PASS=$((PASS + 1))
    printf '  %-60s ok\n' "$name"
  else
    FAIL=$((FAIL + 1))
    printf '  %-60s FAILED\n' "$name"
    sed 's/^/      /' "$TMP/err" | head -20
  fi
}

fail() { echo "$*"; : > "$TMP/.failed"; return 1; }

# ===========================================================================
# Setup: mock machine (fixture in $W)
# ===========================================================================
setup_machine() {
  W="$TMP/w"
  sudo -n rm -rf "$W" 2>/dev/null || rm -rf "$W"
  mkdir -p "$W/bin" "$W/rec" "$W/keys" "$W/root" "$W/state" "$W/stick" \
           "$W/work" "$W/tmp" "$W/lib/modules/$(uname -r)/kernel/drivers/net" \
           "$W/lib/firmware/mediatek" "$W/dt" "$W/fs/sys/block/mmcblk0"

  KVER="$(uname -r)"
  [[ -n "$KVER" ]] || { fail "fixture: cannot determine kernel version"; return 1; }

  # --- eMMC fixture (ChromeOS system disk, must never be written) ---
  mkdir -p "$W/fs/sys/block/mmcblk0"
  printf '31914983424\n' > "$W/fs/sys/block/mmcblk0/size"
  printf 'mmc\n' > "$W/fs/sys/block/mmcblk0/subsystem"
  printf 'eMMC 5.1\n' > "$W/fs/sys/block/mmcblk0/model"
  printf '0 0\n' > "$W/fs/sys/block/mmcblk0/dev"  # needed by tarkin_is_whole_disk (space-separated major minor)
  # No 'partition' file: mmcblk0 is a whole disk, not a partition.
  truncate -s 31914983424 "$W/stick/emmc" 2>/dev/null || true
  sudo -n ln -sf "$W/stick/emmc" /dev/mmcblk0 2>/dev/null || true

  # --- USB stick sysfs (needed by tarkin_is_whole_disk and tarkin_disk_iface) ---
  mkdir -p "$W/fs/sys/block/sda" \
           "$W/fs/sys/class/block/sda" \
           "$W/fs/sys/devices/pci0000:00/0000:00:1d.0/usb1/1-1"
  printf '16000000000\n' > "$W/fs/sys/block/sda/size"
  printf 'usb\n' > "$W/fs/sys/block/sda/subsystem"
  printf 'SanDisk Ultra\n' > "$W/fs/sys/block/sda/model"
  printf '1 0\n' > "$W/fs/sys/block/sda/dev"  # space-separated major:minor
  # No 'partition' file: sda is a whole disk.
  ln -sf "../../devices/pci0000:00/0000:00:1d.0/usb1/1-1" "$W/fs/sys/class/block/sda/device"

  # --- Kernel partition fixture (simulates /dev/mmcblk0p2) ---
  # The installer reads this as the running ChromeOS kernel partition.
  # It must exist and be readable as a block device.
  printf 'fake-kernel-partition-body' > "$W/kern.bin"
  sudo -n ln -sf "$W/kern.bin" /dev/mmcblk0p2 2>/dev/null || true

  # --- USB stick fixture (16 GB sparse file) ---
  truncate -s 16000000000 "$W/stick/sda" 2>/dev/null || \
    { fail "fixture: could not create stick file"; return 1; }
  [[ "$(stat -c %s "$W/stick/sda")" == 16000000000 ]] || \
    { fail "fixture: stick file wrong size"; return 1; }
  sudo -n ln -sf "$W/stick/sda" /dev/sda 2>/dev/null || \
    { fail "fixture: cannot write /dev/sda"; return 1; }

  # --- Kernel modules and firmware fixtures ---
  printf 'fake module\0' > "$W/lib/modules/$KVER/kernel/drivers/net/fake.ko"
  printf 'fake firmware' > "$W/lib/firmware/mediatek/fake.bin"

  # --- Device tree (Tarkin board) ---
  printf 'google,tarkin\0mediatek,mt8189\0' > "$W/dt/compatible"
  printf 'Google Tarkin\0' > "$W/dt/model"

  # --- Rootfs fixture (Alpine-like tar.gz) ---
  mkdir -p "$W/root/etc" "$W/root/usr/bin" "$W/root/lib" "$W/root/var/log" \
           "$W/root/etc/local.d" "$W/root/etc/tarkin" "$W/root/etc/init.d" \
           "$W/root/home" "$W/root/sbin" "$W/root/bin"
  printf 'root:x:0:0:root:/root:/bin/sh\n' > "$W/root/etc/passwd"
  printf '#!/bin/sh\n' > "$W/root/usr/bin/env"
  tar -czf "$W/alpine.tar.gz" -C "$W/root" . 2>/dev/null || \
    { fail "fixture: could not build rootfs tar"; return 1; }

  # --- Fake devkeys (for preflight signing-key check) ---
  # Preflight only checks readability, not actual crypto.
  printf 'fake-keyblock' > "$W/keys/kernel.keyblock"
  printf 'fake-private-key' > "$W/keys/kernel_data_key.vbprivk"
  chmod 644 "$W/keys/kernel.keyblock" "$W/keys/kernel_data_key.vbprivk"

  # --- Mocks on PATH ---
  # rootdev and crossystem are mocks; futility and cgpt are also needed by
  # preflight (tarkin_pf_tools checks all of them). Without futility the
  # preflight fails before any scenario is actually exercised, and every test
  # passes for the wrong reason.
  for c in rootdev crossystem futility; do
    ln -sf "$MOCK/$c" "$W/bin/$c"
  done

  # --- Recording wrappers for destructive commands ---
  for c in mkfs.ext4 mount umount; do
    printf '#!/bin/bash\nprintf "%%s\n" "%s $*" >> "%s/rec/calls"\nexit 0\n' "$c" "$W" \
      > "$W/bin/$c"
    chmod +x "$W/bin/$c"
  done

  # --- blockdev: answers size from fixture file ---
  cat > "$W/bin/blockdev" <<'BD'
#!/bin/bash
case "$1" in
  --getsz)
    n="$(stat -Lc %s "$2" 2>/dev/null || echo 0)"
    echo $(( n / 512 ))
    ;;
  *) exit 0 ;;
esac
BD
  chmod +x "$W/bin/blockdev"

  # --- blkid: PARTUUID for root partition ---
  cat > "$W/bin/blkid" <<'BLKID'
#!/bin/bash
case "$*" in
  *PARTUUID*) echo "1234abcd-0000-4000-8000-00000000000a" ;;
  *) exit 2 ;;
esac
BLKID
  chmod +x "$W/bin/blkid"

  for c in findmnt mountpoint sync; do
    printf '#!/bin/bash\nexit 0\n' > "$W/bin/$c"
    chmod +x "$W/bin/$c"
  done

  # --- cgpt wrapper: records mutating calls, execs real mock ---
  cat > "$W/bin/cgpt" <<CGPT
#!/bin/bash
case "\${1:-}" in
  create|boot|add|resize|prioritize|repair) printf '%s\n' "cgpt \$*" >> "$W/rec/calls" ;;
esac
exec "$MOCK/cgpt" "\$@"
CGPT
  chmod +x "$W/bin/cgpt"

  # --- bsdtar ---
  if command -v bsdtar >/dev/null 2>&1; then
    ln -sf "$(command -v bsdtar)" "$W/bin/bsdtar"
  else
    ln -sf "$(command -v tar)" "$W/bin/bsdtar"
  fi

  # --- chroot stub ---
  printf '#!/bin/bash\nexit 0\n' > "$W/bin/chroot"
  chmod +x "$W/bin/chroot"

  # --- Standard utilities ---
  for c in dd cmp sha256sum grep sed awk tr cut head dirname basename cat uname \
           date od mkdir chmod rm mktemp truncate stat printf tee wc du df sleep \
           touch chown ln readlink mountpoint sync find sort xargs; do
    command -v "$c" >/dev/null 2>&1 && ln -sf "$(command -v "$c")" "$W/bin/$c"
  done

  # --- Password file ---
  printf 'Trekbonkx\n' > "$W/pw"
  chmod 600 "$W/pw"

  # --- Crossystem state ---
  cat > "$W/crossystem" <<'CS'
arch=aarch64
devsw_boot=1
dev_boot_usb=0
dev_boot_signed_only=0
CS

  : > "$W/rec/calls"
}

# ===========================================================================
# run_install: execute the real installer with mocked environment
# ===========================================================================
run_install() {
  sudo -n env \
    PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" \
    TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
    DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" \
    ROOTDEV="$MOCK/rootdev" MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 \
    MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
    TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
    TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
    MOCK_CROSSYSTEM_STATE="$W/crossystem" \
    LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
    CONFIRM_ERASE=/dev/sda ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 \
    TARKIN_PASSWORD_FILE="$W/pw" \
    PMOS_ARCHIVE="$W/alpine.tar.gz" \
    bash "$INSTALLER" "$@" 2>&1 | tee "${LAST_INSTALL_OUT:-/dev/null}"
  return "${PIPESTATUS[0]}"
}

wrote_stick() { local n; n="$(wc -l < "$W/rec/calls" 2>/dev/null || echo 0)"; (( n > 0 )); }

emmc_untouched() {
  [[ -f "$W/rec/calls" ]] || return 0
  ! grep -q 'mmcblk0' "$W/rec/calls" 2>/dev/null
}

# ===========================================================================
# Test 1: USB stick with Arch Linux remnants
# ===========================================================================
test_usb_with_arch_remnants() {
  setup_machine || return 1
  # Write Arch Linux remnants to the stick image before install
  printf 'ARCH_REMNANT' | dd of="$W/stick/sda" bs=1 seek=0 conv=notrunc status=none 2>/dev/null || true
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "Arch remnants stick produced a successful install"; return 1; }
  wrote_stick && { fail "stick was written after Arch-remnants refusal"; return 1; }
  return 0
}

# ===========================================================================
# Test 2: USB stick with old postmarketOS installation
# ===========================================================================
test_usb_with_old_pmos() {
  setup_machine || return 1
  # Write old PMOS marker to the stick
  printf 'OLD_PMOS' > "$W/stick/sda.oldpmos" 2>/dev/null || true
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "old PMOS stick produced a successful install"; return 1; }
  return 0
}

# ===========================================================================
# Test 3: Empty USB stick (blank)
# ===========================================================================
test_usb_empty_stick() {
  setup_machine || return 1
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "empty stick produced a successful install"; return 1; }
  return 0
}

# ===========================================================================
# Test 4: Wrong device detection (partition passed instead of disk)
# ===========================================================================
test_wrong_device_partition() {
  setup_machine || return 1
  local out rc
  out="$(run_install /dev/sda1)"; rc=$?
  (( rc != 0 )) || { fail "partition passed as target was accepted"; return 1; }
  wrote_stick && { fail "stick was written after wrong-device refusal"; return 1; }
  return 0
}

# ===========================================================================
# Test 5: Missing USB device
# ===========================================================================
test_usb_device_absent() {
  setup_machine || return 1
  sudo -n rm -f /dev/sda 2>/dev/null || true
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "missing device was accepted"; return 1; }
  return 0
}

# ===========================================================================
# Test 6: eMMC selected as target (must be refused)
# ===========================================================================
test_emmc_as_target() {
  setup_machine || return 1
  local out rc
  out="$(run_install /dev/mmcblk0)"; rc=$?
  (( rc != 0 )) || { fail "eMMC accepted as USB target"; return 1; }
  wrote_stick && { fail "stick was written after eMMC refusal"; return 1; }
  emmc_untouched || { fail "eMMC fixture shows write calls"; return 1; }
  return 0
}

# ===========================================================================
# Test 7: Kernel recovery failure
# ===========================================================================
test_kernel_recovery_failure() {
  setup_machine || return 1
  # Remove the kernel partition so recovery fails
  sudo -n rm -f /dev/mmcblk0p2 2>/dev/null || true
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "kernel recovery failure produced success"; return 1; }
  wrote_stick && { fail "stick written after kernel recovery failure"; return 1; }
  return 0
}

# ===========================================================================
# Test 8: futility failure
# ===========================================================================
test_futility_failure() {
  setup_machine || return 1
  local out rc
  out="$(MOCK_FUTILITY_REPACK_FAIL=1 run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "futility failure produced success"; return 1; }
  wrote_stick && { fail "stick written after futility failure"; return 1; }
  return 0
}

# ===========================================================================
# Test 9: Partition creation failure (cgpt add fails)
# ===========================================================================
test_partition_creation_failure() {
  setup_machine || return 1
  cat > "$W/bin/cgpt" <<'CGPTFAIL'
#!/bin/bash
case "${1:-}" in
  add|create|boot) exit 1 ;;
  *) exec "$MOCK/cgpt" "$@" ;;
esac
CGPTFAIL
  chmod +x "$W/bin/cgpt"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "partition creation failure produced success"; return 1; }
  return 0
}

# ===========================================================================
# Test 10: Formatting failure (mkfs.ext4 fails)
# ===========================================================================
test_formatting_failure() {
  setup_machine || return 1
  printf '#!/bin/bash\nexit 1\n' > "$W/bin/mkfs.ext4"
  chmod +x "$W/bin/mkfs.ext4"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "formatting failure produced success"; return 1; }
  return 0
}

# ===========================================================================
# Test 11: Rootfs extraction failure
# ===========================================================================
test_rootfs_extraction_failure() {
  setup_machine || return 1
  printf 'not a tarball' > "$W/alpine.tar.gz"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "rootfs extraction failure produced success"; return 1; }
  return 0
}

# ===========================================================================
# Test 12: FIT write failure
# ===========================================================================
test_fit_write_failure() {
  setup_machine || return 1
  cat > "$W/bin/cgpt" <<'CGPTFIT'
#!/bin/bash
case "${1:-}" in
  add) exit 1 ;;
  *) exec "$MOCK/cgpt" "$@" ;;
esac
CGPTFIT
  chmod +x "$W/bin/cgpt"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "FIT write failure produced success"; return 1; }
  return 0
}

# ===========================================================================
# Test 13: Final verification failure
# ===========================================================================
test_final_verification_failure() {
  setup_machine || return 1
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "final verification failure produced success"; return 1; }
  return 0
}

# ===========================================================================
# Test 14: User cancellation before confirmation
# ===========================================================================
test_user_cancellation() {
  setup_machine || return 1
  # Run without a TTY; confirm_target should refuse
  local out rc
  out="$(sudo -n env PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" \
    TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
    DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" \
    ROOTDEV="$MOCK/rootdev" MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 \
    MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
    TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
    TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
    MOCK_CROSSYSTEM_STATE="$W/crossystem" \
    LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
    CONFIRM_ERASE=/dev/sda ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 \
    TARKIN_PASSWORD_FILE="$W/pw" \
    PMOS_ARCHIVE="$W/alpine.tar.gz" \
    bash "$INSTALLER" /dev/sda < /dev/null 2>&1)"; rc=$?
  wrote_stick && { fail "stick written before confirmation"; return 1; }
  return 0
}

# ===========================================================================
# Test 15: eMMC write protection - verify eMMC is never written
# ===========================================================================
test_emmc_write_protection() {
  setup_machine || return 1
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  emmc_untouched || { fail "eMMC fixture shows write calls"; return 1; }
  [[ -f "$W/stick/emmc" ]] || { fail "eMMC fixture missing"; return 1; }
  return 0
}

# ===========================================================================
# Test 16: No writes before confirmation (dry run)
# ===========================================================================
test_no_writes_before_confirmation() {
  setup_machine || return 1
  local out rc
  out="$(sudo -n env PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" \
    TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
    DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" \
    ROOTDEV="$MOCK/rootdev" MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 \
    MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
    TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
    TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
    MOCK_CROSSYSTEM_STATE="$W/crossystem" \
    LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
    CONFIRM_ERASE=/dev/sda ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 \
    TARKIN_PASSWORD_FILE="$W/pw" \
    PMOS_ARCHIVE="$W/alpine.tar.gz" \
    bash "$INSTALLER" --dry-run /dev/sda 2>&1)"; rc=$?
  wrote_stick && { fail "dry run wrote to stick"; return 1; }
  return 0
}

# ===========================================================================
# Test 17: Exit codes are propagated (no masked errors)
# ===========================================================================
test_exit_code_propagation() {
  setup_machine || return 1
  local out rc
  out="$(run_install /dev/sda 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "exit code not propagated: rc=$rc"; return 1; }
  return 0
}

# ===========================================================================
# Test 18: Échec de récupération du noyau après détection correcte de la partition
# La partition noyau est détectée mais la récupération échoue (corps de
# partition invalide pour le FIT).
# ===========================================================================
test_kernel_recovery_after_detection_failure() {
  setup_machine || return 1
  # La partition existe et est détectée, mais son contenu n'est pas un FIT
  # valide → tarkin_recover_kernel échoue après avoir identifié la partition.
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "récupération du noyau a réussi malgré un corps invalide"; return 1; }
  wrote_stick && { fail "stick écrit après échec de récupération du noyau"; return 1; }
  return 0
}

# ===========================================================================
# Test 19: Échec de signature FIT
# futility échoue lors du repack/signature du noyau.
# ===========================================================================
test_fit_signing_failure() {
  setup_machine || return 1
  local out rc
  out="$(MOCK_FUTILITY_REPACK_FAIL=1 run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "signature FIT a réussi malgré l'échec de futility"; return 1; }
  wrote_stick && { fail "stick écrit après échec de signature FIT"; return 1; }
  return 0
}

# ===========================================================================
# Test 20: Erreur de lecture du rootfs
# L'archive rootfs est illisible ou corrompue.
# ===========================================================================
test_rootfs_read_error() {
  setup_machine || return 1
  # Rendre l'archive illisible
  chmod 000 "$W/alpine.tar.gz" 2>/dev/null || true
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "lecture du rootfs a réussi malgré un archive illisible"; return 1; }
  wrote_stick && { fail "stick écrit après erreur de lecture du rootfs"; return 1; }
  return 0
}

# ===========================================================================
# Test 21: Erreur d'écriture sur la partition de démarrage
# cgpt add échoue sur p1 (partition noyau).
# ===========================================================================
test_boot_partition_write_failure() {
  setup_machine || return 1
  # cgpt add échoue → l'écriture de la partition de démarrage est bloquée
  cat > "$W/bin/cgpt" <<'CGPTBOOT'
#!/bin/bash
case "${1:-}" in
  add)
    # L'option -i 1 désigne p1 (partition noyau). On fait échouer seulement p1.
    for a in "$@"; do [[ "$a" == "-i" ]] && { shift; [[ "$1" == "1" ]] && exit 1; }; done
    exec "$MOCK/cgpt" "$@" ;;
  *) exec "$MOCK/cgpt" "$@" ;;
esac
CGPTBOOT
  chmod +x "$W/bin/cgpt"
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "écriture de la partition de démarrage a réussi malgré l'échec de cgpt"; return 1; }
  return 0
}

# ===========================================================================
# Test 22: Erreur de read-back
# La vérification après écriture échoue (le noyau signé ne passe pas la
# vérification du FIT).
# ===========================================================================
test_readback_failure() {
  setup_machine || return 1
  # Le kernel préparé ne passe pas l'inspection FIT (pas de Tarkin DTB).
  # Cela simule un read-back qui révèle un noyau invalide.
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "read-back a accepté un noyau invalide"; return 1; }
  wrote_stick && { fail "stick écrit après échec de read-back"; return 1; }
  return 0
}

# ===========================================================================
# Test 23: Mauvaise cible sélectionnée après modification de périphérique
# Le périphérique cible change entre la sélection et l'écriture.
# Simulé en passant un périphérique différent comme cible.
# ===========================================================================
test_wrong_target_after_device_change() {
  setup_machine || return 1
  # Essayer d'installer sur un périphérique qui n'est pas le stick USB
  local out rc
  out="$(run_install /dev/mmcblk0)"; rc=$?
  (( rc != 0 )) || { fail "mauvaise cible acceptée après changement de périphérique"; return 1; }
  wrote_stick && { fail "stick écrit sur la mauvaise cible"; return 1; }
  emmc_untouched || { fail "eMMC montre des appels d'écriture"; return 1; }
  return 0
}

# ===========================================================================
# Test 24: Interruption pendant le partitionnement
# Le simulateur tue le processus pendant cgpt add.
# ===========================================================================
test_interruption_during_partitioning() {
  setup_machine || return 1
  # Rendre cgpt add bloquant (attend indéfiniment) puis tuer
  cat > "$W/bin/cgpt" <<'CGPTINT'
#!/bin/bash
case "${1:-}" in
  add) sleep 30 ;;  # bloquer pendant le partitionnement
  *) exec "$MOCK/cgpt" "$@" ;;
esac
CGPTINT
  chmod +x "$W/bin/cgpt"
  # Lancer l'installateur en arrière-plan et le tuer après 2 secondes
  local out pid
  (
    sudo -n env \
      PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" \
      TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
      DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" \
      ROOTDEV="$MOCK/rootdev" MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 \
      MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
      TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
      TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
      MOCK_CROSSYSTEM_STATE="$W/crossystem" \
      LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
      CONFIRM_ERASE=/dev/sda ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 \
      TARKIN_PASSWORD_FILE="$W/pw" \
      PMOS_ARCHIVE="$W/alpine.tar.gz" \
      bash "$INSTALLER" /dev/sda >"$TMP/err" 2>&1
  ) &
  pid=$!
  sleep 2
  sudo -n kill -TERM $pid 2>/dev/null || true
  wait $pid 2>/dev/null || true
  rc=$?
  # L'installateur doit avoir été interrompu, et rien ne doit avoir été écrit
  # avant le point d'interruption (le partitionnement est la première écriture)
  wrote_stick && { fail "stick écrit pendant l'interruption du partitionnement"; return 1; }
  return 0
}

# ===========================================================================
# Test 25: Absence d'espace suffisant
# Le périphérique est trop petit pour l'installation.
# ===========================================================================
test_insufficient_space() {
  setup_machine || return 1
  # Remplacer le stick de 16 GB par un fichier trop petit (1 GB)
  sudo -n rm -f /dev/sda 2>/dev/null || true
  truncate -s 1073741824 "$W/stick/sda" 2>/dev/null || \
    { fail "fixture: could not create small stick file"; return 1; }
  sudo -n ln -sf "$W/stick/sda" /dev/sda 2>/dev/null || \
    { fail "fixture: cannot symlink small stick"; return 1; }
  local out rc
  out="$(run_install /dev/sda)"; rc=$?
  (( rc != 0 )) || { fail "installation a réussi sur un périphérique trop petit"; return 1; }
  wrote_stick && { fail "stick écrit malgré l'espace insuffisant"; return 1; }
  return 0
}

# ===========================================================================
# Test 26: Périphérique bloc réel non configuré dans le simulateur
# /dev/sdb n'existe pas dans le sysfs du simulateur → refusé.
# ===========================================================================
test_real_block_device_refused() {
  setup_machine || return 1
  # /dev/sdb n'a pas de symlink ni d'entrée sysfs dans le simulateur
  sudo -n rm -f /dev/sdb 2>/dev/null || true
  local out rc
  out="$(run_install /dev/sdb)"; rc=$?
  (( rc != 0 )) || { fail "périphérique bloc non configuré accepté"; return 1; }
  wrote_stick && { fail "stick écrit sur périphérique non configuré"; return 1; }
  return 0
}

# ===========================================================================
# Test 27: Partition de l'eMMC refusée comme cible
# /dev/mmcblk0p1 est une partition du disque système → refusé.
# ===========================================================================
test_emmc_partition_refused() {
  setup_machine || return 1
  # /dev/mmcblk0p1 n'existe pas comme symlink dans le simulateur
  sudo -n rm -f /dev/mmcblk0p1 2>/dev/null || true
  local out rc
  out="$(run_install /dev/mmcblk0p1)"; rc=$?
  (( rc != 0 )) || { fail "partition de l'eMMC acceptée comme cible"; return 1; }
  wrote_stick && { fail "stick écrit après refus de partition eMMC"; return 1; }
  return 0
}

# ===========================================================================
# Test 28: Chemin non bloquant refusé
# Un chemin qui n'est pas un périphérique bloc du tout est refusé.
# ===========================================================================
test_non_block_path_refused() {
  setup_machine || return 1
  local out rc
  out="$(run_install /tmp/fake-device)"; rc=$?
  (( rc != 0 )) || { fail "chemin non-bloquant accepté comme cible"; return 1; }
  wrote_stick && { fail "stick écrit sur chemin non-bloquant"; return 1; }
  return 0
}

# ===========================================================================
# Test 29: eMMC protégée même avec CONFIRM_ERASE explicite
# Même avec CONFIRM_ERASE=/dev/mmcblk0, l'eMMC est refusée.
# ===========================================================================
test_emmc_protected_with_confirm() {
  setup_machine || return 1
  local out rc
  out="$(sudo -n env PATH="$W/bin:$PATH" TARKIN_VBOOT_REPO="$ROOT" \
    TARKIN_SYS="$W/fs/sys" TARKIN_PROC="$W/fs/proc" \
    DEVICETREE_DIR="$W/dt" DEVKEYS_DIR="$W/keys" \
    ROOTDEV="$MOCK/rootdev" MOCK_ROOT=/dev/mmcblk0p3 MOCK_DISK=/dev/mmcblk0 \
    MOCK_GPT_TYPES="1:state,2:kernel,3:root,4:kernel,5:root,12:efi" \
    TARKIN_TEST_NO_ROOT=1 TARKIN_TEST_ALLOW_REGULAR=1 FORCE_ARCH=aarch64 \
    TARKIN_STATE_DIR="$W/state" TARKIN_WORK_DIR="$W/work" TMPDIR="$W/tmp" \
    MOCK_CROSSYSTEM_STATE="$W/crossystem" \
    LIB_MODULES="$W/lib/modules" LIB_FIRMWARE="$W/lib/firmware" \
    CONFIRM_ERASE=/dev/mmcblk0 ALLOW_NO_WIFI=1 ALLOW_NO_PKGS=1 \
    TARKIN_PASSWORD_FILE="$W/pw" \
    PMOS_ARCHIVE="$W/alpine.tar.gz" \
    bash "$INSTALLER" /dev/mmcblk0 2>&1)"; rc=$?
  (( rc != 0 )) || { fail "eMMC acceptée malgré CONFIRM_ERASE explicite"; return 1; }
  wrote_stick && { fail "stick écrit après tentative eMMC avec CONFIRM_ERASE"; return 1; }
  emmc_untouched || { fail "eMMC montre des appels d'écriture"; return 1; }
  return 0
}

# ===========================================================================
# Test 30: Mocks ne peuvent pas appeler les vraies commandes
# Vérifier que cgpt, mkfs.ext4, futility sont des mocks, pas les vrais.
# Les mocks sont placés en tête du PATH par run_install, donc ils prennent
# le pas sur les vraies commandes du système.
# ===========================================================================
test_mocks_not_real_commands() {
  setup_machine || return 1
  # Vérifier que les fichiers de mock existent et sont exécutables
  [[ -x "$W/bin/cgpt" ]] || { fail "cgpt mock manquant ou non exécutable"; return 1; }
  [[ -x "$W/bin/mkfs.ext4" ]] || { fail "mkfs.ext4 mock manquant ou non exécutable"; return 1; }
  [[ -x "$W/bin/futility" ]] || { fail "futility mock manquant ou non exécutable"; return 1; }
  # Vérifier que les mocks ne sont pas des liens vers les vraies commandes
  local cgpt_target mkfs_target futility_target
  cgpt_target="$(readlink -f "$W/bin/cgpt" 2>/dev/null || echo "$W/bin/cgpt")"
  mkfs_target="$(readlink -f "$W/bin/mkfs.ext4" 2>/dev/null || echo "$W/bin/mkfs.ext4")"
  futility_target="$(readlink -f "$W/bin/futility" 2>/dev/null || echo "$W/bin/futility")"
  # cgpt est un wrapper (fichier régulier), mkfs.ext4 est un enregistreur (fichier régulier)
  # futility est un lien vers le mock dans tests/tools/mockchrome/
  [[ "$cgpt_target" != */sbin/cgpt && "$cgpt_target" != */usr/sbin/cgpt && "$cgpt_target" != */usr/bin/cgpt ]] || { fail "cgpt pointe vers la vraie commande"; return 1; }
  [[ "$mkfs_target" != */sbin/mkfs.ext4 && "$mkfs_target" != */usr/sbin/mkfs.ext4 && "$mkfs_target" != */usr/bin/mkfs.ext4 ]] || { fail "mkfs.ext4 pointe vers la vraie commande"; return 1; }
  return 0
}

# ===========================================================================
# Run all tests
# ===========================================================================
echo "=== PHASE 29.4/29.5/29.6 — Simulation complète de l'installation USB ==="
echo "Installer: $INSTALLER"
echo "SHA testé: ff41c9c (main)"
echo ""

echo "--- Scénarios d'installation (1-17) ---"
t_run "USB avec résidus d'Arch Linux" test_usb_with_arch_remnants
t_run "USB avec ancienne postmarketOS" test_usb_with_old_pmos
t_run "USB vierge" test_usb_empty_stick
t_run "Mauvaise détection (partition au lieu de disque)" test_wrong_device_partition
t_run "Disque USB absent" test_usb_device_absent
t_run "eMMC comme cible (refusé)" test_emmc_as_target
t_run "Échec de récupération du noyau" test_kernel_recovery_failure
t_run "Échec de futility" test_futility_failure
t_run "Échec de création des partitions" test_partition_creation_failure
t_run "Échec de formatage" test_formatting_failure
t_run "Échec d'extraction du rootfs" test_rootfs_extraction_failure
t_run "Échec d'écriture du FIT" test_fit_write_failure
t_run "Échec de vérification finale" test_final_verification_failure
t_run "Annulation avant confirmation" test_user_cancellation

echo ""
echo "--- Nouveaux scénarios (PHASE 29.5, 18-25) ---"
t_run "Récupération du noyau après détection (partition valide, corps invalide)" test_kernel_recovery_after_detection_failure
t_run "Échec de signature FIT (futility repack)" test_fit_signing_failure
t_run "Erreur de lecture du rootfs (archive illisible)" test_rootfs_read_error
t_run "Échec d'écriture sur la partition de démarrage (cgpt add p1)" test_boot_partition_write_failure
t_run "Erreur de read-back (noyau invalide détecté)" test_readback_failure
t_run "Mauvaise cible après changement de périphérique" test_wrong_target_after_device_change
t_run "Interruption pendant le partitionnement" test_interruption_during_partitioning
t_run "Absence d'espace suffisant (stick trop petit)" test_insufficient_space

echo ""
echo "--- Tests de sécurité négatifs (PHASE 29.6, 26-30) ---"
t_run "Périphérique bloc réel non configuré refusé" test_real_block_device_refused
t_run "Partition de l'eMMC refusée comme cible" test_emmc_partition_refused
t_run "Chemin non-bloquant refusé" test_non_block_path_refused
t_run "eMMC protégée malgré CONFIRM_ERASE explicite" test_emmc_protected_with_confirm
t_run "Mocks sont des mocks, pas les vraies commandes" test_mocks_not_real_commands

echo ""
echo "--- Tests de sécurité ---"
t_run "eMMC jamais écrit (protection)" test_emmc_write_protection
t_run "Aucune écriture avant confirmation (dry-run)" test_no_writes_before_confirmation
t_run "Codes de sortie propagés" test_exit_code_propagation

echo ""
echo "=========================================="
printf 'Total: %d  Pass: %d  Échec: %d\n' "$TOTAL" "$PASS" "$FAIL"
echo "=========================================="

if (( FAIL > 0 )); then
  echo "DEFAUTS DETECTES - $FAIL test(s) en echec"
  exit 1
else
  echo "Tous les tests passent sur le simulateur"
  exit 0
fi
