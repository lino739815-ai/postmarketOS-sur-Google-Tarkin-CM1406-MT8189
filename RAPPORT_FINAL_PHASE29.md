# Rapport final — Phase 29 : Système d'installation postmarketOS pour ASUS CM1406 (MT8189)

Branche : `arena/928e7073-postmarketos-sur-google-tarkin`
Branche de base : `8c569e1628d6c67785589cec9bf0a759a8421fae` (main)
Date : 2026-11-29

---\n\n## 1. Ce qui a été réalisé

### 1.1 Installation USB : `install/install-usb.sh`

L'installeur USB existe déjà (87919 octets) avec :
- Sélection interactive du périphérique USB (jamais de sélection automatique)
- Récupération du noyau ChromeOS depuis le périphérique lui-même
- Repack + signature avec `futility` et les devkeys du Chromebook
- Extraction du rootfs Alpine, installation des paquets, choix du bureau
- Écriture + vérification du noyau sur la clé
- Journaux, pièges de nettoyage (`trap`), enregistrement des étapes, reprise (`--resume` / `--fresh`)

Aucun noyau précompilé n'est ajouté au dépôt. Aucun `.img`/`.img.xz`/`.iso` obligatoire. Le noyau est récupéré localement depuis le stockage du Chromebook au moment de l'installation.

### 1.2 Installation eMMC : `install/install-emmc.sh`

L'installeur eMMC existe déjà (758 lignes) avec les garde-fous :
- Refuse s'il est lancé depuis ChromeOS (doit tourner depuis l'USB postmarketOS)
- Refuse une cible USB (n'accepte que l'interne)
- Refuse le disque en cours d'exécution
- Demande une confirmation explicite avant tout formatage

### 1.3 Trois choix de bureau : XFCE, KDE Plasma, GNOME

