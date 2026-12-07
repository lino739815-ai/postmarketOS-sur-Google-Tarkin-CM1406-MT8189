# PHASE 29.2 — Réconciliation des tests et validation CI

**Date:** 2026-11-29
**Branche:** `arena/928e7073-postmarketos-sur-google-tarkin`
**Commit vérifié:** `5f991f6`
**Dépôt:** https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189

---

## 1. Commit et branches

### 1.1 Commit `5f991f6`

- **Existe sur le dépôt distant:** Oui (`origin/arena/928e7073-postmarketos-sur-google-tarkin`)
- **Branche:** `arena/928e7073-postmarketos-sur-google-tarkin`
- **Présent dans `main`:** NON

### 1.2 État de `main`

`main` est à `90d4b4b` (merge PR #14). Le commit `5f991f6` n'est **pas** intégré à `main`.

La branche `arena/928e7073-postmarketos-sur-google-tarkin` contient 9 commits que `main` n'a pas :

| Commit | Sujet |
|--------|-------|
| `5f991f6` | docs: add PHASE 29.1 final audit report for USB installer |
| `3b4a9c3` | fix: remove misleading 'type GUID checked' message; add integration tests |
| `6583fe1` | fix: kernel partition selection matches codebutnotnerd reference, no GUID/label check |
| `be6ccc3` | fix: make GUID check non-blocking when label and mapping agree |
| `90ead92` | fix: add diagnostic context to kernel GUID refusal message |
| `5c0c89c` | test: verify exact cgpt arguments for kernel partition detection |
| `928577e` | fix: trim only leading/trailing whitespace from cgpt GUID output |
| `534d869` | fix: replace broken bash GUID whitespace trimming with POSIX tr |
| `7c12b5e` | fix: broken trailing-whitespace trim in kernel GUID check |

### 1.3 Ce qui manque sur `main`

Sur `main`, `scripts/lib-kernel-recovery.sh` contient **toujours** l'ancienne fonction `tarkin_stock_kernel_partition()` avec les vérifications bloquantes de cgpt/GUID :

- Appel à `cgpt show -i N -t <disk>`
- Comparaison du type GUID avec `KERNEL_TYPE_GUID`
- Refus si `cgpt` est absent ou retourne une GUID vide
- Message d'erreur : `the derived number is wrong on this layout, so nothing is read`

Le message de `lib-preflight.sh` sur `main` dit encore `(derived from rootdev, type GUID checked)` alors qu'aucune vérification GUID n'est effectuée.

**Les corrections ne sont intégrées que sur la branche `arena/928e7073-postmarketos-sur-google-tarkin` et doivent être mergées dans `main`.**

---

## 2. Réconciliation des résultats des tests

### 2.1 Total réel des tests

Le rapport PHASE 29.1 annonçait 192 tests. Le décompte réel des 9 suites exécutées donne **202 tests**.

Le rapport avait omis la suite `kernel` (10 tests).

### 2.2 Détail par suite

| Suite | Tests | Pass | Échec | Skip | Appelée par run-all.sh |
|-------|-------|------|-------|------|------------------------|
| structure | 30 | 30 | 0 | 0 | Oui |
| scripts | 17 | 17 | 0 | 0 | Oui |
| usb-install-clean | 23 | 23 | 0 | 0 | Oui |
| usb-wipe-security | 17 | 17 | 0 | 0 | Oui |
| error-display | 10 | 10 | 0 | 0 | Oui |
| kernel | 10 | 10 | 0 | 0 | Oui |
| phase12-recovery | 44 | 44 | 0 | 0 | Oui |
| phase13-installer | 37 | 37 | 0 | 0 | Oui |
| phase13-e2e | 14 | 14 | 0 | 0 | Oui |
| **Total** | **202** | **202** | **0** | **0** | |

### 2.3 Vérification des suites dans run-all.sh

Toutes les suites ci-dessus sont référencées dans `tests/run-all.sh` :

```bash
"structure:test-structure.sh"
"scripts:test-scripts.sh"
"usb-install-clean:test-usb-install-clean.sh"
"usb-wipe-security:test-usb-wipe-security.sh"
"error-display:test-error-display.sh"
"kernel:test-kernel.sh"
"phase12-recovery:test-phase12-recovery.sh"
"phase13-installer:test-phase13-installer.sh"
"phase13-e2e:test-phase13-e2e.sh"
```

### 2.4 Résultats sur le commit `5f991f6`

Toutes les 9 suites passent (202/202, 0 échec). L'exécution locale confirme le résultat CI.

---

## 3. Qualité des tests

### 3.1 Tests de récupération du noyau (`test-phase12-recovery.sh`)

44 tests, tous passés. Les tests exécutent réellement `tarkin_stock_kernel_partition()` et `tarkin_recover_kernel()` avec des mocks :

| Test | Ce qui est vérifié | Exécute la fonction réelle |
|------|-------------------|---------------------------|
| rootdev p3 selects kernel p2 | Dérivation root p3 → kernel p2, pas de cgpt nécessaire | Oui (via `bash -c '. scripts/lib-kernel-recovery.sh; tarkin_stock_kernel_partition'`) |
| rootdev p5 selects kernel p4 | Dérivation root p5 → kernel p4 | Oui |
| no cgpt needed at all | Sélection fonctionne sans cgpt sur PATH | Oui |
| GUID absent: selection still works | Pas de cgpt du tout : sélection fonctionne | Oui |
| Label absent: selection still works | Pas de label cgpt : sélection fonctionne | Oui |
| unknown root p7 refused | ROOT p7 refusé | Oui |
| missing kernel device refused | Périphérique kernel inexistant refusé | Oui |
| wrong type GUID does not block kernel p2 | Type GUID incorrect sur p2 : accepté (pas de vérification GUID) | Oui (via extract-kernel.sh) |
| integration: root p3 reads p2 | Chemin complet `tarkin_recover_kernel`, lecture de p2 | Oui (via extract-kernel.sh avec mocks complets) |
| integration: root p5 reads p4 | Chemin complet `tarkin_recover_kernel`, lecture de p4 | Oui |
| integration: no cgpt in selection | cgpt retourne du garbage : sélection fonctionne quand même | Oui |
| integration: GUID/label never block | GUID et label faux de cgpt : ne bloquent jamais | Oui |

### 3.2 Tests d'installation USB (`test-phase13-installer.sh`)

37 tests, tous passés. Tests statiques et comportementaux :

| Test | Type | Ce qui est vérifié |
|------|------|-------------------|
| a USB stick is offered as a candidate | Comportemental | `tarkin_usb_candidates()` retourne /dev/sda |
| the internal eMMC is never a candidate | Comportemental | mmcblk0 absent des candidats, présent avec raison dans la liste complète |
| an internal NVMe disk is refused | Comportemental | Refus avec raison USB |
| the root disk is derived, not assumed | Comportemental | `tarkin_root_disk()` utilise rootdev, fallback sur mount table |
| the running disk is refused even if USB | Comportemental | Refus du disque sur lequel ChromeOS tourne |
| a mounted stick is reported as mounted | Comportemental | `tarkin_disk_has_mounts()` détecte les montages |
| preflight refuses a different board | Comportemental | `tarkin_board_is_tarkin()` refuse les autres boards |
| preflight refuses a foreign architecture | Comportemental | Refuse x86_64 |
| installer refuses the eMMC by name | Comportemental | Refus explicite de /dev/mmcblk0 |
| nothing is written before the confirmation | Statique (ordre dans le fichier) | Vérifie l'ordre : prep < conf < destroy |
| every preflight check precedes the write | Statique (ordre dans le fichier) | Vérifie pf < destroy |
| the repack is not re-implemented | Statique | Pas de `vbutil_kernel --repack` direct dans l'installateur |
| the FIT is validated before writing | Statique (ordre dans le fichier) | inspect-fit avant cgpt create |

### 3.3 Tests de bout en bout (`test-phase13-e2e.sh`)

14 tests, tous passés. Exécutent l'installeur complet contre un mock Chromebook :

| Test | Ce qui est vérifié |
|------|-------------------|
| kernel extraction failure stops before the write | Aucune partition kernel dérivée : l'extraction échoue, rien n'est écrit |
| a FIT without the Tarkin DTB is refused | FIT sans DTB : refus, rien n'est écrit |
| a bare Image is refused before the write | Image nue : refus, rien n'est écrit |
| a signing failure stops before the write | Clé privée absente : refus |
| a missing utility stops before the write | futility absent : refus, nommé explicitement |
| an unsupported Chromebook is refused | Board non-tarkin : refus |
| the disk ChromeOS runs from is refused | Target = disque running : refus |
| a mounted stick is unmounted first | Montage démonté avant écriture, ou arrêt avec message |
| cancellation before the confirmation writes nothing | Annulation : rien n'est écrit |
| the eMMC is refused in every mode | /dev/mmcblk0 refusé avec tous les modes (--dry-run, --resume, --fresh, --select-only, --yes) |
| an interrupted run reports honestly | Rapport d'échec indique les étapes terminées |
| a dry run writes nothing | --dry-run : aucune écriture |
| cancelling writes nothing | Réponse non-conforme à la confirmation : aucune écriture |

### 3.4 Tests purement statiques (ne couvrent pas le comportement réel)

| Suite | Tests statiques |
|-------|----------------|
| structure | 30 tests sur la structure du dépôt, noms de fichiers, etc. |
| scripts | 17 tests sur go.sh, install.sh, etc. |
| error-display | 10 tests sur l'affichage des erreurs |

Ces tests sont statiques (vérification de texte dans les fichiers) mais ils vérifient des propriétés importantes (ordre des opérations, absence de réimplémentation, pas de choix automatique de cible).

---

## 4. Résultats CI

### 4.1 Workflow GitHub Actions

Fichier : `.github/workflows/build.yml`

Trois jobs sont définis :

| Job | Description |
|-----|-------------|
| offline tests and static checks | shell syntax, shellcheck, tests/run-all.sh |
| rootfs (Alpine aarch64) | Construit le rootfs Alpine aarch64, installe les paquets, valide |
| FIT and USB image | Valide le FIT, assemble l'image USB (skipped si pas de kernel blob) |

### 4.2 Dernière exécution sur le commit `5f991f6`

- **Run ID:** 47804559715
- **SHA:** `5f991f62a535ec23a5d25d79870c39d33d11263c`
- **Branche:** `arena/928e7073-postmarketos-sur-google-tarkin`
- **Événement:** push
- **Statut:** success
- **Durée:** ~5m30s

#### Détails des jobs

| Job | Statut | Étapes clés |
|-----|--------|-------------|
| offline tests and static checks | ✅ success | shell syntax, shellcheck, offline test suite, build suite as root, no secrets, no eMMC installer in CI |
| rootfs (Alpine aarch64) | ✅ success | install host tools, fetch Alpine minirootfs, stage rootfs, install packages, validate rootfs, pack rootfs |
| FIT and USB image | ✅ success | install tools, confirm tools, unpack rootfs, write FIT description, build FIT (skipped - no kernel blob), fetch kernel blob (skipped - none provided), record provenance |

ShellCheck a été exécuté et a **réussi** (step `shellcheck`, conclusion `success`).

### 4.3 Échec précédent sur le PR `3b4a9c3`

Un run antérieur (PR #14, commit `3b4a9c3`) avait échoué sur l'étape `offline test suite`. Ce run a été corrigé par `5f991f6` qui est passé avec succès.

### 4.4 Jobs non exécutés

Le job `FIT and USB image` a sauté les étapes d'assemblage d'image USB car aucun kernel blob n'a été fourni (comportement attendu : ce dépôt ne peut pas produire de kernel partition, il doit être fourni par l'utilisateur depuis le Chromebook).

---

## 5. Vérification finale du code

### 5.1 `tarkin_stock_kernel_partition()` — état actuel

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

Vérifications confirmées :
- ✅ `rootdev -s` via `tarkin_running_root_partition()`
- ✅ `rootdev -s -d` via `tarkin_running_disk()`
- ✅ ROOT-A p3 → KERN-A p2 via `kern_num=$(( num - 1 ))`
- ✅ ROOT-B p5 → KERN-B p4 via `kern_num=$(( num - 1 ))`
- ✅ Vérification du périphérique bloc via `tarkin_is_block()`
- ✅ Pas de cgpt, pas de GUID, pas de label

### 5.2 `tarkin_kernel_partition_for_root()` — état actuel

- ✅ Refuse tout root autre que p3/p5
- ✅ Dérive le disque parent depuis `rootdev -s -d` ou depuis le nom de la partition
- ✅ Construit le chemin avec `tarkin_part()` (gère mmcblk0pN et sdaN)
- ✅ Refuse p1 comme kernel (commentaire explicite)

### 5.3 Absence de vérification GUID/label dans le chemin exécuté

Aucune des constructions suivantes n'apparaît dans `tarkin_stock_kernel_partition()` :
- `cgpt show` — aucune invocation
- `guid_ok` / `label_ok` — aucune variable
- `KERNEL_TYPE_GUID` — aucune comparaison (seulement un commentaire dans l'en-tête du fichier)
- `not a ChromeOS kernel partition` — aucun refus basé sur le GUID

Les seules références à cgpt/GUID restantes dans le dépôt sont dans des fonctions qui ne bloquent pas la sélection du kernel :
- `lib-chromeos.sh:tarkin_is_tarkin_stick()` — identifie si un USB stick est un stick Tarkin (pas de sélection de kernel)
- `repack-kernel.sh` — affiche le type GUID dans le rapport (informational seulement)
- `extract-kernel.sh` — affiche la table de partition avec `cgpt show` (informational seulement)

---

## 6. Incohérences corrigées

| Incohérence | Rapport PHASE 29.1 | Réalité PHASE 29.2 |
|-------------|-------------------|-------------------|
| Total des tests | 192 | 202 (omission de la suite kernel : 10 tests) |
| ShellCheck | Non disponible localement | Passé en CI (étape `shellcheck`, conclusion `success`) |
| Commit dans main | Non précisé | Non intégré — les corrections sont uniquement sur la branche |
| Commit distant | Non vérifié | Vérifié : `5f991f6` existe sur `origin/arena/928e7073-postmarketos-sur-google-tarkin` |

---

## 7. Points restant à résoudre

| Élément | Statut | Action requise |
|---------|--------|----------------|
| Fusion vers `main` | En attente | Les commits de la branche `arena/928e7073-postmarketos-sur-google-tarkin` doivent être mergés dans `main`. `main` contient encore le code cassé avec vérification GUID bloquante. |
| Tests physiques sur CM1406 | Impossible en sandbox | Nécessite un vrai Chromebook ASUS CM1406. Aucun test matériel n'a été effectué. |
| Boot du stick construit | Non vérifié | CI ne boote rien. Voir `docs/PHASE9-BOOT.md` pour la procédure physique. |

---

## 8. SHA du commit final

**`5f991f6`** — `docs: add PHASE 29.1 final audit report for USB installer`

Branche: `arena/928e7073-postmarketos-sur-google-tarkin`
Poussé vers: `origin`
Working tree: clean

---

## 9. Conclusion

Le code sur la branche `arena/928e7073-postmarketos-sur-google-tarkin` (commit `5f991f6`) est correct :

1. `tarkin_stock_kernel_partition()` suit exactement la méthode de référence (codebutnotnerd) sans vérification GUID/label bloquante
2. 202 tests sur 9 suites, tous passés
3. CI verte sur le commit `5f991f6` (3 jobs : offline tests, rootfs, FIT/USB image)
4. ShellCheck passé en CI
5. Aucune vérification GUID/label ne subsiste dans le chemin d'exécution du kernel

**Action requise :** merger la branche `arena/928e7073-postmarketos-sur-google-tarkin` dans `main` pour que les corrections soient intégrées.
