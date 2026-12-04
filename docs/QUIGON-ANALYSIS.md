# QUIGON-ANALYSIS — étude fichier par fichier du port MT8189 de quigon

> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

> Objet : établir **ce que le port quigon apporte réellement**, sur quel noyau, et
> ce qui est transposable au Tarkin (ASUS CM1406). Chaque ligne est référencée à
> un fichier et à un commit ; rien ici n'est repris d'un rapport antérieur sans
> avoir été revérifié dans le dépôt.
>
> Ce document ne prétend pas que le port quigon fonctionne, ni qu'il fonctionnera
> sur le Tarkin. Il établit ce qu'il contient.

## 0. Ce qui a été audité, et comment

| Élément | Valeur vérifiée | Preuve |
|---|---|---|
| Dépôt quigon | `zoan37/lenovo-slim3-chromebook-omarchy` | clone local |
| Commit | `27ba99f` | `git -C /tmp/q rev-parse HEAD` |
| Licence | MIT (fichiers de patch inclus) | `LICENSE` du dépôt |
| Corpus copié | 11 patches + 16 DTS, verbatim | `patches/quigon/PROVENANCE.txt` (SHA-256 + taille) |
| Noyau cible du port | `7.3.0-rc6-next-20261008` | `uname` du rapport quigon, cohérent avec les index de blob (§2) |
| Noyau ChromeOS d'origine | `6.6.147` | `docs/KERNEL-MAINLINE.md` §versions, revérifié sur le DTS |

Deux outils du dépôt rendent cet audit rejouable sans moi :

* `kernel/mainline/lib-patchcheck.py --base` vérifie que les empreintes pré-image
  enregistrées dans `patches/BASE-EVIDENCE.txt` correspondent encore aux patches
  présents. Si un patch est modifié, l'analyse ci-dessous est invalidée et le test
  échoue.
* `kernel/mainline/lib-patchcheck.py --chain` vérifie que les patches
  s'empilent réellement les uns sur les autres (§2).

## 1. Les patches, un par un

Chiffres obtenus par `grep -c '^+' / '^-'` sur chaque fichier : ordre de grandeur,
pas métrique de qualité.

### 1.1 `mainline-mt8189-gpu.patch` — 69 ajouts, 5 suppressions, 5 fichiers

| Fichier | Ce qui est fait | Fonction / objet |
|---|---|---|
| `drivers/clk/mediatek/clk-mt8189-mfg.c` | **nouveau** : le contrôleur de clock MFG (registres `mfgcfg`, 1 porte `CLK_MFG_BG3D`), `mtk_clk_desc`, `of_device_id`, `module_platform_driver` | probe/sonde complète |
| `drivers/clk/mediatek/Kconfig`, `Makefile` | ajoute `CLK_MT8189_MFG` | — |
| `include/dt-bindings/clock/mediatek,mt8189-clk.h` | ajoute l'identifiant `CLK_MFG_BG3D` | — |
| `drivers/gpu/drm/panfrost/panfrost_drv.c` | ajoute **une ligne** : `{ "mediatek,mt8189-mali", &mediatek_mt8370_data }` | table `dt_match[]` |

**Point critique.** Ce patch ne modifie pas `panfrost_gpu.c` : il ne touche
**aucune** table d'identification GPU. Le GPU est identifié comme partout
ailleurs, par le registre `GPU_ID` lu au probe (`panfrost_gpu_init`), et comparé
aux `gpu_id` de `panfrost_gpu.c`. La seule chose que le compatible fait, c'est
**choisir une configuration** dans `panfrost_drv.c` — nombre de supplies, nombre
de power domains, quirks. C'est exactement la distinction que le brief impose :
on ne force pas un identifiant, on déclare comment se comporte la plateforme.

**Ce que la configuration choisie (`mediatek_mt8370_data`) implique** :

