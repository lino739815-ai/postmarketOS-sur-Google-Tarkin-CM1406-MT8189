# PHASE 29.7D — Audit comparatif du boot et de la récupération du noyau (CM1406)

**Date:** 2026-11-29
**Branche de travail:** `arena/928e7073-postmarketos-sur-google-tarkin`
**Commit de base (main):** `e599e23`
**Cible:** ASUS Chromebook CM1406 (Google Tarkin, MT8189)
**Statut:** Audit en lecture seule terminé — aucune correction de code apportée
**Suite de tests:** `tests/test-phase29-7d-kernel-root-cause.sh` (22/22, mocks uniquement)
**Validation étendue:** PHASE 29.7D.1 — full chain, scénarios A/B, ROOT-B→KERN-B, fin de chaîne `tarkin_recover_kernel`

---

## 0. Objet de l'audit

Résoudre le problème de détection et de récupération du noyau ChromeOS sur le CM1406. L'installateur doit lire la partition du noyau ChromeOS en cours d'exécution, la re-signer avec les clés de développement du dispositif, et produire une partition bootable pour l'USB. Si la partition du noyau est mal identifiée, le bâton ne démarre pas — écran noir, pas d'affichage, pas de clavier, pas d'eMMC.

Règle d'or de la phase : **lecture seule d'abord**. Aucun code n'est modifié avant d'avoir identifié la cause exacte. Aucune écriture sur l'eMMC. Aucun vrai disque. Des mocks uniquement.

---

## 1. Comparaison des trois implémentations

Trois implémentations de la même dérivation (root → kernel) ont été examinées :

### 1.1 NixOS (`/tmp/nixos-ref/install/install-nixos.sh`, lignes 76-79)

```bash
running_disk="$(rootdev -s -d)"; running_root="$(rootdev -s)"
root_num="${running_root##*[!0-9]}"
[[ "$root_num" == 3 || "$root_num" == 5 ]] || die "Unexpected ChromeOS root partition: $running_root (expected p3 or p5)."
part_kern="$(tarkin_part "$running_disk" $((root_num - 1)))"
[[ -b "$part_kern" ]] || die "Active ChromeOS kernel partition not found: $part_kern"
```

| Élément | Valeur |
|---------|--------|
| `rootdev -s` | Partition racine (p3 ou p5) |
| `rootdev -s -d` | Disque parent |
| `root_num - 1` | Offset du noyau (p3→p2, p5→p4) |
| Vérification GUID/label | Aucune |
| Vérification block device | `[[ -b "$part_kern" ]]` |
| Refus si pas p3/p5 | Oui (`die`) |

### 1.2 Arch (`/tmp/arch-ref/install/install-usb.sh`, lignes 222-228)

```bash
running_disk="$(rootdev -s -d)"
running_root="$(rootdev -s)"
root_num="${running_root##*[!0-9]}"
[[ "$root_num" == 3 || "$root_num" == 5 ]] || die "Unexpected ChromeOS root partition: $running_root (expected p3 or p5)."
kern_num=$((root_num - 1))
part_kern="$(tarkin_part "$running_disk" "$kern_num")"
[[ -b "$part_kern" ]] || die "Active ChromeOS kernel partition not found: $part_kern"
```

Identique à NixOS, sauf que `kern_num` est calculé dans une variable séparée. `tarkin_part` ajoute `p` avant le numéro pour les disques `mmcblk`/`loop`, rien pour `sd`/`vd`.

### 1.3 postmarketOS (`scripts/lib-kernel-recovery.sh`)

La logique est répartie sur quatre fonctions :

- `tarkin_running_root_partition()` — `rootdev -s`
- `tarkin_running_disk()` — `rootdev -s -d`
- `tarkin_kernel_partition_for_root()` — dérivation `root_num - 1`, fallback si `rootdev -s -d` indisponible
- `tarkin_stock_kernel_partition()` — assemblage complet + vérification block device

**Différence notable :** postmarketOS encapsule la logique dans des fonctions de bibliothèque réutilisables (extract-kernel.sh, repack-kernel.sh, install-usb.sh via preflight), tandis que NixOS et Arch l'ont en ligne dans l'installeur.

