# Noyau mainline MT8189 : état réel, dépendances, et ce qui manque au Tarkin

> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

Ce document répond à une question unique, et y répond avec des sources :
**peut-on faire tourner le CM1406 sur un noyau Linux principal (mainline) plutôt que
sur le noyau ChromeOS ?**

Réponse courte : **techniquement oui, la preuve existe sur le même SoC mais sur une
autre carte ; pour le Tarkin, il manque la carte elle-même (DTS), pas les pilotes.**

Tout ce qui suit distingue trois niveaux, comme le reste du dépôt :

| Niveau | Sens |
|---|---|
| **Prouvé** | vérifié par une source citable (arbre amont, fil LKML/Patchwork, journal de sonde) |
| **Déduit** | conséquence mécanique d'un fait prouvé, non exécutée sur cette carte |
| **Inconnu** | personne ne l'a fait pour le Tarkin |

**Aucun noyau mainline n'a été compilé ni démarré sur un CM1406 dans le cadre de ce
projet.** Ce document ne prétend donc rien de tel. Ce qu'il apporte, c'est la
matrice ci-dessous, la liste exacte des dépendances, et la raison précise pour
laquelle on peut désormais dire « c'est jouable » au lieu de « c'est impossible ».

---

## 1. La découverte de la phase 3 : le même SoC tourne déjà en mainline

En octobre 2026, le portage **quigon** (`zoan37/lenovo-slim3-chromebook-omarchy`)
a fait démarrer un noyau `linux-next` sur un **Lenovo IdeaPad Slim 3 Chromebook
(14M8911)**, c'est-à-dire :

* le **même SoC** : MediaTek **MT8189** (Kompanio 540), 2×A78 + 6×A55, Mali-G57 MC2 ;
* le **même baseboard ChromeOS** : `skywalker`, variante `quigon`, compatible
  `google,obiwan` ;
* la **même chaîne de démarrage** : depthcharge, image FIT signée avec les clés de
  développement, en mode développeur, sans UEFI.

Extraits de leur journal de sonde (`notes/mainline-20261009.md`) :

```
panfrost 13000000.gpu: mali-g57 id 0x9093 major 0x0 minor 0x1 status 0x0
[drm] Initialized panfrost 1.3.0 for 13000000.gpu on minor 0
/dev/dri/card0 + renderD128, devfreq 390-560 MHz … MFG2/MFG3 runtime-suspended when idle
```

et, côté Mesa (version stock d'Arch, **sans** blob propriétaire) :

```
eglinfo -p surfaceless → OpenGL core profile renderer: Mali-G57 MC2 (Panfrost)
```

C'est un changement de nature par rapport à la phase 2 : en phase 2, la conclusion
« accélération impossible » était correcte **pour le noyau ChromeOS**. La phase 3
établit que le verrou est le noyau, et qu'un noyau mainline **existe déjà et
fonctionne sur ce silicium**.

Ce que cela ne prouve **pas** : que le Tarkin démarre. Une carte est décrite par
son device tree, et celui du Tarkin n'existe pas en amont (§4).

---

## 2. Matrice de compatibilité par sous-système

Colonnes : présence dans l'arbre principal (`torvalds/linux`, vérifié sur la
branche `master` au 2026-11-29), état des séries postées sur la liste
`linux-mediatek`, et situation sur le Tarkin.

