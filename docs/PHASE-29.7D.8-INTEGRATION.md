# PHASE 29.7D.8 — Intégration Propre dans Main

## État final

| Champ | Valeur |
|-------|--------|
| SHA de départ de main | `e599e23746355b4d156ca05574796309672434d2` |
| SHA fonctionnel source | `9be6470947c3f8186d5f64e0fb2a50d4973d6703` (branche arena) |
| SHA du commit d'intégration | `0187bd4099e5867912974da2fccc6144e5764ae1` |
| Branche d'intégration | `integrate/phase29-7d5-library-compatibility` |
| Branche cible | `main` (`e599e23`) |
| Pull Request | #17 — https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/pull/17 |
| État de la PR | OPEN (mergeable) |
| CI PR | IN_PROGRESS (run 48109433740, démarrée à 16:43 UTC) |

## Fichiers intégrés (17)

### Modifiés (12)
| Fichier | Changement |
|---------|------------|
| `scripts/lib-kernel-recovery.sh` | +94/−1 : versions, `lib_versions`, `tarkin_check_libraries()`, `tarkin_detect_git_commit()`, `tarkin_report_identity()`, fix `rc_fail` dans `tarkin_verify_kernel()` |
| `scripts/lib-chromeos.sh` | +1 : `LIB_CHROMEOS_VERSION="1"` |
| `scripts/lib-desktop.sh` | +1 : `LIB_DESKTOP_VERSION="1"` |
| `scripts/lib-usb-select.sh` | +1 : `LIB_USB_SELECT_VERSION="1"` |
| `scripts/lib-preflight.sh` | +1 : `LIB_PREFLIGHT_VERSION="1"` |
| `scripts/lib-tarkin.sh` | +1 : `LIB_TARKIN_VERSION="1"` |
| `scripts/lib-modules.sh` | +1 : `LIB_MODULES_VERSION="1"` |
| `packages/manifest.sh` | +1 : `LIB_MANIFEST_VERSION="1"` |
| `install/install-usb.sh` | +5 : `tarkin_report_identity` + `tarkin_check_libraries` avant toute opération disque |
| `install/install-emmc.sh` | +3 : `tarkin_firmware_refs_report` post-install (lecture seule) |
| `tests/run-all.sh` | +1 : enregistrement de `phase29.7d-kernel-root-cause` |
| `docs/PHASE-29.7D.5-COMPATIBILITY-INTEGRATION.md` | +85 : documentation PHASE 29.7D.5 |

### Nouveaux (5)
| Fichier | Lignes |
|---------|--------|
| `docs/PHASE-29.7D-KERNEL-ROOT-CAUSE.md` | 262 |
| `docs/PHASE-29.7D.2-EXECUTION-AND-READBACK.md` | 329 |
| `docs/PHASE-29.7D.3-VERSION-AND-DIAGNOSTICS.md` | 280 |
| `docs/PHASE-29.7D.4-FINAL-AUDIT.md` | 266 |
| `tests/test-phase29-7d-kernel-root-cause.sh` | 1297 |

### Total
- 5 764 insertions, 1 suppression (bug fix ligne unique dans `tarkin_verify_kernel()`)
- Aucun fichier supprimé
- Aucun fichier déjà présent sur main réintégré à l'identique (sauf les 12 modifiés qui existent déjà sur main)

## Conflits

**Aucun conflit.** Les modifications sont purement additives. Le seul changement de code existant (`RC_MSG=` → `rc_fail ` dans `tarkin_verify_kernel()`) est une correction de bug ciblée sur une seule ligne. Aucune section modifiée n'a été touchée par d'autres commits sur main depuis `e599e23`.

## Résultats de tests (local)

| Suite | Résultat |
|-------|----------|
| `phase29.7d-kernel-root-cause` | 116/116 passé, 0 échoué |
| `phase13-installer` | 37/37 passé, 0 échoué |
| `phase13-e2e` | 14/14 passé, 0 échoué |
| `phase12-recovery` | 44/44 passé, 0 échoué |
| `phase24` | 25/25 passé, 0 échoué |
| Bash syntax checks | Tous les fichiers OK |
| ShellCheck | Non disponible localement, passé en CI (run 48105175351) |

## Résultats CI

### CI sur la branche arena (commit `9be6470`, run 48105175351) — TERMINÉE ✅

| Job | Durée | Statut |
|-----|-------|--------|
| offline tests and static checks | 2m59s | ✅ Succès |
| rootfs (Alpine aarch64) | 1m02s | ✅ Succès |
| FIT and USB image | 37s | ✅ Succès |

URL : https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/runs/48105175351

### CI sur la PR #17 (commit `0187bd4`, run 48109433740) — EN COURS

Démarrée à 16:43 UTC, toujours `in_progress` après ~15 minutes (le run précédent sur la même branche arena a complété en ~4-5 minutes ; probable attente de runner GitHub Actions).

URL : https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/runs/48109433740

## Contraintes respectées

- main non modifiée directement ✅
- Aucun merge automatique ✅
- Aucune installation réelle lancée ✅
- Aucun accès eMMC ✅
- Calcul ROOT→KERN inchangé (p3→p2, p5→p4) ✅
- Aucun noyau précompilé ni image obligatoire ✅
- Aucun autre sous-système modifié ✅
- Aucun échec masqué ✅

## Procédure pour finaliser (après succès CI)

```bash
# La CI de la PR doit passer (statusCheckRollup = success)
# Puis, avec autorisation explicite :
gh pr merge 17 --merge
```

**Attention :** ne pas merger sans autorisation explicite de l'utilisateur.

## Problèmes identifiés

1. **CI PR en cours** : le run 48109433740 est encore `in_progress` après ~15 minutes. Même code que le run 48105175351 qui est passé. À surveiller.
2. **Échecs préexistants sous `run-all.sh`** : `structure` (docs NIXOS 29.7A/29.7B/29.7C référencent des chemins inexistants) et `phase23` (flaky sous ordonnancement, passe individuellement) — non liés à cette phase.

## Verdict final : PR OUVERTE, CI EN COURS

La PR #17 est ouverte et mergeable. Le code fonctionnel a déjà passé la CI complète sur la branche arena (run 48105175351). La CI de la PR est en cours d'exécution. Aucun échec n'a été identifié dans les modifications de cette phase.