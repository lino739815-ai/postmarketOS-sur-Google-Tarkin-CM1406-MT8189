# TARKIN-DT-VALIDATION — quatre arbres, une seule carte

> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

> Objet : comparer les quatre descriptions du même matériel, dire ce que chacune
> prouve, et justifier **chaque** différence significative entre le DTS
> expérimental et le DTS ChromeOS du Tarkin.
>
> Les quatre arbres :

| Nom court | Fichier | Origine | Ce qu'il prouve |
|---|---|---|---|
| **ChromeOS** | `kernel/mainline/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts` | blob `0b249f94…`, ChromeOS `chromeos-6.6`, copié verbatim le 2026-11-29 | ce que le firmware du CM1406 décrit réellement — **la référence de câblage** |
| **quigon** | `kernel/mainline/dts/reference/quigon/mt8189-quigon{,-*}.dts*` (16 fichiers) | `zoan37/…@27ba99f`, MIT | quelles fonctions *existent* sur ce silicium en mainline — **jamais une valeur de câblage** |
| **mainline MT8189** | `mt8189.dtsi` (série `10-dtsi`, non appliquée ici) | série Genio 520/720 EVK en review | la description du SoC, seule source des `#include` de notre DTS |
| **expérimental** | `kernel/mainline/dts/mt8189-tarkin.dts` | ce dépôt | la traduction Tarkin sur bindings mainline |

Deux outils rendent la comparaison rejouable, et ce sont eux — pas ce texte — qui
font foi :

```sh
# structure, includes, phandles, compatibles
python3 kernel/mainline/lib-dts2.py -I kernel/mainline/dts \
        check kernel/mainline/dts/mt8189-tarkin.dts --board-compat google,tarkin

# valeurs de câblage : chaque GPIO/adresse/IRQ confronté au DTS du Tarkin
python3 kernel/mainline/lib-dtcompare.py \
  --board kernel/mainline/dts/reference/chromeos-6.6/mt8189-skywalker-tarkin.dts \
  --port  kernel/mainline/dts/mt8189-tarkin.dts \
  --quigon kernel/mainline/dts/reference/quigon/mt8189-quigon-all.dts \
  -I kernel/mainline/dts
```

## 0. Ce que la validation est, et n'est pas

**Ce qu'elle est** : un contrôle structurel (le fichier se parse, les accolades
s'équilibrent, les phandles définis sont ceux référencés, un `compatible` de
carte est présent, modèle cohérent) et un contrôle de provenance (chaque valeur
de câblage est traçable au DTS de la carte, par *nom de GPIO* et non seulement
par numéro).

**Ce qu'elle n'est pas** :

* pas une compilation : aucun `dtc` n'est disponible dans cet environnement
  (il exige `flex`/`bison`, absents) ; aucun DTB n'a été produit ;
* pas une validation par schéma : `dt-schema` n'est pas installable ici
  (`pylibfdt` échoue à se construire), donc `dt-validate` n'a jamais tourné ;
* pas une preuve de fonctionnement : rien de tout cela n'a démarré sur un CM1406.

`lib-dts2.py` est un **linter structurel**, pas un `dtc` : il ne résout pas les
valeurs symboliques (`<GIC_SPI 271 …>`), ne valide pas les `reg` contre les
`#address-cells`, ne vérifie pas les `interrupt-parent` par héritage. Le dire
fait partie du résultat.

## 1. Structure : les quatre arbres se parsent

Résultat de `lib-dts2.py check` sur tous les fichiers présents :

| Arbre | Fichiers | Erreurs | Notes |
|---|---|---|---|
| ChromeOS Tarkin | 1 | 0 | `mt8189-skywalker.dtsi` non résolu (hors dépôt) |
| quigon | 16 (4 `.dts`, 12 `.dtsi`) | 0 | `mt8189.dtsi`/`mt6359.dtsi` non résolus |
| expérimental | 1 | 0 | idem + 7 en-têtes `dt-bindings` absents |

« 0 erreur » signifie **« le texte est bien formé »**, pas « le DT est correct ».
Les notes d'inclusion non résolue sont exactement ce qui manque pour aller plus
loin, et elles sont comptées, pas masquées.

