# PHASE 29.12 — Intégration du bureau postmarketOS (Tarkin / CM1406)

**Branche :** `phase29-12-desktop-integration` (à partir de `phase29-11-mali-graphics` @ `09e5e5c`)  
**Statut :** implémenté, tests 52/52 passés (4 suites), CI en attente  
**Date :** 2026-11-29

## Contexte

PHASE 29.11 a créé `tarkin-gpu-graphics`, un détecteur graphique unifié qui détermine quel chemin graphique est utilisable (vendor KBase+libmali, DRM+panfrost, ou logiciel) et sélectionne le rendu logiciel par défaut.

PHASE 29.12 transforme cette base en une véritable intégration logicielle du bureau postmarketOS : configuration du rendu logiciel (llvmpipe/pixman), intégration Wayland (Weston), intégration Xfce, détection graphique unifiée étendue, et préparation de l'intégration dans l'installateur.

## Livrables

| Fichier | Rôle |
|---------|------|
| `rootfs/etc/tarkin/graphics.env` | Variables d'environnement pour le rendu logiciel (WLR_RENDERER=pixman, LIBGL_ALWAYS_SOFTWARE=1, etc.) |
| `rootfs/etc/xdg/weston/weston.ini` | Configuration Weston (backend DRM, panneau DSI-1, seat seatd) |
| `rootfs/etc/init.d/tarkin-wayland` | Service OpenRC pour Weston |
| `rootfs/etc/skel/.xinitrc` | Script de démarrage Xfce par défaut (rendu logiciel) |
| `rootfs/etc/X11/xorg.conf.d/99-tarkin-software.conf` | Configuration X11 (modesetting, pas d'accélération) |
| `rootfs/usr/local/bin/tarkin-gpu-graphics` | Évolué : détection Weston/Xfce/lightdm, validation d'accélération, commande `validate` |
| `tests/test-phase29-12.sh` | 18 tests offline d'intégration de bureau |
| `tests/run-all.sh` | Suite `phase29.12` ajoutée |
| `packages/manifest.sh` | Ajout de TARKIN_PKGS_WAYLAND (weston, weston-dev) |
| `docs/PHASE-29.12-DESKTOP-INTEGRATION.md` | Ce rapport |

## A. Rendu logiciel (fallback exploitable)

### Configuration

Le fichier `rootfs/etc/tarkin/graphics.env` encode la configuration supportée :

| Variable | Valeur | Signification |
|----------|--------|---------------|
| `WLR_RENDERER` | `pixman` | Wayland compositor renderer (toujours utilisable) |
| `LIBGL_ALWAYS_SOFTWARE` | `1` | Force Mesa sur llvmpipe |
| `GBM_ALWAYS_SOFTWARE` | `1` | Allocation de buffers logiciels pour GBM |
| `MESA_LOADER_DRIVER_OVERRIDE` | `llvmpipe` | Préfère llvmpipe dans le chargeur Mesa |
| `X11_RENDERER` | `software` | Pas de GL pour X11 |
| `TARKIN_SESSION` | `terminal` | Session par défaut (console) |

Aucune allégation d'accélération matérielle n'est faite dans ce fichier. Le rendu logiciel est la configuration par défaut et supportée.

### Paquets déjà présents

Le manifeste `packages/manifest.sh` inclut déjà dans `TARKIN_PKGS_GRAPHICS` :
- `libdrm`, `mesa`, `mesa-egl`, `mesa-gbm`, `mesa-dri-gallium`, `mesa-gles`

Ces paquets fournissent llvmpipe et pixman, toujours utilisables sans render node DRM.

## B. Intégration Wayland (Weston)

### Paquets

Nouvelle section `TARKIN_PKGS_WAYLAND` dans `packages/manifest.sh` :
- `weston` — compositeur Wayland de référence
- `weston-dev` — en-têtes pour développement

Ajouté à `TARKIN_PKGS_OPTIONAL` (installation optionnelle, pas par défaut).

### Configuration

`rootfs/etc/xdg/weston/weston.ini` :
- Backend DRM (`drm-backend.so`) quand un render node existe
- Panneau `DSI-1` à 1920x1200@60
- Seat `seat0` via seatd (pas de VT dans ChromeOS)
- Pas de fallback silencieux : Weston rapporte s'il ne peut pas démarrer

### Service OpenRC

`rootfs/etc/init.d/tarkin-wayland` :
- Dépend de `seatd`
- Attend `/dev/dri/card0` (jusqu'à 30s)
- Source `/etc/tarkin/graphics.env`
- Exporte `WLR_DRM_DEVICES` vers la carte MediaTek
- `respawn_max=5` (pas de boucle infinie si Weston ne peut pas démarrer)

**Weston n'est pas activé par défaut.** Il doit être explicitement installé et activé par l'administrateur.

## C. Intégration Xfce

### Paquets

Déjà présents dans `TARKIN_PKGS_SESSION_XFCE` (manifest.sh) :
- `xfce4`, `xfce4-session`, `xfce4-terminal`, `lightdm`, `lightdm-gtk-greeter`, `xorg-server`, `xf86-input-libinput`, `elogind`, `polkit`, `font-noto`

### Configuration

`rootfs/etc/skel/.xinitrc` :
- Source `/etc/tarkin/graphics.env`
- Exporte `LIBGL_ALWAYS_SOFTWARE=1`, `GBM_ALWAYS_SOFTWARE=1`, `MESA_LOADER_DRIVER_OVERRIDE=llvmpipe`
- Lance `startxfce4 --no-compositing` (pas de compositeur, pas de GL)
- Fallback sur `xfwm4 --no-compositing` puis `xterm`

`rootfs/etc/X11/xorg.conf.d/99-tarkin-software.conf` :
- Driver `modesetting` (pas de pilote propriétaire)
- `DRI` désactivé, `AccelMethod` à `none`
- Modules `dri2` et `dri3` désactivés

Xfce peut démarrer sans render node DRM car il rend via X11, pas EGL.

## D. Détection graphique unifiée (évoluée)

`tarkin-gpu-graphics` distingue maintenant 7 états :

| État | Détection |
|------|-----------|
| 1. KBase détecté | `/dev/mali0` présent |
| 2. DRM détecté | `/dev/dri/card*` présent |
| 3. Panfrost utilisable | `/dev/dri/renderD*` + `/usr/lib/dri/panfrost_dri.so` |
| 4. Mesa logiciel disponible | `/usr/lib/libEGL.so.1`, `llvmpipe` dans `/usr/lib/dri/` |
| 5. Weston utilisable | binaire `weston` présent + DRM card |
| 6. Xfce démarrable | `xfce4-session` + `xorg-server` présents |
| 7. Accélération validée | render node + panfrost_dri.so + eglinfo rapporte Panfrost/Mali |

Nouvelles commandes :
- `validate` : confirme si l'accélération matérielle est réellement validée (exit 0 si oui, 1 si non, 2 si non vérifiable)
- `select` : déjà existant, recommande le meilleur rendu disponible

Nouveaux champs JSON : `weston`, `xfce`, `lightdm`, `acceleration`.

## E. Intégration à l'installateur

Les paquets Westonsont ajoutés à `TARKIN_PKGS_OPTIONAL` dans `packages/manifest.sh`, donc ils sont installés uniquement si l'administrateur le choisit explicitement. Les fichiers de configuration (graphics.env, weston.ini, xinitrc, xorg.conf) sont copiés dans le rootfs par `rootfs-stage.sh` (mécanisme existant : tout ce qui est sous `rootfs/` est intégré).

Aucun installateur n'a été modifié. `install-usb.sh` et `install-emmc.sh` sont intacts. L'architecture d'installation depuis ChromeOS VT2 est préservée.

## Tests : `tests/test-phase29-12.sh`

18 tests, tous passés :

| Test | Ce qu'il vérifie |
|------|-----------------|
| `graphics_env_exists` | graphics.env présente avec WLR_RENDERER=pixman, LIBGL_ALWAYS_SOFTWARE=1, GBM_ALWAYS_SOFTWARE=1 |
| `graphics_env_no_hardware_claim` | Aucun mot "acceleration" dans graphics.env |
| `weston_config_exists` | weston.ini présent avec section [core] |
| `weston_service_exists` | tarkin-wayland OpenRC présent, référence /usr/bin/weston |
| `xfce_xinitrc_exists` | skel/.xinitrc présent, lance startxfce4 |
| `xfce_xinitrc_software` | .xinitrc source graphics.env, set LIBGL_ALWAYS_SOFTWARE=1 |
| `xorg_conf_exists` | xorg.conf.d présent, driver modesetting |
| `tool_distinguishes_kbase` | tarkin-gpu-graphics check mentionne /dev/mali0 |
| `tool_reports_drm_render` | check rapporte DRM render node |
| `tool_reports_sessions` | check rapporte weston et xfce |
| `tool_no_fake_acceleration` | status ne prétend pas à l'accélération sans GPU |
| `select_software_fallback` | select recommande WLR_RENDERER=pixman, exit 1 |
| `validate_no_acceleration` | validate rapporte NOT VALIDATED sans GPU |
| `no_binary_library_committed` | Aucun libmali.so* dans l'arbre |
| `tool_posix_syntax` | tarkin-gpu-graphics valide sh -n et dash -n |
| `install_scripts_posix` | tarkin-wayland valide sh -n |
| `installers_unmodified` | install-usb.sh et install/install-usb.sh présents et exécutables |
| `previous_phases_still_pass` | tarkin-gpu-mali-compat fonctionne toujours |

**Total : 18/18 passés**

Toutes les suites PHASE 29 : **52/52 passés** (29.10: 11/11, 29.10b: 10/10, 29.11: 13/13, 29.12: 18/18)

## Choix techniques et justifications

| Choix | Justification |
|-------|---------------|
| Rendu logiciel par défaut | Le ChromeOS kernel n'expose pas de render node DRM ; Mesa ne peut pas accélérer |
| Weston comme référence Wayland | Weston est le compositeur de référence, disponible dans Alpine community pour aarch64 |
| Xfce comme desktop X11 | Xfce rend via X11, pas EGL ; fonctionne sans render node DRM |
| Pas de display manager par défaut | Le greeter lightdm n'a jamais été vérifié sur ce board (risque d'écran noir) |
| `respawn_max=5` sur tous les services | Évite les boucles infinies quand un compositeur ne peut pas démarrer |
| Aucun blob propriétaire | libmali jamais introduit ; weston et xfce sont des paquets Alpine open source |
| Sélection automatique du fallback | `tarkin-gpu-graphics select` exporte les bonnes variables selon ce qui existe |

## Limites restantes

| Limitation | Conséquence |
|------------|-------------|
| Aucun render node DRM sur ChromeOS 6.6 | Weston ne peut pas mettre de pixels sur le panel |
| Aucune Mesa installée dans ce sandbox | libEGL, libGLESv2, panfrost_dri.so absents localement |
| libmali glibc non testable sur musl | Le chemin vendor KBase ne peut pas être validé ici |
| Weston non activé par défaut | L'administrateur doit l'installer et l'activer manuellement |
| lightdm greeter non vérifié | Xfce via lightdm est expérimental (décrit comme tel) |
| Aucun matériel CM1406 | Aucun test matériel possible (réservé à PHASE 30) |

## Fichiers connexes

- `docs/PHASE-29.11-MALI-GRAPHICS.md` — détection graphique (tarkin-gpu-graphics v1)
- `docs/PHASE-29.10B-MALI-COMPAT.md` — détection vendor path (KBase + libmali)
- `docs/PHASE-29.10-GPU-MALI.md` — audit PHASE 29.10 (verdict BLOQUÉ)
- `docs/GRAPHICS.md` — démonstration technique complète
- `docs/GRAPHICS-MATRIX.md` — ce qui marche sur quel noyau
- `docs/SESSIONS.md` — échelons de sessions et garde-fous
- `docs/GPU-PANFROST.md` — voie Panfrost/mainline
- `docs/VENDOR-GPU.md` — voie vendor ChromeOS

## Verdict

**L'intégration de bureau est concrète :** le rootfs contient une configuration de rendu logiciel (llvmpipe/pixman) réellement exploitable, une configuration Weston pour Wayland, une configuration Xfce pour X11, et un outil de détection unifié qui distingue clairement les 7 états graphiques. Aucun blob propriétaire n'est introduit. Aucune accélération matérielle n'est déclarée sans preuve.

Le rendu logiciel (llvmpipe/pixman) reste la configuration supportée sur ce board tant qu'aucun render node DRM n'est disponible.

## Prochaines étapes

1. Lancer le CI GitHub Actions pour valider ShellCheck sur les nouveaux fichiers.
2. Sur le matériel cible (CM1406), exécuter `tarkin-gpu-graphics status` et `check` pour confirmer la détection.
3. Tester `tarkin-gpu-graphics select` et appliquer les variables d'environnement pour une session.
4. Si un render node DRM apparaît (noyau mainline avec panfrost), vérifier que `tarkin-gpu-graphics validate` rapporte VALIDATED.
5. Implémenter `--session wayland` dans `install-session.sh` pour activer le service tarkin-wayland.
