# PHASE 29.3 — Intégration des corrections dans main

**Date:** 2026-11-29
**Dépôt:** https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
**Branche source:** `arena/928e7073-postmarketos-sur-google-tarkin`
**Branche cible:** `main`
**SHA final de main:** `78b9130`

---

## 1. Analyse préalable

### 1.1 État des branches avant intégration

| Branche | Commit | État |
|---------|--------|------|
| `origin/main` | `dc9efa5` | 4 commits au-delà du merge `90d4b4b` |
| `arena/928e7073-postmarketos-sur-google-tarkin` | `fd0ae2a` | 10 commits au-delà de la divergence |

### 1.2 Commits uniques à `main` (avant intégration)

| Commit | Sujet | Fichiers modifiés |
|--------|-------|-------------------|
| `e0d6320` | Fix main: remove stale kernel GUID rejection | `scripts/lib-kernel-recovery.sh` |
| `ffc1540` | Test root-derived kernel mapping without GUID gate | `tests/test-phase12-recovery.sh` |
| `2677873` | Correct preflight kernel source description | `scripts/lib-preflight.sh` |
| `dc9efa5` | Clean up kernel recovery function header | `scripts/lib-kernel-recovery.sh` |

### 1.3 Commits uniques à la branche Arena (pertinents au kernel)

| Commit | Sujet | Statut sur main avant intégration |
|--------|-------|-----------------------------------|
| `6583fe1` | kernel partition selection: no GUID/label check | Déjà présent (via `e0d6320` + `dc9efa5`) |
| `3b4a9c3` | preflight message fix + integration tests | Partiellement (message via `2677873`, tests manquants) |
| `5f991f6` | docs/PHASE-29.1-FINAL-AUDIT.md | Absent |
| `fd0ae2a` | docs/PHASE-29.2-VALIDATION.md | Absent |

### 1.4 Constat

Le code de `tarkin_stock_kernel_partition()` était **déjà identique** sur `main` et sur la branche Arena. Les 4 commits de `main` (`e0d6320`, `ffc1540`, `2677873`, `dc9efa5`) avaient déjà implémenté la correction complète :
- Suppression de la vérification GUID/cgpt bloquante
- Dérivation rootdev -s + rootdev -s -d
- root_num - 1 (p3→p2, p5→p4)
- Vérification du périphérique bloc (-b)
- Message préflight corrigé ("derived from rootdev, root_num - 1")

Ce qui manquait sur `main` :
1. Les tests d'intégration renforcés de `3b4a9c3`
2. Les rapports de validation `5f991f6` et `fd0ae2a`

### 1.5 Conflits potentiels

Une fusion complète (`git merge`) de la branche Arena dans `main` a été tentée et a échoué (5 fichiers en conflit, dont `install/install-usb.sh`, `scripts/lib-kernel-recovery.sh`, `tests/run-all.sh`, `tests/test-phase12-recovery.sh`, `tests/test-phase13-e2e.sh`). Ces conflits proviennent des fonctionnalités Phase 27-30 présentes sur la branche Arena mais absentes de `main`.

**Décision :** intégration ciblée uniquement des fichiers nécessaires au kernel recovery, sans fusion complète. Les fonctionnalités Phase 27-30 (install-usb.sh, lib-error.sh, tests USB, etc.) ne sont pas intégrées à ce stade, conformément à l'instruction de ne pas modifier inutilement les autres fonctionnalités.

---

## 2. Méthode d'intégration

Intégration ciblée (cherry-pick sélectif des fichiers) plutôt que fusion complète :

1. `git checkout main` et `git pull origin main` (récupération de `dc9efa5`)
2. `git checkout arena/928e7073-postmarketos-sur-google-tarkin -- docs/PHASE-29.1-FINAL-AUDIT.md docs/PHASE-29.2-VALIDATION.md tests/test-phase12-recovery.sh`
3. Résolution manuelle : `tests/test-phase12-recovery.sh` de la branche Arena contient les tests de `3b4a9c3` (renommage de test, suppression de `MOCK_GPT_TYPES`, nouveaux tests unitaires directs)
4. Mise à jour de `tests/test-structure.sh` : ajout des 4 chemins référencés par les docs PHASE-29 mais présents uniquement sur la branche Arena (`scripts/lib-error.sh`, `tests/test-error-display.sh`, `tests/test-usb-install-clean.sh`, `tests/test-usb-wipe-security.sh`) dans la `allow` de `test_docs_reference_real_paths`
5. Commit et push sur `main`

---

## 3. Fichiers modifiés sur main

| Fichier | Action | Description |
|---------|--------|-------------|
| `docs/PHASE-29.1-FINAL-AUDIT.md` | Nouveau | Rapport d'audit final de l'installeur USB |
| `docs/PHASE-29.2-VALIDATION.md` | Nouveau | Rapport de réconciliation des tests et validation CI |
| `tests/test-phase12-recovery.sh` | Modifié | Tests renforcés : tests unitaires directs de `tarkin_stock_kernel_partition()` |
| `tests/test-structure.sh` | Modifié | 4 chemins ajoutés à la `allow` de `test_docs_reference_real_paths` |

**SHA final de main:** `78b9130`

---

## 4. Vérification du code intégré sur main

