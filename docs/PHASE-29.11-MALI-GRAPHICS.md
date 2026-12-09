# PHASE 29.11 — Intégration graphique Mali-G57 / KBase

**Branche :** `phase29-11-mali-graphics` (à partir de `phase29-10b-mali-compat-final` @ `24731ec`)  
**Statut :** implémenté, tests 34/34 passés, CI non encore lancée  
**Date :** 2026-11-29

## Contexte

PHASE 29.10 a conclu `BLOQUÉ` sur la voie propriétaire Mali (KBase + libmali r54p1, glibc, non redistribuable, pas de render node DRM sur le kernel ChromeOS 6.6). PHASE 29.10B a implémenté l'outil de détection `tarkin-gpu-mali-compat` et vérifié que les 3 verdicts (KBase/userspace, glibc/musl, accélération) sont correctement rapportés.

PHASE 29.11 fait progresser l'intégration graphique de manière concrète et légale : au lieu d'un nouveau rapport théorique, elle implémente un outil de détection unifié qui détermine quel chemin graphique est réellement utilisable sur ce système, vérifie les bibliothèques EGL/GLES Mesa, détecte la compatibilité ABI (glibc vs musl), et sélectionne automatiquement le rendu logiciel quand l'accélération matérielle n'est pas disponible.

## Livrables

| Fichier | Rôle |
|---------|------|
| `rootfs/usr/local/bin/tarkin-gpu-graphics` | Outil POSIX sh de détection graphique unifiée (status, check, --json, select) |
| `tests/test-phase29-11.sh` | 13 tests offline de détection graphique |
| `tests/run-all.sh` | Suite `phase29.11` ajoutée |
| `docs/PHASE-29.11-MALI-GRAPHICS.md` | Ce rapport |

## L'outil `tarkin-gpu-graphics`

### Commandes

| Commande | Rôle |
|----------|------|
| `status` | Une ligne + code de sortie (0 = accélération possible, 1 = logiciel, 2 = indéterminable, 77 = rien à tester) |
| `check` | Rapport détaillé couche par couche |
| `--json` | Rapport machine-lisible (un objet JSON) |
| `select` | Meilleures variables d'environnement à exporter pour le rendu choisi |

### Couches détectées