```
.num_supplies = ARRAY_SIZE(default_supplies) - 1,   /* 2 : mali + sram */
.num_pm_domains = 2,  pm_domain_names = mediatek_pm_domains  /* "core0","core1" */
.gpu_quirks = BIT(GPU_QUIRK_FORCE_AARCH64_PGTABLE),
```

Donc, pour que ce patch soit *cohérent*, le DTS doit fournir : deux supplies
(`mali-supply` + `sram-supply`), deux power domains nommés `core0`/`core1`, et
le GPU doit être un Valhall JM (sinon `FORCE_AARCH64_PGTABLE` n'a pas de sens).
Notre DTS fournit bien deux power domains et un OPP table, mais **pas**
`sram-supply` : voir `docs/GPU-COMPATIBILITY.md`, point manquant n°1.

Confiance : **élevée** sur le contenu (patch court, lu intégralement) ;
**moyenne** sur la justesse du mapping `mt8189 -> mt8370_data` (aucun document
MediaTek ne le dit, seule l'expérience quigon le soutient).

### 1.2 `mainline-panfrost-mt8189-suspend.patch` — 66 ajouts, 3 fichiers

Remplace le mapping précédent par une configuration propre :

```
mediatek_mt8189_data = {
    .num_supplies = ARRAY_SIZE(default_supplies) - 1,
    .num_pm_domains = 2, .pm_domain_names = mediatek_pm_domains,
    .pm_features = 0,                 /* ni clock ni regulator en veille */
    .gpu_quirks = BIT(GPU_QUIRK_FORCE_AARCH64_PGTABLE),
};
```

et ajoute `panfrost_pm_domains_hold()`, plus un bit `GPU_PM_DOMAINS_FOR_CLK`
dans `enum panfrost_gpu_pm`.

**La raison est physique et vérifiable dans notre propre DTS** : la porte
d'horloge MFG (`mfgcfg` à `0x13fbf000`) est à l'intérieur du domaine de
puissance MFG1. Couper l'horloge *après* avoir coupé le domaine signifie écrire
dans un registre non alimenté ; la remettre *avant* de rallumer le domaine
produit la même faute. `pm_features = 0` supprime le problème en ne faisant, en
veille système, qu'un runtime-suspend (comme une période d'inactivité).

**Dépendance dure** : ce patch modifie le `mediatek_mt8189_data` créé par...
lui-même, mais son contexte de `dt_match[]` est celui produit par 1.1
(pré-image `5a44b7ca0`). Il faut donc appliquer 1.1 puis 1.2. **Vérifié par
`--chain`.**

### 1.3 `mainline-mt8189-display.patch` — 2682 ajouts, 65 suppressions, 24 fichiers

Le plus gros morceau, et celui qui contient le plus de code nouveau, pas seulement
de l'intégration :

| Fichier | Rôle | Nouveau ? |
|---|---|---|
| `drivers/gpu/drm/mediatek/mtk_dvo.c`, `mtk_dvo_regs.h` | pont DVO vers eDP (MT8189 n'a pas de DSI câblé sur cette base) | **oui** |
| `drivers/phy/mediatek/phy-mtk-edp.c` | PHY eDP | **oui** |
| `drivers/soc/mediatek/mt8189-mmsys.h` | descripteurs de routes du pipeline | **oui** |
| `drivers/clk/mediatek/clk-mt8189-mmsys.c` | clock MMSYS | **oui** |
| `mtk_disp_ovl.c`, `mtk_disp_rdma.c`, `mtk_dp.c`, `mtk_drm_drv.c`, `mtk_crtc.c`, `mtk_ddp_comp.*`, `mtk-mmsys.c`, `mtk-mutex.c` | intégration MT8189 | modifiés |

Conséquences pour nous :

* c'est **le** patch qui rend l'affichage possible en mainline ; sans lui, le
  bloc `mmsys`/`dvo`/`edp_tx` de notre DTS décrit du matériel que rien ne pilote ;
* il n'existe **aucun binding upstream** pour le nœud `edp-panel` utilisé par le
  DTS quigon (le nœud `panel { compatible = "edp-panel" }`) : le nom est un
  marqueur local, pas un `compatible` documenté. Il n'est donc pas validable par
  `dt-validate`, seulement par lecture ;
* il dépend des clocks système (§1.9) : les fichiers qu'il crée utilisent
  `CLK_TOP_*` et `CLK_APMIXED_*` fournis par la série 20-clocks.

Confiance : **élevée** sur l'inventaire, **faible** sur la portabilité : 24
fichiers, dont plusieurs en cours de refonte upstream (`mtk_dp.c` a changé
depuis), signifient une réécriture de contexte à chaque rebase.

### 1.4 `mainline-mt8189-gpu-ref-mux-mainpll.patch` — 8 ajouts, 1 fichier

Touche `clk-mt8189-topckgen.c`, fichier **créé par la série 20-clocks**. Pré-image
`6ed766111`, fichier absent de master aujourd'hui. Sans la série, ce patch ne
s'applique pas — vérifié par `--chain` (« base », pas « break » : c'est le premier
à toucher ce fichier dans notre pile).

Rôle : l'horloge MFG doit être prise sur `MAINPLL` et non sur l'horloge de
référence par défaut, sinon la fréquence de consigne de la table OPP ne
correspond pas à la fréquence réelle. C'est un correctif de fréquence, pas de
compatibilité.

### 1.5 `mainline-mt8189-smi-bus-sel.patch` — 6 ajouts, 1 fichier

Touche `drivers/memory/mtk-smi.c` (attention : **ancien chemin** ; master a
déplacé le fichier en `drivers/memory/mediatek/mtk-smi.c`, d'où le 404 sur ce
chemin lors de la vérification). Ajoute une sélection de bus pour MT8189.
Pré-image `8c4606cbd` ≠ master (`66bc2289f`).

### 1.6 `mainline-mt8189-rdma-golden.patch` — 22 ajouts, 1 fichier

`mtk_disp_rdma.c` : valeurs « golden » du RDMA (offsets de réglage fins).
S'applique **après** le patch display (`--chain` le confirme : base
`c9d41d75e` = sortie de 1.3).

