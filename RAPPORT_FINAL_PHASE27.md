# Rapport final — Phase 27 : Desktop Environment Integration

Branche : `arena/928e7073-postmarketos-sur-google-tarkin`
Commit final : `d1b385a` (poussé sur la branche canonique)
Date : 2026-12-05

---

## 1. Diagnostic ShellCheck exact

**Fichier** : `tests/test-phase27.sh`, ligne 351
**Directive invalide** : `# shellcheck disabled: we source it to check variables.`
**Erreurs levées** :
- **SC1072 (error)** : Expected '=' after directive key — ShellCheck attend `disable=SC####`, pas `disabled: ...`
- **SC1073 (error)** : Couldn't parse this shellcheck directive — la directive n'est pas reconnu

ShellCheck essaie d'interpréter `# shellcheck disabled: ...` comme une directive, mais `disabled` n'est pas une clé valide. Les clés valides sont `disable`, `enable`, `source`. Comme `SC1091` est déjà exclue globalement via `-e SC1091`, aucune directive n'était nécessaire ici.

Ce diagnostic a été récupéré en instrumentant temporairement le workflow GitHub Actions pour émettre chaque ligne de sortie ShellCheck comme annotation `::error::` (accessible via l'API check-runs, puisque l'artefact et les logs redirigent vers Azure Blob Storage, bloqué depuis le sandbox).

---

## 2. Fichiers et lignes corrigés

**`tests/test-phase27.sh`, ligne 351** :
- Avant : `# shellcheck disabled: we source it to check variables.`
- Après : `# we source manifest.sh to check variables (SC1091 is excluded globally).`

---

## 3. Changements apportés

### a) `tests/test-phase27.sh`
- Remplacement de la directive ShellCheck invalide `# shellcheck disabled: ...` par un commentaire ordinaire.
- (Corrections antérieures conservées : retrait de `declare -A` + `${!var}`, retrait de la variable inutilisée `comp`, séparation des déclarations/assignations de locaux, ajout des directives `# shellcheck source=scripts/lib-desktop.sh` adjacentes aux `. "$LIBDESKTOP"`, réparation de `is_tarkin()` dans les deux doctors — `return 0` n'était plus dans un sous-shell de pipe.)

### b) `.github/workflows/build.yml`
- Suppression de l'instrumentation temporaire de l'étape shellcheck (capture de `shellcheck-report.txt` / `shellcheck-exit-code.txt`, upload d'artefact `if: always()`, émission d'annotations `::error::`).
- L'étape shellcheck est revenue à sa forme originale exacte :
  ```
  shellcheck -S error -e SC1091,SC2034 $(find scripts install tests -name '*.sh')
  shellcheck -s sh -S error -e SC1091,SC2034 $(find rootfs -type f -exec ... openrc-run ...)
  shellcheck -S error -e SC1091,SC2034 $(find rootfs -type f -exec ... #!/bin/(ba)?sh ...)
  ```
- Aucune règle ShellCheck n'a été désactivée. Aucune règle n'a été ajoutée.

---

## 4. Résultats des tests (validation locale)

| Suite | Résultat |
|-------|----------|
| `tests/test-phase27.sh` | 21 passed, 0 failed, 0 skipped |
| `tests/test-structure.sh` | 30 passed, 0 failed, 0 skipped |
| `tests/check-packages.sh --offline` | exit 0 |
| `bash -n` / `sh -n` sur tous les fichiers | OK |

---

## 5. Commit final

- **Commit** : `d1b385a` — "phase27: fix invalid ShellCheck directive in test-phase27.sh"
- **Branche** : `arena/928e7073-postmarketos-sur-google-tarkin`
- **Fichiers modifiés** : 2 (build.yml : −53/+9, test-phase27.sh : −1/+1)

---

## 6. Trois résultats CI (run 47561294551)

| Job | Statut |
|-----|--------|
| `offline tests and static checks` | **success** |
| `rootfs (Alpine aarch64)` | **success** |
| `FIT and USB image` | **success** |

Les 3 jobs du workflow `build` sont verts. Aucune régression.

---

## 7. Statut de la Phase 27

**Terminée.** ShellCheck est débloqué, la CI est verte sur les 3 jobs, tous les tests Phase 27 passent (21/21), aucune règle ShellCheck n'a été désactivée, le comportement fonctionnel des deux doctors est conservé, l'instrumentation temporaire a été retirée. Aucune Phase 28 n'a été commencée.

---

## Contexte : ce qui a été fait durant cette session

- **Cause originelle de l'échec CI (run 47551371068)** : `test-structure.sh` échouait car `docs/DESKTOPS.md` référence `tests/test-phase27.sh` qui avait été supprimé pendant le diagnostic. Corrigé en restaurant `tests/test-phase27.sh` et les deux doctors (commits `c3e1889`, `78d2ea1`).
- **Blocage ShellCheck** : à partir du commit `c3e1889`, l'étape shellcheck échouait. Après 5 tentatives spéculatives (refactor de test-phase27.sh, retrait de `comp`, réparation de `is_tarkin()`, directives `source=`, boucle d'annotations), le diagnostic exact a été récupéré via l'instrumentation du workflow : SC1072/SC1073 sur une directive invalide dans `tests/test-phase27.sh` ligne 351.
- **Correction définitive** : remplacement de la directive invalide par un commentaire ordinaire (commit `d1b385a`), CI verte sur les 3 jobs.
