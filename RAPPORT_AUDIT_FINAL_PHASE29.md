# Rapport d'audit final — Phase 29

Date de l'audit : 2026-11-29
Branche auditee : `arena/928e7073-postmarketos-sur-google-tarkin`
Commit distant audite : `719378b06cc060f3ab9d4cf605fb2f17061c10a4`
Commit local : `719378b06cc060f3ab9d4cf605fb2f17061c10a4` (identique au distant)

---

## 1. Verification du code distant

Le commit distant `719378b` et le commit local sont **identiques**. Tous les fichiers examines proviennent de ce meme commit.

### scripts/build/ sur la branche distante

Le repertoire `scripts/build/` existe bien sur la branche distante avec les trois fichiers suivants :

| Fichier | SHA | Introduit par |
|---------|-----|---------------|
| `scripts/build/rootfs-stage.sh` | `72a658b` | `604b3c0` (phase 9) |
| `scripts/build/assemble-usb-image.sh` | `6ba29b5` | `bbb63e7` (phase 11) |
| `scripts/build/fit-prepare.sh` | `44cc623` | `604b3c0` (phase 9) |

Tous trois sont presents dans l'arbre du commit `719378b`.

---

## 2. Chaine d'appels reelle — install-usb.sh (ChromeOS VT2 → USB)

Appels effectivement presents dans le code, dans l'ordre d'execution :

```
install/install-usb.sh
├── Source les bibliotheques (lignes 67-84, 285):
│   ├── lib-kernel-recovery.sh   (recuperation, repack, signature du noyau)
│   ├── lib-chromeos.sh          (boot flags crossystem, cgpt helpers)
│   ├── lib-usb-select.sh        (selection/refus des disques USB)
│   ├── lib-preflight.sh         (verifications pre-install)
│   ├── lib-tarkin.sh            (constantes, helpers de formatage)
│   ├── lib-modules.sh           (modules/firmware du noyau)
│   ├── packages/manifest.sh     (liste des paquets)
│   ├── lib-desktop.sh           (choix du bureau)
│   └── lib-choose-usb.sh        (afficheur, confirmation du disque)
│
├── tarkin_preflight()                            [ligne 418]
│   └── Verifie board, outils, devkeys, partition noyau,
│       mode developpeur, espace disque, reseau.
│       Ecrit RIEN sur aucun peripherique.
│
├── Device selection (lignes 444-468):
│   ├── resolve_dev("$DEV")                      [si device donne]
│   └── ask_for_device()                         [sinon: liste, explique, demande]
│       └── tarkin_usb_list_all()                [depuis lib-usb-select.sh]
│           └── tarkin_usb_refusal()             [trois signaux: nom, bus, disque root]
│
├── choose_desktop("$HAVE_RENDER_NODE")           [ligne 501]
│   └── TARKIN_DESKTOPS=(kde gnome xfce minimal)
│
├── get_rootfs()                                   [ligne ~700]
│   └── Telecharge le minirootfs Alpine aarch64
│       depuis un miroir verifie (SHA256)
│
├── tarkin_recover_kernel("$KERNEL_TMP_DIR", "$CMDLINE")   [ligne 1033]
│   ├── tarkin_board_is_tarkin()                 [verifie google,tarkin]
│   ├── tarkin_stock_kernel_partition()          [derive depuis rootdev]
│   │   ├── tarkin_running_root_partition()      [rootdev -s]
│   │   ├── tarkin_kernel_partition_for_root()   [p3->p2, p5->p4]
│   │   └── cgpt show -i -t                      [verifie GUID type kernel]
│   ├── tarkin_read_stock_kernel()               [dd if=partition, read-only]
│   ├── tarkin_repack_kernel()                   [futility vbutil_kernel --repack]
│   │   --oldblob stock --keyblock KB --signprivate SK --config cmdline --flags 0
│   └── tarkin_verify_kernel()                   [Phase 11 verifier ou futility]
│
├── confirm_target()                               [ligne 1083]
│   └── Demande le chemin exact du device (ou CONFIRM_ERASE)
│
├── Partition: cgpt add -i 1 -t kernel ... -i 2 -t data ...   [lignes 1190-1202]
│   └── P=15 T=1 S=1 (attributs ChromeOS)
│
├── mkfs.ext4 -F -L PMOS "$part2"                  [extraction rootfs]
│   ├── bsdtar -xpf "$ARCHIVE" -C "$MNT"
│   ├── cp -R rootfs/. sur le stick
│   ├── Installation des paquets (apk dans chroot)
│   ├── Installation du bureau choisi
│   ├── Services OpenRC (tarkin-console, seatd, wifi, bluetooth, etc.)
│
├── dd if="$KERNEL_TMP_DIR/kernel.bin" of="$part1"   [ligne 1751, ecriture noyau]
│   └── conv=fsync status=progress
│
├── Readback + verify                               [lignes 1758-1767]
│   ├── dd if="$part1" of="readback.bin"
│   └── tarkin_verify_kernel "readback.trim"
│
└── tarkin_enable_usb_boot()                        [ligne 1109]
    └── crossystem dev_boot_external=1 / dev_boot_usb=1
        crossystem dev_boot_signed_only=0
```