Deux bogues du linter ont été trouvés par le corpus quigon lui-même (syntaxe
`&{/chemin/complet}`), corrigés, et couverts par un test :
`tests/test-kernel-mainline.sh` vérifie que la forme par chemin parse.

## 2. Inventaire des périphériques, nœud activé par nœud activé

Comptage brut sur les nœuds portant un `compatible` et non désactivés :

| `compatible` | expérimental | quigon | ChromeOS | Commentaire |
|---|---|---|---|---|
| `google,tarkin` (racine) | 1 | — (`google,obiwan`) | 1 | identité de carte, identique au firmware |
| `elan,ekth3000` | 1 | — (Pixart 0x15) | 1 | trackpad Elan 0x2c, GPIO 125 |
| `realtek,rt5650` | 1 | — (`rt5682s`) | 1 | codec du Tarkin, absent de quigon |
| `sbs,sbs-battery` | 1 | — (0x0b) | 1 | adresse 0x0f sur le tunnel EC |
| `google,cros-ec-spi` | 1 | 1 | 1 | EC, IRQ GPIO 132 |
| `google,cros-ec-i2c-tunnel` | 1 | 1 | 1 | tunnel vers la batterie |
| `mediatek,mt8189-mali` | 1 | 1 | 1 | GPU, mêmes adresse/IRQ/domaines |
| `mediatek,mt8189-mfgcfg` | 1 | 1 | 1 | clock MFG |
| `mediatek,mt8189-emicfg-ao-mem` | 1 | 1 | — | syscon SMI de MFG1 |
| `mediatek,mt8189-mmsys` | 1 | 1 | 1 | pipeline d'affichage |
| `mediatek,mt8189-edp-tx` | 1 | 1 | 1 | 4 lanes, swing 3 |
| `mediatek,mt8189-edp-dvo` | 1 | 1 | 1 | pont DVO |
| `mediatek,mt8189-disp-{mutex,ovl,rdma,pwm}` | 4 | 4 | 4 | pipeline |
| `mediatek,mt8189-xhci` | 1 | 1 | 1 | VBUS GPIO 131 |
| `mediatek,mt8189-tphy` | 1 | 1 | 1 | PCIe, `generic-tphy-v2` |
| `mediatek,mt8189-spi` | 1 | 1 | 1 | EC sur SPI0 |
| `mediatek,mt8189-wdt` | — | 1 | — | **différence assumée**, §4.4 |
| `mediatek,mt8183-ufshci` | — | 1 | — | le CM1406 n'a pas d'UFS |
| `mediatek,mt8189-rt5650-sound` | — | — | 1 | **manquant**, §4.2 |
| `pwm-backlight`, `regulator-fixed`, `edp-panel` | 1 / 5 / 1 | — | — | le ChromeOS exprime ces rails par d'autres moyens |
| `operating-points-v2`, `shared-dma-pool` | 1 / 2 | 1 / 2 | — / — | OPP GPU, pools SCP/ADSP |

Le nombre de nœuds totaux (expérimental 122, quigon 56, ChromeOS 51) n'a pas de
sens en soi : notre fichier ajoute des nœuds `power-domain` explicites et des
`pins` que les autres expriment dans un `.dtsi` non inclus.

## 3. Les douze domaines, un par un

### 3.1 CPU et clusters

Aucun des quatre arbres board ne décrit les CPU : ils viennent de
`mt8189.dtsi` (mainline) et du `dtsi` ChromeOS. Le contrôle se limite donc à :

* le `compatible` de carte est `google,tarkin","mediatek,mt8189` dans les deux
  arbres Tarkin — **vérifié identique** ;
* aucun nœud `cpu` n'est redéfini : notre fichier ne touche pas aux clusters, ce
  qui est le comportement voulu (une erreur de fréquence CPU n'a pas à être
  introduite par un port de carte).