### 1.7 `mainline-mtk-crtc-route-priv.patch` — 5 ajouts, 1 fichier

`mtk_crtc.c` : accès aux données de route privées. **Rupture de chaîne
mesurée** : le patch attend la pré-image `4ae389bfd`, alors que
`mainline-mt8189-display.patch` laisse `216901410`. Conclusion : il a été écrit
**avant** une révision du patch display, pas après. On ne peut pas empiler
1.3 puis 1.7 tel quel : il faut soit régénérer 1.7 sur la sortie de 1.3, soit
vérifier que le hunk est déjà contenu dans 1.3. **C'est une action à faire avant
tout build**, et `mainline-patch.sh --check` la signalera.

### 1.8 `mainline-mtk-wdt-{arm-at-boot,stop-in-sleep}.patch` — 27 + 7 ajouts

Deux patches sur `drivers/watchdog/mtk_wdt.c`, et **nouvelle rupture de chaîne** :
`stop-in-sleep` attend `3b5b0d281`, `arm-at-boot` laisse `b040220c1`. Deux
écritures concurrentes du même fichier, à deux moments différents. Le second
(apparemment basé sur une version *plus ancienne* que la pré-image du premier)
doit être régénéré.

`arm-at-boot` ajoute un `module_param` `start_timeout` : c'est ce que notre
ligne de commande utilise (`mtk_wdt.start_timeout=31`). Si le paramètre n'est pas
présent, le noyau ignore silencieusement l'argument — pas d'erreur, juste pas de
watchdog armé tôt. À vérifier dans le binaire avant de compter dessus.

### 1.9 `mainline-mt8189-suspend.patch` — 173 ajouts, 9 fichiers, dont 4 DTS

Trois hunks de drivers utiles, quatre fichiers DTS **qui ne nous concernent pas** :