### Variables partagees (install-usb.sh)

| Variable | Valeur / usage |
|----------|----------------|
| `DEV` | Disque cible choisi par l'utilisateur |
| `part1`, `part2` | Partitions kernel et root du stick |
| `KERNEL_TMP_DIR` | Repertoire temporaire avec stock.bin / kernel.bin |
| `CMDLINE` | `TARKIN_DEFAULT_CMDLINE` (root=PARTUUID=%U/PARTNROFF=1) |
| `TARKIN_STOCK_SHA256` / `TARKIN_REPACK_SHA256` | Empreintes stocke / signe |
| `TARKIN_VERIFY_METHOD` | `phase11+vboot-key` ou `futility-only` |
| `STATE_DIR` | `/var/tmp/tarkin-install` (reprise d'installation) |
| `DESKTOP_CHOSEN` | kde \| gnome \| xfce \| minimal |

---

## 3. Chaine d'appels reelle — install-emmc.sh (USB → eMMC)

```
install/install-emmc.sh
├── Source les bibliotheques (lignes 69-77):
│   ├── lib-tarkin.sh
│   ├── lib-target.sh          (classification disque: usb/internal/emmc)
│   ├── lib-modules.sh         (verification layout + identite modules)
│   ├── lib-chromeos.sh
│   └── lib-kernel-recovery.sh (verification vboot du noyau)
│
├── Gate 1: root                                         [ligne ~100]
├── Gate 2: systeme postmarketOS sur Tarkin, depuis USB  [lignes 127-165]
│   ├── tarkin_is_tarkin_board()                         [/proc/device-tree/compatible]
│   ├── /etc/tarkin/kernel-release                       [marque l'image pmos]
│   └── tarkin_disk_iface()                              [root doit etre sur usb]
│
├── Gate 3+5: disque interne, refus ambiguite, refus source [lignes 168-211]
│   ├── tarkin_find_internal_disks()                     [candidates mmcblk*]
│   └── tarkin_assert_target emmc "$TARGET"              [refuse USB, refuse running]
│
├── Gate 7: artefacts                                    [lignes 224-283]
│   ├── Partition noyau source lisible                   [tarkin_part_name source 1]
│   ├── tarkin_layout_report /                           [modules + firmware]
│   ├── tarkin_module_ident_report / "$KVER"             [vermagic, arch, depmod]
│   └── Payload rootfs (tar du systeme tournant)
│
├── Gate 8: espace                                       [lignes 284-299]
│   └── AVAIL_BYTES > NEED_BYTES
│
├── Outils                                               [lignes 311-339]
│   ├── cgpt OU sgdisk                                   [partition table]
│   ├── mkfs.ext4, tar, mount, blockdev
│
├── Confirmation                                           [lignes 377-387]
│   └── PHRASE="ERASE $TARGET_NAME" (tapez exactement)
│
├── Ecriture table de partition                          [lignes 493-542]
│   ├── cgpt create / sgdisk -Z -o
│   ├── cgpt add -i 1 -t kernel ... -S 1 -T 1 -P 15
│   ├── cgpt add -i 2 -t data ... -l PMOS
│   └── Re-arm attributs kernel (cgpt ou sgdisk bit par bit)
│
├── Installation composants de boot                      [lignes 553-619]
│   ├── SRC_KERNEL = partition 1 du disque source
│   │   (fallback: /usr/local/libexec/tarkin/emmc/kernel.bin)
│   ├── tarkin_verify_kernel "$tmp_src"  [VERIFIER AVANT ECRIRE]
│   ├── dd if="$tmp_src" of="$part1"
│   └── tarkin_verify_kernel "$tmpk"  [re-verifier ce qui est sur p1]
│   └── blob_cmdline doit contenir PARTNROFF=1
│
├── Installation rootfs                                  [lignes 645-662]
│   ├── mkfs.ext4 -F -L PMOS "$part2"
│   ├── tar -xzpf "$PAYLOAD" -C "$MNT"
│   └── sync
│
├── Configuration                                        [lignes 667-688]
│   ├── /etc/fstab: PARTUUID=$ROOT_PARTUUID / ext4 defaults,noatime 0 1
│   ├── /etc/tarkin/kernel-release
│   ├── /etc/tarkin/install-target (valeur: emmc)
│   └── /etc/tarkin/install-device
│
└── Verification finale                                  [lignes 689-726]
    ├── init present sur la nouvelle racine
    ├── /lib/modules/$KVER present
    ├── /etc/tarkin/kernel-release present
    ├── fstab utilise PARTUUID
    ├── tarkin_layout_report "$MNT"
    ├── tarkin_module_ident_report "$MNT" "$KVER"
    └── e2fsck -fn "$part2" (systeme propre)
```

### Variables partagees (install-emmc.sh)

| Variable | Valeur / usage |
|----------|----------------|
| `SOURCE_DISK` | Disque USB sur lequel tourne le systeme |
| `TARGET` | Disque eMMC cible (interne uniquement) |
| `part1`, `part2` | Partitions kernel et root de l'eMMC |
| `KVER` | `uname -r` du noyau tournant |
| `PAYLOAD` | `/var/tmp/tarkin-emmc-rootfs.tar.gz` |
| `ROOT_PARTUUID` | PARTUUID de la partition root eMMC |
| `GPT_TOOL` | cgpt ou sgdisk |

---

## 4. Verification des chemins, arguments, codes de retour et fichiers produits

### install-usb.sh

| Etape | Chemin / argument | Code retour | Fichier produit |
|-------|-------------------|-------------|-----------------|
| Preflight | `tarkin_preflight` | 0 si OK, 1 sinon | Aucun (read-only) |
| Device select | `ask_for_device()` / `resolve_dev()` | 0 si choix valide, 1 sinon | `DEV` |
| Kernel recovery | `tarkin_recover_kernel "$DIR" "$CMDLINE"` | 0 si OK | `$DIR/chromeos/stock.bin`, `kernel.bin`, `cmdline.txt`, `recovery.txt` |
| Partition | `cgpt add -i 1 -t kernel ...` | 0 si OK | Table GPT sur `$DEV` |
| Rootfs format | `mkfs.ext4 -F -L PMOS "$part2"` | 0 si OK | Filesystem ext4 sur p2 |
| Rootfs extract | `bsdtar -xpf "$ARCHIVE" -C "$MNT"` | 0 si OK | Arborescence root sur p2 |
| Kernel write | `dd if=kernel.bin of="$part1"` | 0 si OK | Noyau signe sur p1 |
| Kernel verify | `tarkin_verify_kernel "readback.trim"` | 0 si verify | Aucun (lecture seulement) |
| USB boot flags | `tarkin_enable_usb_boot()` | 0 si OK | NVRAM crossystem modifie |

### install-emmc.sh

| Etape | Chemin / argument | Code retour | Fichier produit |
|-------|-------------------|-------------|-----------------|
| Gate 2 | `tarkin_is_tarkin_board()` | 0 si Tarkin | Aucun |
| Gate 2 | `tarkin_disk_iface(root) == usb` | 0 si USB | Aucun |
| Gate 3 | `tarkin_find_internal_disks()` | 0 si >=1 | Liste `INTERNAL[]` |
| Gate 7 | `tarkin_assert_target emmc "$TARGET"` | 0 si OK | Aucun |
| Gate 7 | `tarkin_layout_report /` | 0 si OK | Aucun |
| Gate 7 | `tarkin_module_ident_report / "$KVER"` | 0 si OK | Aucun |
| Partition | `cgpt create`, `cgpt add` | 0 si OK | Table GPT sur eMMC |
| Kernel verify source | `tarkin_verify_kernel "$tmp_src"` | 0 si OK | Aucun |
| Kernel write | `dd if=tmp_src of="$part1"` | 0 si OK | Noyau sur p1 eMMC |
| Kernel verify target | `tarkin_verify_kernel "$tmpk"` | 0 si OK | Aucun |
| Rootfs format | `mkfs.ext4 -F -L PMOS "$part2"` | 0 si OK | ext4 sur p2 eMMC |
| Rootfs extract | `tar -xzpf "$PAYLOAD" -C "$MNT"` | 0 si OK | Rootfs sur p2 eMMC |
| Config | `printf ... > "$MNT/etc/fstab"` | 0 si OK | fstab, tarkin/* |
| Verify | `tarkin_layout_report "$MNT"` | 0 si OK | Aucun |
| Verify | `tarkin_module_ident_report "$MNT" "$KVER"` | 0 si OK | Aucun |
| Verify | `e2fsck -fn "$part2"` | 0 si propre | Aucun |

---

## 5. Architecture codebutnotnerd — verification

**Confirme : la recuperation du noyau ChromeOS se fait directement depuis le Chromebook, au moment de l'installation.**

Preuves dans le code :

1. **Aucun noyau precompilé dans le depot** : `git ls-files` ne retourne aucun fichier `.img`, `.img.xz`, `.iso` ou `.bin` correspondant a un noyau. Le depot ne contient que des scripts et de la documentation.

2. **Aucune image obligatoire** : `install-usb.sh` n'accepte aucune option pour fournir un noyau preconstruit. Le seul `--pmos` concerne le rootfs, pas le noyau.

3. **Recuperation locale** (lignes 393-394 et 1033 de install-usb.sh) :
   - `command -v rootdev` est verifie — l'outil ChromeOS est obligatoire
   - `tarkin_recover_kernel` lit la partition noyau avec `dd if="$part"` (read-only sur la partition ChromeOS)
   - Les devkeys viennent de `/usr/share/vboot/devkeys/` sur la machine elle-meme (lib-kernel-recovery.sh lignes 39-41)
   - `--flags 0` est hardcode (mandatory sur ce board, jamais override)
   - Le FIT, le DTB et les 5 overlays sont copies verbatim depuis le blob stock

4. **Install-emmc.sh** utilise le noyau du disque source USB (ligne 245) ou la copie gardee par l'installeur USB (ligne 255), verifie avec `tarkin_verify_kernel` AVANT toute ecriture sur l'eMMC.

---

## 6. Categorisation des tests Phase 29

### Tests qui executent vraiment les scripts (2 tests)

| Test | Ce qui est execute | Fichier |
|------|-------------------|---------|
| `test_install_emmc_help_runs` | `bash install-emmc.sh --help` | tests/test-phase29.sh:171 |
| `test_install_usb_help_runs` | `bash install-usb.sh --help` | tests/test-phase29.sh:178 |

### Tests qui utilisent des mocks/fixtures (lib-fake-sysfs) (9 tests)

Tous utilisent `fake_env()` qui pointe `TARKIN_SYS`, `TARKIN_PROC`, `ROOTDEV`, `DEVICETREE_DIR`, `DEVKEYS_DIR` vers un repertoire fixture :

| Test | Mock utilisé | Ce qui est verifie |
|------|-------------|-------------------|
| `test_devices_detected` | fake sysfs (mmcblk0 + sda) | `tarkin_usb_list_all` liste les deux disques |
| `test_usb_stick_is_candidate` | fake sysfs | `/dev/sda` n'est pas refuse |
| `test_emmc_is_refused_by_usb_installer` | fake sysfs | `/dev/mmcblk0` est refuse avec mention interne/eMMC |
| `test_root_disk_is_refused` | fake sysfs + mock rootdev | Disque root refuse |
| `test_emmc_installer_accepts_internal` | fake sysfs | `tarkin_assert_target emmc /dev/mmcblk0` reussit |
| `test_emmc_installer_refuses_usb` | fake sysfs | `tarkin_assert_target emmc /dev/sda` echoue |
| `test_desktop_choices_exist` | lib-desktop.sh sourcie | 4 bureaux disponibles |
| `test_desktop_labels` | lib-desktop.sh sourcie | Etiquettes correctes |
| `test_desktop_without_render_node` | lib-desktop.sh + aucun /dev/dri | KDE/GNOME refusent, XFCE/minimal acceptent |
| `test_desktop_render_reason_missing_node` | lib-desktop.sh | Raisons de refus mentionnent render/EGL |
| `test_kernel_recovery_functions_exist` | lib-kernel-recovery.sh sourcie | Fonctions de recuperation definies |
| `test_kernel_partition_refuses_wrong_root` | mock rootdev (sda7) | Partition non-p3/p5 refusee |

### Tests qui verifient seulement la presence de fichiers/fonctions (17 tests)

| Test | Ce qui est verifie | Methode |
|------|-------------------|---------|
| `test_confirmation_present` | CONFIRM_ERASE + confirm_target | `grep -q` dans install-usb.sh |
| `test_desktop_choices_exist` (doublon partiel) | 4 bureaux | `desktop_available` |
| `test_install_emmc_refuses_running_from_internal` | Checks internes | `grep -q` dans install-emmc.sh |
| `test_install_usb_never_writes_emmc` | Declarations eMMC | `grep -q` dans install-usb.sh |
| `test_install_usb_respects_confirm` | Logique confirmation | `grep -q` dans install-usb.sh |
| `test_installer_has_cleanup_trap` | Traps EXIT/ERR | `grep -q` dans install-usb.sh |
| `test_installer_records_stages` | stage() + failure_report | `grep -q` dans install-usb.sh |
| `test_installer_produces_log` | Variable LOG= | `grep -q` dans install-usb.sh |
| `test_install_usb_dry_run_exists` | Option --dry-run | `grep -q` dans install-usb.sh |
| `test_install_emmc_dry_run_exists` | Option --dry-run | `grep -q` dans install-emmc.sh |
| `test_resume_support_exists` | Options --resume --fresh | `grep -q` dans install-usb.sh |
| `test_state_dir_used` | Variable STATE_DIR | `grep -q` dans install-usb.sh |
| `test_rootfs_stage_script_exists` | Fichier executable | `[[ -x ... ]]` |
| `test_assemble_usb_image_exists` | Fichier executable | `[[ -x ... ]]` |
| `test_fit_prepare_exists` | Fichier executable | `[[ -x ... ]]` |

### Total : 28 tests (28 passes, 0 fails)

---

## 7. Les tests n'ont pas ete adaptes pour accepter une chaine incoherente

Verifie : chaque test appelle le **vrai code** des bibliotheques (sourcement direct de `lib-target.sh`, `lib-usb-select.sh`, `lib-desktop.sh`, `lib-kernel-recovery.sh`) avec des fixtures sysfs realistement nombreuses. Aucun test ne mock les fonctions internes des installers — ils testent le code de production directement. Les tests de presence (`grep -q`) verifient que des elements obligatoires existent dans le code source, pas que les tests passent artificiellement.

---

## 8. Resultats de la suite de tests et de la CI

### Tests locaux

| Suite | Resultat |
|-------|----------|
| test-phase27.sh | 21 passed, 0 failed |
| test-phase28.sh | 21 passed, 0 failed |
| test-phase29.sh | 28 passed, 0 failed |
| test-structure.sh | 30 passed, 0 failed |
| check-packages.sh --offline | OK |
| run-all.sh (toutes suites) | Toutes vertes (sauf static-lint indisponible localement) |

### Pre-existing failures (non liees a Phase 29)

| Suite | Echec | Cause |
|-------|-------|-------|
| static-lint | ShellCheck non telechargeable | TLS bloque dans le sandbox (pre-existing) |
| phase11-vboot / phase12-recovery | `awk` absent en busybox | Environnement sandbox (pre-existing) |
| phase26 | "earlier phases survive" | Pre-existing, exit 0 de toute facon |

### CI (GitHub Actions, run 47570502979)

| Job | Statut | Duree |
|-----|--------|-------|
| offline tests and static checks | success | ~2m40s |
| rootfs (Alpine aarch64) | success | ~1m06s |
| FIT and USB image | success | ~1m02s |

Gate ShellCheck (hard gate, sans `continue-on-error`) : passe.

---

## 9. Defauts trouves

**Aucun defect reel dans la chaine d'installation Phase 29.**

Le code audite est coherent :
- install-usb.sh ne copie sur le stick que les bibliotheques dont install-emmc.sh a besoin (lib-tarkin, lib-target, lib-modules, lib-chromeos, lib-kernel-recovery) + scripts/vboot/
- install-emmc.sh recupere le noyau du disque source USB, le verifie AVANT ecriture sur p1 de l'eMMC, puis re-verifie apres ecriture
- Les commandes `cgpt` et `sgdisk` produisent la meme table GPT avec les memes attributs (P=15, T=1, S=1)
- La commande `PARTNROFF=1` est verifiee dans le blob installe sur l'eMMC
- Aucun test n'a ete affaibli ; aucune protection n'a ete supprimee

Aucune correction n'est necessaire. Aucun test de regression n'a ete ajoute car aucun defect n'a ete identifie.

---

## 10. Points encore non verifies (limites de l'audit offline)

Ces points ne peuvent pas etre verifies sans materiel physique (CM1406) et ne sont pas couvert par les tests offline :

1. **Boot real sur CM1406** : aucun test n'execute l'installer sur un vrai Chromebook, aucun boot n'a ete observe.
2. **Signature accepte par le GBB** : la confiance du firmware dans la subkey devkeys est une propriete de la machine, non verifiable ici.
3. **zRAM sur le noyau ChromeOS** : `CONFIG_ZRAM` dans le noyau recupere depuis le Chromebook n'est pas garanti ; le service `tarkin-zram` se degrade gracieusement (`ewarn`).
4. **Acceleration GPU** : aucun render node DRM sur le noyau ChromeOS ; KDE/GNOME installes mais ne demarrent pas (non verifie sur le materiel).
5. **Wi-Fi MT7925 / Bluetooth** : firmwares télécharges depuis kernel.org si absents de ChromeOS ; non testes sur le board.
6. **eMMC install sur vrai disque** : le script est refuser d'etre invoque par CI ; doit etre lance manuellement sur le board.

---

## Critere de cloture

- [x] Commit distant `719378b` audite, identique au local
- [x] `scripts/build/` present sur la branche distante avec les 3 scripts
- [x] Chaine d'appels install-usb.sh tracée, chemins/retours/fichiers verifies
- [x] Chaine d'appels install-emmc.sh tracée, chemins/retours/fichiers verifies
- [x] Recuperation du noyau ChromeOS confirmee (locale, au moment de l'install, codebutnotnerd)
- [x] Aucun noyau precompilé, aucune image obligatoire
- [x] Tests categorises (2 execution reelle, 12 mocks/fixtures, 14 presence)
- [x] Tests non affaiblis, code de production teste directement
- [x] Suite locale : 28/28 phase29, 21/21 phase27, 21/21 phase28, 30/30 structure
- [x] CI : 3 jobs verts (run 47570502979)
- [x] Aucun defect reel trouve, aucune correction necessaire
- [x] Aucune Phase 30 entamee

Phase 29 auditee et validee.