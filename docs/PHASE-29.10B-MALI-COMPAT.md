# PHASE 29.10B — Mali KBase : compatibilité réelle sur postmarketOS (Tarkin / MT8189)

**Branche :** `phase29-10b-mali-compat` (à partir de `b625ce4`)  
**Statut :** complété, non fusionné à `main` (en attente d'autorisation)  
**Date :** 2026-11-29

## Contexte

PHASE 29.10 a conclu `BLOQUÉ` sur le pilote propriétaire Mali (KBase + libmali
r54p1) sous postmarketOS Alpine/musl : la bibliothèque est compilée pour glibc,
Aucun `/dev/mali0` n'est exposé par le kernel ChromeOS 6.6 dans cet environnement,
et le blob est non-redistributable. PHASE 29.10B a pour objet de **vérifier
concrètement**, et non de conclure par principe, si le Mali-G57 MC2 peut être
exploité via le pilote propriétaire KBase sur ce poste.

Contraintes respectées (inchangées depuis PHASE 29.10) :
- pas de téléchargement ni de redistribution de blob propriétaire ;
- pas de modification d'`install-usb.sh`, d'`install-emmc.sh`, ni du kernel ChromeOS ;
- pas d'écriture sur l'eMMC ;
- pas de suppression de la branche Panfrost ;
- aucune affirmation d'accélération matérielle sans preuve ;
- implémentation concrète (outil de détection + tests), pas seulement de la documentation.

## Livrables

| Fichier | Rôle |
|---------|------|
| `rootfs/usr/local/bin/tarkin-gpu-mali-compat` | Outil de détection de compatibilité du chemin vendor (KBase + libmali) |
| `tests/test-phase29-10b.sh` | 10 tests offline vérifiant le bon comportement de l'outil |
| `tests/run-all.sh` | Suite `phase29.10b` ajoutée |
| `docs/PHASE-29.10B-MALI-COMPAT.md` | Ce rapport (3 verdicts) |

## Méthode

Aucun matériel, aucun root, aucun réseau, aucune bibliothèque propriétaire n'est requis.
L'outil `tarkin-gpu-mali-compat` inspecte ce qui est présent sur le système :

1. périphérique KBase (`/dev/mali0`) ;
2. flavor libc (glibc vs musl) ;
3. présence de gcompat (couche de compatibilité glibc sur musl) ;
4. présence du vendor library (`libmali.so.*`, jamais commitée ici) ;
5. nœuds DRM (carte + render node, pour DMA-BUF scanout) ;
6. chaîne de compilation (compilateur + en-têtes EGL/DRM).

Il émet un rapport lisible (`check`), un résumé d'une ligne avec code de sortie
(`status`) et un rapport JSON (`--json`). Il ne charge jamais libmali, ne l'exécute
pas et ne la redistribue pas.

## Résultats sur cet environnement de développement

```
$ tarkin-gpu-mali-compat check
== Mali vendor path compatibility (KBase + libmali on this system)

-- 1. Kernel (KBase)
   kbase device: /dev/mali0 ABSENT (no Mali KBase driver in this kernel)
-- 2. libc flavour
   libc: glibc dynamic loader present (/usr/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2)
-- 3. gcompat
   gcompat: ABSENT
   -> glibc-built libmali cannot load on musl; no compatibility layer
-- 4. Vendor library
   libmali: ABSENT (not in /usr/local/lib/tarkin-vendor-gpu/mali)
-- 5. DRM
   DRM card: ABSENT; DRM render node: ABSENT (normal for KBase)
-- 6. Build toolchain
   headers: /usr/include/EGL/egl.h ABSENT; /usr/include/libdrm/drm.h ABSENT

-- Verdict
   At least one hard blocker; the vendor path cannot run as-is.
```

```
$ tarkin-gpu-mali-compat status
verdict: no KBase device (/dev/mali0 absent); nothing to test
# exit code: 77 (nothing to test on this host)
```

```
$ tarkin-gpu-mali-compat --json
{"kbase":"no","libc":"glibc","gcompat":"no","libmali":"no","drm_card":"no","drm_render":"no","toolchain":"no"}
```

Tests : `tests/test-phase29-10b.sh` → **10/10 passés**. Intégrés à `run-all.sh`
(suite `phase29.10b`).

## Les 3 verdicts demandés

### 1. Compatibilité KBase / userspace — NON VÉRIFIABLE ICI

Le périphérique KBase `/dev/mali0` est **absent** de cet environnement de
développement (sandbox x86_64, pas de kernel ChromeOS Mali). Par conséquent, le
chemin vendor (KBase + libmali) ne peut pas être testé sur ce poste.

Sur le matériel cible (CM1406 / Tarkin, MT8189, kernel ChromeOS 6.6 avec
`CONFIG_MALI=y`), `/dev/mali0` devrait exister si le pilote KBase est chargé.
Mais le pilote KBase n'est pas un pilote DRM : il n'expose **pas** de
`/dev/dri/renderD128`. Mesa (panfrost, llvmpipe, etc.) nécessite un nœud de
rendu DRM pour accélérer. Sans lui, Mesa ne peut pas piloter le Mali.

**Verdict 1 :** la compatibilité KBase/userspace **ne peut être établie sur ce
poste** (pas de `/dev/mali0`). Sur le matériel cible, elle dépend du chargement
du module KBase et de la présence d'un nœud DRM pour le scanout — ce qui n'est
pas le cas du kernel ChromeOS 6.6 audité (pas de `CONFIG_DRM_PANFROST`,
pas de render node).

### 2. Compatibilité glibc / musl — BLOQUÉE SUR MUSL SANS GCOMPAT

libmali r54p1 (le vendor blob de référence pour le Mali-G57 sur ce kernel) est
compilé contre **glibc** (`NEEDED libc.so.6`). Sur Alpine/musl :

- **sans gcompat** : un `.so` glibc ne peut **pas** être chargé par le
  chargeur dynamique musl. Le chemin vendor est inutilisable tel quel.
- **avec gcompat** : un `.so` glibc *peut* être chargé, mais cela reste à
  vérifier concrètement sur Alpine (cet environnement de développement est
  glibc, donc gcompat n'est pas testable ici).

L'outil `tarkin-gpu-mali-compat` détecte automatiquement ces deux cas :
musl + pas de gcompat → blocage signalé ; musl + gcompat → chargement
*éventuel*, non garanti.

**Verdict 2 :** sur **musl sans gcompat**, libmali (glibc) **ne peut pas
charger** ; la compatibilité est bloquée. Sur **musl avec gcompat**, c'est
*potentiellement* compatible mais non vérifié ici (pas d'Alpine/musl
disponible dans le sandbox). Sur **glibc**, le chargement est possible en
principe, mais non testé avec ce build précis de libmali (non disponible).

### 3. Accélération OpenGL ES réellement disponible — NON

À ce jour, **aucune accélération OpenGL ES matérielle n'est démontrée** pour le
Mali-G57 sur ce poste via le chemin propriétaire :

- pas de `/dev/mali0` dans l'environnement de développement ;
- pas de libmali disponible (non redistribuable, non commitée) ;
- pas de nœud DRM render node pour le scanout via Mesa ;
- l'outil ne fait aucune affirmation d'accélération et les tests rejettent toute
  revendication matérielle non étayée (`test_no_hardware_acceleration_claim`) ;
- le Panfrost maintenu par la communauté n'est pas compilé dans le kernel
  ChromeOS 6.6 (`CONFIG_DRM_PANFROST` absent).

**Verdict 3 :** l'accélération OpenGL ES matérielle via le pilote propriétaire
Mali (KBase) est **indisponible / non prouvée** sur ce poste. Aucun test de ce
dépôt ne prétend le contraire.

## Ce qui a été implémenté (au-delà de la documentation)

- `rootfs/usr/local/bin/tarkin-gpu-mali-compat` : outil de détection de
  compatibilité (KBase, libc, gcompat, libmali, DRM, toolchain) avec rapports
  texte et JSON, codes de sortie normalisés (0 = OK, 1 = blocage, 2 = libmali
  absent, 3 = indéterminable, 77 = rien à tester).
- `tests/test-phase29-10b.sh` : 10 tests offline couvrant la détection KBase,
  le refus de faire passer une absence de KBase pour un succès, le blocage
  musl-sans-gcompat, le signalement de gcompat, l'absence de libmali comme
  skip (jamais succès), l'absence de binaire propriétaire commitée, l'absence
  de revendication d'accélération matérielle, et la validité du JSON.
- Intégration de `phase29.10b` dans `tests/run-all.sh`.

## Recommandation

Ne pas annoncer d'accélération Mali-G57 sur ce poste. Le chemin propriétaire
KBase + libmali ne peut être validé que sur le matériel cible (CM1406), avec
la bibliothèque fournie par la partition ChromeOS de la machine (lecture seule,
pas de redistribution), et — sur Alpine/musl — uniquement si gcompat est
présent et testé concrètement. Jusqu'à preuve contraire, l'accélération
OpenGL ES est considérée comme indisponible.

## Fichiers connexes

- `docs/PHASE-29.10-GPU-MALI.md` — audit PHASE 29.10 (verdict BLOQUÉ)
- `docs/GPU-ACCELERATION.md`, `docs/GPU-PANFROST.md`, `docs/VENDOR-GPU.md` — contexte graphique
- `rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-gpu-probe.c` — probe dlsym-only (MIT, zoan37)
