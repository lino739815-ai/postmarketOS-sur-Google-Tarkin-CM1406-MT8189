# Noyau, modules et micrologiciels — reproductibilité

Ce document répond à une seule question : **comment mettre à jour le noyau d'une
clé Tarkin de façon reproductible et vérifiable, sans jamais perdre la machine ?**

Le noyau n'est pas construit par ce projet. Il est fourni par ChromeOS, signé avec
les clés de développement, et démarré par depthcharge. Ce que ce projet rend
reproductible, c'est **l'ensemble des fichiers qui doivent voyager avec lui** —
modules, micrologiciels, version, empreintes — pour qu'une mise à jour de ChromeOS
puisse être suivie d'une mise à jour déterministe de la clé au lieu d'une
réinstallation.

> **Aucun noyau alternatif n'est proposé ici.** Remplacer le noyau ChromeOS par un
> noyau principal (mainline) n'a pas été prouvé bootable sur le CM1406 : la
> condition posée en phase 1 reste entière. Voir la section « Piste mainline » en
> fin de document — c'est une piste documentée, pas une recette appliquée.

## 1. Ce qui est vérifié, et pourquoi

| Élément | Emplacement sur la clé | Pourquoi il doit être identique |
|---|---|---|
| Modules | `/usr/lib/modules/<version>/` | Un module d'une autre version ne se charge pas (`Unknown symbol`, ou pire : chargement silencieux d'un module incompatible). La version doit correspondre **exactement** à `uname -r`. |
| Micrologiciels | `/usr/lib/firmware/updates/` | Le noyau cherche d'abord dans `updates/`, puis dans le dossier du paquet `linux-firmware`. Écrire dans `updates/` garantit que les blobs ChromeOS l'emportent sur ceux d'Alpine. |
| Image FIT | partition 1 de la clé | Contient le noyau **et** le DTB de la carte **et** les DTBO. Changer le noyau sans re-signer cette image ne change rien au démarrage. |
| Version | `/etc/tarkin/kernel-release` | Permet de refuser un démarrage sur des modules qui ne correspondent pas. |
| Manifeste | `/etc/tarkin/kernel-manifest` | La liste `<sha256>  <taille>  <chemin>` qui rend la comparaison possible entre deux machines. |

Le manifeste est trié avec `LC_ALL=C` et les chemins y sont **relatifs à la
racine** : deux clés préparées sur deux Chromebooks différents produisent des
fichiers comparables octet pour octet.

## 2. Modules indispensables

Liste tenue dans `scripts/lib-kernel.sh` (`TARKIN_KERNEL_MODULES_REQUIRED`), donc
partagée par le script de synchronisation et par les tests :

| Module | Rôle | Sans lui |
|---|---|---|
| `mt7925e` | Wi-Fi MediaTek MT7925 (PCIe) | pas de réseau |
| `mtk_drm` | DRM/KMS MediaTek | pas d'affichage après le noyau |
| `mtk_dsi` | sortie DSI vers le panneau | écran noir |
| `mtk_mutex` | arbitrage des plans d'affichage | artefacts, écran figé |
| `cros_ec_spi` | bus de l'EC ChromeOS | pas de clavier, pas de capteurs |
| `cros_ec_keyb` | clavier via l'EC | pas de clavier interne |
| `i2c_hid` | périphériques HID I²C | pas de pavé tactile |
| `hid_multitouch` | pavé tactile Elan | pas de gestes |
| `snd_soc_rt5650` | codec Realtek RT5650 | pas de son |
| `snd_soc_mt8189` | carte son de la plateforme | pas de carte ALSA |

Les modules sont vérifiés *présents* et non *chargés* : beaucoup sont compilés en
dur (`=y`) dans le noyau ChromeOS et n'ont donc pas de `.ko`. Le test accepte les
trois cas : `.ko` présent, `builtin` dans la liste du noyau, ou entrée
`/sys/module/<nom>` sur la carte.

## 3. Micrologiciels indispensables

Trois blobs MT7925, sans lesquels ni le Wi-Fi ni le Bluetooth ne fonctionnent :

```
mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin
mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin
mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin
```

Ils proviennent de ChromeOS (`/lib/firmware/`). Une version distribuée par
`linux-firmware` peut être plus ancienne ; c'est précisément pourquoi l'installeur
et `kernel-sync.sh` écrivent dans `updates/`, qui a priorité.

## 4. Le cycle de mise à jour

### 4.1 Après une mise à jour de ChromeOS

ChromeOS met à jour son noyau ; la clé contient encore les modules de l'ancienne
version. La clé démarre (le noyau est celui de la partition 1 de la clé, re-signé
lors de la préparation), mais peut se retrouver sans réseau ou sans affichage si
un module a changé d'ABI.

Depuis ChromeOS, sur le Chromebook :

```sh
sudo bash scripts/kernel-sync.sh --diff      # que ferait --update ?
sudo bash scripts/kernel-sync.sh --update    # copie modules + firmware, re-signe
```

`--update` :