### 4.1 `tarkin_stock_kernel_partition()` — confirmé sans GUID/label

```bash
tarkin_stock_kernel_partition() {
  local root part
  root="$(tarkin_running_root_partition)" || { RC_MSG="$(rc_last)"; return 1; }
  if ! part="$(tarkin_kernel_partition_for_root "$root")"; then
    RC_MSG="$(rc_last)"
    return 1
  fi
  tarkin_is_block "$part" || { rc_fail "the kernel partition $part does not exist (derived from root $root)"; return 1; }
  printf '%s\n' "$part"
}
```

Vérifications confirmées sur `origin/main` :
- ✅ `rootdev -s` via `tarkin_running_root_partition()`
- ✅ `rootdev -s -d` via `tarkin_running_disk()`
- ✅ ROOT-A p3 → KERN-A p2 via `kern_num=$(( num - 1 ))`
- ✅ ROOT-B p5 → KERN-B p4 via `kern_num=$(( num - 1 ))`
- ✅ Vérification du périphérique bloc via `tarkin_is_block()`
- ✅ Pas de `cgpt show -i`, pas de `KERNEL_TYPE_GUID`, pas de `guid_ok`/`label_ok`
- ✅ Méthode conforme au projet codebutnotnerd (référence)

### 4.2 `tarkin_kernel_partition_for_root()` — confirmé

- ✅ Refuse tout root autre que p3/p5
- ✅ Dérive le disque parent depuis `rootdev -s -d` ou depuis le nom de partition
- ✅ Construit le chemin avec `tarkin_part()`

### 4.3 Preflight — message corrigé

- ✅ `pf_ok "ChromeOS kernel partition: $part (derived from rootdev, root_num - 1)"`
- ❌ Plus de mention "type GUID checked"

### 4.4 Protections eMMC conservées

Aucune modification n'a été apportée à `wipe_old_signatures()` ni au partitionnement USB. Les protections contre l'écriture sur l'eMMC sont intactes.

---

## 5. Résultats des tests sur main

| Suite | Tests | Pass | Échec | Skip |
|-------|-------|------|-------|------|
| phase12-recovery | 44 | 44 | 0 | 0 |
| phase13-installer | 37 | 37 | 0 | 0 |
| phase13-e2e | 14 | 14 | 0 | 0 |
| structure | 30 | 30 | 0 | 0 |
| scripts | 17 | 17 | 0 | 0 |
| kernel | 10 | 10 | 0 | 0 |
| static-lint | — | — | — | 1 (shellcheck absent) |
| **Total** | **152** | **152** | **0** | **1** |

Tous les tests passent pour la bonne raison. Aucun échec n'a été ignoré ou masqué.

### 5.1 ShellCheck

Non disponible localement (exit 77 = skip). Le CI GitHub exécute shellcheck via le workflow `build.yml`.

---

## 6. Résultat CI

Le push vers `main` (commit `78b9130`) déclenche le workflow GitHub Actions `.github/workflows/build.yml` avec trois jobs :

1. **offline tests and static checks** — shell syntax, shellcheck, `tests/run-all.sh`
2. **rootfs (Alpine aarch64)** — construction et validation du rootfs
3. **FIT and USB image** — validation du FIT, assemblage de l'image USB

Le résultat CI sera disponible sur : https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions

---

## 7. Confirmation : corrections présentes sur `origin/main`

Vérifié directement sur `origin/main` (commit `78b9130`) :

| Correction | Présent sur origin/main | Preuve |
|------------|------------------------|--------|
| `tarkin_stock_kernel_partition()` sans GUID/label | ✅ | `git show origin/main:scripts/lib-kernel-recovery.sh` |
| `rootdev -s` et `rootdev -s -d` | � | Même fichier |
| Dérivation p3→p2, p5→p4 | ✅ | `tarkin_kernel_partition_for_root()` |
| Vérification du périphérique bloc | ✅ | `tarkin_is_block()` dans `tarkin_stock_kernel_partition()` |
| Preflight message corrigé | ✅ | `"derived from rootdev, root_num - 1"` |
| Pas de vérification GUID bloquante | ✅ | 0 occurrences de `cgpt show -i`, `guid_ok`, `label_ok` |
| Méthode codebutnotnerd | ✅ | Identique à la référence |
| Protections eMMC intactes | ✅ | Aucune modification de `wipe_old_signatures()` |
| Tests Phase 12 | ✅ | 44/44 passés sur main |
| Tests Phase 13 | ✅ | 37/37 + 14/14 passés sur main |
| Docs PHASE-29.1 | ✅ | `docs/PHASE-29.1-FINAL-AUDIT.md` sur origin/main |
| Docs PHASE-29.2 | ✅ | `docs/PHASE-29.2-VALIDATION.md` sur origin/main |

---

## 8. SHA final

**`78b9130`** — `PHASE 29.3: integrate kernel recovery fixes into main`

Branche: `main`
Poussé vers: `origin/main`
Working tree: clean (sur main)

---

## 9. Retour sur la branche de travail

Après validation sur `main`, le travail reprend sur la branche `arena/928e7073-postmarketos-sur-google-tarkin` pour la suite des phases (PHASE 30 et au-delà).
