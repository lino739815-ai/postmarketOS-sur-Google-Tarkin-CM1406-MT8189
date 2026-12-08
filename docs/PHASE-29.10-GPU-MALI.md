# PHASE 29.10 — GPU Mali propriétaire ChromeOS : audit et état

> **Verdict : BLOQUÉ.** La pile Mali propriétaire (kbase + libmali) du noyau
> ChromeOS ne peut pas être intégrée à cette distribution pour les raisons
> documentées ci-dessous. Rien dans cette phase ne déclare le GPU accéléré.

## 1. Contexte

Le CM1406 (Google Tarkin, MT8189) embarque un **Mali-G57 MC2**, Valhall v9,
Job Manager (pre-CSF), identifié `0x9093` par le silicium. Deux voies
graphiques existent :

| Voie | Pilote noyau | Interface | Userspace | État sur ce projet |
|------|-------------|-----------|-----------|-------------------|
| **Panfrost (mainline)** | `drm/panfrost` | DRM render node `/dev/dri/renderD*` | Mesa `panfrost_dri.so` | Expérimental, verdict B (docs/GPU-COMPATIBILITY.md) |
| **KBase (ChromeOS)** | `mali_kbase` (propriétaire ARM) | `/dev/mali0`, ioctls privés | `libmali.so` (blob ARM) | **Bloqué** — voir ci-dessous |

Le noyau ChromeOS 6.6 qui démarre aujourd'hui est construit avec
`CONFIG_MALI=y` et **sans** `CONFIG_DRM_PANFROST`. Il expose donc :

* `/dev/mali0` — interface kbase (ABI propriétaire, propre à la release kbase)
* **pas** de `/dev/dri/renderD128` — le nœud DRM que Mesa utilise
* aucun `DRM_IOCTL_PANFROST_SUBMIT`

## 2. Pourquoi la voie propriétaire est bloquée

### 2.1 glibc vs musl

`libmali.so.0.54.1` (la version kbase `r54p1` du ChromeOS 6.6 de ce board) est
un binaire **glibc**. Cette distribution utilise **musl** (Alpine). Les deux
ABI C ne sont pas compatibles :

* glibc utilise le symbol versioning (`GLIBC_ABI_DT_RELR` entre autres) ;
* musl n'a **pas** de symbol versioning.

Le contournement documenté par les projets de référence (correction du symbole
`GLIBC_ABI_DT_RELR`) est spécifique à glibc et **ne peut pas s'appliquer sur
musl**. Que `libmali` charge au moins sur ce rootfs est une question **sans
réponse** : personne ne l'a testé sur musl.

### 2.2 Pas de redistribution du blob

Le blob Mali (libmali + pilotes propriétaires associés) est couvert par une
licence propriétaire ARM. Il peut exister sur la machine (partition ChromeOS),
mais il **ne peut pas être commité dans ce dépôt**, ni installé par un script
d'installation sans provenance vérifiée. Le script `tarkin-gpu-mali install`
ne copie **jamais** une bibliothèque depuis un emplacement que l'appelant n'a
pas explicitement nommé (`TARKIN_MALI_SO`).

### 2.3 Mesa ne parle pas kbase

Mesa (panfrost, panvk) pilote le GPU par le sous-système DRM, pas par kbase.
`/dev/mali0` parle les ioctls privés de kbase. Ce sont deux contrats
incompatibles. Sur le noyau ChromeOS, Mesa ne peut donc pas ouvrir de
périphérique de rendu, quel que soit le userspace installé.

## 3. Ce qui existe déjà dans le dépôt

| Fichier | Rôle |
|---------|------|
| `rootfs/usr/local/bin/tarkin-gpu-mali` | Outil vendor path : status, probe, renderer, install, remove, session |
| `rootfs/usr/local/bin/tarkin-gpu-check` | Check des 7 couches graphiques, séparément |
| `rootfs/usr/local/src/tarkin-vendor-gpu/tarkin-gpu-probe.c` | Probe C : EGL, contexte GLES, rendu dans un dumb buffer DMA-BUF |
| `vendor/mali-reference/src/egl-mali-shim.c` | Shim LD_PRELOAD pour faire croire aux compositeurs qu'un device DRM existe |
| `vendor/mali-reference/src/mali-probe.c` | Source du probe (adaptée du projet quigon, licence MIT) |
| `tests/test-vendor-gpu.sh` | Suite de tests du vendor path (déjà dans run-all.sh) |

Aucune bibliothèque binaire propriétaire n'est commise. Aucun test ne prétend
que le GPU fonctionne.

## 4. Ce que PHASE 29.10 apporte

### 4.1 Tests : `tests/test-phase29-10.sh`

Onze tests offline qui prouvent que les outils disent la bonne chose sur ce qui
existe et ce qui manque :

