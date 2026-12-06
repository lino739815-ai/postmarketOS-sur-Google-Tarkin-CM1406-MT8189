# GPU-COMPATIBILITY — le Mali-G57 du CM1406 est-il accélérable ?

> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

> Question posée : le GPU du Tarkin est-il compatible avec le driver Panfrost
> mainline et avec Mesa ? Réponse exigée : **A** compatibilité démontrée,
> **B** probable avec des éléments manquants, **C** non démontrée, **D**
> incompatibilité identifiée.
>
> ## Verdict : **B — probable, éléments manquants**
>
> Probable sur la foi de trois preuves indépendantes qui concordent ; pas
> démontrée, parce que rien de tout cela n'a été exécuté sur un CM1406, et parce
> qu'il manque au moins quatre éléments matériels que seul un boot peut fournir.
>
> Ce verdict **n'est pas** une promesse d'accélération. Le driver peut sonder et
> échouer ; Mesa peut ouvrir un contexte et rendre des artefacts ; un GPU détecté
> n'est pas un GPU correctement accéléré.

## 1. Ce qu'on ne fait pas, et pourquoi

Le brief est explicite : *ne jamais modifier les tables du driver pour forcer une
correspondance d'identifiant*. Ce document respecte cette règle, et le dépôt la
fait respecter mécaniquement :

* `kernel/mainline/scripts/mainline-patch.sh --check` échoue si un patch de la
  pile contient `GPU_MODEL(g57` ou touche `panfrost_gpu.c` ;
* le seul patch GPU de la pile (`mainline-mt8189-gpu.patch`) ajoute **une ligne**
  dans `dt_match[]` de `panfrost_drv.c` — une configuration de plateforme, pas un
  identifiant. Preuve : `docs/QUIGON-ANALYSIS.md` §1.1, et le patch lui-même,
  vérifiable par `--base`.

La différence est réelle, pas rhétorique :

| | forcé (interdit) | fait ici |
|---|---|---|
| où | `panfrost_gpu.c`, table `gpu_ids[]` | `panfrost_drv.c`, table `dt_match[]` |
| effet | un GPU inconnu est traité comme un autre modèle connu | le GPU est identifié normalement, seule la *configuration* de plateforme est choisie |
| si le GPU n'est pas celui attendu | fonctionne en apparence, corrompt la mémoire plus tard | le probe échoue proprement avec `-ENODEV` |

## 2. Les preuves, et leur portée

### 2.1 Contexte matériel

| Fait | Valeur | Source | Confiance |
|---|---|---|---|
| SoC | MediaTek MT8189 (Genio 520/720) | `compatible` du DTS ChromeOS, `docs/HARDWARE.md` | élevée |
| GPU annoncé | Mali-G57 MC2 (Valhall, 2 cœurs) | quigon (`docs/QUIGON-ANALYSIS.md`), nomenclature MediaTek | moyenne : pas de document constructeur local |
| Base de registres GPU | `0x13000000`, 16 KiB | DTS ChromeOS Tarkin | élevée |
| Interruptions | SPI 271 (job), 270 (mmu), 269 (gpu) | DTS ChromeOS Tarkin | élevée |
| Power domains | `MFG2`, `MFG3` (enfants de MFG1, enfant de MFG0) | DTS ChromeOS Tarkin + patch quigon | élevée |
| OPP | 390 → 1100 MHz, 19 points, rails `vproc1`/`vsram_proc1` | DTS ChromeOS Tarkin | élevée |

### 2.2 Le `GPU_ID` n'a pas été lu sur la machine

C'est le point central, et il est négatif : **le registre `GPU_ID` du CM1406 n'a
jamais été lu**. Tout ce qui suit repose sur des déductions, pas sur une mesure.

Ce que dit le code mainline (`panfrost_gpu.c`, `panfrost_gpu_init`) : le modèle
est déterminé par les champs `PRODUCT_MAJOR`/`MINOR`/`STATUS`/`VERSION` du
registre, comparés aux entrées `GPU_MODEL()` — et **aucune** entrée n'a
`0x9093` comme identifiant complet. Le commentaire d'en-tête de ce fichier est
sans ambiguïté : les IDs de Mali-G57 « are not present in the official ARM
documentation, and differ between revisions of the same model » — c'est-à-dire
que `0x9093` (la valeur citée dans la phase 3 et dans `docs/GPU-PANFROST.md`)
n'est pas une identité de modèle utilisable, mais au mieux une valeur de
révision.

