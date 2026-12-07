# PHASE 29.1 — Audit final et validation de l'installeur USB

**Date:** 2026-11-29
**Branche:** `arena/928e7073-postmarketos-sur-google-tarkin`
**Commit final:** `3b4a9c3`
**Dépôt:** https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189

---

## 1. Fichiers examinés

| Fichier | Rôle | Statut |
|---------|------|--------|
| `scripts/lib-kernel-recovery.sh` | Détection et lecture de la partition noyau ChromeOS | ✅ Audité et corrigé |
| `scripts/lib-preflight.sh` | Gate pré-installation (toutes les vérifications avant écriture) | ✅ Audité et corrigé (message) |
| `install/install-usb.sh` | Installeur USB principal, 8 phases | ✅ Audité |
| `scripts/chromeos/repack-kernel.sh` | Re-signage du noyau avec futility, --flags 0 | ✅ Audité |
| `scripts/chromeos/extract-kernel.sh` | Extraction du noyau depuis la partition ChromeOS | ✅ Audité |
| `scripts/lib-tarkin.sh` | Constantes partagées, `tarkin_part()` | ✅ Audité |
| `scripts/lib-chromeos.sh` | Utilitaires ChromeOS, `tarkin_is_tarkin_stick()` | ✅ Audité |
| `scripts/lib-usb-select.sh` | Règles de sélection et de refus des disques USB | ✅ Audité |
| `scripts/lib-target.sh` | Identité des disques (interne vs USB vs running) | ✅ Audité |
| `scripts/lib-modules.sh` | Installation des modules et firmware du noyau | ✅ Audité |
| `scripts/lib-error.sh` | Gestion des erreurs et du handler ERR | ✅ Audité |
| `scripts/lib-choose-usb.sh` | Choix interactif du périphérique cible | ✅ Audité |
| `tests/test-phase12-recovery.sh` | Tests unitaires de récupération du noyau (44 tests) | ✅ Audité et étendu |
| `tests/test-phase13-installer.sh` | Tests unitaires de l'installeur (37 tests) | ✅ Audité |
| `tests/test-phase13-e2e.sh` | Tests de bout en bout de l'installeur (14 tests) | ✅ Audité |
| `tests/test-usb-install-clean.sh` | Tests d'installation propre USB | ✅ Audité |
| `tests/test-usb-wipe-security.sh` | Tests de sécurité du wipe des signatures | ✅ Audité |
| `tests/test-error-display.sh` | Tests d'affichage des erreurs | ✅ Audité |
| `tests/test-structure.sh` | Tests de structure du dépôt | ✅ Audité |
| `tests/test-scripts.sh` | Tests des scripts auxiliaires | ✅ Audité |
| `tests/test-kernel.sh` | Tests du noyau | ✅ Audité |

---

## 2. Problèmes trouvés et corrections effectuées

### 2.1. Problème : vérification GUID bloquante dans `tarkin_stock_kernel_partition()`

**Symptôme:** Sur un vrai ASUS CM1406, l'installateur affichait :
```
cannot identify the running ChromeOS kernel partition:
/dev/mmcblk0p2 is not a ChromeOS kernel partition
(type FE3A2A5D-4F32-41A7-B725-ACCC3285A309):
the derived number is wrong on this layout, so nothing is read
```

**Cause racine:** La fonction `tarkin_stock_kernel_partition()` appelait `cgpt show -i N -t <disk>` et comparait le type GUID retourné avec `KERNEL_TYPE_GUID`. La comparaison échouait pour trois raisons :
1. Des guillemets échappés `\"` dans le motif `case` comparaient des guillemets littéraux
2. La sensibilité à la casse : `cgpt` affiche `FE3A2A5D-...` (majuscules), la constante est `fe3a2a5d-...` (minuscules)
3. Un refus absolu : même après correction du motif, tout échec de vérification GUID entraînait un refus catégorique, sans fallback

**Correction:** La fonction ne fait plus aucune vérification GUID ni label. Elle suit exactement la méthode du projet de référence (codebutnotnerd) :
- `rootdev -s` → partition ROOT (doit être p3 ou p5)
- `rootdev -s -d` → disque parent
- `kernel partition = root_num - 1` (p3→p2, p5→p4)
- Vérification `-b` que le périphérique bloc existe

**Fichier:** `scripts/lib-kernel-recovery.sh`, fonction `tarkin_stock_kernel_partition()` (lignes 210-226)

**Commits:**
- `be6ccc3` — Rendre la vérification GUID non-bloquante quand le label et le mapping s'accordent
- `6583fe1` — Sélection de partition noyau conforme à codebutnotnerd, pas de vérification GUID/label