| Test | Ce qu'il vérifie |
|------|-----------------|
| `chromeos_kernel_exposes_mali_not_render` | ChromeOS 6.6 : `CONFIG_MALI=y`, pas de `CONFIG_DRM_PANFROST`, `/dev/mali0`, pas de render node |
| `mesa_cannot_use_kbase` | Mesa panfrost/panvk nécessitent DRM, pas kbase |
| `musl_cannot_load_glibc_blob` | libmali est glibc, Alpine est musl, pas de mélange possible |
| `tarkin_gpu_check_reports_layers` | Le check rapporte chaque couche séparément, sans inventer de renderer |
| `tarkin_gpu_mali_status_separates_facts` | Le tool sépare kbase, render node, libmali |
| `tarkin_gpu_mali_probe_skips_without_kbase` | Sans `/dev/mali0`, sortie 3 (skip), jamais 0 |
| `tarkin_gpu_mali_install_refuses_unnamed_library` | Pas de copie silencieuse de blob propriétaire |
| `no_hardware_acceleration_claim` | Aucune déclaration d'accélération matérielle dans le dépôt |
| `vendor_path_is_experimental_untested` | Le doc dit expérimental, non testé |
| `software_fallback_is_supported` | llvmpipe/pixman est la configuration supportée |
| `no_mali_binary_committed` | Aucun binaire propriétaire dans l'arbre |

### 4.2 Documentation : ce document

Architecture retenue, composants, incompatibilités, procédures, limitations.

## 5. Composants réellement récupérés

Aucun composant userspace propriétaire n'a été récupéré ni intégré. Le blob
`libmali.so.0.54.1` n'est pas dans ce dépôt et n'y sera jamais placé. Les
sources ouvertes déjà présentes (shim, probe, outils) sont conservées telles
quelles.

## 6. Limitations

| Limitation | Conséquence |
|------------|-------------|
| libmali est glibc, Alpine est musl | Le blob ne chargera probablement pas ; non vérifié sur musl |
| Pas de render node DRM sur ChromeOS | Mesa ne peut pas accélérer, quel que soit le userspace |
| kbase est un pilote propriétaire | Non présent dans un noyau mainline ; impossible à construire ici |
| Blob non redistribuable | Impossible à inclure dans un installeur sans provenance |
| Aucun matériel CM1406 disponible | Aucun test matériel possible (réservé à PHASE 30) |

## 7. Configuration supportée

Le rendu logiciel (**llvmpipe / pixman**) est la configuration supportée sur ce
board :

* `tarkin-console` (cage + foot) sur pixman — par défaut
* Session sway optionnelle (wlroots, pixman)
* Session XFCE minimale (xfwm4, pas de compositeur GL) — expérimentale
* KDE Plasma, GNOME, Hyprland — **refusés** tant qu'aucun render node n'existe

## 8. Garde-fous dans le code

* `scripts/install-session.sh` refuse d'installer une session OpenGL sans
  render node
* `rootfs/usr/local/bin/tarkin-session-info` mesure le renderer, ne le
  déclare pas
* `tarkin-gpu-check` distingue `/dev/mali0` (kbase) d'un render node DRM
  et ne confond jamais les deux
* Aucun script n'installe une bibliothèque système `libEGL`, `libGLESv2` ou
  `libgbm` depuis une source propriétaire

## 9. Sources

* `docs/GRAPHICS.md` — démonstration technique (config noyau ChromeOS, interfaces DRM, chaîne de preuve)
* `docs/GRAPHICS-MATRIX.md` — ce qui marche sur quel noyau
* `docs/GPU-PANFROST.md` — voie Panfrost/mainline (verdict B)
* `docs/GPU-COMPATIBILITY.md` — verdict de compatibilité GPU
* `docs/VENDOR-GPU.md` — voie vendor ChromeOS (détails du shim, du probe, de la session)
* `vendor/mali-reference/` — sources adaptées du projet quigon (MIT, attribution préservée)

## 10. Blocages restants (hors périmètre de cette phase)

1. **Aucun mainline kernel ne démarre sur le CM1406** (PHASE 29.9 bloquée sur les séries MT8189 manquantes).
2. **Aucun render node DRM** sur le noyau ChromeOS actuel.
3. **libmali glibc non testable sur musl** — aucune preuve que le blob charge.
4. **Aucun matériel CM1406** pour validation physique (réservé à PHASE 30).

## 11. Verdict

**BLOQUÉ** — La voie propriétaire Mali (ChromeOS kbase + libmali) ne peut pas
être intégrée à cette distribution : incompatibilité glibc/musl, absence de
render node DRM, blob non redistribuable, et aucun matériel pour valider. La
voie Panfrost/mainline (PHASE 29.9) est également bloquée sur les séries
upstream MT8189 introuvables dans cet environnement.

Le rendu logiciel (llvmpipe/pixman) reste la configuration supportée.