* `mtk_dp.c`, `pcie-mediatek-gen3.c`, `xhci-mtk.{c,h}`, `mt8189-pm-domains.h` :
  correctifs de veille. `mt8189-pm-domains.h` a la **même empreinte que master**
  (`c28b9460c`) — la seule preuve directe que ce fichier-là n'a pas bougé ;
* `mt8189-quigon-all.dts`, `mt8189-quigon-{suspend,usb}.dtsi`,
  `mt8189-quigon.dts` : **matériel d'une autre carte**. Ils sont retirés à
  l'application (`mainline-patch.sh --no-dts`).

**Rupture de chaîne** : sur `pcie-mediatek-gen3.c`, ce patch attend une
pré-image `e2fb6e372` (= master aujourd'hui), alors que
`mainline-pcie-gen3-chromeos-init.patch` laisse `cfa8fb72e`. Les deux touchent le
même fichier avec deux bases différentes : l'un des deux doit être rebasé. Le
`--chain` le prouve ; ORDER.md l'ordonne pour que le conflit apparaisse au bon
endroit et pas au milieu d'un build de 40 minutes.

### 1.10 `mainline-pcie-gen3-chromeos-init.patch` — 18 ajouts, 1 fichier

`pcie-mediatek-gen3.c` : réutilise l'initialisation « ChromeOS » du contrôleur
(valeurs MediaTek de la 6.6). C'est ce qui fait fonctionner le `mediatek,generic-tphy-v2`
de notre DTS au lieu du v3, dont quigon rapporte un gel dur du SoC. Pré-image =
master ; donc écrit récemment.

### 1.11 Les patches quigon **non** repris

Le dépôt quigon contient 16 DTS et une trentaine de patches. Ceux qui ne sont
pas dans notre pile, et pourquoi :

| Sujet | Pourquoi il est hors périmètre |
|---|---|
| HDMI, USB-C DisplayPort, DP-altmode | pas nécessaires pour console + panneau + GPU ; chacun ajoute un driver complet à relire |
| IT61620 (convertisseur HDMI) | matériel quigon, absent du Tarkin |
| NAU8825 / machine driver audio | le Tarkin a un RT5650 ; le driver machine n'est pas transposable |
| Bluetooth (MT7922 vs MT7925) | parties radio différentes entre quigon et Tarkin, aucune preuve de compatibilité |
| caméra, capteurs | le Tarkin n'en a pas d'exploitables et ce n'est pas l'objet |
| chargeur, thermal zones de quigon | valeurs d'une autre carte |

Aucun de ces patches n'est « supprimé » : ils restent dans le dépôt quigon, et
`docs/TARKIN-DT-VALIDATION.md` dit pourquoi on ne les traduit pas.

## 2. Preuve que la pile est (ou n'est pas) empilable

`lib-patchcheck.py --chain` lit les lignes `index <pré>..<post>` de chaque patch ;
si la pré-image d'un patch n'est pas la post-image du précédent sur le même
fichier, la chaîne est rompue **mécaniquement**.

Résultat brut sur les 11 patches (ordre décroissant de dépendance) :

| Fichier | Patch | Pré attendue | Produite par | État |
|---|---|---|---|---|
| `mtk_wdt.c` | `wdt-stop-in-sleep` | `3b5b0d281` | `wdt-arm-at-boot` `b040220c1` | **rompu** |
| `pcie-mediatek-gen3.c` | `mt8189-suspend` | `e2fb6e372` | `pcie-gen3-chromeos-init` `cfa8fb72e` | **rompu** |
| `mtk_dp.c` | `mt8189-display` | `f656b85b8` | `mt8189-suspend` `37ecc2baa` | **rompu** (ordre inverse) |
| `mtk_crtc.c` | `mtk-crtc-route-priv` | `4ae389bfd` | `mt8189-display` `216901410` | **rompu** |
| `Kconfig`, `Makefile`, `panfrost_drv.c`, `mediatek,mt8189-clk.h` | `mt8189-gpu` vs `mt8189-display` | — | — | rompu si ordre alphabétique, **résolu** en ordonnant gpu avant display et en gardant l'ordre de `ORDER.md` |

**Ce que cela signifie concrètement** : la suite de patches quigon n'est pas une
pile applicable telle quelle. Certains patches sont indépendants (fichiers
disjoints) et peuvent être appliqués dans n'importe quel ordre ; d'autres se
contredisent. Le rôle de `mainline-patch.sh` est de refuser au lieu de produire
un demi-noyau, et le rôle de `ORDER.md` de donner l'ordre qui minimise les
ruptures. Trois rebases sont nécessaires, listés ci-dessous.

### Rebases requis avant tout build

1. `mtk-crtc-route-priv` sur la sortie de `mt8189-display` (ou fusion dans le
   patch display).
2. `wdt-stop-in-sleep` sur la sortie de `wdt-arm-at-boot`.
3. `mt8189-suspend` : hunk `pcie-mediatek-gen3.c` réordonné ou rebasé par
   rapport à `pcie-gen3-chromeos-init`.

Ces trois rebases sont des **modifications de patches tiers**, donc datées, et
notées dans `PROVENANCE.txt` comme « dérivé », jamais comme « identique ».

## 3. Base du port : quelle version de départ choisir

Le port quigon est `7.3.0-rc6-next-20261008`. Reste à savoir *sur quoi* il a été
coupé. `patches/BASE-EVIDENCE.txt` enregistre, fichier par fichier,
l'empreinte pré-image du patch et l'empreinte du fichier dans master au
2026-11-29 :

* **3 fichiers identiques** à master : `mtk_disp_rdma.c` (avant rdma-golden),
  `pcie-mediatek-gen3.c` (avant le patch chromeos-init), `mt8189-pm-domains.h` ;
* **20 fichiers différents**, et ce ne sont pas des fichiers quelconques : à
  chaque fois, ce sont les fichiers que **les séries MT8189 en review**
  modifient (clocks, display, smi, panfrost) ou des fichiers créés par ces
  séries.

Conclusion mesurée, pas supposée : **le port est coupé sur une base qui contient
déjà les séries 20-clocks / 40-display / 70-smi**, pas sur un `linux-next` nu.
Les fichiers « identiques » sont précisément ceux que ces séries ne touchent pas.

Trois options, avec leur coût :

| Option | Base | Coût | Risque |
|---|---|---|---|
| **A** | `linux-next` (tag du jour) | réappliquer les séries + 11 patches + 3 rebases + rebases des séries sur le tag | le plus fidèle, le plus lourd ; les séries changent toutes les deux semaines |
| **B** | `7.3.0-rc6-next-20261008` | réappliquer les séries telles que quigon les avait, puis les 11 patches | dépend d'un tag linux-next précis, non épinglable en SHA sans accès réseau au moment du build |
| **C** | arbre quigon lui-même | aucun patch à appliquer | ce n'est plus « construire depuis les sources MT8189 », c'est réutiliser un binaire d'autrui : rejeté |

**Décision : B**, avec `TARKIN_ML_BASE_TAG` surchargeable et un contrôle de
version explicite dans `mainline-fetch.sh` (il refuse une base dont le
`Makefile` ne dit pas `7.3.0-rc6`). Raison : c'est la seule base sur laquelle les
11 patches s'appliquent *sans* rebase des fichiers qu'ils modifient, et le seul
moyen d'avoir une chaîne reproductible sans dépendre d'un état de review
mouvant. Si le tag n'existe plus (les tags linux-next sont quotidiens), le script
échoue **en le disant**, il ne se rabat pas silencieusement sur master.

## 4. Ce que le DTS quigon dit du matériel, et ce qui ne se transpose pas

Le Tarkin et le quigon partagent le SoC et la carte-mère de référence : mêmes
adresses de contrôleurs, même PMIC, même EC. Ils **ne** partagent pas le câblage
des périphériques. Différences établies en comparant les deux arbres (l'outil
`lib-dtcompare.py` fait ce diff automatiquement) :

| Élément | Quigon | Tarkin | Source de la conclusion |
|---|---|---|---|
| codec audio | `realtek,rt5682s` @0x1a | **`realtek,rt5650`** @0x1a | `compatible` dans les deux DTS |
| interrupt du trackpad | GPIO 125 | GPIO 125 | identique |
| adresse du trackpad | 0x15 (Pixart) + 0x2c (Elan) | **0x2c (Elan) uniquement** | DTS Tarkin : le nœud 0x15 est `fail-needs-probe` |
| batterie (tunnel EC) | 0x0b | **0x0f** | DTS Tarkin : nœud @0b supprimé, @f ajouté |
| pavé tactile alimenté par | rail quigon | `pp3300_s3` | DTS Tarkin |
| carte Wi-Fi | MT7922 | **MT7925** | nomenclature ASUS / DTS |
| keymap du clavier | matrice obiwan v3.0 | **différente, inconnue** | voir §5 |
| USB-A | hub en DSP1..4 | **mêmes DSP**, GPIO 131 | DTS Tarkin |
| eDP | 4 lanes, swing 3 | **identique** | DTS Tarkin |

**Règle appliquée** : aucun nœud n'est copié de quigon vers le Tarkin. Les
valeurs viennent du DTS ChromeOS du Tarkin ; quigon ne sert qu'à savoir si une
fonction *existe* sur ce silicium. Chaque endroit où quigon a été suivi est
marqué `QUIGON:` dans `kernel/mainline/dts/mt8189-tarkin.dts`, avec la raison.

## 5. Les points où quigon ne peut pas nous aider

1. **Keymap du clavier.** Quigon fournit `linux,keymap` pour un obiwan v3.0 ; le
   Tarkin a une autre matrice. Un keymap faux donne un clavier qui « marche » et
   tape faux — pire qu'un clavier absent, parce que ça se croit validé. Notre DTS
   **omet** `linux,keymap` et le documente. Pour l'obtenir : extraire la matrice
   du firmware Tarkin (procédure en `docs/TARKIN-DT-VALIDATION.md` §5). Confiance
   dans le fait que le keymap quigon est inutilisable ici : **élevée** ;
   confiance dans la matrice Tarkin : **nulle**, on ne l'a pas.
2. **Codec audio.** Il n'existe pas de driver machine `mt8189-rt5650`. Quigon a dû
   en écrire un pour son NAU8825. Écrire l'équivalent pour le RT5650 est un
   travail de driver complet, hors du périmètre « console + panneau + GPU ».
3. **Veille (suspend).** Le patch suspend de quigon existe, mais ses hunks PCIe
   sont en conflit de base (§2). La veille n'est de toute façon **pas revendiquée**
   par ce projet.
4. **GPU.** Le mapping `mt8189-mali -> mediatek_mt8189_data` est une affirmation de
   quigon, pas une mesure sur Tarkin. Elle est traitée à part, dans
   `docs/GPU-COMPATIBILITY.md`, et n'est **pas** une preuve de compatibilité.

## 6. Ce qui reste incertain, et qui doit rester écrit

| Affirmation | Niveau de confiance | Ce qui la changerait |
|---|---|---|
| Le port quigon tourne sur obiwan | **élevée** (rapport + dépôt cohérent) | — |
| Le port tourne sur Tarkin | **nulle** : non testé | un boot réel |
| Base = `7.3.0-rc6-next-20261008` | **moyenne** (empreintes cohérentes, pas de tag vérifiable hors ligne) | un `git describe` sur un clone |
| `mt8189 -> mt8370_data` correct | **faible** | lecture du `GPU_ID` sur la machine |
| Le patch display suffit à l'affichage | **faible** | un build + un boot |
| Les 3 rebases suffisent | **moyenne** | application réelle ; `--chain` repassera à 0 rupture |
