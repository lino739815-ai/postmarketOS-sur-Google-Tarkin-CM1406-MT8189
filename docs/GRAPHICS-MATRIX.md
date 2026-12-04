# GRAPHICS-MATRIX — ce qui marche, sur quel noyau, à quel degré

> Une seule question par ligne : **sur quelle base, et à quel niveau
> d'assurance** ? Les libellés sont limitatifs, jamais optimistes :
>
> | Libellé | Signification |
> |---|---|
> | **fonctionnel** | testé sur un CM1406, avec la preuve citée |
> | **fonctionnel avec limites** | testé, avec des limitations connues et nommées |
> | **expérimental** | plausible, non démontré ici ; aucune promesse |
> | **indisponible** | ne peut pas fonctionner sur cette base, et on sait pourquoi |
>
> Une cellule **expérimental** n'est pas une cellule « presque fonctionnel » :
> c'est une cellule « rien ne l'a prouvé ». Et une cellule **indisponible** ne
> devient jamais verte par un changement de configuration.

## 1. Deux colonnes, parce qu'il y a deux noyaux

Cette matrice a deux colonnes d'état, et c'est le point le plus important de la
page. Le noyau ChromeOS (celui qui démarre aujourd'hui) et le noyau mainline
(l'expérience) n'offrent **pas** le même espace de possibilités :

* ChromeOS 6.6 : `CONFIG_MALI=y`, pas de `CONFIG_DRM_PANFROST` → `/dev/mali0`
  (ABI propriétaire kbase), **pas** de `/dev/dri/renderD128` ;
* mainline + notre pile : `DRM_PANFROST=y` → `/dev/dri/renderD128`, sous réserve
  du verdict **B** de `docs/GPU-COMPATIBILITY.md`.

Conséquence contre-intuitive mais vérifiée : **Mesa ne peut pas accélérer sur le
noyau actuel**, quel que soit l'état de la pile graphique. Ce n'est pas une
limite de la distribution, c'est une limite du noyau installé. La seule
accélération possible aujourd'hui serait le blob `libmali` de la version kbase
exacte — hors périmètre, et non testé ici.

## 2. La matrice

| Élément | Noyau ChromeOS 6.6 (actuel, par défaut) | Mainline expérimental | Pourquoi / preuve |
|---|---|---|---|
| **Rendu logiciel** (`llvmpipe`, `LIBGL_ALWAYS_SOFTWARE=1`) | **fonctionnel avec limites** | **fonctionnel avec limites** | ne dépend d'aucun driver GPU ; coût CPU élevé ; rendu correct. C'est la base de tous les essais |
| **fbdev / `efifb` / `simpledrm`** | **fonctionnel** (mode graphique de la console) | **expérimental** | ChromeOS configure l'affichage ; en mainline, `simpledrm` ne prend le relais qu'après le framebuffer laissé par le firmware, qu'on ne sait pas encore conserver |
| **DRM-KMS** (MediaTek `mtk-drm`, pas de rendu 3D) | **fonctionnel** (mode fixé par ChromeOS) | **expérimental** | nécessite le patch display quigon (25 fichiers) ; aucune compilation testée ; panneau eDP sans binding |
| **Panneau eDP intégré** | **fonctionnel** | **expérimental** | en mainline, le nœud `edp-panel` n'a pas de binding et aucun driver ne s'y lie (voir `TARKIN-DT-VALIDATION.md` §3.8) |
| **Panfrost (drm/panfrost)** | **indisponible** | **expérimental** | absent du noyau ChromeOS ; en mainline, verdict **B** : probable, non démontré |
| **Accélération Mali via kbase + blob** | **expérimental** | **indisponible** | nécessite le blob de la version kbase exacte (`r54p1`) ; non testé ici, et mainline n'a pas kbase du tout |
| **Mesa `panfrost` (GLES)** | **indisponible** | **expérimental** | Mesa exige un render node DRM ; le noyau ChromeOS n'en expose pas |
| **Mesa `panfrost` (GL desktop)** | **indisponible** | **expérimental** | même raison ; GL 3.1 est le maximum annoncé par Mesa sur G57, non mesuré ici |
| **Vulkan (panvk)** | **indisponible** | **indisponible** | driver Vulkan de Mesa expérimental, jamais testé ici, et sans render node sur ChromeOS. **Aucune promesse** |
| **Wayland (compositeur logiciel)** | **fonctionnel avec limites** | **expérimental** | le compositeur peut tourner sur llvmpipe ; sans KMS validé en mainline, pas de sortie écran |
| **XFCE** | **fonctionnel avec limites** | **expérimental** | session minimale, rendu logiciel ; c'est la session de référence du projet |
| **KDE Plasma** | **expérimental** | **indisponible** | exige une composition GPU ou un llvmpipe très rapide ; non testé |
| **GNOME** | **expérimental** | **indisponible** | idem, et GNOME 4x refuse de démarrer sans accélération dans certaines configurations |
| **Hyprland** | **indisponible** | **indisponible** | exige un contexte OpenGL accéléré (WL/EGL) ; refus explicite au démarrage sans GPU accéléré |
| **Décodage vidéo matériel** | **fonctionnel** (via ChromeOS : le board active `&scp`, le driver est `=y`) | **indisponible** | deux séries non mergées (vcodec, SCP) **et** le firmware `scp.img` non redistribuable ; voir `HARDWARE-VIDEO-DECODING.md` §4 |
| **Jeux 3D** | **indisponible** | **indisponible** | découle des lignes précédentes ; non testé |

## 3. Ce que cette matrice ne dit pas

* Elle ne dit **pas** que le mainline « marchera » : presque toutes ses cellules
  sont **expérimental**, c'est-à-dire non démontré.
* Elle ne dit **pas** que le noyau ChromeOS est « mauvais » : il est
  **fonctionnel** pour l'affichage, il est simplement fermé à Mesa.
* Elle ne classe **pas** les sessions par confort. Voir `docs/SESSIONS.md` pour
  l'échelle et le garde-fou qui refuse une session GL sans render node.
* Elle ne remplace pas `docs/GRAPHICS.md`, qui contient la démonstration
  technique (configuration du noyau ChromeOS, interfaces DRM, chaîne de preuve).

## 4. Comment une cellule changerait de libellé

Une cellule ne passe de **expérimental** à **fonctionnel** que par une mesure
faite sur un CM1406, consignée avec sa commande et sa sortie. Les mesures
attendues sont dans `docs/GPU-COMPATIBILITY.md` §5 (GPU) et, pour l'affichage,
dans la procédure de `docs/BOOT-SELECTION.md` (démarrage USB réversible).

Une cellule ne passe **jamais** de *indisponible* à *fonctionnel* par un
changement de configuration : il faudrait un autre noyau (Pannefrost sur
ChromeOS) ou un autre driver (kbase sur mainline), et aucun des deux n'est dans
ce dépôt.

## 5. Le garde-fou, dans le code

`scripts/install-session.sh` refuse d'installer une session qui demande OpenGL
lorsqu'aucun render node n'est présent, et `rootfs/usr/local/bin/tarkin-session-info` mesure le
renderer au lieu de le déclarer. Les tests correspondants
(`tests/test-sessions.sh`) vérifient ces deux comportements, y compris qu'aucune
session n'est appelée « accélérée » dans le catalogue.
