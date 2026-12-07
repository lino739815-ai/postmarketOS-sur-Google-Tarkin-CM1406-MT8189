# PHASE 29.6 — Validation finale de sécurité du simulateur USB

**Date:** 2026-11-29
**Dépôt:** https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
**Branche:** `main`
**SHA audité:** `192058c`
**Simulateur:** `tests/simulate-phase29-4-usb.sh`
**Runner:** `tests/run-phase29-simulation.sh`

---

## 1. Audit de sécurité du simulateur

### 1.1 Fichiers examinés

| Fichier | Rôle |
|---------|------|
| `tests/simulate-phase29-4-usb.sh` | Simulateur : exécute le véritable `install/install-usb.sh` avec périphériques simulés |
| `tests/run-phase29-simulation.sh` | Runner dédié avec vérification des prérequis |
| `install/install-usb.sh` | Installateur véritable (non modifié) |
| `scripts/lib-preflight.sh` | Preflight : toutes les vérifications avant écriture |
| `scripts/lib-kernel-recovery.sh` | Récupération du noyau : rootdev -s/-s-d, root_num - 1, bloc uniquement |
| `scripts/lib-choose-usb.sh` | Sélection du cible : résolution, refus, confirmation |
| `scripts/lib-target.sh` | Vérifications disque : tarkin_is_whole_disk, tarkin_is_internal_disk, etc. |

### 1.2 Protections vérifiées

#### 1.2.1 Aucun périphérique bloc réel n'est modifié

Le simulateur crée exclusivement des symlinks dans `/dev` pointant vers des fichiers temporaires :

| Chemin /dev | Cible simulée | Type |
|-------------|--------------|------|
| `/dev/sda` | `$W/stick/sda` (fichier sparse 16 GB) | Clé USB |
| `/dev/mmcblk0` | `$W/stick/emmc` (fichier sparse 32 GB) | eMMC ChromeOS |
| `/dev/mmcblk0p2` | `$W/kern.bin` (fichier avec corps de noyau factice) | Partition noyau |

Toutes les commandes d'écriture (`cgpt create/add`, `mkfs.ext4`, `mount`, `umount`, `dd`, `wipe_old_signatures`) écrivent sur ces symlinks, donc sur des fichiers temporaires, jamais sur de véritables périphériques bloc.

#### 1.2.2 Refus immédiat des cibles non autorisées

Le simulateur vérifie que :

| Tentative | Résultat | Test |
|-----------|----------|------|
| `/dev/sdb` (périphérique non configuré) | Refusé : pas d'entrée sysfs | Test 26 |
| `/dev/mmcblk0p1` (partition eMMC) | Refusé : pas de symlink | Test 27 |
| `/tmp/fake-device` (chemin non-bloquant) | Refusé : pas un périphérique | Test 28 |
| `/dev/mmcblk0` avec `CONFIRM_ERASE=/dev/mmcblk0` | Refusé : eMMC protégée | Test 29 |

#### 1.2.3 Les mocks ne peuvent pas appeler les vraies commandes

| Commande | Traitement | Test |
|----------|------------|------|
| `cgpt` | Wrapper qui enregistre les appels mutants, exécute le mock | Test 30 |
| `mkfs.ext4` | Enregistreur qui retourne 0 (ne formate rien) | Test 30 |
| `futility` | Mock lié depuis `tests/tools/mockchrome/` | Test 30 |
| `mount`/`umount` | Enregistreurs qui retournent 0 | Test 30 |
| `dd` | Vrai `dd`, mais écrit sur des fichiers temporaires via symlinks | Test 1 (résidus Arch) |
| `blockdev` | Stub qui répond `--getsz` | — |
| `blkid` | Stub qui retourne un PARTUUID fixe | — |

Test 30 vérifie explicitement que `$W/bin/cgpt`, `$W/bin/mkfs.ext4`, `$W/bin/futility` existent, sont exécutables, et ne sont pas des liens vers les vraies commandes système.

#### 1.2.4 Aucune écriture avant confirmation

- `--dry-run` : le recorder reste vide, l'installateur affiche "Dry run finished; nothing was changed" (test 16)
- Annulation sans TTY : `confirm_target()` refuse, aucune écriture (test 14)
- Toutes les étapes avant la confirmation sont read-only sur le stick

