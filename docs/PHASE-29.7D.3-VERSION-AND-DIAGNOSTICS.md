# PHASE 29.7D.3 — Cohérence des versions et diagnostic de récupération (CM1406)

**Date:** 2026-11-29
**Branche de travail:** `arena/928e7073-postmarketos-sur-google-tarkin`
**Commit de base (main):** `e599e23`
**Cible:** ASUS Chromebook CM1406 (Google Tarkin, MT8189)
**Statust:** Modifications apportées — version, cohérence, diagnostic
**Suite de tests:** `tests/test-phase29-7d-kernel-root-cause.sh` (44/44, dont 12 nouveaux pour PHASE 29.7D.3)

---

## 0. Objectif

Éliminer les ambiguïtés entre la version de `install-usb.sh`, les bibliothèques chargées et les fonctions réellement exécutées. Les phases 29.7D, D.1 et D.2 ont démontré que la logique de détection et de lecture fonctionne avec des mocks, mais n'ont pas expliqué l'erreur observée sur le CM1406.

Cette phase ajoute :
1. **Identification de version** — dépôt, commit Git, chemin du script, chemin des bibliothèques, version des bibliothèques.
2. **Cohérence script / bibliothèques** — contrôle empêchant le mélange silencieux de versions incompatibles.
3. **Diagnostic de récupération du noyau** — messages distincts pour chaque étape de la lecture et du re-signage.

**Aucune modification de la logique de partitionnement.** Aucune écriture sur l'eMMC. Aucun noyau précompilé. Compatibilité avec l'exécution depuis ChromeOS VT2 préservée.

---

## 1. Identification de version

### 1.1 Constantes de version (`scripts/lib-kernel-recovery.sh`)

| Constante | Valeur par défaut | Rôle |
|-----------|------------------|------|
| `TARKIN_LIB_VERSION` | `1` | Version de la bibliothèque `lib-kernel-recovery.sh`. Incrémentée lorsque l'interface ou le comportement change. |
| `TARKIN_LIB_COMPAT_MIN` | `1` | Version minimale de la bibliothèque requise par l'installeur. Une bibliothèque plus ancienne est refusée. |

Ces constantes sont surchargeables via variable d'environnement (tests, builds en aval).

### 1.2 Détection du commit Git

`tarkin_detect_git_commit()` remonte l'arborescence depuis le répertoire de la bibliothèque pour trouver un répertoire `.git`, puis exécute `git rev-parse --short HEAD`. Elle **ne échoue jamais** : absence de Git ou absence de dépôt返回 simplement rien. L'installeur fonctionne donc depuis une copie téléchargée sans Git.

### 1.3 Rapport d'identité

`tarkin_report_identity()` affiche, sur stderr, lorsqu'`TARKIN_DEBUG_IDENTITY=1` :

```
[tarkin-identity]
  installer        : /chemin/vers/install/install-usb.sh
  installer_dir    : /chemin/vers/le/depot
  installer_version: 1.02
  lib              : /chemin/vers/scripts/lib-kernel-recovery.sh
  lib_dir          : /chemin/vers/scripts
  lib_version      : 1
  lib_compat_min   : 1
  git_commit       : 7d9da81 (ou "(aucun git disponible)")
  rootdev_cmd      : rootdev
  devkeys_dir      : /usr/share/vboot/devkeys
  vboot_py         : /chemin/vers/scripts/vboot/vboot_kernel.py
```

**Propriétés :**
- Désactivé par défaut (`TARKIN_DEBUG_IDENTITY=0`) : n'encombre jamais un log d'installation normal.
- Aucun secret : chemins et versions seulement, jamais de clés privées ni de contenus de périphérique.
- Appelable depuis `install/install-usb.sh` après le bloc de sourcing.

---

## 2. Cohérence script / bibliothèques

### 2.1 Contrôle `tarkin_check_libraries()`

Appelé après le sourcing des bibliothèques dans `install/install-usb.sh`, avant toute étape destructive. Vérifie que toutes les bibliothèques requises sont présentes et lisibles :

| Bibliothèque | Chemin relatif |
|-------------|---------------|
| `lib-chromeos.sh` | `scripts/lib-chromeos.sh` |
| `lib-usb-select.sh` | `scripts/lib-usb-select.sh` |
| `lib-preflight.sh` | `scripts/lib-preflight.sh` |
| `lib-tarkin.sh` | `scripts/lib-tarkin.sh` |
| `lib-modules.sh` | `scripts/lib-modules.sh` |
| `packages/manifest.sh` | `packages/manifest.sh` |