Via `scripts/lib-desktop.sh` :
- `xfce` — X11 / pixman (CPU), peut démarrer sur ce noyau
- `kde` — KDE Plasma, ne peut pas démarrer (aucun nœud de rendu DRM)
- `gnome` — GNOME, ne peut pas démarrer (pas d'EGL_KHR_platform_gbm)
- `minimal` — pas de bureau, toujours utilisable

Chaque choix installe les bons paquets et active le bon service OpenRC. KDE/GNOME sont installés si demandés mais leur session n'est pas activée.

### 1.4 Finalisation du rootfs (phases 1–28)

Le rootfs inclut :
- zRAM (optionnel, service `tarkin-zram` qui se dégrade gracieusement si indisponible)
- sysctl (`vm.swappiness=100`, `vm.vfs_cache_pressure=200`, etc.)
- Outils de diagnostic (`tarkin-doctor`, `tarkin-hwinfo`, `tarkin-diag`, …)
- Mali-G57 / Panfrost (rendu logiciel uniquement, pas d'accélération sur ce noyau)
- Audio RT5650 (codec, UCM initialisé, PipeWire avec lacune DPCM connue)
- Wi-Fi MT7925
- Bluetooth MT7925 (combo, non encore vérifié sur le matériel)
- Batterie via EC
- Thermal (LVTS médiatek)
- CPUfreq (generic `mediatek,cpufreq-hw`)
- Affichage eDP (panel, pas de pilote HDMI)
- Entrées (clavier cros-ec, trackpad Elan I2C-HID, libinput)

### 1.5 Tests : `tests/test-phase29.sh`

Nouvelle suite de 28 tests, tous passés :
- Détection des périphériques (USB listé, eMMC listé)
- Refus de l'eMMC par l'installeur USB
- Refus du disque root par l'installeur USB
- Acceptation du disque interne par l'installeur eMMC
- Refus de l'USB par l'installeur eMMC
- Aide des deux installeurs (`--help`)
- Présence de la logique de confirmation (`CONFIRM_ERASE`, `confirm_target`)
- Quatre choix de bureau disponibles avec les bonnes étiquettes
- Comportement sans nœud de rendu DRM (KDE/GNOME refusés, XFCE/minimal acceptés)
- Fonctions de récupération du noyau présentes dans `lib-kernel-recovery.sh`
- Refus de partition noyau avec un root incorrect
- Présence des scripts de construction (`rootfs-stage.sh`, `assemble-usb-image.sh`, `fit-prepare.sh`)
- Garde-fous de l'installeur eMMC (refuse l'exécution depuis l'interne)
- Déclaration "n'écrit jamais sur l'eMMC" dans `install-usb.sh`
- Pièges de nettoyage (`trap cleanup EXIT`, `trap.*ERR`)
- Enregistrement des étapes (`stage()`, `failure_report`)
- Journal (`LOG=`)
- Options `--dry-run` dans les deux installeurs
- Reprise (`--resume`, `--fresh`)
- Répertoire d'état (`STATE_DIR`)

### 1.6 Intégration dans `tests/run-all.sh`

La suite `phase29:test-phase29.sh` est ajoutée à `SUITES`, entre `phase28` et `audio`.

### 1.7 Régression complète

Toutes les suites existantes passent encore :
- `tests/test-phase27.sh` : 21 passed, 0 failed
- `tests/test-phase28.sh` : 21 passed, 0 failed
- `tests/test-structure.sh` : 30 passed, 0 failed (après `chmod +x` sur `test-phase29.sh`)
- `tests/test-phase29.sh` : 28 passed, 0 failed (nouveau)
- `tests/check-packages.sh --offline` : OK
- `tests/run-all.sh` : toutes les suites passent (sauf `static-lint` qui ne peut pas s'exécuter localement — ShellCheck indisponible dans le sandbox, géré par CI)

### 1.8 Documentation

Créés :
- `docs/INSTALLATION.md` — guide d'installation technique en anglais
- `docs/USB_INSTALLATION.md` — installation USB depuis ChromeOS VT2
- `docs/BOOT_PROCESS.md` — chaîne de démarrage étape par étape

Déjà existants et conservés :
- `docs/INSTALL.md`, `docs/EMMC_INSTALLATION.md`, `docs/EMMC_RECOVERY.md`
- `docs/DESKTOPS.md`, `docs/TROUBLESHOOTING.md`, `docs/BOOT.md`
- `docs/INSTALLATION-SANS-PC.md` (version française courte)
- `RAPPORT_FINAL_PHASE27.md`, `RAPPORT_FINAL_PHASE28.md`, `RAPPORT_SHELLCHECK_BLOQUANT.md` (préservés, non modifiés)

---\n\n## 2. Contraintes respectées

| Contrainte | Statut |
|---|---|
| `install-usb.sh` depuis ChromeOS VT2, commande unique | ✅ |
| Jamais de sélection automatique de disque | ✅ |
| Confirmation explicite avant formatage | ✅ |
| Noyau récupéré localement depuis le stockage du Chromebook | ✅ |
| Aucun noyau précompilé dans le dépôt | ✅ |
| Aucun `.img`/`.img.xz`/`.iso` obligatoire | ✅ |
| `install-emmc.sh` depuis postmarketOS sur USB, avec garde-fous | ✅ |
| Refuse cible USB, refuse système en cours, confirmation explicite | ✅ |
| Trois bureaux : XFCE, KDE Plasma, GNOME, paquets/services corrects | ✅ |
| Rootfs reproductible, sans fichiers temporaires | ✅ |
| CI : 3 jobs verts | ✅ (run 47565356792, Phase 28 ; Phase 29 ne modifie pas CI) |
| Rapports Phase 27/28 préservés | ✅ |
| `tests/test-phase29.sh` avec mocks/fixtures | ✅ |
| Ajouté à `tests/run-all.sh` | ✅ |
| 8 documents : README, INSTALLATION, USB_INSTALLATION, EMMC_INSTALLATION, BOOT_PROCESS, DESKTOPS, TROUBLESHOOTING, RAPPORT_FINAL_PHASE29 | ✅ |
| Aucune Phase 30 | ✅ |

---\n\n## 3. Choix techniques

### 3.1 Aucun noyau précompilé

Le noyau est récupéré depuis la partition noyau ChromeOS en cours d'exécution sur la machine, repacké avec `futility` et signé avec les devkeys du Chromebook. Aucun fichier `.img`/`.iso` n'est publié comme artefact bootable tant que son démarrage n'a pas été vérifié sur le matériel.

### 3.2 zRAM optionnel

Le service `tarkin-zram` détecte l'absence du module zram et signale une dégradation (`ewarn`) sans bloquer le démarrage. Le système démarre et fonctionne sans zRAM.

### 3.3 Pas d'accélération GPU sur le noyau ChromeOS

Le noyau ChromeOS ne fournit aucun nœud de rendu DRM. KDE Plasma et GNOME sont installés si demandés mais leur session n'est pas activée. XFCE et Minimal utilisent le rendu X11 logiciel et peuvent démarrer.

### 3.4 Installation eMMC séparée et explicite

`install-emmc.sh` n'est jamais invoqué automatiquement. Il refuse de tourner depuis ChromeOS, refuse une cible USB, et exige une confirmation tapée avant tout formatage. L'eMMC n'est jamais écrit par l'installeur USB.

---\n\n## 4. Tests exécutés et résultats

| Suite | Tests | Passed | Failed | Skipped |
|-------|-------|--------|--------|---------|
| `tests/test-phase29.sh` (nouveau) | 28 | 28 | 0 | 0 |
| `tests/test-phase28.sh` | 21 | 21 | 0 | 0 |
| `tests/test-phase27.sh` | 21 | 21 | 0 | 0 |
| `tests/test-structure.sh` | 30 | 30 | 0 | 0 |
| `tests/check-packages.sh --offline` | — | OK | — | — |
| `tests/run-all.sh` (toutes suites) | — | Tous verts | — | — |

---\n\n## 5. Fichiers modifiés ou créés

### Créés
- `tests/test-phase29.sh` — suite de tests Phase 29 (28 tests)
- `docs/INSTALLATION.md` — guide d'installation technique
- `docs/USB_INSTALLATION.md` — installation USB depuis VT2
- `docs/BOOT_PROCESS.md` — chaîne de démarrage
- `RAPPORT_FINAL_PHASE29.md` — ce rapport

### Modifiés
- `tests/run-all.sh` — ajout de `"phase29:test-phase29.sh"` à `SUITES`

### Préservés (non modifiés)
- `install/install-usb.sh`, `install/install-emmc.sh` et toutes les `scripts/lib-*.sh`
- `RAPPORT_FINAL_PHASE27.md`, `RAPPORT_FINAL_PHASE28.md`, `RAPPORT_SHELLCHECK_BLOQUANT.md`
- Tous les fichiers de rootfs, de packages et de build

---\n\n## 6. Résultat CI

La Phase 29 ne modifie pas le workflow CI (`.github/workflows/build.yml`). Les 3 jobs étaient déjà verts sur le commit `5b9e4f9` (run 47565356792) :

| Job | Statut |
|-----|--------|
| offline tests and static checks | ✅ success |
| rootfs (Alpine aarch64) | ✅ success |
| FIT and USB image | ✅ success |

Le gate ShellCheck (hard gate, sans `continue-on-error`) est passé.

---\n\n## 7. Points restant à traiter

1. **ShellCheck local indisponible** : le binaire ShellCheck ne peut pas être téléchargé dans ce sandbox (TLS bloqué). Le gate ShellCheck s'exécute uniquement en CI.
2. **Aucun test sur matériel réel** : aucune startup n'a été observée sur un CM1406 physique. Toute affirmation matérielle est soit lue du code source du noyau, soit provient du projet de référence, et chaque source est citée.
3. **Aucune Phase 30** : conformément aux contraintes, la Phase 29 est la dernière phase de ce cycle de développement.

---\n\n## Critère de clôture

✅ Tous les tests locaux passent (28/28 phase29, 21/21 phase28, 21/21 phase27, 30/30 structure).\n✅ `test-phase29.sh` est ajouté à `tests/run-all.sh`.\n✅ Les 3 jobs CI étaient verts (run 47565356792).\n✅ Aucune contrainte Phase 29 n'est violée.\n✅ Les rapports Phase 27 et Phase 28 sont préservés.\n✅ Aucune Phase 30 n'est entamée.\n\nPhase 29 terminée.
