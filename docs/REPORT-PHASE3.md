# Rapport de phase 3 — noyau mainline MT8189, GPU Mali-G57, amorçage expérimental

> **Historical document.** This records what was decided and built during
> phase 3. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


**Version 1.02** — suite des phases 1 et 2, qui restent intactes. Aucun correctif
antérieur n'est annulé. Le noyau qui fait booter la machine aujourd'hui n'est pas
modifié : tout ce que cette phase ajoute vit dans une branche et un emplacement
séparés, et ne s'active que sur commande explicite.

Même règle de preuve que les rapports précédents :

| Niveau | Signification |
|---|---|
| **Prouvé** | vérifié par une source citable (arbre amont, DTS, APKBUILD, code du noyau) |
| **Testé** | exécuté par les suites hors-ligne du dépôt |
| **Attendu** | découle du matériel et du code, mais n'a tourné sur aucun CM1406 |
| **Non fait** | hors de portée aujourd'hui, ou refusé volontairement |

> **Aucun noyau mainline n'a été compilé ni démarré sur un CM1406 pendant cette
> phase.** Les tests matériels correspondants existent, sont séparés, et sortent
> en code 78 (« non tenté ») quand le noyau ChromeOS est celui qui tourne.

---

## 1. Réponse courte aux huit points de la demande

| # | Demande | Réponse |
|---|---|---|
| 1 | Étude du mainline MT8189 + matrice | **fait** : `docs/KERNEL-MAINLINE.md`. Verdict : MT8189 **n'est pas** dans torvalds ; il n'existe qu'en séries postées + `mt8189.dtsi` des EVK Genio v3. La matrice compare ChromeOS 6.6, mainline, linux-next, et l'expérimental. |
| 2 | Branche indépendante, compilation séparée | **fait** : arbre `kernel/mainline/` autonome (série, fragment, scripts, FIT). Il ne touche ni `device/`, ni le noyau ChromeOS, ni ses modules. |
| 3 | Étude sérieuse Panfrost | **fait** : `docs/GPU-PANFROST.md`, chaîne de preuve complète. GLES 3.1 atteignable **si** le noyau lie `mediatek,mt8189-mali` ; **Vulkan non**, et non revendiqué. |
| 4 | Amorçage expérimental sans modifier le firmware | **fait** : `docs/BOOT-SELECTION.md` + `scripts/kernel-select.sh`. Slot p3, FIT signé, priorité armée à la main, retour arrière en une commande. |
| 5 | Comparaison avec le projet Arch | **fait** : `docs/VS-ARCH.md`, avec la séparation noyau / espace utilisateur / méthode d'installation. |
| 6 | Architecture graphique multi-bureaux | **fait** : `docs/SESSIONS.md` + `scripts/install-session.sh`. KDE/GNOME/Hyprland sont **refusés en code** sans nœud de rendu. |
| 7 | Tests noyau/DTB/modules/ABI/GPU/DRM/… | **fait** hors-ligne : `tests/test-kernel-mainline.sh` (15 cas), `tests/test-sessions.sh` (9 cas), cas matériels `mainline-*` ajoutés à `tests/test-hardware.sh`. |
| 8 | Livrables | **fait** : branche stable intacte, arbre expérimental, docs, tests, rapport, artefact de release distinct. |

---

## 2. La question centrale : « est-ce que le mainline peut démarrer ? »

Réponse honnête, en trois temps.

**a) Ce qui manque est identifié, et ce n'est pas le GPU.**
Le point bloquant est le **device tree de la board**. Le fichier de la machine
s'appelle `mt8189-skywalker-tarkin.dts`, il vit dans l'arbre ChromeOS 6.6, et
**aucun `mt8189*.dtb` n'existe dans le `Makefile` de torvalds**. Un noyau
mainline sans DT de board ne démarre pas, même parfaitement compilé.

**b) Ce qui existe déjà en amont est réel mais partiel.**
Pinctrl est fusionné depuis 2025. Les séries horloges (v6), DRM/DSI, SMI, PCIe
et ASoC sont postées, pas fusionnées, et la série horloges exclut explicitement
le multimédia et le graphique. Les EVK Genio 520/720 (v3) apportent un
`mt8189.dtsi`, ce qui donne un socle de SoC — pas une board.