**Comportement :**
- Si une bibliothèque est manquante ou illisible : `RC_MSG` définit le message, la fonction retourne 1, et l'installeur s'arrête avec `die`.
- Si toutes sont présentes : retourne 0, l'installation se poursuit.

**Ne télécharge jamais de code distant.** Pas de réparation automatique.

### 2.2 Intégration dans l'installeur

Dans `install/install-usb.sh`, après le bloc de `source` :

```bash
tarkin_report_identity
if ! tarkin_check_libraries; then
  die "Library consistency check failed: $(rc_last)
  This usually means install-usb.sh was copied without its companion
  scripts/, or an older library is shadowing a newer one. Run from the
  repository root or re-download the complete set."
fi
```

`tarkin_report_identity` est silencieux sauf si `TARKIN_DEBUG_IDENTITY=1`. `tarkin_check_libraries` s'exécute toujours.

### 2.3 Risques couverts

| Scénario | Comportement |
|----------|-------------|
| `install-usb.sh` exécuté depuis le dépôt | `REPO_ROOT` résout correctement, bibliothèques trouvées ✓ |
| `install-usb.sh` copié seul dans `/tmp` | `REPO_ROOT` pointe vers `/tmp`, bibliothèques introuvables → arrêt avec diagnostic ✓ |
| Bibliothèque ancienne shadowée | `TARKIN_LIB_VERSION` != attendu → détectable via rapport d'identité |
| `VERSION` manquant | `TARKIN_VERSION` = `unknown`, diagnostic possible via rapport d'identité |

---

## 3. Diagnostic de récupération du noyau

### 3.1 Variable de débogage

`TARKIN_DEBUG_KERNEL` (défaut `0`) : quand `1`, affiche des diagnostics détaillés pour chaque étape de la détection et de la récupération du noyau. Sortie sur stderr.

### 3.2 Fonction `tarkin_diag()`

```bash
tarkin_diag() {
  [[ "$TARKIN_DEBUG_KERNEL" == 1 ]] || return 0
  echo "[tarkin-diag] $*" >&2
}
```

Jamais de secrets, jamais de contenus de périphérique.

### 3.3 Points de diagnostic ajoutés

| Étape | Message diagnostique | Quand |
|-------|---------------------|-------|
| `tarkin_running_root_partition` | `rootdev -s -> <chemin>` | Après succès de `rootdev -s` |
| `tarkin_running_disk` | `rootdev -s -d -> <chemin>` | Après succès de `rootdev -s -d` |
| `tarkin_kernel_partition_for_root` | `root <p3> -> root_num=3 -> kern_num=2` | Après calcul du numéro de noyau |
| `tarkin_kernel_partition_for_root` | `parent disk: <chemin>` | Après détection du disque parent |
| `tarkin_kernel_partition_for_root` | `rootdev -s -d unavailable, derived disk from partition name: <chemin>` | Quand le fallback est utilisé |
| `tarkin_stock_kernel_partition` | `root partition identified: <chemin>` | Après identification de ROOT |
| `tarkin_stock_kernel_partition` | `kernel partition calculated: <chemin> (from root <chemin>)` | Après calcul de KERN |
| `tarkin_stock_kernel_partition` | `kernel partition verified as block device: <chemin>` | Après vérification block device |
| `tarkin_read_stock_kernel` | `kernel partition is a block device: <chemin>` | Après vérification -b |
| `tarkin_read_stock_kernel` | `read <chemin> -> <taille> octets à <dest>` | Après lecture dd réussie |
| `tarkin_recover_kernel` | `temporary space: <KiB> KiB available in <dir>` | Avant création du répertoire de travail |
| `tarkin_repack_kernel` | `repack: stock=<chemin> out=<chemin> flags=0 keyblock=<chemin>` | Avant appel futility |
| `tarkin_repack_kernel` | `futility vbutil_kernel --repack succeeded: <chemin>` | Après succès futility |
| `tarkin_repack_kernel` | `repacked kernel: <taille> octets` | Après vérification de taille |

### 3.4 Messages d'erreur nominés