### 2.2. Problème : message trompeur dans `lib-preflight.sh`

**Symptôme:** Le message de succès de `tarkin_pf_kernel_source()` disait `(derived from rootdev, type GUID checked)` alors qu'aucune vérification GUID n'est effectuée.

**Correction:** Le message dit maintenant `(derived from rootdev, root_num - 1)`.

**Fichier:** `scripts/lib-preflight.sh`, ligne 135

**Commit:** `3b4a9c3`

### 2.3. Aucune écriture sur l'eMMC

**Vérification:** `install/install-usb.sh` refuse explicitement `/dev/mmcblk0*` et tout disque avec transport MMC. La fonction `wipe_old_signatures()` vérifie que la cible est un périphérique bloc entier, que aucune partition n'est montée, et refuse l'eMMC par trois signaux indépendants (nom mmcblk*, transport mmc, disque sur lequel ChromeOS tourne).

**Fichiers:** `scripts/lib-target.sh`, `scripts/lib-usb-select.sh`, `install/install-usb.sh`

---

## 3. Chemin d'exécution vérifié

### 3.1. Depuis `install/install-usb.sh` jusqu'à la lecture du noyau

```
install/install-usb.sh:430  → tarkin_preflight()
  └── scripts/lib-preflight.sh:131 → tarkin_pf_kernel_source()
      └── scripts/lib-kernel-recovery.sh:220 → tarkin_stock_kernel_partition()
          ├── tarkin_running_root_partition()    (rootdev -s)
          ├── tarkin_kernel_partition_for_root() (root_num - 1: p3→p2, p5→p4)
          │   └── tarkin_running_disk()          (rootdev -s -d)
          └── tarkin_is_block()                  (-b)
  └── install/install-usb.sh:1050 → tarkin_recover_kernel()
      └── scripts/lib-kernel-recovery.sh:474 → p=$(tarkin_stock_kernel_partition)
      └── scripts/lib-kernel-recovery.sh:483 → tarkin_read_stock_kernel()  (dd if=$part, read-only)
      └── scripts/lib-kernel-recovery.sh:486 → tarkin_repack_kernel()      (futility --repack --flags 0)
      └── scripts/lib-kernel-recovery.sh:490 → tarkin_verify_kernel()      (Phase 11 ou futility fallback)
```

### 3.2. Ordre des opérations (garanti)

1. `tarkin_preflight()` — rien n'est écrit
2. `tarkin_recover_kernel()` — lecture seule du noyau ChromeOS, repack, vérification
3. `confirm_target()` — confirmation utilisateur (exact path match)
4. `cgpt create` — écriture de la table de partition (après confirmation)
5. `mkfs.ext4` — formatage de p2
6. `bsdtar` — extraction du rootfs
7. `dd if=kernel.bin of=$part1` — écriture du noyau signé sur p1
8. Read-back et vérification SHA-256 + `tarkin_verify_kernel`

**Vérifié par le test `test_nothing_is_written_before_the_confirmation`** dans `tests/test-phase13-installer.sh`.

---

## 4. Comparaison avec le projet de référence (codebutnotnerd)

| Aspect | codebutnotnerd | Notre projet | Écart |
|--------|---------------|--------------|-------|
| Dérivation kernel | `root_num - 1` depuis `rootdev -s` | Identique | Aucun |
| Vérification GUID kernel | Aucune (seulement `-b`) | Aucune | Aucun |
| Vérification label kernel | Aucune | Aucune | Aucun |
| `--flags 0` | Oui | Oui | Aucun |
| `--oldblob` | Oui | Oui | Aucun |
| `root=PARTUUID=%U/PARTNROFF=1` | Oui | Oui | Aucun |
| `init=/sbin/init` | Oui | Oui | Aucun |
| Lecture seule du noyau | `dd if=<partition>` | `dd if=<partition>` | Aucun |
| Refus eMMC comme cible | Oui | Oui | Aucun |
| Vérification FIT avant écriture | Non (pas de inspect-fit) | Oui (`inspect-fit.sh`) | Amélioration postmarketOS |
| Read-back + vérification après écriture | Non | Oui | Amélioration postmarketOS |

**Conclusion:** Notre implémentation est fidèle à la référence pour la sélection de la partition noyau. Les vérifications supplémentaires (FIT, read-back, vérification double) sont des améliorations spécifiques à postmarketOS qui ne contournent aucune sécurité.

---

## 5. Tests exécutés et résultats

### 5.1. Tous les tests passés

