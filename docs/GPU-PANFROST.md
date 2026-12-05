# Mali-G57 MC2 et Panfrost : compatibilité réelle, sans déclaration DT magique


> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

> **Note de phase 4.** Ce document est conservé tel quel : il contient la
> démonstration technique (configuration du noyau ChromeOS, interfaces DRM,
> absence de render node) qui reste valable. Deux de ses affirmations ont été
> corrigées depuis, et c'est `docs/GPU-COMPATIBILITY.md` qui fait foi :
>
> * le verdict de compatibilité n'est plus « il ne manque qu'un compatible » mais
>   **B — probable, éléments manquants** (pas de `GPU_ID` lu, pas de binding
>   upstream, pas de test de rendu, rail SRAM non couplé) ;
> * `0x9093` n'est pas une identité de modèle utilisable : le code mainline
>   indique lui-même que les IDs des G57 varient selon la révision.
>
> Pour l'état à jour : `docs/GPU-COMPATIBILITY.md` (verdict),
> `docs/GRAPHICS-MATRIX.md` (ce qui marche, sur quel noyau).


Ce document reprend la question du GPU là où la phase 2 l'avait laissée. En phase 2
la conclusion était : « pas d'accélération avec le noyau ChromeOS, le verrou est le
noyau ». En phase 3 la question change : **si un noyau mainline démarre, Panfrost
fonctionnera-t-il sur *ce* GPU ?**

Réponse : **oui pour OpenGL ES 3.1 / OpenGL 3.1, non pour Vulkan.** Et la preuve
n'est pas une déclaration dans un device tree — c'est un ID silicium, une table de
support amont, et un journal de sonde sur le même SoC.

---

## 1. Identifier le GPU, pas le deviner

Un compatible DT ne prouve rien : il dit seulement ce que quelqu'un a *écrit*. Ce
qui identifie un GPU, c'est le registre d'identification que le silicium répond.
Panfrost l'imprime au moment de sonder :

```
panfrost 13000000.gpu: mali-g57 id 0x9093 major 0x0 minor 0x1 status 0x0
```

Cette ligne vient d'un **MT8189 (Kompanio 540)** — donc du même SoC que le CM1406 —
sur le portage quigon, noyau `7.3.0-rc6-next-20261008`.

| Élément | Valeur | Source |
|---|---|---|
| Modèle | Mali-G57 **MC2** (2 cœurs) | fiche SoC Kompanio 540 ; `mt8189.dtsi` ChromeOS |
| ID produit | **`0x9093`** | journal de sonde ci-dessus |
| Architecture | **Valhall v9** | table Panfrost (Mesa) |
| Frontend | **Job Manager** (JM), pas CSF | `compatible = "arm,mali-valhall-jm"` + ID v9 |
| Nœud | `gpu@13000000`, IRQ job/mmu/gpu | `mt8189.dtsi` ChromeOS |

`0x9093` est exactement la ligne « Mali-G57 » de la table d'identification de
Panfrost (`docs/drivers/panfrost/drm-shim`, Mesa) :

| Product | Architecture | GPU ID |
|---|---|---|
| Mali-G57 | Valhall (v9) | **9093** |

**Conclusion du §1** : ce n'est pas un GPU exotique. C'est le G57 que Mesa
supporte, avec l'ID que Mesa attend.

---

## 2. Ce que Panfrost sait faire avec un G57

Table de support amont (Mesa, `docs/drivers/panfrost.rst`) :

| Product | Architecture | OpenGL ES | OpenGL | Vulkan |
|---|---|---|---|---|
| G57 | Valhall (v9) | **3.1** | **3.1** | *(vide)* |

Point important et souvent mal cité : Panfrost est **conforme** Khronos sur
Mali-G52, Mali-G57 et Mali-G610 ; non conforme sur les autres. Donc : GLES 3.1 et
GL 3.1 sont un engagement, pas une approximation.

La colonne Vulkan est vide. Ce n'est pas un oubli de documentation : **PanVK amont
ne couvre pas Valhall v9**. Les projets qui font tourner Vulkan 1.3/1.4 sur un G57
(JimVulkan/mali-panvk, FristOneRR, panvk-kbase) parlent l'interface **kbase**
propriétaire, `/dev/mali0`, celle du noyau ChromeOS — pas `drm/panfrost`.

Conséquence pour ce projet, sans détour :

* **OpenGL ES / OpenGL via Panfrost : atteignable.** C'est ce que quigon mesure,
  `eglinfo` donnant `Mali-G57 MC2 (Panfrost)` avec la Mesa stock.
* **Vulkan : non.** L'annoncer via un fork kbase reviendrait à réintroduire une
  dépendance propriétaire incompatible, ce que les règles du projet interdisent.

---

## 3. Ce qu'il faut côté noyau — et pourquoi ce n'est pas « juste un compatible »

Le pilote `drm/panfrost` existe déjà et gère : MMU, Job Manager, gestion d'énergie,
`devfreq`/OPP, plusieurs domaines de puissance. Ce qui manque pour MT8189 tient en
quatre éléments, tous vérifiables :

### 3.1 Un compatible