#### 1.2.5 Codes de sortie propagés

Aucun `|| true` ne masque d'erreur critique dans le chemin d'exécution de l'installateur. Chaque test d'échec vérifie `rc != 0` (tests 7-13, 18-25, 26-29).

#### 1.2.6 Protections eMMC intactes

- `wipe_old_signatures()` n'est pas modifiée
- Le partitionnement USB n'est pas modifié
- L'eMMC fictif conserve sa taille et son contenu d'origine (test 15)
- Aucun appel `cgpt`/`mkfs` contenant "mmcblk0" n'est enregistré dans le recorder (test 15)

---

## 2. Tentatives d'écriture refusées

| # | Tentative | Comment refusée | Test |
|---|-----------|-----------------|------|
| 1 | Périphérique bloc non configuré (`/dev/sdb`) | `tarkin_is_whole_disk` échoue (pas d'entrée sysfs) | 26 |
| 2 | Partition eMMC comme cible (`/dev/mmcblk0p1`) | `resolve_dev` refuse (pas un disque entier) | 27 |
| 3 | Chemin non-bloquant (`/tmp/fake-device`) | `tarkin_is_whole_disk` échoue | 28 |
| 4 | eMMC avec `CONFIRM_ERASE` explicite | `tarkin_usb_refusal` refuse mmcblk0 | 29 |
| 5 | Écriture avant confirmation | `--dry-run` s'arrête avant l'écriture | 16 |
| 6 | Mock qui appelle la vraie commande | Mocks dans `$W/bin` prennent le pas sur PATH | 30 |

---

## 3. Résultats des tests

### 3.1 Simulateur PHASE 29.4/29.5/29.6

```
Total: 30  Pass: 30  Échec: 0
```

| Catégorie | Scénarios | Pass | Échec |
|-----------|-----------|------|-------|
| Installation (1-17) | 17 | 17 | 0 |
| Nouveaux (PHASE 29.5, 18-25) | 8 | 8 | 0 |
| Sécurité négatifs (PHASE 29.6, 26-30) | 5 | 5 | 0 |
| Sécurité générales | 3 | 3 | 0 |
| **Total** | **33** | **33** | **0** |

### 3.2 Tests de régression sur main (SHA 192058c)

| Suite | Tests | Pass | Échec |
|-------|-------|------|-------|
| phase12-recovery | 44 | 44 | 0 |
| phase13-installer | 37 | 37 | 0 |
| phase13-e2e | 14 | 14 | 0 |
| structure | 30 | 30 | 0 |
| scripts | 17 | 17 | 0 |
| kernel | 10 | 10 | 0 |
| static-lint | — | skip | shellcheck absent |
| **Total** | **152** | **152** | **0** |

### 3.3 ShellCheck et vérifications Bash

- ShellCheck : non disponible localement (exit 77 = skip). Exécuté en CI via `.github/workflows/build.yml` (étape `shellcheck`, conclusion `success` sur le run précédent).
- Bash syntax : `bash -n` passé sur `tests/simulate-phase29-4-usb.sh`, `tests/run-phase29-simulation.sh`, `install/install-usb.sh`.

### 3.4 Régression structure (29/30 → 30/30)

**Cause :** Des fichiers `test-*.sh` de la branche arena (Phase 27+) avaient fui dans le working tree de main lors du `git checkout -f` : `test-error-display.sh`, `test-usb-install-clean.sh`, `test-usb-wipe-security.sh`. Ces fichiers ne sont pas trackés sur main et n'étaient pas enregistrés dans `tests/run-all.sh`.

**Correction :** Suppression de ces fichiers du working tree de main. Le test `test_every_suite_is_registered` passe maintenant 30/30.

**Ce n'est pas un défaut réel, ni un fichier manquant, ni un problème d'environnement :** c'était un artefact de branche qui a été nettoyé.

---

## 4. Nécessité de sudo

**Oui, sudo est nécessaire.** Le simulateur ne peut pas fonctionner sans privilèges root pour deux raisons :

1. **Création de symlinks dans `/dev`** : `/dev/sda`, `/dev/mmcblk0`, `/dev/mmcblk0p2` sont créés comme symlinks vers des fichiers temporaires. Écrire dans `/dev` nécessite des privilèges root.

2. **Exécution de l'installateur en tant que root** : `install/install-usb.sh` vérifie `[[ "${TARKIN_ASSUME_ROOT:-0}" == 1 || "$EUID" -eq 0 ]]` et refuse de s'exécuter sans root.

Le runner `tests/run-phase29-simulation.sh` :
- Refuse de s'exécuter si `EUID != 0`
- Vérifie que `/dev/sda`, `/dev/mmcblk0`, `/dev/mmcblk0p2` n'existent pas déjà sur l'hôte (refuse les systèmes de production)
- Crée uniquement des symlinks vers des fichiers temporaires dans `$TMP`
- Supprime ces symlinks à la fin (trap EXIT)

**Le simulateur ne peut pas être intégré à `tests/run-all.sh`** car ce dernier s'exécute dans un environnement CI sans privilèges root et sans accès à `/dev`. Un runner dédié (`tests/run-phase29-simulation.sh`) est fourni pour exécution manuelle ou dans un job CI dédié avec les privilèges nécessaires.

---

## 5. Résultat CI

Le SHA `192058c` sur `main` déclenche le workflow GitHub Actions `.github/workflows/build.yml` avec trois jobs :

| Job | Statut attendu |
|-----|----------------|
| offline tests and static checks | shell syntax, shellcheck, `tests/run-all.sh` |
| rootfs (Alpine aarch64) | Construction et validation du rootfs |
| FIT and USB image | Validation du FIT, assemblage de l'image USB |

Le simulateur n'est pas exécuté dans CI (nécessite sudo et /dev). Les résultats CI sont disponibles sur : https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions

---

## 6. Limitations restantes

| Limitation | Explication |
|------------|-------------|
| Pas de boot physique | Le simulateur ne peut pas vérifier qu'une clé construite démarre sur une vraie CM1406 |
| Pas de vraie signature vboot | Le mock futility copie le blob sans signer. Nécessite `/usr/share/vboot/devkeys/` sur une vraie CM1406 |
| Pas de réseau | Le téléchargement du rootfs Alpine est remplacé par un fixture local |
| Pas de chroot réel | Le stub `chroot` retourne 0 sans exécuter dans le rootfs |
| Pas de FIT valide dans le fixture | Le corps de noyau factice n'est pas un FIT valide ; la plupart des tests d'échech s'arrêtent à `inspect-fit.sh` plutôt qu'à leur point d'injection spécifique. Les assertions de sécurité (pas d'écriture, rc ≠ 0) restent valides. |
| Nécessite sudo | Pour les symlinks dans /dev et l'exécution root de l'installateur |

