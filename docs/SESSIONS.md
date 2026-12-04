# Sessions graphiques — de la console au bureau complet

> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

Ce document décrit **ce qui peut tourner à l'écran sur le CM1406, dans quel
ordre, et avec quel moteur de rendu**. Il ne promet rien : chaque marche de
l'échelle n'est déclarée disponible qu'après avoir été mesurée sur la machine.

Point de départ, mesuré : sur le noyau ChromeOS 6.6 livré, il n'y a **pas de
nœud de rendu DRM** (`/dev/dri/renderD128` absent), donc **aucune session ne
peut être accélérée par le GPU**. `docs/GPU-PANFROST.md` en donne la preuve et
la seule voie de sortie connue (noyau mainline + Panfrost). Tant que cette voie
n'est pas validée sur la machine, tout ce qui suit tourne sur le CPU.

---

## 1. L'échelle

Chaque marche est utilisable seule, et chaque marche peut être défaite par
`--session console`. On monte d'un cran à la fois, jamais deux.

| # | Session | Rendu | Ce qu'elle prouve | État |
|---|---------|-------|-------------------|------|
| 0 | `console` — cage + foot | direct, KMS | l'écran, le clavier, le pavé tactile fonctionnent sans serveur graphique | **validé sur la machine** |
| 1 | `desk-min` — X11 + xfwm4 + panneau | X11, sans compositeur | le serveur X démarre, les entrées et l'écran eDP sont bons | à valider |
| 2 | `sway` — wlroots | pixman (CPU) | un compositeur Wayland pur logiciel fonctionne | à valider |
| 3 | `xfce` + lightdm | X11 + pixman | un bureau complet, sans accélération | **expérimental**, greeter jamais vérifié ici |
| 4 | `sway` sur Panfrost | GLES (Mali-G57) | **la** marche matérielle : elle exige un noyau mainline | hors d'atteinte aujourd'hui |
| 5 | `kde`, `gnome`, `hyprland` | GLES obligatoire | des bureaux GL-only | **verrouillés** tant que la marche 4 n'existe pas |

Les marches 4 et 5 ne sont pas « prévues » : elles sont **conditionnées**. Le
script refuse d'installer une session GL-only si `/dev/dri/renderD*` est absent,
plutôt que d'installer un bureau qui affichera un écran noir. C'est un refus
volontaire, pas un manque.

## 2. Pourquoi cet ordre

- **La console d'abord** : elle ne dépend d'aucune bibliothèque graphique. Si
  elle casse, le problème est dans le noyau ou dans le disque, pas dans le
  bureau. C'est le point de retour.
- **X11 minimal ensuite** : X11 sait très bien fonctionner sans GL. Il sépare
  « l'affichage marche » de « le rendu 3D marche ». C'est la marche la plus
  utile pour diagnostiquer le panneau eDP.
- **Wayland logiciel après** : sway en `WLR_RENDERER=pixman` valide la pile
  Wayland (seatd, libinput, DRM) sans GL. Si sway marche en pixman mais pas en
  GLES, le problème est le pilote graphique, et rien d'autre.
- **Wayland GLES en dernier** : c'est la seule marche qui prouve réellement le
  GPU. Tout ce qui est en dessous peut être vert avec un GPU mort.

## 3. Comment on décide qu'une session « marche »

Une session n'est déclarée disponible que si **les trois** sont vrais, dans cet
ordre :

1. le service démarre et **reste** démarré 5 minutes (`rc-service tarkin-session status`) ;
2. une fenêtre s'affiche et répond (frappe au clavier, clic au pavé tactile) ;
3. `tarkin-session-info` rapporte le moteur attendu, et pour une session GLES :
   `verdict: hardware` **et** `egl_renderer` contenant `Panfrost`.

Un `dmesg` propre ne compte pas. Un nœud DT non plus.

```
$ tarkin-session-info
== Rendering on this machine
   kernel
     DRM card node    : /dev/dri/card0
     DRM render node  : /dev/dri/renderD128
     KBase (/dev/mali0): no
   Mesa
     DRI directory    : /usr/lib/dri
     panfrost_dri.so  : yes
     swrast (llvmpipe): yes
     Vulkan ICDs      : none
   a real EGL client
     renderer         : Mali-G57 (Panfrost)

   verdict: hardware
```

Sur le noyau actuel, la même commande dit `verdict: software`, avec
`KBase (/dev/mali0): yes` et `panfrost_dri.so : yes` — c'est-à-dire : Mesa est
installé, mais le noyau ne lui parle pas. Cette ligne est le résumé de toute la
phase 3.

## 4. Ce que chaque session coûte en mémoire

Le CM1406 a 4 Go (partagés avec le GPU). Rendus CPU compris :

| Session | Résident approximatif | Remarque |
|---------|----------------------|----------|
| `console` | ~120 Mo | cage + foot |
| `desk-min` | ~350 Mo | xfwm4 + panneau + terminal |
| `sway` (pixman) | ~450 Mo | + barre, fond d'écran |
| `xfce` | ~700 Mo | + lightdm, elogind, polkit |
| `kde` / `gnome` | > 1,5 Go | et en pratique inutilisable sans GL |

Ces chiffres sont des ordres de grandeur, pas des mesures : ils servent à
choisir, pas à prouver. Les mesures réelles sont dans `docs/REPORT-PHASE3.md`.

## 5. Les pièges déjà rencontrés

- **Un seul programme possède l'écran.** `install-session.sh` désactive
  `tarkin-console` avant d'activer autre chose, et inversement. Deux
  propriétaires = écran noir et logs dans deux fichiers différents.
- **`seatd` sans VT.** Il faut `seatd_opts="-s /run/seatd.sock"` ; sinon seatd
  essaie de prendre le VT de la console et le compositeur n'a plus de siège.
- **lightdm sur ce tableau est le point faible.** Le projet de référence
  rapporte un greeter noir. `--session xfce` le dit à l'installation, et
  `--session desk-min` existe précisément pour l'éviter.
- **Le panneau eDP est le seul écran.** Pas de HDMI à l'installation (les pins
  114–118 existent mais ne sont pas validés sur cette machine). Une session qui
  suppose deux écrans échouera.
- **Pas de Wayland sous ChromeOS-kernel sans pixman.** `WLR_RENDERER` est écrit
  dans `/etc/tarkin/console.env` à l'installation ; le forcer à `gles2` sur le
  noyau actuel donne un compositeur qui refuse de démarrer.

## 6. Commandes

```
sudo scripts/install-session.sh --list
sudo scripts/install-session.sh --session desk-min
sudo scripts/install-session.sh --session sway
sudo scripts/install-session.sh --session console      # retour arrière
tarkin-session-info                                    # ce qui rend vraiment
```

`--dry-run` montre ce qui serait installé sans rien changer.

## 7. Ce que ce document ne dit pas

Il ne dit pas que KDE ou GNOME « marcheront » un jour sur cette machine. Il dit
que **si** un noyau expose un jour un nœud de rendu Panfrost, la même commande
les installera, et que d'ici là elle les refuse. La différence entre les deux
phrases est exactement la règle de la phase 3 : on ne déclare pas, on mesure.