1. supprime les arbres `/usr/lib/modules/*` dont la version n'est pas celle qui
   tourne — un arbre périmé fait croire à `depmod` qu'il existe des modules
   qu'aucun noyau ne sait charger ;
2. copie `/lib/modules/<version>` **tel quel** ;
3. copie `/lib/firmware/` dans `/usr/lib/firmware/updates/` ;
4. écrit `/etc/tarkin/kernel-release` et régénère le manifeste **depuis la clé**,
   pas depuis la machine hôte : le manifeste décrit donc ce qui est réellement
   parti sur la clé ;
5. appelle `scripts/repair-boot.sh --kernel-only`, qui re-signe l'image FIT avec
   `--flags 0` et la réécrit en vérifiant la relecture.

Aucune étape ne formate, ne repartitionne, ni n'écrit sur le disque interne. Les
paquets installés et les fichiers de l'utilisateur sont conservés.

### 4.2 Vérification

Sur la clé, après redémarrage :

```sh
sudo bash scripts/kernel-sync.sh --verify
```

Quatre contrôles, dans cet ordre :

1. le dossier de modules de la version du manifeste existe ;
2. `uname -r` correspond à la version du manifeste ;
3. les modules et micrologiciels **indispensables** sont présents (§2, §3) ;
4. chaque fichier du manifeste est présent et son SHA-256 est identique.

Code de sortie `0` si tout concorde, `1` sinon, avec la liste des différences.

Depuis ChromeOS, sur une clé non montée :

```sh
sudo bash scripts/kernel-sync.sh --verify --stick /dev/sdX
```

La partition 2 est montée **en lecture seule** et démontée automatiquement.

### 4.3 Reprise après une mise à jour qui casse la clé

Deux cas, deux gestes :

| Symptôme | Cause | Geste |
|---|---|---|
| La clé démarre, mais pas de Wi-Fi / pas d'écran | modules plus à jour | `kernel-sync.sh --update` |
| La clé refuse de démarrer (écran « missing OS ») | image FIT non re-signée, ou priorité perdue | `scripts/repair-boot.sh` |

`repair-boot.sh` refait la chaîne complète : re-signature du noyau qui tourne,
copie des modules, `cgpt add -i 1 -S 1 -T 1 -P 15`, réactivation du démarrage USB.
Il vérifie ensuite la relecture (`cmp` + `vbutil_kernel --verify`) : si la clé
ment, il s'arrête au lieu de laisser une machine non démarrable.

## 5. Ce que ce mécanisme ne prouve pas

Il rend le **contenu** identique et auditable. Il ne prouve pas que le noyau
démarre sur le CM1406 : cette preuve ne peut venir que de la carte. Après chaque
`--update`, la séquence obligatoire est :

1. démarrer la clé (Ctrl+U), se connecter ;
2. `sudo bash tests/test-hardware.sh --report /tmp/hw.json` ;
3. `sudo bash scripts/kernel-sync.sh --verify`.

Une mise à jour de noyau n'est **terminée** que lorsque ces trois étapes ont
tourné sur la carte. Les résultats se conservent dans `/var/log/tarkin/` et le
rapport JSON permet de comparer deux mises à jour.

## 6. Piste mainline (documentée, non appliquée)

Remplacer le noyau ChromeOS par un noyau principal est la seule voie vers
l'accélération GPU (voir `docs/GRAPHICS.md`), et c'est aussi la seule qui
détruirait le filet de sécurité actuel. L'état factuel :

- l'arbre principal ne contient pas encore de `mt8189.dtsi` ni de compatible
  `mediatek,mt8189` ; la série est en revue ;
- la carte sœur MT8189 (« quigon », Lenovo IdeaPad Slim 3 Chromebook) tourne
  `linux-next` d'après le fil ALSA UCM ; c'est la meilleure référence existante ;
- sur MediaTek, depthcharge ne sait pas démarrer un binaire UEFI : il n'y a pas de
  chemin MrChromebox. Un noyau mainline doit donc être empaqueté en image FIT et
  signé avec les clés de développement, exactement comme le noyau ChromeOS ;
- le retour arrière n'est possible que si la clé USB de secours (ChromeOS
  récupération) est prête **avant** l'essai.

Conséquence pratique : un noyau mainline s'essaierait **sur la clé**, jamais sur
le disque interne, et seulement après avoir vérifié la procédure de retour. Ce
document ne fournit pas de recette, parce qu'aucune n'a été validée sur un CM1406.

## 7. Fichiers concernés

| Fichier | Rôle |
|---|---|
| `scripts/lib-kernel.sh` | définitions partagées : modules requis, micrologiciels, manifeste |
| `scripts/kernel-sync.sh` | `--manifest`, `--verify`, `--diff`, `--update` |
| `scripts/repair-boot.sh` | re-signature complète ; `--kernel-only` pour `kernel-sync` |
| `scripts/check-usb.sh` | diagnostic de la clé (`--full`) |
| `tests/test-kernel.sh` | 10 tests hors ligne : déterminisme du manifeste, détection d'un fichier modifié, absence d'écriture sur le disque interne |
| `tests/test-hardware.sh` | 14 contrôles physiques, dont `modules` et `firmware` |