Amont a `mediatek,mt8370-mali` avec `mediatek_mt8370_data`. Le **MT8370 (Genio 510)
embarque le même Mali-G57 MC2**, et le même couple de domaines (cœur 0 / cœur 1).
Le portage quigon ajoute une ligne :

```c
{ .compatible = "mediatek,mt8189-mali", .data = &mediatek_mt8370_data },
```

C'est la partie facile. Elle ne suffit pas — voir 3.2 et 3.3.

### 3.1 bis D'où vient le render node, exactement (vérifié en phase 20)

C'est le point que deux phases de documents ont raconté de travers, alors il est
écrit ici avec les fichiers :

| Fait | Fichier amont | Conséquence |
|---|---|---|
| `panfrost` déclare `DRIVER_RENDER \| DRIVER_GEM \| DRIVER_SYNCOBJ` | `drivers/gpu/drm/panfrost/panfrost_drv.c` | **le render node vient de panfrost**, pas de mediatek-drm |
| `mediatek-drm` déclare seulement `DRIVER_MODESET \| DRIVER_GEM \| DRIVER_ATOMIC` | `mtk_drm_drv.c` | KMS seul ne crée jamais `/dev/dri/renderD*` |
| `arm,mali-valhall-jm` → `default_data`, `.num_pm_domains = 1`, `pm_domain_names = NULL` | `panfrost_drv.c` | le repli du second compatible **échoue proprement** à la sonde : `panfrost_pm_domain_init()` renvoie `-EINVAL` quand le DT déclare plus d'un domaine (voir plus bas) |
| `mediatek,mt8189-mali` est absent de `dt_match[]` | `panfrost_drv.c` | sans notre patch, le DT ne se lie à rien |
| `mediatek,mt8189-mali` est absent du binding | `arm,mali-bifrost.yaml` | `dtbs_check` rejette l'arbre tant que le binding n'est pas patché |

**Correction (phase 21), parce que la phase 20 l'avait écrit de travers.** Le
repli `arm,mali-valhall-jm` ne « sonde pas quand même avec un seul domaine ».
Dans `panfrost_pm_domain_init()` :

```c
if (num_domains < 2 && pfdev->comp->num_pm_domains < 2)
	return 0;
if (num_domains != pfdev->comp->num_pm_domains) {
	dev_err(..., "Incorrect number of power domains: %d provided, %d needed\n", ...);
	return -EINVAL;
}
```

Notre nœud déclare **deux** domaines (`MFG2`, `MFG3`). Avec `default_data`
(`num_pm_domains = 1`) la comparaison échoue et la sonde s'arrête sur
`-EINVAL` : pas de render node, et `dmesg` porte le décompte exact. Le repli ne
mord vraiment que sur un DT qui déclarerait aussi ≤ 1 domaine. C'est une
**erreur franche**, pas une séquence de rails silencieusement fausse — et c'est
pour cela que le correctif de la phase 21 est la donnée de plateforme nommée
`mediatek_mt8189_data` (deux domaines, noms `core0`/`core1`), pas un simple
alias.

Sur le noyau ChromeOS, `/dev/dri/card0` existe et `mediatek-drm` ne demande pas
`DRIVER_RENDER` : **il n'y a donc pas de render node**, et Mesa n'a pas de
périphérique pour dessiner. Le `renderD128` du projet de référence vient de son
shim EGL (`egl-mali-shim.c` renvoie cette chaîne littérale pour
`EGL_DRM_RENDER_NODE_FILE_EXT`). Ce n'est pas un nœud créé par le noyau, et ce
dépôt ne fait pas ça.

Pour vérifier tout cela **avant** de compiler :

```sh
tarkin-gpu-preflight --tree <arbre noyau> --config .config
```

Il refuse quand le compatible du DT, la table de panfrost, le nombre de domaines,
le binding et la configuration ne s'accordent pas — et il rappelle, quand tout
passe, que cela prouve seulement que les pièces sont cohérentes.

### 3.2 La clock MFG, qui vit *dans* le domaine de puissance

C'est le piège de ce SoC, et la raison pour laquelle « il suffit d'ajouter le nœud
GPU » est faux. Les registres de la gate `CLK_MFG_BG3D` (`mfgcfg`, `0x13fbf000`)
sont **à l'intérieur du domaine MFG**. Les lire domaine éteint provoque une
**SError** (plantage du SoC, pas une erreur propre). Le portage quigon l'écrit
noir sur blanc :

> Without runtime PM, reading the gate state (e.g. `clk_summary`) with the MFG
> domain off is an **SError panic**. The DT node gets
> `power-domains = <&spm MT8189_POWER_DOMAIN_MFG1>`.

D'où un driver `clk-mt8189-mfg` avec `need_runtime_pm`, et une hiérarchie de
domaines `MFG0 > MFG1 > MFG2/MFG3` (absente du `mt8189.dtsi` Genio).

### 3.3 L'alimentation