Conclusion : **non validable ici** (le SoC dtsi n'est pas appliqué), **non
modifié** par nous.

### 3.2 GIC

Idem : le contrôleur d'interruption appartient au dtsi du SoC. Ce que nous
apportons sont des numéros de SPI (269-271 pour le GPU, 243 pour xHCI, 459 pour
SPI0, 471 pour le PWM, 302-380 pour l'affichage) : ils sont **recopiés du DTS
ChromeOS**, et `lib-dtcompare.py` vérifie que le GPU et xHCI portent les mêmes
numéros que l'arbre de la carte.

### 3.3 Clocks

| Élément | ChromeOS | quigon | expérimental | Verdict |
|---|---|---|---|---|
| source MFG | `mfgcfg` | `mfgcfg` + `MAINPLL` (patch ref-mux) | `mfgcfg` + `MAINPLL` | suivi quigon : sans le mux, la fréquence demandée par l'OPP n'est pas celle obtenue |
| clock du GPU | 1 (`CLK_MFG_BG3D`) | 1 | 1 | identique |
| clock du pipeline | `mmsys` | `mmsys` | `mmsys` + `mm-infra` | ajout mainline, la hiérarchie est explicite |

### 3.4 Régulateurs

| Rail | ChromeOS | expérimental | Pourquoi |
|---|---|---|---|
| `vproc1` (GPU core) | nom d'origine, couplé à `vsram_proc1` | renommé `buck_vgpu`, non couplé | `mtk-regulator-coupler` refuse `vproc1` en mainline → -ENOTSUPP → échec du probe MT6359 entier |
| `vsram_proc1` | couplé, suit `vproc1` | figé 900 mV | conséquence du précédent ; risque documenté dans `docs/GPU-COMPATIBILITY.md` §4.2 |
| `pp3300_edp_x` | sans `regulator-boot-on`, piloté par un GPIO | idem, GPIO 25 | **identique au firmware** : le rail est coupé au repos |
| `pp3300_s3` (trackpad) | présent | présent | alimentation du Elan |
| `ppvar_sys`, `pp3300_z1` | implicites | modélisés | le régulateur fixe est le seul moyen mainline de représenter un rail toujours présent |
| `vufs`, `vpa` | toujours allumés | idem | laissé par le bootloader ; ne pas les couper évite un crash précoce |

### 3.5 Domaines de puissance

Hiérarchie **identique** entre ChromeOS, quigon et expérimental :
`MFG0 → MFG1 → {MFG2, MFG3}`, `MM_INFRA → DISP`, `EDP_TX_DORMANT`.

Deux ajouts par rapport à ChromeOS, tous deux repris de quigon et justifiés :

* `mediatek,smi = <&emicfg_ao_mem>` sur MFG1 : sans lui, la protection du bus est
  écrite dans `INFRACFG_AO` et MFG1 se rallume non protégé après une veille ;
* `clocks`/`clock-names` explicites sur MFG1 et MM_INFRA.

### 3.6 eMMC

**Aucun nœud `mmc0` dans notre DTS, volontairement.** Le disque interne n'est
jamais décrit par ce projet : un `mmc0` activé est exactement le chemin par
lequel un noyau expérimental écrirait dans le stockage de la machine. ChromeOS
l'active, quigon aussi ; nous non. `lib-dtcompare.py` échoue si quelqu'un l'ajoute
(entrée `FORBIDDEN`). `mmc1` est explicitement désactivé (le CM1406 n'a pas de
carte SD accessible).

### 3.7 USB

| Élément | ChromeOS | quigon | expérimental |
|---|---|---|---|
| contrôleur | `xhci` MT8189 | idem | idem |
| VBUS | GPIO 131 (`AP_XHCI_INIT_DONE`) | GPIO 131 | GPIO 131 |
| phys | u2 + u3 (SS) | idem | idem |
| hub USB-A | DSP1↔c1, DSP2↔a0, DSP3↔c0, DSP4↔a1 | n/a | non décrit (hors périmètre) |

Le hub n'est pas décrit : le décrire exigerait un nœud `usb-hub` sur un bus
qu'on n'a pas encore validé, et il n'est pas nécessaire pour booter depuis le
stick. `xhci0` suffit au strict nécessaire.

### 3.8 Affichage / eDP

C'est la partie la plus fragile, et il faut être précis sur ce qu'on affirme :

* **structure** (DVO → eDP-TX → panneau par `aux-bus`) : identique aux trois
  arbres ;
* **adresses et IRQ** : recopiées de ChromeOS (`0x14017000`, `0x11b70000`,
  `0x11e10000`, SPI 325/380) ;
* **liaison** : 4 lanes, `swing-level = <3>`, `max-linkrate-mhz = <5400>` —
  valeurs quigon, **non vérifiées sur Tarkin** ; le ChromeOS ne les donne pas
  (son driver eDP les code en dur). C'est le seul endroit de notre DTS où une
  valeur vient de quigon sans confirmation par l'arbre de la carte, et c'est
  marqué `QUIGON:` dans le fichier ;
* **panneau** : nœud `compatible = "edp-panel"` — **aucun binding upstream
  n'existe pour ce nom**. Le nœud décrit le matériel mais ne peut pas être
  validé, et aucun driver ne se liera dessus en mainline pur. Conséquence :
  l'affichage est **expérimental**, pas fonctionnel, jusqu'à un driver de
  panneau eDP ;
* **rétroéclairage** : PWM GPIO 29, enable GPIO 13, `post-pwm-on-delay-ms = <1>`
  (valeur quigon, non contestée par ChromeOS qui n'a pas de nœud backlight).

### 3.9 GPU

Voir `docs/GPU-COMPATIBILITY.md` pour le verdict (**B**). Ce qui relève du DT :

| Élément | ChromeOS | quigon | expérimental |
|---|---|---|---|
| `reg` | `0x13000000`, 16 KiB | identique | identique |
| interruptions | 271/270/269 | identiques | identiques |
| domaines | MFG2, MFG3 | identiques | identiques |
| clock | `CLK_MFG_BG3D` | identique | identique |
| `mali-supply` | `vproc1` | `buck_vgpu` | `buck_vgpu` |
| OPP | 390-1100 MHz | identique | identique (recopiée, non étendue) |
| `compatible` | `mediatek,mt8189-mali` | idem + `arm,mali-valhall-jm` | idem |

Noter que le ChromeOS DTS **n'a pas** de fallback `arm,mali-valhall-jm` : le
noyau ChromeOS (KBase/native) ne s'en sert pas. L'ajouter est le seul moyen de
rendre le nœud acceptable pour Panfrost — et cela **ne prouve rien** sur le GPU :
c'est une déclaration de modèle, pas une mesure.

### 3.10 Audio

| Élément | ChromeOS | quigon | expérimental |
|---|---|---|---|
| codec | `realtek,rt5650` @0x1a | `rt5682s` @0x1a | `realtek,rt5650` @0x1a |
| IRQ | GPIO 4 | GPIO 4 | GPIO 4 |
| sleeve/jack | GPIO 30 | `cbj-sleeve-gpio` absent | GPIO 30 |
| driver machine | `mediatek,mt8189-rt5650-sound`, dai-link 0/1 | machine nau8825 écrite par quigon | **absent** |

**Différence assumée et bloquante** : aucun driver machine `mt8189-rt5650`
n'existe. Le nœud du codec est déclaré (le driver `rt5645` le prendra en charge),
mais **aucune carte son ne se liera**. Le dire est le seul comportement honnête :
un `aplay -l` vide est attendu.

Réserve d'adresse mémoire : deux pools `shared-dma-pool` (SCP `0x50000000`,
AFE `0x60000000`) sont déclarés. Sans le dtsi du SoC, on ne peut pas vérifier
qu'ils ne chevauchent pas une autre réservation — **point à contrôler au premier
build** (`dtc` échouerait, ou pire, ne le verrait pas).

### 3.11 Wi-Fi

| Élément | ChromeOS | quigon | expérimental |
|---|---|---|---|
| bus | PCIe | PCIe | PCIe |
| carte | MT7925 (CM1406) | MT7922 | **non décrite** |
| T-PHY | v2 | v2 (patch chromeos-init) | v2 |

La carte Wi-Fi n'est **pas** décrite : le driver `mt7925e` n'est pas dans le
périmètre minimal, et une erreur d'identification radio (MT7922 vs MT7925) est
exactement le genre d'hypothèse que le brief interdit. `pcie` est activé,
`pciephy` en v2, donc **le bus est prêt** ; la radio reste à faire.

### 3.12 Bluetooth

Absent des trois arbres board (il est sur UART dans le dtsi quigon). Non décrit
ici, non revendiqué.

### 3.13 Trackpad

| Élément | ChromeOS | quigon | expérimental |
|---|---|---|---|
| contrôleur | `ap_i2c_tchpad` | même | `&i2c4` |
| périphériques | Elan 0x2c **et** Pixart 0x15 (`fail-needs-probe`) | Pixart 0x15 | **Elan 0x2c seul** |
| IRQ | GPIO 125 | GPIO 125 | GPIO 125 |
| alimentation | `pp3300_s3` | — | `pp3300_s3` |

Le nœud Pixart est **omis** : ChromeOS lui-même ne le sonde pas. Un nœud par
périphérique réellement présent ; l'ajouter créerait un second périphérique
I2C qui échouerait au probe à chaque boot.

### 3.14 Clavier

| Élément | ChromeOS | quigon | expérimental |
|---|---|---|---|
| EC | `cros-ec-spi` | `cros-ec-spi` | `cros-ec-spi` |
| `linux,keymap` | matrice Tarkin | matrice obiwan v3.0 | **omis** |
| `function-row-physmap` | présente | présente | **omise** |

C'est la décision la plus discutable du fichier, et elle est délibérée : recopier
le keymap quigon donnerait un clavier qui produit des caractères faux. Un clavier
muet se voit ; un clavier faux se croit validé. La matrice Tarkin doit être
extraite du firmware (§5).

## 4. Les cinq différences qui comptent, expliquées

### 4.1 Pas de `mmc0` (eMMC)

Voit §3.6. Différence **par rapport aux trois autres arbres**, et c'est un choix
de sécurité, pas un oubli. Le nœud eMMC est le seul objet du DT capable de faire
écrire un noyau expérimental dans le disque de la machine.

### 4.2 Pas de driver machine audio

Voir §3.10. Le nœud codec existe, la carte son n'existera pas. Un `compatible`
`mediatek,mt8189-rt5650-sound` recopié du ChromeOS produirait un nœud que
personne ne sonde ; nous ne l'avons pas mis.

### 4.3 Pas de keymap clavier

Voir §3.14.

### 4.4 Pas de nœud watchdog

Quigon déclare un `mediatek,mt8189-wdt`. Notre DTS ne le fait pas parce que le
DTS ChromeOS du Tarkin ne le fait pas non plus : le watchdog y est décrit dans
le dtsi du SoC. En revanche notre ligne de commande utilise
`mtk_wdt.start_timeout=31`, paramètre ajouté par
`mainline-mtk-wdt-arm-at-boot.patch`. **Si ce paramètre n'existe pas dans le
noyau construit, l'argument est ignoré silencieusement** — pas d'erreur, juste
pas de chien de garde. C'est un point de vérification au boot, pas une
supposition (§5).

### 4.5 Rails SRAM et couplage

Voir §3.4 : c'est une conséquence directe d'une limitation mainline, pas un choix
de conception. Le risque associé est décrit dans `docs/GPU-COMPATIBILITY.md`.

## 5. Ce qui reste à faire pour valider davantage, dans l'ordre

| # | Action | Ce que ça débloque | Coût |
|---|---|---|---|
| 0 | Extraire la matrice clavier du firmware Tarkin (sur une machine, hors de ce dépôt) | un clavier utilisable | faible |
| 1 | Appliquer la série `10-dtsi` puis re-lancer `lib-dts2.py` **avec** les vrais `dt-bindings` | phandles réellement résolus, `#include` complets | moyen |
| 2 | Compiler avec `dtc` (dans le noyau) et regarder **tous** les avertissements | `reg`/`#address-cells`, chevauchements de `reserved-memory` | faible, dès qu'un noyau compile |
| 3 | `make dtbs_check` avec `dt-schema` | les schémas, y compris le manque de binding du GPU et de `edp-panel` | moyen |
| 4 | Booter sur un CM1406 via le stick, sans accélération revendiquée | les quatre commandes de `docs/GPU-COMPATIBILITY.md` §5 | élevé, et c'est la seule preuve |

Tant que 1 à 3 ne sont pas faits, la validation de ce document est
**structurelle et de provenance** : elle prouve que le fichier est bien formé et
que ses valeurs viennent de la bonne carte, pas qu'il décrit correctement le
matériel.