**Conséquence** : on ne peut pas affirmer « le CM1406 a le même GPU que le
quigon » à partir d'un numéro. On peut seulement constater que le même SoC, au
même stepping, sur la même carte-mère, porte le même bloc graphique — ce qui est
une induction raisonnable, pas une preuve.

### 2.3 La chaîne de compatibilité, maillon par maillon

| Maillon | État | Preuve / manque |
|---|---|---|
| `compatible` dans un binding upstream | **absente** | `arm,mali-bifrost.yaml` (lu le 2026-11-29) liste `mediatek,mt8183/8183b/8186/8365/8195/8192/8188/8370`, **pas** `mediatek,mt8189-mali`. Le `compatible` est donc accepté par le driver (via `dt_match[]` du patch), pas par un schéma : `dt-validate` le signalera. |
| `arm,mali-valhall-jm` comme fallback | **présente** | le binding `arm,mali-valhall-jm.yaml` existe upstream et couvre les Mali-G57/76 « JM ». C'est le fallback de notre nœud, et il est correct *si* le GPU est bien un JM. |
| Configuration de plateforme | **fournie par patch** | `mediatek_mt8189_data` : 1 supply (`mali`), 2 power domains `core0`/`core1`, `FORCE_AARCH64_PGTABLE`, `pm_features = 0`. Cohérent avec le DTS. |
| `mali-supply` | **fournie** | `mt6359_vproc1_buck_reg`, renommé `buck_vgpu` pour que `mtk-regulator-coupler` ne casse pas le probe du PMIC (quigon, `QUIGON:` dans le DTS). |
| `sram-supply` | **volontairement absente, et c'est le choix mainline** | `default_supplies = { "mali", NULL }` dans master (vérifié le 2026-11-29) : `num_supplies = ARRAY_SIZE - 1 = 1`. Le DT ChromeOS active **deux** rails (`vproc1` + `vsram_proc1`) via `mtk-regulator-coupler` ; Panfrost mainline, lui, attend **un seul rail couplé** et laisse le coupleur gérer la SRAM. Notre DTS suit donc mainline : `mali-supply` seul, `vsram_proc1` fixé à 900 mV. Voir §4.2, qui est un vrai risque et non un détail. |
| Clocks | **fournies** | `mfgcfg` + `CLK_MFG_BG3D`, driver `clk-mt8189-mfg.c` (patch quigon), avec `.need_runtime_pm` puisque la porte est dans le domaine MFG. |
| Runtime PM | **préparé** | `pm_domains` + `opp` + `mali-supply` ; `pm_features = 0` évite le piège identifié par quigon (porte d'horloge dans le domaine). |
| Power domains (hiérarchie) | **fournie** | `MFG0 → MFG1 → {MFG2, MFG3}`, `domain-supply` sur MFG0/MFG1, `mediatek,smi = <&emicfg_ao_mem>` sur MFG1. |
| IRQ | **fournies** | 3 interruptions, noms `job`/`mmu`/`gpu` — l'ordre attendu par `panfrost_device`. |
| DRM / UAPI | **identique à Panfrost** | le nœud utilise le driver Panfrost standard : c'est le même `/dev/dri/renderD128`, le même `DRM_IOCTL_PANFROST_*`. Aucun driver propriétaire (KBase) n'est en jeu, et **KBase n'est pas compatible avec Mesa Panfrost** — ce projet ne prétend pas le contraire. |
| Mesa | **compatible si le GPU est un JM** | Mesa `panfrost` supporte Bifrost/Valhall JM. Si le `GPU_ID` révèle un stepping non géré, Mesa refusera d'ouvrir un contexte (`panfrost_open` → `drmIoctl(GET_PARAM)` puis vérification de la version). |
| Accélérateur non graphique | **n/a** | le VPU du MT8189 n'est pas traité ici, et n'a rien à voir avec Panfrost. |

## 3. Ce que « B » implique concrètement

Le verdict **B** signifie : la chaîne est complète *sur le papier*, avec
quatre-vingt-dix pour cent de ses éléments attestés par des sources
indépendantes, mais il manque les mesures qui transformeraient la probabilité en
démonstration. Les manques, nommés :

1. **`GPU_ID` non lu.** Sans lui, on ne sait pas si le GPU est un G57 JM géré, un
   stepping inconnu (→ `-ENODEV` propre), ou autre chose.
2. **Rail SRAM non couplé.** Ce n'est pas un oubli : mainline attend un seul
   rail et laisse le coupleur gérer la SRAM, mais le coupleur a dû être
   contourné sur ce SoC (nom `vproc1` refusé). Le rail SRAM est donc figé à
   900 mV, comme le fait quigon. Si la fréquence monte au-delà de ce que cette
   tension supporte, la mémoire interne du GPU peut se corrompre sans planter.
   C'est le genre de bug qui ressemble à un bug Mesa.
3. **Aucun test de rendu.** Pas de build, pas de boot, donc pas d'ouverture de
   contexte Mesa, pas de `glxinfo`, pas de test de stress.
4. **Binding upstream absent.** `dt-validate` échouera sur le nœud GPU (compatible
   inconnu). Ce n'est pas bloquant pour le noyau, c'est bloquant pour une
   éventuelle soumission amont.

## 4. Les deux points techniques qui décident du succès

### 4.1 La porte d'horloge est dans le domaine de puissance

`mfgcfg` (les registres de la porte `CLK_MFG_BG3D`) est à `0x13fbf000`, à
l'intérieur de MFG1. Deux conséquences, toutes deux déjà dans le code :

* le pilote de clock doit utiliser le runtime PM (`clk-mt8189-mfg.c`,
  `.need_runtime_pm`) pour que le domaine soit allumé avant toute lecture ;
* Panfrost ne doit pas couper l'horloge en veille système avant le domaine
  (`pm_features = 0`).

Si l'un des deux manque, le symptôme est un **SError** ou un gel, pas un message
d'erreur clair. C'est pourquoi ces deux points sont traités comme des
prérequis, pas comme des optimisations.

### 4.2 Le rail SRAM

Dans le DT ChromeOS, `vproc1` et `vsram_proc1` sont **coupés ensemble**
(`mtk-regulator-coupler`). En mainline, ce couplage échoue (le nom `vproc1` n'est
pas reconnu) et fait échouer tout le probe du MT6359 ; quigon contourne en
renommant `buck_vgpu` et en **fixant** `vsram_proc1` à 900 mV. C'est correct pour
un rail SRAM, qui n'a pas besoin de suivre la tension dynamique du cœur, mais
cela veut dire :

* le coupleur ne fera pas son travail (il est en pratique neutralisé) ;
* une montée en fréquence au-delà de ce que 900 mV de SRAM supporte peut
  corrompre la mémoire interne du GPU.

C'est pour cette raison que la table OPP n'est **pas** étendue au-delà de ce que
ChromeOS utilise, et que `docs/GRAPHICS.md` devra noter que les fréquences
élevées ne sont pas validées.

## 5. Ce qui ferait passer le verdict à A

Par ordre de coût croissant, sur un CM1406 réel, depuis un stick USB :

```sh
# 1. le GPU est-il détecté, et avec quel identifiant ?
dmesg | grep -i -e panfrost -e mali
#    attendu : "panfrost 13000000.gpu: Probed as Mali-G57 ..." ou un -ENODEV
cat /sys/kernel/debug/dri/0/name 2>/dev/null

# 2. la configuration de plateforme est-elle celle attendue ?
ls /sys/bus/platform/devices/13000000.gpu/power/     # runtime PM actif
cat /sys/class/devfreq/13000000.gpu/available_frequencies

# 3. un contexte Mesa s'ouvre-t-il ?
eglinfo -B 2>/dev/null | grep -i -e renderer -e panfrost
glxinfo -B 2>/dev/null | grep -i -e renderer -e "OpenGL version"

# 4. rendu correct (pas seulement un contexte)
#    kmscube sur le panneau, ou un rendu offscreen + comparaison de pixels
```

Tant que ces quatre commandes n'ont pas été exécutées **sur la machine**, le
verdict reste **B**. `tests/test-hardware.sh` contient ces contrôles et renvoie
`SKIP` (code 78) en l'absence de CM1406 — jamais `PASS`.

## 6. Ce qu'on ne promet pas

* **Pas de Vulkan.** Panfrost expose Vulkan via `PanVK`, expérimental, et rien
  ici ne l'a testé. Aucune ligne de ce dépôt ne doit annoncer Vulkan.
* **Pas de jeu 3D fluide.** Un GPU qui rend une image n'est pas un GPU qui rend
  à une fréquence utile.
* **Pas de support vidéo.** Le décodeur matériel du MT8189 n'est pas couvert par
  Panfrost et n'est pas dans ce périmètre.
* **Pas de soumission amont.** Le `compatible` n'a pas de binding ; un envoi
  amont demanderait le binding *et* une justification du mapping vers
  `mediatek_mt8370_data`, qui n'existe pas encore.