| Sous-système | Driver en amont | Série MT8189 postée | Nécessaire au Tarkin | Verdict |
|---|---|---|---|---|
| Clocks (topckgen, apmixedsys, vlpckgen, bus, i2c, scp, ufs) | Non | « MT8189: system and base clock controllers » **v6, 27 patches**, en revue | oui (tout en dépend) | **bloquant amont**, contournable en appliquant la v6 |
| Clocks multimédia/GPU (`mmsys`, `mfgcfg`) | Non | découpés de la série v5/v6 ; GPU traité à part par le port quigon | oui pour l'écran et le GPU | patch local nécessaire |
| Pinctrl | **Oui** (`pinctrl-mt8189.c` fusionné) | header `mt8189-pinfunc.h` séparé, non fusionné | oui (codec, jack, PCIe, EC) | header à embarquer |
| Power domains (SCPSYS) | **Oui** (`mtk-pm-domains`), entrées MT8189 | — | oui | prouvé sur quigon (14 domaines liés) |
| IOMMU (mtk_iommu) | **Oui** | — | oui (affichage, codec) | prouvé sur quigon |
| SMI / LARB | **Oui** | v4 (raffinements MT8189) | oui (affichage) | prouvé sur quigon |
| Watchdog (mtk_wdt) | **Oui** | — | oui (filet anti-hang) | prouvé sur quigon |
| UART 8250-mtk / pstore-ramoops | **Oui** | — | oui (journal console) | prouvé sur quigon |
| PMIC MT6359 (pwrap + SPMI) | **Oui** (`mt6359.dtsi` dans l'arbre) | bindings pwrap/SPMI postés | oui (rails, batterie) | prouvé sur quigon |
| DRM MediaTek + eDP + DSI | **Oui** pour les anciens SoC | « Add MediaTek SoC DRM support for MT8189 » **v1** ; « DSC, WDMA, MT8189/96 DSI » **v6+** | oui (dalle) | **validé sur quigon par portage manuel** (DVO/eDP depuis ChromeOS) |
| Panfrost (GPU Mali-G57) | **Oui** (`mediatek,mt8370-mali` = même G57, même couple de domaines MFG) | **rien de posté** pour MT8189 | oui | il ne manque qu'un compatible + le DTS — voir `docs/GPU-PANFROST.md` |
| USB (XHCI + T-PHY / XS-PHY) | **Oui** (génériques) | bindings T-PHY postés | oui (clé USB = racine) | validé sur quigon (`xhci3`/`xhci4`, VBUS GPIO) |
| eMMC (mtk-sd) | **Oui** | — | non (on reste sur USB) ; utile plus tard | prouvé sur quigon pour l'UFS ; eMMC `mtk-sd` est le même driver que MT8183 |
| UFS | **Oui** (`ufs-mediatek`, compatible `mediatek,mt8183-ufshci`) | — | non (le CM1406 n'a pas d'UFS : `ufshci` est `disabled` dans son DTS) | sans objet ici |
| PCIe Gen3 | **Oui** | bindings `mediatek,mt8189-pcie` postés (compatible MT8192) | oui — c'est là qu'est le **Wi-Fi MT7925** | validé sur quigon (mais MT8189 = MT7922 chez eux) |
| Wi-Fi MT7925 | **Oui** (`mt7925e`) | — | oui | **différence avec quigon**, non validé sur MT8189+Tarkin |
| Codec embarqué (cros_ec) | **Oui** (`cros_ec_spi`, clavier, batterie SBS) | — | oui (clavier, pavé, batterie) | validé sur quigon |
| Pavé tactile Elan `ekth3000` | **Oui** (`hid-multitouch` + quirk) | — | oui | validé sur quigon (autre référence Elan) |
| Audio (ASoC MT8189) | machine driver ChromeOS uniquement | série « ASoC MT8189 » postée (non fusionnée) | **RT5650**, propre au Tarkin | **le plus incertain** : aucun machine driver `mt8189-rt5650` en amont |
| Suspend (s2idle + SPM) | partiel | série SPM | non prioritaire | validé sur quigon après patch |
| Vidéo (V4L2) | **Oui** | v8/v10 postée | non prioritaire | hors périmètre |
| Device tree `mt8189.dtsi` | **Non** (absent de `arch/arm64/boot/dts/mediatek/Makefile`, vérifié) | série Genio 520/720 EVK **v3** (apporte le `dtsi`) | oui | **c'est LA pièce manquante côté Tarkin** |
| Device tree `mt8189-skywalker-tarkin.dts` | Non | — | oui | existe uniquement dans l'arbre ChromeOS |

Légende : « prouvé sur quigon » signifie « journal de sonde publié par ce
portage, sur le même SoC » — pas sur un CM1406.

---

## 3. Les quatre noyaux comparés

| | ChromeOS 6.6 (actuel) | Mainline `master` (2026-11) | `linux-next` + séries MT8189 | Expérimental quigon (référence) |
|---|---|---|---|---|
| Version | 6.6.147 (Tarkin : `6.6.x` signé) | 6.1x | `next-2026xxxx` | `7.3.0-rc6-next-20261008` |
| MT8189 : clocks | oui (tout l'arbre ChromeOS) | **non** | oui (série v6 appliquée) | oui |
| MT8189 : `dtsi` | oui | **non** | oui (série Genio v3) | oui |
| Tarkin `dts` | **oui** (`mt8189-skywalker-tarkin.dts`) | non | non | non (ils ont `quigon`) |
| GPU | KBase (`/dev/mali0`) | Panfrost si DTS + compatible | Panfrost + compatible local | **Panfrost, GLES/GL 3.1 validés** |
| Affichage | vendor DRM complet | MT8189 non décrit | série DRM v1 + portage | **eDP 1920×1200 validé** |
| Audio RT5650 | oui (machine driver ChromeOS) | non | série ASoC partielle | RT5682S, **pas RT5650** |
| Wi-Fi | MT7925 via PCIe, validé par le projet Arch | oui | oui + bindings PCIe | MT7922, validé |
| Suspend | s2idle « natif » non testé | partiel | série SPM | validé après patch |
| Peut démarrer le CM1406 | **oui** (c'est le statu quo) | non | non sans DTS Tarkin | non testé |
| Licence / redistribution | noyau signé Google, binaires non redistribuables | GPL, libre | GPL, libre | GPL, libre |

Conclusion de la matrice : le noyau expérimental **n'est pas un projet de pilotes**,
c'est un projet de **device tree + application de séries en revue**. Les pilotes
existent ou sont postés ; ce qui n'existe pas, c'est la description de *cette*
carte.

---

## 4. Ce qui manque précisément pour le Tarkin

Trois choses, dans cet ordre de difficulté.

### 4.1 Le device tree de la carte (`mt8189-skywalker-tarkin.dts`)

Il existe dans l'arbre ChromeOS (`arch/arm64/boot/dts/mediatek/mt8189-skywalker-tarkin.dts`,
307 lignes, plus les `.dtso` du baseboard `skywalker`). Il faudrait le réécrire pour
le mainline, comme quigon l'a fait pour `obiwan`. Le travail réel, relevé dans le
DTS ChromeOS du Tarkin :

| Élément Tarkin | Détail relevé dans le DTS ChromeOS | Difficulté mainline |
|---|---|---|
| Codec | `rt5650@0x1a` sur `ap_i2c_aud`, `cbj-sleeve-gpio = <&pio 30>`, IRQ `<&pio 4 EDGE_BOTH>`, `realtek,jd-mode=<2>`, `dmic1-data-pin=<2>` | pilote codec existe (`rt5645` gère la famille RT5650) ; **machine driver `mt8189-rt5650` à écrire** |
| Carte son | `&sound { compatible = "mediatek,mt8189-rt5650-sound"; model = "mt8189_rt5650"; }`, BE0 = `I2SOUT0_BE`, BE1 = `I2SIN0_BE`, `dai-link-2` supprimé | idem : soit `simple-audio-card`, soit un machine driver |
| Micro | DMIC0 sur GPIO 119/120 (fonction `DMIC0_CLK`/`DMIC0_DATA`) | DTS seulement |
| Jack | GPIO 30 (`CODEK_PWR_SOC_EN` partagé) + IRQ GPIO 4 | DTS seulement |
| Pavé tactile | `elan,ekth3000@0x2c` sur `ap_i2c_tchpad`, IRQ GPIO 125, `vcc-supply = pp3300_s3` | DTS seulement (même famille que quigon) |
| Batterie | `sbs,sbs-battery@0xf` via le tunnel I²C de l'EC | DTS seulement |
| Wi-Fi | PCIe : `PCIE_WLAN_WAKE`(48), `PCIE_WLAN_RST_L`(49), `PCIE_WLAN_CLKREQ`(50), `WIFI_KILL_1V8_L`(146) | DTS + PCIe gen3 + `mt7925e` |
| Bluetooth | `BT_KILL_1V8_L`(145) | DTS seulement |
| eMMC | `mmc0` actif (`vmmc`/`vqmmc` sur les LDO MT6359) | ne pas l'activer (on ne touche pas à l'eMMC) |
| Clavier | via `cros_ec_spi` (SPI0), IRQ GPIO 132 | DTS seulement |
| Audio HDMI | `PCIE_/PCM_HDMI_*` GPIO 114-118 | reporté |

Le fichier complet n'est **pas** livré dans ce dépôt : le recopier de mémoire serait
une source d'erreurs silencieuses, et un DTS faux produit un noyau qui démarre puis
se fige, ce qui est pire qu'un noyau qui ne démarre pas. La démarche correcte est
celle de quigon : extraire le DTS **du device lui-même** (`/sys/firmware/fdt`, ou le
`dtb` du FIT), puis le traduire nœud par nœud vers les bindings mainline.
`kernel/mainline/scripts/fetch-board-dt.sh` prépare cette extraction (lecture seule).

### 4.2 Le `mt8189.dtsi` (description du SoC)

Fourni par la série « Add mt8189 dts evaluation board » v7 / Genio 520-720 v3. Il
suffit de l'appliquer ; elle est en revue, pas fusionnée.

### 4.3 Les séries de pilotes

Clocks v6 (27 patches), DRM MT8189 v1 + DSI v6, PCIe/T-PHY bindings, SMI v4,
ASoC. `kernel/mainline/series/*.series` liste les URL Patchwork à appliquer dans
l'ordre, avec leur état. Rien n'y est inventé : chaque entrée a été relevée dans
les fils cités en §7.

---

## 5. Le GPU : la bonne nouvelle, et ses limites

Détaillé dans **[docs/GPU-PANFROST.md](GPU-PANFROST.md)**. Résumé :

* GPU = Mali-G57 MC2, **ID silicium `0x9093`**, architecture Valhall v9 (Job
  Manager, pas de CSF) — `0x9093` est exactement la ligne « Mali-G57 » de la table
  d'identification de Panfrost ;
* Panfrost (gallium) est **conforme** sur Mali-G57, **OpenGL ES 3.1 / OpenGL 3.1** ;
* côté noyau, il ne manque qu'un compatible : `mediatek,mt8189-mali` réutilisant
  `mediatek_mt8370_data` (MT8370 = Genio 510 = **le même** G57 avec deux domaines
  de puissance), plus la clock MFG et les domaines MFG2/MFG3 ;
* **Vulkan n'est pas acquis** : dans Mesa amont, la colonne Vulkan de la ligne G57
  est vide ; le PanVK qui fonctionne sur G57 existe sous forme de forks communautaires
  qui parlent l'interface propriétaire **kbase** (`/dev/mali0`), pas DRM. Les
  annoncer comme solution violerait deux règles du projet (pas de pilote
  propriétaire, pas de fausse promesse).

C'est un changement net par rapport à la phase 2 : **l'accélération OpenGL ES est
atteignable**, sur la même puce que quigon, dès qu'un noyau mainline pour le
Tarkin existe. Vulkan reste hors de portée.

---

## 6. Démarrage expérimental : conception

Détaillé dans **[docs/BOOT-SELECTION.md](BOOT-SELECTION.md)**. Résumé :

* le noyau ChromeOS ne bouge **jamais** : il reste dans la partition 1 (KERN-A,
  priorité 15) ;
* le noyau expérimental va dans une **partition 3** de type `kernel`, marquée
  `-S 1 -T 1 -P 4` : une seule tentative, jamais marquée « successful » → si elle
  échoue, depthcharge revient seul sur la partition 1. C'est exactement le
  mécanisme que quigon a validé sur MT8189 (« boot-once dry run passed ») ;
* l'emplacement est réservé à l'installation (`install/install-usb.sh
--kernel-slot`) et
  `scripts/kernel-select.sh` gère l'installation, la sélection et le retour ;
* la signature reste obligatoire : image FIT re-signée avec les clés de
  développement, `--flags 0` (jamais `0x1`) ;
* **la variable `firmware` n'est jamais touchée**, et aucun mode n'écrit sur
  l'eMMC interne.

---

## 7. Ce qu'il faut faire, dans l'ordre, et ce que ça coûte

| Étape | Contenu | Dépendances | Preuve attendue |
|---|---|---|---|
| 0 | Extraire le DTS du CM1406 (`/sys/firmware/fdt`) | la carte | fichier `tarkin-fdt.dtb` + décompilation |
| 1 | Noyau minimal **sans affichage** : CPU, GIC, timer, clocks v6, pinctrl, PD, watchdog, ramoops | séries clocks + dtsi + DTS | journal sur `pstore` : 8 CPU, domaines liés, rien en « deferred » |
| 2 | Stockage + réseau : XHCI (clé USB), PCIe gen3 + `mt7925e` | bindings PCIe/T-PHY | la clé USB monte, `wlan0` s'associe |
| 3 | Affichage : DRM MT8189 + eDP + rétroéclairage | série DRM v1 | `card0` + connecteur eDP-1 avec ses modes |
| 4 | GPU : compatible + clock MFG + domaines + OPP, `CONFIG_DRM_PANFROST` | étape 3 (kmsro) | `renderD128`, `glmark2-es2` sur Mali-G57 (Panfrost) |
| 5 | Entrées + batterie : cros_ec, clavier, pavé Elan, SBS | rien de neuf | clavier et pavé fonctionnels |
| 6 | Audio : machine driver `mt8189-rt5650` + UCM existant | driver codec RT5645 | haut-parleurs et casque |
| 7 | Suspend s2idle + SPM | série SPM | cycles de veille sans perte de périphérique |

Aucune de ces étapes n'est faite. Toutes ont un précédent sur le même SoC, sauf
l'étape 6 (RT5650, propre au Tarkin) et l'étape 4 sur *cette* carte.

---

## 8. Risques et conditions d'arrêt

| Risque | Gravité | Mitigation prévue |
|---|---|---|
| Noyau expérimental qui se fige au boot | élevée | slot dédié `-T 1`, retour automatique, `panic=5`, watchdog armé |
| Panfrost qui plante le SoC (les clocks MFG vivent dans les domaines de puissance : les lire hors tension = SError) | élevée | clock MFG avec `need_runtime_pm`, comme quigon ; jamais de `clk_summary` à chaud sur le GPU |
| Régulateur couplé vproc1/vsram qui fait échouer tout le PMIC | moyenne | ne pas coupler, fixer `ldo_sram_gpu` à 900 mV |
| IOMMU non fonctionnel → l'affichage reste en mode physique | moyenne | `cma=256M` sur la ligne de commande de test |
| Image trop grosse pour depthcharge | faible | rester ≤ ~33 Mo non compressé, comme ChromeOS |
| Perte de données sur la clé | faible | le noyau expérimental ne vit que dans p3 ; `p2` n'est jamais écrite par `kernel-select.sh` |

Condition d'arrêt explicite : **si l'étape 1 n'atteint pas `/init` en trois
tentatives documentées, le projet s'arrête là et le noyau expérimental reste
expérimental** — c'est exactement l'état demandé par la consigne.

---

## 9. Sources

* Arbre principal, `arch/arm64/boot/dts/mediatek/Makefile` (vérifié : aucun
  `mt8189*.dtb`) — https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/tree/arch/arm64/boot/dts/mediatek
* Série clocks « MT8189: Add support for system and base clock controllers » v6,
  27 patches, base `next-20260730` — https://ratatoskr.run/linux-devicetree/2026/09/17515358/t
* Série DRM « drm/mediatek: Add DSC, WDMA, MT8189/96 DSI support » v6 — https://ratatoskr.run/linux-arm-kernel/2026/07/17263395/t
* Série SMI MT8189 v4 — https://ratatoskr.run/linux-devicetree/2026/08/17481485/t
* Série Genio 520/720 EVK v3 (apporte `mt8189.dtsi`, `mt6359.dtsi`) — https://ratatoskr.run/u-boot/2026/03/10316204/t
* pinctrl MT8189 (driver fusionné), header `mt8189-pinfunc.h` séparé — https://ratatoskr.run/linux-devicetree/2025/09/3223123/t
* Portage quigon, notes de bring-up mainline (journal de sonde Panfrost, eDP,
  USB, PCIe, suspend) — https://github.com/zoan37/lenovo-slim3-chromebook-omarchy/blob/main/notes/mainline-20261009.md
* Projet Arch CM1406 (référence utilisateur, noyau ChromeOS) — https://github.com/codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh
* DTS ChromeOS du Tarkin — https://chromium.googlesource.com/chromiumos/third_party/kernel/+/refs/heads/chromeos-6.6/arch/arm64/boot/dts/mediatek/mt8189-skywalker-tarkin.dts