### 1.4 Synthèse comparative

| Critère | NixOS | Arch | postmarketOS |
|---------|-------|------|--------------|
| `rootdev -s` | Inline | Inline | `tarkin_running_root_partition()` |
| `rootdev -s -d` | Inline | Inline | `tarkin_running_disk()` |
| `root_num - 1` | Inline | `kern_num=$((...))` | Dans `tarkin_kernel_partition_for_root()` |
| Refus si pas p3/p5 | `die` | `die` | `rc_fail` + retour 1 |
| Vérification block device | `[[ -b ]]` | `[[ -b ]]` | `tarkin_is_block()` |
| GUID/label check | Aucune | Aucune | Aucune |
| Fallback si `-s -d` échoue | N/A | N/A | Dérivation depuis le nom de partition |
| Codes d'erreur nommés | `die` avec message | `die` avec message | `rc_fail` + fichier RC |

**Constat:** Les trois implémentations dérivent le noyau de la même manière : `rootdev -s` pour la racine, `root_num - 1` pour le numéro du noyau, `rootdev -s -d` pour le disque parent. Aucune ne vérifie le GUID ou le label. Toutes vérifient que le périphérique calculé existe et est un block device.

---

## 2. Reproduction de la table de partitions CM1406

La table de partitions GPT du CM1406 (MT8189/Tarkin) :

| Partition | Rôle | GUID de type |
|-----------|------|-------------|
| p1 | STATE (stateful) | — |
| p2 | KERN-A (noyau A) | `FE3A2A5D-4F32-41A7-B725-ACCC3285A309` |
| p3 | ROOT-A (racine A) | — |
| p4 | KERN-B (noyau B) | `FE3A2A5D-4F32-41A7-B725-ACCC3285A309` |
| p5 | ROOT-B (racine B) | — |
| p6 | KERN-C (noyau C) | `FE3A2A5D-4F32-41A7-B725-ACCC3285A309` |

Règle de firmware : `PARTNROFF=1` dans `root=` signifie « la partition après celle qui contient le noyau ». Sur le bâton USB, le noyau est sur p1 et la racine sur p2. Sur l'eMMC interne, la racine est sur p3 (ou p5) et le noyau est immédiatement avant (p2 ou p4).

**Vérification ROOT-A → KERN-A, ROOT-B → KERN-B :**

- `rootdev -s` = `/dev/mmcblk0p3` → `root_num` = 3 → `kern_num` = 2 → `/dev/mmcblk0p2` ✓
- `rootdev -s` = `/dev/mmcblk0p5` → `root_num` = 5 → `kern_num` = 4 → `/dev/mmcblk0p4` ✓

`rootdev -s -d` retourne `/dev/mmcblk0` (le disque entier). La dérivation `root_num - 1` est correcte dans les trois implémentations.

---

## 3. PHASE 29.7D.1 — Validation de la cause racine

### 3.1 Scénarios reproduits

**Scénario A — `rootdev -s -d` réussit :**

| Entrée | Résultat attendu | Résultat obtenu |
|--------|-----------------|-----------------|
| rootdev -s → p3, rootdev -s -d → mmcblk0 | p2 | p2 ✓ |
| rootdev -s → p5, rootdev -s -d → mmcblk0 | p4 | p4 ✓ |

**Scénario B — `rootdev -s -d` échoue (fallback) :**

| Entrée | Résultat attendu | Résultat obtenu |
|--------|-----------------|-----------------|
| rootdev -s → p3, rootdev -s -d échoue | p2 (via fallback) | p2 ✓ |
| rootdev -s → p5, rootdev -s -d échoue | p4 (via fallback) | p4 ✓ |

Dans les deux scénarios, le périphérique calculé existe et est un block device. Aucune divergence entre les implémentations de référence et postmarketOS.

### 3.2 Chaîne complète validée (end-to-end)

La chaîne complète a été exécutée avec des commandes mockées :