1. **KBase** : présence de `/dev/mali0` (pilote propriétaire kbase)
2. **DRM card** : présence de `/dev/dri/card*` (pilote d'affichage bound)
3. **DRM render node** : présence de `/dev/dri/renderD*` (nécessaire pour Mesa)
4. **Mesa libEGL** : `/usr/lib/libEGL.so.1` ou `/usr/lib/libEGL.so`
5. **Mesa libGLESv2** : `/usr/lib/libGLESv2.so.2` ou `/usr/lib/libGLESv2.so`
6. **Mesa DRI drivers** : `/usr/lib/dri/panfrost_dri.so` (Mesa peut piloter ce Mali)
7. **Mesa GBM** : `/usr/lib/libgbm.so.1` (nécessaire pour Wayland)
8. **eglinfo** : commande disponible pour sonder le renderer EGL
9. **Vulkan ICDs** : `/usr/share/vulkan/icd.d/` (panvk, nécessite aussi un render node)
10. **Vendor library** : `libmali.so.*` (jamais commitée, fournie par l'appelant)
11. **libc flavour** : glibc vs musl (décide si un blob glibc pourrait charger)
12. **Compositors** : sway, labwc, cage, foot (ce qui pourrait utiliser un renderer)

### Logique de sélection (`select`)

1. Si KBase + libmali présents → vendor path (GPU rendering, non testé sur ce rootfs)
2. Sinon si DRM render node + panfrost_dri.so → panfrost path (accélération possible)
3. Sinon → rendu logiciel (llvmpipe/pixman, configuration supportée)

## Résultats sur cet environnement de développement

```sh
$ tarkin-gpu-graphics status
verdict: no KBase device and no DRM render node: software rendering only (llvmpipe/pixman)
# exit code: 1

$ tarkin-gpu-graphics --json
{"kbase":"no","drm_card":"no","drm_render":"no","libegl":"no","libglesv2":"no","panfrost_dri":"no","libgbm":"no","eglinfo":"no","vulkan":"no","libmali":"no","libc":"glibc"}

$ tarkin-gpu-graphics select
# No hardware acceleration path: software rendering (supported configuration)
export WLR_RENDERER=pixman
export LIBGL_ALWAYS_SOFTWARE=1
export GBM_ALWAYS_SOFTWARE=1
```

Cet environnement de développement (sandbox x86_64, pas de kernel ChromeOS Mali, pas de Mesa installé) ne dispose d'aucun chemin d'accélération. L'outil le déclare correctement et sélectionne le rendu logiciel.

## Tests : `tests/test-phase29-11.sh`

13 tests, tous passés :

| Test | Ce qu'il vérifie |
|------|-----------------|
| `kbase_device_reported` | L'outil mentionne /dev/mali0 (présent ou absent) |
| `no_kbase_is_software_not_acceleration` | Sans /dev/mali0, le tool ne prétend pas à l'accélération |
| `drm_card_reported` | L'outil rapporte la présence/absence de la carte DRM |
| `drm_render_reported` | L'outil rapporte la présence/absence du render node |
| `no_render_node_means_software` | Sans render node, le tool rapporte le rendu logiciel |
| `libegl_reported` | L'outil rapporte Mesa libEGL (présent ou absent) |
| `libglesv2_reported` | L'outil rapporte Mesa libGLESv2 (présent ou absent) |
| `dri_drivers_reported` | L'outil rapporte les pilotes DRI Mesa (présents ou absents) |
| `libc_flavour_reported` | L'outil rapporte glibc ou musl |
| `json_output_is_valid` | --json produit un objet JSON valide avec kbase, libc, drm_render |
| `select_gives_software_fallback` | Sans chemin d'accélération, select recommande le rendu logiciel |
| `no_hardware_acceleration_claim` | Aucun fichier ne prétend que l'accélération matérielle fonctionne |
| `no_mali_binary_committed` | Aucun binaire propriétaire dans l'arbre |

## Choix techniques et justifications

1. **POSIX sh, pas bash** : `tarkin-gpu-graphics` est écrit en POSIX sh (comme `tarkin-gpu-mali-compat`), avec `set -u`, sans `local`, sans `[[ ]]`, sans tableaux. Cela permet le contrôle ShellCheck avec le dialecte `-s sh`.

2. **Trois chemins indépendants, jamais confondus** : KBase (vendor, propriétaire), DRM/panfrost (open source, besoin de render node), logiciel (toujours disponible). L'outil ne déclare jamais qu'un chemin implique un autre.

3. **Aucune affirmation d'accélération sans preuve** : l'outil dit "possible en principe mais non testé" quand un chemin est détecté, et sélectionne le rendu logiciel par défaut. Le test `no_hardware_acceleration_claim` vérifie qu'aucun fichier du dépôt ne prétend que l'accélération fonctionne.

4. **Aucun blob propriétaire** : `libmali.so.*` n'est jamais commitée ni copiée par l'outil. `find_mali()` ne lit que depuis un chemin nommé par l'appelant (`TARKIN_MALI_SO`) ou depuis le prefix vendor.

5. **Sélection automatique du rendu logiciel** : quand aucun chemin d'accélération n'est détecté, `select` exporte `WLR_RENDERER=pixman`, `LIBGL_ALWAYS_SOFTWARE=1`, `GBM_ALWAYS_SOFTWARE=1` — la configuration supportée sur ce board.

6. **Intégration avec l'existant** : `tarkin-gpu-graphics` complète `tarkin-gpu-mali-compat` (vendor path uniquement) et `tarkin-gpu-check` (7 couches) en ajoutant une sélection automatique du meilleur rendu disponible.

## Limites restantes

| Limitation | Conséquence |
|------------|-------------|
| Aucun `/dev/mali0` dans cet environnement | Le chemin vendor KBase ne peut pas être testé ici |
| Aucun render node DRM | Le chemin panfrost ne peut pas être testé ici |
| Aucune Mesa installée | libEGL, libGLESv2, panfrost_dri.so absents |
| libmali glibc non testable sur musl | Même avec gcompat, le chargement n'est pas vérifié |
| Aucun matériel CM1406 | Aucun test matériel possible (réservé à PHASE 30) |
| Aucun render node sur ChromeOS 6.6 | Mesa ne peut pas accélérer, quel que soit le userspace |

## Fichiers connexes

- `docs/PHASE-29.10B-MALI-COMPAT.md` — détection du vendor path (KBase + libmali)
- `docs/PHASE-29.10-GPU-MALI.md` — audit PHASE 29.10 (verdict BLOQUÉ)
- `docs/GPU-ACCELERATION.md` — les sept couches de l'accélération GPU
- `docs/GPU-COMPATIBILITY.md` — verdict B (probable, éléments manquants) pour Panfrost
- `docs/GPU-PANFROST.md` — voie Panfrost/mainline
- `docs/GRAPHICS-MATRIX.md` — ce qui marche sur quel noyau
- `docs/GRAPHICS.md` — démonstration technique complète
- `docs/VENDOR-GPU.md` — voie vendor ChromeOS (shim, probe, session)

## Verdict

**L'intégration graphique progresse concrètement :** un outil de détection unifié est implémenté, testé, et intégré au rootfs. Il détermine quel chemin graphique est utilisable, vérifie les bibliothèques EGL/GLES, détecte la compatibilité ABI, et sélectionne automatiquement le rendu logiciel quand nécessaire. Aucun blob propriétaire n'est introduit. Aucune accélération matérielle n'est déclarée sans preuve.

Le rendu logiciel (llvmpipe/pixman) reste la configuration supportée sur ce board tant qu'aucun render node DRM ni aucun blob libmali compatible n'est disponible.

## Prochaines étapes

1. Lancer le CI GitHub Actions pour valider le workflow ShellCheck sur les nouveaux fichiers.
2. Sur le matériel cible (CM1406), exécuter `tarkin-gpu-graphics status` et `check` pour confirmer la détection.
3. Si un render node DRM apparaît (noyau mainline avec panfrost), vérifier que `tarkin-gpu-graphics select` recommande le chemin panfrost.
4. Si libmali est fournie depuis la partition ChromeOS, vérifier que `tarkin-gpu-graphics` détecte le vendor path sans prétendre à l'accélération sans test de rendu réel.