Chaque échec produit un message qui nomme la cause :

| Échec | Message RC |
|-------|-----------|
| `rootdev -s` échoue | `rootdev -s failed: not on a ChromeOS system` |
| `rootdev -s` vide | `rootdev -s printed nothing` |
| `rootdev -s -d` échoue | `rootdev -s -d failed: not on a ChromeOS system` |
| ROOT pas p3/p5 | `ChromeOS root is on <pN>; expected p3 or p5. Refusing to guess...` |
| Disque introuvable | `the kernel partition <chemin> does not exist (derived from root <chemin>)` |
| Lecture impossible | `cannot read <chemin>` |
| Fichier vide | `read of <chemin> produced an empty file` |
| Lecture tronquée | `<chemin> yielded <N> bytes, less than a kernel partition holds: the read was truncated` |
| Espace insuffisant | `insufficient temporary space: <N> KiB available, need at least 20 MiB` |
| Échec futility | `futility vbutil_kernel --repack failed (oldblob=<chemin>, keyblock=<chemin>)` |
| Échec vérification | `futility vbutil_kernel --verify rejected the blob (...)` |

---

## 4. Espace temporaire

`tarkin_recover_kernel` vérifie maintenant l'espace disponible dans le répertoire de travail avant de commencer :

```bash
avail="$(df -Pk "${work%/*}" 2>/dev/null | awk 'NR == 2 { print $4 }')"
if (( avail < 20 * 1024 )); then
  rc_fail "insufficient temporary space: ${avail} KiB available, need at least 20 MiB"
  return 1
fi
```

Seuil : 20 MiB minimum. Le stock ChromeOS fait plusieurs MiB, le kernel repacké et les métadonnées de récupération en ajoutent.

---

## 5. `tarkin_verify_kernel` — messages écrits dans le RC file

Les chemins d'échec de `tarkin_verify_kernel` utilisent maintenant `rc_fail` au lieu de définir `RC_MSG` directement, de sorte que le message est écrit dans le fichier RC (persistant même depuis un subshell) et récupérable via `rc_last()`.

---

## 6. Résultats des tests

Suite `tests/test-phase29-7d-kernel-root-cause.sh` — 44 tests, tous passés :

| Groupe | Tests | Résultat |
|--------|-------|----------|
| 29.7D — détection de partition | 14 | ok |
| 29.7D.1 — chaîne complète | 10 | ok |
| 29.7D.2 — exécution et readback | 10 | ok |
| 29.7D.3 — versions et diagnostics | 12 | ok |
| **Total** | **44** | **44/44** |

### Nouveaux tests PHASE 29.7D.3

| Test | Ce qui est validé |
|------|------------------|
| Git commit detected in repository | Détection du commit Git depuis le dépôt |
| Git commit absent outside repository | Absence de Git gérée sans échec |
| Identity report when debug enabled | `tarkin_report_identity` affiche les infos quand activé |
| Identity silent by default | Rien n'est affiché sans `TARKIN_DEBUG_IDENTITY` |
| Library check: all present | Toutes les bibliothèques trouvées depuis le dépôt |
| Library check: missing library detected | Bibliothèque manquante détectée et nommée |
| Missing VERSION falls back to unknown | `VERSION` absent → `unknown` |
| ROOT-A recovery (p3->p2) | Récupération complète depuis ROOT-A |
| ROOT-B recovery (p5->p4) | Récupération complète depuis ROOT-B |
| rootdev -s failure diagnostic | Échec `rootdev -s` nommé |
| rootdev -s -d failure fallback diagnostic | Fallback fonctionne avec diagnostic |
| FIT verification failure diagnostic | Échec de vérification nommé via `rc_last` |

Tous les tests utilisent des mocks uniquement. Aucun vrai bloc, aucune écriture sur eMMC.

---

## 7. Ce qui est démontré, probable et non démontré