**c) Ce que ce dépôt fait de cette réponse.**
Il ne prétend pas avoir résolu le problème. Il prépare tout ce qui est
préparable (série de patches nommée, fragment de config commenté, outil
d'extraction du DT de la board, packaging FIT avec contrôle du `compatible`),
et il s'arrête au seul endroit où il faut la carte : la compilation et le boot.

**Condition d'arrêt, écrite d'avance :** trois tentatives documentées échouées
à l'étape 1 (DT extrait, noyau compilé, FIT signé, un boot, pstore lu) ⇒ le
mainline reste expérimental, sans promotion, avec les raisons consignées. C'est
l'état actuel : zéro tentative, donc zéro promotion.

---

## 3. GPU : ce qui est prouvé, ce qui ne l'est pas

**Prouvé par les sources :**
- l'identifiant matériel `0x9093` correspond à un **Mali-G57**, architecture
  Valhall v9, Job Manager ;
- Mesa liste le G57 comme conforme **GLES 3.1 / GL 3.1** ;
- la colonne Vulkan de Mesa est **vide** pour Valhall v9 en amont : seule une
  implémentation issue des forks KBase existe, et elle est exclue par les règles
  du projet (on ne présente pas KBase comme compatible Panfrost) ;
- le noyau livré expose `CONFIG_MALI=y` (KBase, plateforme `mediatek`) et **pas**
  `CONFIG_DRM_PANFROST` ⇒ `/dev/mali0`, aucun `/dev/dri/renderD128`.

**Ce qu'il faudrait côté noyau, et qui n'est pas fait ici :**
`compatible = "mediatek,mt8189-mali"` lié à `mediatek_mt8370_data`, l'horloge
`clk-mt8189-mfg` avec runtime PM (couper `CLK_MFG_BG3D` avec le domaine éteint
donne une SError), les domaines MFG0 > MFG1 > MFG2/MFG3 dans cet ordre, les OPP
390–1100 MHz, `mali-supply = <&vproc1>`, et un SRAM fixé à 900 mV faute de
coupleur IOC.

**La règle que le dépôt s'impose.** Un GPU n'est déclaré fonctionnel que si les
trois conditions sont réunies **et mesurées** :

1. `renderD128` existe ;
2. `tarkin-gpu-check --json` rapporte `drm_render_node` **et** `gpu_model` lus
   depuis le pilote ;
3. un vrai client de rendu réussit (`eglinfo -B` ou `glmark2-es2-drm`), avec un
   `egl_renderer` contenant `Panfrost`.

Un nœud DT qui déclare le `compatible` ne franchit aucune des trois. C'est
pourquoi `tests/test-hardware.sh` ne conclut jamais sur un nœud, et pourquoi
`rootfs/usr/local/bin/tarkin-session-info` lit `/dev` et Mesa, jamais
`/proc/device-tree`.

---

## 4. Amorçage expérimental : ce qui est garanti, et comment

| Garantie | Mécanisme |
|---|---|
| le noyau stable n'est pas remplacé | le noyau expérimental vit sur la partition **p3**, jamais sur p1 |
| le firmware n'est pas modifié | aucune écriture hors GPT et partition 3 ; pas de `crossystem` en écriture |
| l'eMMC interne n'est pas touchée | `tarkin_is_safe_usb_disk` refuse tout disque non-USB, et tout disque qui n'est pas une clé Tarkin |
| on revient en arrière | `--restore` remet p1 à `15 / 1 / 1` et p3 à `4 / 1 / 1` |
| pas de gel de la machine | `--flags 0`, jamais `--flags 1` |
| pas de boot perdu | p3 n'est jamais marquée « successful » ⇒ Depthcharge retombe sur p1 après échec |
| on sait pourquoi ça a échoué | `pstore` + `--log` |

Le détail, y compris la contrainte de signature (clés de développeur, kernel
re-signé par `futility`, taille ≤ 64 Mio, `--flags 0` obligatoire), est dans
`docs/BOOT-SELECTION.md`.

---

## 5. Sessions graphiques : l'échelle, et le verrou

`docs/SESSIONS.md` décrit six marches. Les trois dernières (KDE, GNOME,
Hyprland) sont **refusées en code** :

```
$ sudo scripts/install-session.sh --session kde
[-] --session kde is not available on this kernel.
    Plasma needs OpenGL and a working compositor (KWin).
    Right now there is no /dev/dri/renderD* node, ...
    What works today:  --session console | sway | xfce | desk-min
```

Ce n'est pas une limitation documentaire, c'est un test qui échoue si le verrou
disparaît (`tests/test-sessions.sh`, `tests/test-gpu.sh`). La marche 0 (console)
est validée sur la machine ; les marches 1–3 sont installables mais **non
vérifiées** ici ; les marches 4–5 ne s'ouvriront que si le noyau expose Panfrost,
et le jour où ce sera vrai, la même commande les installera sans changement.

---

## 6. Tests

| Suite | Cas | Ce qu'elle protège |
|---|---|---|
| `tests/test-kernel-mainline.sh` | 15 | géométrie des slots, ligne de commande (panic/watchdog/clk_ignore_unused), fragment de config, **le vérificateur de config échoue vraiment** sur un symbole manquant ou renommé, contrôle du `compatible` dans le DTB, validateur DTS indépendant (`dtc` absent), `kernel-select` ne touche jamais p1, refus d'un FIT non vérifié, aucun noyau/FIT committé, aucun boot ni Vulkan revendiqué, `kernel-sync` ne supprime pas les modules expérimentaux |
| `tests/test-sessions.sh` | 9 | échelle documentée dans l'ordre, verrou GL en code, `desk-min` sans compositeur, `tarkin-session-info` rend un JSON valide et conclut `software` sans GPU, aucun paquet Mesa inexistant en Alpine |
| `tests/test-hardware.sh` | 19 | les 14 cas de phase 2 + `mainline-boot`, `mainline-drm`, `mainline-gpu`, `mainline-usb`, `mainline-suspend` ; sortie 77 hors carte, **78** quand la condition n'est pas remplie (jamais PASS) |

Total hors-ligne : **12 suites, 150 cas**, tous verts. `shellcheck -S warning -x`
propre sur l'ensemble des scripts, y compris les nouveaux.

Deux bugs réels ont été trouvés par ces tests pendant l'écriture, et corrigés :
`tarkin_ml_kernel_config_ok` lisait `SYM=VAL` avec `read -r sym val`, ce qui
laissait `val` vide pour **tous** les symboles (le contrôle était toujours
négatif, donc inutile) ; et le statut de `kernel-select.sh` comparait des
entiers vides avec `-gt` sous `2>/dev/null`, ce qui transformait une erreur en
silence.

---

## 7. Ce qui reste non fait, et pourquoi

| Non fait | Raison |
|---|---|
| compilation d'un noyau mainline | pas de toolchain aarch64 croisée, pas d'arbre noyau de 6 Go, et surtout pas de `mt8189-tarkin.dts` |
| extraction du DT de la board | lecture de `/sys/firmware/fdt` **sur la machine** ; l'outil existe, il n'a pas tourné |
| boot mainline | dépend de la ligne précédente |
| validation GPU réelle | dépend du boot |
| suspend, vidéo matérielle | dépendent du boot, et la vidéo n'a même pas de pilote amont |
| audio sur mainline | pas de pilote machine `mt8189-rt5650` en amont : le cas le **moins** certain de la pile |
| KDE/GNOME/Hyprland | verrouillés tant qu'il n'y a pas de nœud de rendu |

Aucune de ces lignes n'est présentée comme « presque faite ».

---

## 8. État des livrables

- branche stable : `arena/928e7073-postmarketOS-sur-google-Tarkin`, intacte,
  suites vertes, release 1.01 conservée ;
- arbre expérimental : `kernel/mainline/` (bibliothèque, 7 séries, 1 patch RFC,
  fragment de config, 5 scripts) + `scripts/kernel-select.sh` +
  `install/install-usb.sh --kernel-slot` ;
- documentation : `KERNEL-MAINLINE.md`, `GPU-PANFROST.md`, `BOOT-SELECTION.md`,
  `SESSIONS.md`, `VS-ARCH.md`, ce rapport, et les renvois dans `GRAPHICS.md`,
  `ARCHITECTURE.md`, `INSTALL.md`, `README.md` ;
- release : 1.02, artefact distinct de 1.01 (`dist/postmarketOS-CM1406-1.02.tar.gz`).

**La phrase qui résume la phase :** le mainline MT8189 n'est pas une question de
volonté, c'est une question de device tree de board ; le GPU n'est pas une
question de Mesa, c'est une question de `compatible` dans le noyau ; et rien de
tout cela n'est déclaré avant d'être mesuré.