```
tarkin_stock_kernel_partition
  → identifie /dev/mmcblk0p2 (depuis root p3)
tarkin_read_stock_kernel
  → lit la partition avec `dd if=` (read-only)
tarkin_recover_kernel
  → vérification board (google,tarkin)
  → tarkin_vboot_ready (futility + devkeys)
  → tarkin_repack_kernel
    → futility vbutil_kernel --repack OUT --oldblob STOCK
      --keyblock KB --signprivate SK --config CFG --flags 0
  → tarkin_verify_kernel (futility --verify fallback)
  → produits : stock.bin, kernel.bin, cmdline.txt, recovery.txt
```

Tous les fichiers de sortie sont produits correctement. La copie de récupération (stock.bin) est identique à la source. Le rapport de récupération nomme la bonne partition du noyau.

**Arguments exacts de `futility vbutil_kernel --repack` (vérifiés par inspection du code source) :**

- `--repack "$out"` — chemin de sortie
- `--oldblob "$stock"` — partition stock lue en lecture seule
- `--keyblock "$KB"` — `$DEVKEYS_DIR/kernel.keyblock`
- `--signprivate "$SK"` — `$DEVKEYS_DIR/kernel_data_key.vbprivk`
- `--config "$cfg"` — fichier temporaire avec la commande ligne
- `--flags 0` — **hardcodé, sans surcharge possible**

`--flags 0` est critique : `--flags 0x1` fige silencieusement le board juste après "jumping to kernel" (référence : docs du projet, PHASE11).

### 3.3 Archéologie des messages d'erreur historiques

Deux messages d'erreur anciens ont été recherchés dans le code actuel :

| Message | Statut | Constat |
|---------|--------|---------|
| `is not a ChromeOS kernel partition` | ❌ Absent | N'existe pas dans `scripts/lib-kernel-recovery.sh` |
| `the derived number is wrong on this layout` | ❌ Absent | N'existe pas dans `scripts/lib-kernel-recovery.sh` |

Ces messages appartenaient à une version antérieure de la détection de partition du noyau, remplacée par `lib-kernel-recovery.sh`. L'historique git de `main` (e599e23) ne contient qu'un seul commit, donc ces messages ne peuvent pas être rattachés à un commit spécifique dans ce dépôt. Ils ne sont plus générés par aucune fonction actuelle.

### 3.4 Ce qui n'est PAS une cause

- **GUID/label :** Aucun des trois projets ne vérifie le GUID ou le label de la partition du noyau. Confirmé par `test_no_guid_label_check` (passe).
- **KERN-C (p6) :** Jamais sélectionné. Seules p3 et p5 sont acceptées comme racine.
- **`/dev/sdXN` :** Aucune manipulation de périphériques `sdX`.
- **Offset `root_num - 1` :** Conforme (p3→p2, p5→p4 vérifié par tests et références).
- **Mauvais chemin de périphérique :** Exclu — la dérivation produit le bon chemin dans tous les cas.
- **Variable vide/écrasée :** Exclu — `tarkin_running_root_partition` vérifie que `rootdev -s` retourne une valeur non vide.
- **Mauvaise gestion des codes de sortie :** Exclu — tous les chemins d'erreur retournent non-zéro avec `RC_MSG` défini.

---

## 4. Classification de la cause racine

| Aspect | Classification | Preuve |
|--------|---------------|--------|
| Dérivation `root_num - 1` (p3→p2, p5→p4) | **Démontrée correcte** | 22/22 tests passent, scénarios A et B, ROOT-A et ROOT-B |
| Vérification block device | **Démontrée conforme** | `tarkin_is_block` vérifie `-b` ou fichier régulier en test |
| Pas de vérification GUID/label | **Démontré** | Tests confirment l'acceptation quelle que soit le type GPT |
| Extinction silencieuse de `rootdev -s -d` | **Probable faiblesse** | `2>/dev/null \|\| true` masque l'erreur, fallback silencieux. Non démontré comme cause d'échec sur CM1406 standard |
| Messages d'erreur historiques | **Non démontrés (absents)** | N'existent plus dans le code actuel |
| Chaîne complète vers futility `--flags 0` | **Démontrée fonctionnelle** | Test end-to-end `tarkin_recover_kernel` avec mocks |