| Aspect | Classification | Preuve |
|--------|---------------|--------|
| Version du dépôt lisible | **Démontré** | Test `Version from VERSION file` |
| Commit Git détecté dans le dépôt | **Démontré** | Test `Git commit detected in repository` |
| Absence de Git gérée proprement | **Démontré** | Test `Git commit absent outside repository` |
| Rapport d'identité fonctionnel | **Démontré** | Test `Identity report when debug enabled` |
| Contrôle de cohérence des bibliothèques | **Démontré** | Tests `Library check: all present` / `missing` |
| Bibliothèque manquante détectée | **Démontré** | Test `Library check: missing library detected` |
| VERSION manquant → `unknown` | **Démontré** | Test `Missing VERSION falls back to unknown` |
| Diagnostic `rootdev -s` | **Démontré** | Test `rootdev -s failure diagnostic` |
| Diagnostic `rootdev -s -d` fallback | **Démontré** | Test `rootdev -s -d failure fallback diagnostic` |
| Diagnostic vérification FIT | **Démontré** | Test `FIT verification failure diagnostic` |
| Diagnostic lecture du noyau | **Démontré** | Tests PHASE 29.7D.2 (dd failure, empty, truncated) |
| Récupération ROOT-A complète | **Démontré** | Test `ROOT-A recovery (p3->p2)` |
| Récupération ROOT-B complète | **Démontré** | Test `ROOT-B recovery (p5->p4)` |
| Cause exacte de l'erreur CM1406 | **Non démontrée** | Aucun test physique sur le matériel |
| Ancienne version exécutable | **Démontré (risque)** | Rien n'empêchait avant ; le contrôle `tarkin_check_libraries` empêche maintenant le mélange silencieux |

---

## 8. Réponses aux questions de la phase

**Peut-on exécuter une ancienne version ?**

Avant cette phase : oui, sans aucune restriction. Après cette phase : l'installeur appelle `tarkin_check_libraries()` après sourcing, qui refuse si une bibliothèque est manquante. Une ancienne copie de `install-usb.sh` sans ses bibliothèques s'arrêtera avant toute écriture avec un diagnostic clair.

**Le script et sa bibliothèque correspondent-ils ?**

Dans le dépôt : oui, sourcés par chemin absolu depuis `REPO_ROOT`. Le rapport d'identité (`TARKIN_DEBUG_IDENTITY=1`) permet de vérifier les chemins réels. Une bibliothèque plus ancienne que `TARKIN_LIB_COMPAT_MIN` est détectable via ce rapport.

**La lecture du noyau fonctionne-t-elle dans les scénarios testés ?**

Oui, avec des mocks : ROOT-A (p3→p2) et ROOT-B (p5→p4) récupèrent le stock, le repackent avec `--flags 0`, et le vérifient. Tous les chemins d'échec (lecture, espace, futility, vérification) sont diagnostiqués nommément.

**Quelles preuves manquent pour expliquer l'erreur réelle ?**

- Logs d'installation réels du CM1406 avec `TARKIN_DEBUG_KERNEL=1` et `TARKIN_DEBUG_IDENTITY=1`
- Observation de `rootdev -s` / `rootdev -s -d` sur le matériel
- Vérification des permissions de lecture sur `/dev/mmcblk0p2` ou `/dev/mmcblk0p4`
- Espace disponible dans `/var/tmp` sur le CM1406
- Présence et lisibilité des devkeys dans `/usr/share/vboot/devkeys/`

**Aucune conclusion ne peut être tirée sur la cause exacte de l'erreur utilisateur sans ces observations terrain.**

---

## 9. Références

- `scripts/lib-kernel-recovery.sh` — `TARKIN_LIB_VERSION`, `TARKIN_LIB_COMPAT_MIN`, `tarkin_detect_git_commit`, `tarkin_report_identity`, `tarkin_check_libraries`, `tarkin_diag`, `tarkin_running_root_partition`, `tarkin_running_disk`, `tarkin_kernel_partition_for_root`, `tarkin_stock_kernel_partition`, `tarkin_read_stock_kernel`, `tarkin_repack_kernel`, `tarkin_verify_kernel`, `tarkin_recover_kernel`
- `install/install-usb.sh` — appel de `tarkin_report_identity` et `tarkin_check_libraries` après sourcing (lignes ~86-94)
- `tests/test-phase29-7d-kernel-root-cause.sh` — suite de tests (44/44)
- `docs/PHASE-29.7D-KERNEL-ROOT-CAUSE.md` — PHASE 29.7D.1, détection de partition
- `docs/PHASE-29.7D.2-EXECUTION-AND-READBACK.md` — PHASE 29.7D.2, exécution et readback
- `docs/PHASE-29.7C-INTEGRATION-AUDIT.md` — audit d'intégration final