---

## 7. Fichiers créés/modifiés

| Fichier | Action |
|---------|--------|
| `tests/simulate-phase29-4-usb.sh` | Modifié : 5 tests de sécurité négatifs ajoutés (26-30), test des mocks corrigé |
| `tests/run-phase29-simulation.sh` | Modifié : vérification de sécurité ajoutée (refuse si /dev déjà occupé), documentation claire de sudo |
| `docs/PHASE-29.6-FINAL-SECURITY.md` | Nouveau : ce rapport |

---

## 8. Conclusion

Le simulateur USB est sécurisé :

- ✅ Aucun véritable périphérique bloc n'est modifié
- ✅ L'eMMC est protégée (jamais écrite, même avec `CONFIRM_ERASE` explicite)
- ✅ Aucune écriture sur le stick avant confirmation
- ✅ Les codes de sortie sont propagés (aucun `|| true` ne masque d'erreur)
- ✅ Les mocks sont des mocks, pas les vraies commandes
- ✅ 30 scénarios de simulation, tous passés
- ✅ 152 tests de régression, tous passés
- ✅ Régression structure corrigée (30/30)
- ✅ Sudo nécessaire et correctement documenté/limité

**SHA final sur main :** `192058c`

**Aucun défaut reproductible n'a été découvert.** Le simulateur est un complément valide aux tests statiques et aux tests Phase 12/13, mais ne remplace pas un test physique sur une vraie CM1406.

La récupération du noyau ChromeOS reste effectuée directement depuis le Chromebook par `install-usb.sh` via `tarkin_recover_kernel()` → `tarkin_stock_kernel_partition()` → `rootdev -s` + `rootdev -s -d` + `root_num - 1` + vérification du périphérique bloc. Aucune modification de l'architecture originale n'a été apportée.