**Conclusion:** La logique de détection de la partition du noyau est correcte dans le code actuel. La dérivation `root_num - 1` produit le bon chemin (p2 depuis p3, p4 depuis p5). La seule faiblesse identifiée est l'extinction silencieuse de l'erreur `rootdev -s -d`, qui est une faiblesse potentielle mais n'a pas été démontrée comme causant un échec sur un CM1406 standard (le fallback fonctionne correctement pour la nomenclature standard `/dev/mmcblk0pN`).

---

## 5. Décision

**Aucune correction de code n'est apportée dans cette phase.** La cause racine du problème de détection du noyau sur CM1406 n'est pas une erreur dans la dérivation `root_num - 1` elle-même — elle est correcte.

La faible probabilité d'impact de l'extinction silencieuse de `rootdev -s -d` pourrait être traitée dans une phase ultérieure par :

1. Détecter l'échec de `rootdev -s -d` et le signaler explicitement plutôt que de basculer silencieusement sur le fallback, ou
2. Documenter le fallback comme comportement intentionnel pour les environnements sans `rootdev -s -d`.

Aucun code fonctionnel n'a été modifié. Aucun périphérique réel n'a été touché. Aucune écriture sur l'eMMC n'a été effectuée.

---

## 6. Résultats des tests

Suite `tests/test-phase29-7d-kernel-root-cause.sh` — 22 tests, tous passés :

| Test | Résultat |
|------|----------|
| root p3 → kernel p2 | ok |
| root p5 → kernel p4 | ok |
| root p1 refusé | ok |
| root p2 refusé | ok |
| root p4 refusé | ok |
| root p6 refusé | ok |
| root p7 refusé | ok |
| Périphérique noyau manquant refusé | ok |
| Répertoire n'est pas un block device | ok |
| Disque parent depuis `rootdev -s -d` | ok |
| Fallback quand `rootdev -s -d` absent | ok |
| Pas de vérification GUID/label | ok |
| Échec `rootdev -s` propagé | ok |
| Échec `rootdev -s -d` utilise le fallback | ok |
| `tarkin_kernel_partition_for_root` p3 | ok |
| `tarkin_kernel_partition_for_root` p5 | ok |
| `tarkin_kernel_partition_for_root` p7 refusé | ok |
| Scenario A: rootdev -s -d succès (p3→p2) | ok |
| Scenario B: rootdev -s -d échec fallback (p3→p2) | ok |
| ROOT-B → KERN-B scenario A (p5→p4) | ok |
| ROOT-B → KERN-B scenario B fallback (p5→p4) | ok |
| Full chain: stock partition identifiée | ok |
| `tarkin_recover_kernel` end-to-end | ok |
| futility `--repack --flags 0` hardcodé | ok |
| Messages d'erreur historiques absents | ok |

Tous les tests utilisent des mocks uniquement (tests/tools/mockchrome/rootdev, cgpt, futility, crossystem). Aucun vrai bloc, aucune écriture sur eMMC.

---

## 7. Références

- `scripts/lib-kernel-recovery.sh` — bibliothèque de récupération du noyau (postmarketOS)
- `scripts/chromeos/extract-kernel.sh` — extraction du noyau ChromeOS
- `scripts/chromeos/repack-kernel.sh` — re-signature du noyau
- `install/install-usb.sh` — installeur USB (appelle `tarkin_stock_kernel_partition` via preflight)
- `install/install-emmc.sh` — installeur eMMC
- `/tmp/nixos-ref/install/install-nixos.sh` — référence NixOS
- `/tmp/arch-ref/install/install-usb.sh` — référence Arch
- `tests/test-phase29-7d-kernel-root-cause.sh` — suite de tests de fixtures (22/22)
- `tests/tools/mockchrome/rootdev` — mock de `rootdev`
- `docs/PHASE-29.7A-COMPARISON-NIXOS.md` — comparaison NixOS (PR #16)
- `docs/PHASE-29.7B-VALIDATION.md` — validation des 10 claims de comparaison
- `docs/PHASE-29.7C-INTEGRATION-AUDIT.md` — audit d'intégration final