* deux domaines pour le GPU : `MFG2`, `MFG3` (`power-domain-names = "core0", "core1"`) ;
* `mali-supply` = `vproc1` (MT6359) ;
* SRAM GPU sur `ldo_sram_gpu`. ChromeOS couple `vproc1`/`vsram_proc1`, mais le
  coupleur mainline renvoie `-ENOTSUPP` sur ces rails et **fait échouer tout le
  PMIC** si on insiste. Solution retenue par quigon : pas de couplage, SRAM fixée
  à 900 mV, toujours ≥ la tension du cœur à chaque OPP ;
* table OPP complète (390 → 1100 MHz) reprise de ChromeOS.

### 3.4 L'IOMMU / SMI

Panfrost a besoin d'IOMMU pour adresser la mémoire du GPU. Sur quigon, l'IOMMU
mainline existe mais l'affichage reste volontairement en mode physique (CMA) le
temps que tous les LARB aient leur clock. Le GPU, lui, utilise les domaines SMI
déjà fusionnés.

### 3.5 Configuration noyau minimale

```
CONFIG_DRM=y
CONFIG_DRM_PANFROST=y
CONFIG_COMMON_CLK_MT8189_MFG=y
CONFIG_PM_DEVFREQ=y
CONFIG_DEVFREQ_GOV_SIMPLE_ONDEMAND=y
```

---

## 4. Ce que ça donne concrètement, mesuré par quigon

Chiffres publiés sur le même GPU, dans `bringup/gles-bench.c` (1920×1200 hors écran) :

| Scénario | libmali (noyau ChromeOS) | Panfrost (mainline) |
|---|---|---|
| 5000 draws/frame | 5,72 ms | 21,68 ms |
| shader lourd, 3 passes | 102,04 ms | 106,24 ms |
| upload texture + draw | 3,39 ms | 3,12 ms |

Lecture honnête : Panfrost **égale** libmali sur le shader lourd et l'upload, et
**perd** sur l'envoi massif de petits draw calls (coût CPU du driver, cache de
shaders désactivé sur leur racine en lecture seule). Pour un bureau Wayland —
des surfaces, du composite, du défilement — c'est utilisable ; ce n'est pas
« aussi rapide partout ».

Ces chiffres ne sont **pas** les nôtres : nous n'avons pas de CM1406 à mesurer.
Ils sont cités comme preuve de faisabilité sur le silicium, avec leur réserve.

---

## 5. Où en est ce dépôt

| Élément | État |
|---|---|
| Identification du GPU (`0x9093`, Valhall v9 JM) | **prouvée** (table Mesa + sonde sur MT8189) |
| Conformité GLES 3.1 / GL 3.1 sur G57 | **prouvée** (Mesa) |
| Compatible `mediatek,mt8189-mali` → `mediatek_mt8370_data` | **décrit**, non appliqué ici (patch de référence : `kernel/mainline/patches/gpu-mt8189-compatible.patch`) |
| Clock MFG avec `need_runtime_pm` | **décrit**, non appliqué |
| Domaines MFG0..MFG3 + OPP | **décrits**, non appliqués |
| Noyau compilé et démarré sur un CM1406 | **non fait** |
| Vulkan | **non supporté en amont**, non contourné ici |

`rootfs/usr/local/bin/tarkin-gpu-check` sait déjà faire la différence entre
« nœud de rendu présent » et « KBase présent » ; il sera la première commande à
lancer après un démarrage mainline, et il refusera de conclure sur la foi d'un
simple `/dev/mali0`.

### 5.1 La règle que ce dépôt s'impose

Un GPU n'est déclaré fonctionnel **que** si les trois conditions sont réunies :

1. `renderD128` existe ;
2. `tarkin-gpu-check --json` rapporte `drm_render_node` **et** un `gpu_model`
   non nul, lus depuis le pilote ;
3. une commande de rendu (`glmark2-es2-drm` ou `eglinfo -B`) réussit sur la carte.

Un device tree qui déclare un `compatible` ne franchit aucune de ces trois étapes.
C'est exactement pourquoi `tests/test-hardware.sh` ne considère pas le GPU comme
« ok » sur la base d'un nœud DT, et pourquoi `tests/test-kernel-mainline.sh`
vérifie que la configuration du noyau expérimental demande bien `DRM_PANFROST` et
la clock MFG — sans jamais prétendre que le rendu fonctionne.

---

## 6. Sources

* Table Panfrost et conformité : https://docs.mesa3d.org/drivers/panfrost.html
  (Mali-G57 = Valhall v9, GLES 3.1 / GL 3.1, colonne Vulkan vide)
* Identifiants GPU (drm-shim, `9093` = G57) : https://docs.mesa3d.org/drivers/panfrost/drm-shim.html
* Série « Add Mali GPU support for Mediatek MT8370 SoC » (même G57, deux domaines,
  `mediatek_mt8370_data`) : https://patchew.org/linux/20250502-mt8370-enable-gpu-v5-0-98e247b30151@collabora.com/
* Bring-up GPU MT8189 sur quigon (clock MFG dans le domaine, SError, OPP, mesures) :
  https://github.com/zoan37/lenovo-slim3-chromebook-omarchy/blob/main/notes/mainline-20261009.md
* PanVK sur kbase (hors périmètre, cité pour expliquer l'absence de Vulkan) :
  https://github.com/JimVulkan/mali-panvk