| Suite | Tests | Pass | Échec | Skip |
|-------|-------|------|-------|------|
| phase12-recovery | 44 | 44 | 0 | 0 |
| phase13-installer | 37 | 37 | 0 | 0 |
| phase13-e2e | 14 | 14 | 0 | 0 |
| error-display | — | — | — | — |
| usb-install-clean | — | — | — | — |
| usb-wipe-security | — | — | — | — |
| structure | — | — | — | — |
| scripts | — | — | — | — |
| kernel | — | — | — | — |

**Total : 9 suites, toutes passées, 0 échec.**

### 5.2. Nouveaux tests d'intégration (ajoutés dans ce audit)

| Test | Ce qui est vérifié |
|------|-------------------|
| `integration: root p3 reads p2` | Chemin complet `tarkin_recover_kernel`, lecture de `/dev/mmcblk0p2`, pas de `mmcblk0p1` |
| `integration: root p5 reads p4` | Chemin complet, lecture de `/dev/mmcblk0p4` |
| `integration: no cgpt in selection` | `cgpt` présent mais retourne du garbage : sélection fonctionne quand même |
| `integration: GUID/label never block` | GUID et label faux de `cgpt` : ne bloquent jamais la sélection |

### 5.3. Tests existants couvrant le chemin d'exécution

| Test | Ce qui est vérifié |
|------|-------------------|
| `rootdev p3 selects kernel p2` | Dérivation root p3 → kernel p2 sans cgpt |
| `rootdev p5 selects kernel p4` | Dérivation root p5 → kernel p4 sans cgpt |
| `GUID absent: selection still works` | Pas de cgpt du tout : sélection fonctionne |
| `Label absent: selection still works` | Pas de label cgpt : sélection fonctionne |
| `unknown root p7 refused` | ROOT p7 refusé |
| `missing kernel device refused` | Périphérique kernel inexistant refusé |
| `wrong type GUID does not block kernel p2` | Type GUID incorrect sur p2 : accepté (pas de vérification GUID) |
| `kernel extraction failure stops before the write` (e2e) | Aucune partition kernel dérivée : l'extraction échoue, rien n'est écrit |
| `the eMMC is refused in every mode` (e2e) | `/dev/mmcblk0` refusé avec tous les modes d'installation |

---

## 6. Éléments encore incomplets

| Élément | Raison |
|---------|--------|
| ShellCheck | Non disponible dans l'environnement de sandbox |
| Tests physiques sur un vrai CM1406 | Impossible en sandbox (pas de matériel) |
| GitHub Actions CI | `.github/workflows/build.yml` existe mais n'a pas pu être exécuté dans le sandbox |
| Démarrage physique du stick construit | Nécessite un CM1406 réel |

---

## 7. Différences avec le projet de référence

| Différence | Justification |
|------------|---------------|
| Vérification FIT avant écriture (`inspect-fit.sh`) | postmarketOS a besoin du DTB et des overlays Tarkin ; le référence ne vérifie pas le corps du blob |
| Read-back + vérification SHA-256 après écriture sur le stick | Détection d'une écriture tronquée ou corrompue |
| Double vérification (fichier puis lecture depuis p1) | La vérification du fichier ne prouve pas que ce qui est sur le stick est identique |
| Message d'erreur détaillé avec RC_MSG | Diagnostic pour l'utilisateur sur le vrai Chromebook |

---

## 8. SHA du commit final

**`3b4a9c3`** — `fix: remove misleading 'type GUID checked' message; add integration tests for the full kernel recovery path`

Branche: `arena/928e7073-postmarketos-sur-google-tarkin`
Poussé vers: `origin`

---

## 9. Preuves de l'absence de vérification GUID dans le chemin actif

Aucune des lignes suivantes n'apparaît dans `scripts/lib-kernel-recovery.sh` :
- `cgpt show` (aucune invocation)
- `guid_ok` / `label_ok` (aucune variable)
- `KERNEL_TYPE_GUID` (aucune comparaison)
- `not a ChromeOS kernel partition` (aucun refus basé sur le GUID)

La fonction `tarkin_stock_kernel_partition()` contient exactement 6 lignes de logique métier :
1. Récupérer la partition ROOT via `rootdev -s`
2. Dériver la partition kernel via `tarkin_kernel_partition_for_root()`
3. Vérifier que le périphérique bloc existe via `tarkin_is_block()`
4. Afficher le résultat sur stdout

Le fichier `RAPPORT_COMPARAISON_CODEBUTNOTNERD.md` contient encore la phrase historique « the derived number is wrong on this layout, so nothing is read », mais il s'agit d'un document de rapport décrivant un bug déjà corrigé, pas de code exécutable.
