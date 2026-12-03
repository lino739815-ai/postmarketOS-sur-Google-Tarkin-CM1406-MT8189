# postmarketOS sur ASUS Chromebook CM1406 (Google Tarkin, MT8189)

Faire démarrer **postmarketOS** sur le Chromebook **ASUS CM1406** — le « Detachable
CM14 » à SoC MediaTek MT8189 — **depuis une clé USB**, sans ouvrir la machine, sans
souder, sans remplacer le firmware.

Le projet est inspiré de
[codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh](https://github.com/codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh)
(Arch Linux ARM sur le même matériel). L'idée est la même et c'est la clé de tout :

> on **ne remplace pas** le noyau ChromeOS : on reprend le noyau d'origine, on le
> **re-signe** avec les clés de développement présentes dans ChromeOS et on lui
> donne une **ligne de commande** qui monte un rootfs postmarketOS. Ce noyau sait
> déjà piloter cet écran, ce clavier et ce GPU MediaTek ; c'est ce qui rend le
> démarrage possible. Un noyau générique n'y arrive pas.

Ce projet-ci remplace le rootfs Arch par un **rootfs postmarketOS** (base Alpine,
OpenRC, dépôts postmarketOS) et fournit un terminal plein écran sur la dalle
interne, plus les outils pour diagnostiquer et réparer.

> ⚠️ **État : expérimental.** Ce dépôt n'a pas encore été testé sur une machine
> physique avec postmarketOS. Le noyau, l'écran, le clavier et le GPU sont ceux du
> noyau ChromeOS : c'est la partie qui fonctionne. Ce qui reste fragile est la
> couche postmarketOS (paquets, services OpenRC, Wi-Fi). Lisez
> [docs/REFERENCE.md](docs/REFERENCE.md) avant de vous lancer, et gardez une clé de
> secours avec ChromeOS dessus.

---

## Ce que vous obtenez

| | |
|---|---|
| Écran | dalle interne du CM1406, via `cage` + `foot` (terminal plein écran) |
| Clavier | disposition choisie à l'installation (`fr` par défaut) |
| Compte | utilisateur `user`, `sudo` ; le compte `root` est verrouillé |
| Réseau | Wi-Fi MT7925 (WPA2), configuré à l'installation ou après coup |
| Système | postmarketOS edge : `apk`, OpenRC, `postmarketos-base` |
| Stockage | clé USB par défaut ; les partitions ChromeOS ne sont jamais formatées (l'eMMC est un choix séparé, manuel, qui les remplace) |
| Démarrage | `Ctrl+U` au firmware, ou « Boot from external disk » |

Pas de bureau graphique : le projet vise un système qui **démarre**, se connecte et
se met à jour. Un bureau pourra s'ajouter ensuite (voir
[docs/REFERENCE.md](docs/REFERENCE.md), « Aller plus loin »).

---

## Avant de commencer

Il faut :

1. un **ASUS Chromebook CM1406** (google-tarkin, MT8189) ;
2. le **mode développeur activé** (`Échap + Recharger + Power`, puis `Ctrl+D`) ;
3. une **clé USB de 8 Go minimum** (16 Go confortable) — **elle sera effacée** ;
4. une connexion **Internet** dans ChromeOS (le rootfs et les paquets se
   téléchargent) ;
5. environ **10 minutes**, et de la patience pour le premier démarrage.

L'installateur lance lui-même toutes ces vérifications : vous n'avez rien à
préparer à la main. Pour les lire sans rien modifier :

```sh
# dans ChromeOS, en mode développeur : Ctrl+Alt+T, tapez "shell"
cd ~/Downloads/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
sudo bash install/install-usb.sh --select-only   # liste les disques, s'arrête là
```

Le rapport dit précisément ce qui manque (`[FAIL]`) ou ce qui est à surveiller
(`[warn]`).

---

## Installation

Tout se fait **dans ChromeOS**, sur la machine cible. Rien depuis une autre
machine, rien par SSH.

### 1. Récupérer le projet

```sh
cd ~/Downloads
git clone https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
cd postmarketOS-sur-Google-Tarkin-CM1406-MT8189
```

(`git` n'est pas toujours présent ; sinon téléchargez l'archive ZIP depuis GitHub
et décompressez-la dans `~/Downloads`.)

### 2. Brancher la clé USB, puis lancer

Une seule commande, depuis un VT2 de ChromeOS (`Ctrl+Alt+F2`, puis
`chronos` / `sudo`). Pas de Crosh : Crosh n'a ni `sudo` ni `futility`.

```sh
sudo bash install.sh
```

`install/install-usb.sh` est le vrai script ; `install.sh` y mène. Rien d'autre
n'est à lancer : ni `preflight-tarkin.sh`, ni `extract-kernel.sh`, ni
`repack-kernel.sh`. L'installateur les fait lui-même, dans cet ordre :

1. il vérifie la machine (tableau `google,tarkin`, MT8189, outils, devkeys) ;
2. il liste les disques, dit lesquels sont des clés USB utilisables et
   **pourquoi** les autres ne le sont pas (c'est là que l'eMMC interne, le
   disque qui porte ChromeOS, et une clé déjà montée sont écartés) ;
3. il lit la partition du **noyau ChromeOS en cours**, la re-signe avec
   `--flags 0`, et valide le FIT (DTB Tarkin + les cinq overlays) ;
4. il demande le chemin exact du disque — une fois, en dernier ;
5. il écrit.

Si la clé manque, si le noyau ne peut pas être récupéré, ou si le FIT est
invalide, **l'installateur s'arrête avant d'avoir touché la clé**, et le dit.

Le script :

1. liste les disques USB et vous laisse choisir (le disque interne est refusé) ;
2. télécharge la **base Alpine aarch64** (~4 Mo, reprise automatique si coupure) ;
3. demande un **mot de passe** pour `user` (relu deux fois, étoiles affichées) ;
4. demande le **réseau Wi-Fi** (ou reprend celui enregistré dans ChromeOS) ;
5. écrit une table **GPT ChromeOS** : partition 1 = noyau, partition 2 = rootfs ;
6. formate, extrait, installe **postmarketOS + le terminal + le Wi-Fi + sudo** ;
7. copie les **modules et firmwares du noyau ChromeOS en cours** (indispensable) ;
8. **re-signe le noyau** avec `--flags 0`, l'écrit, puis **relit et vérifie** ;
9. active `dev_boot_external=1` et `dev_boot_signed_only=0`.

À la fin, tout est vérifié. Si quelque chose s'arrête (réseau, batterie,
redémarrage), **relancez la même commande** : l'installation propose de reprendre
là où elle s'était arrêtée.

Options utiles :

```sh
sudo bash install.sh --dry-run          # vérifie et affiche le plan, ne touche à rien
sudo bash install.sh --keymap us        # clavier QWERTY
sudo bash install.sh --wifi-ssid "Freebox-1234"
sudo bash install.sh --fresh            # ignore une installation interrompue
```

### 3. Démarrer sur la clé

1. Laissez la clé branchée, éteignez, rallumez.
2. À l'écran « OS verification is OFF », appuyez sur **Ctrl+U** (ou choisissez
   « Boot from external disk »).
3. Comptez **1 à 2 minutes** : le logo du firmware reste affiché un moment, puis le
   terminal apparaît sur la dalle.

Mot de passe : celui choisi à l'installation (pour `sudo`). `root` est verrouillé.

### 4. Revenir à ChromeOS

Éteignez, débranchez la clé, rallumez, puis **Ctrl+D**.

---

## Deux modes d'installation

| Mode | Ce qui est écrit | ChromeOS | Où |
|---|---|---|---|
| **Clé USB** (défaut) | une clé USB, rien d'autre | intact, démarre en premier | `install.sh` |
| **eMMC** (sur demande) | le stockage interne, table de partitions comprise | **détruit** | `install/install-emmc.sh` |

Le mode USB se défait en retirant la clé. Le mode eMMC ne se défait qu'avec une
**clé de récupération ChromeOS** fabriquée pour ce modèle *avant* l'installation,
parce qu'il efface la partition de récupération dont la machine aurait besoin.
Lisez [docs/EMMC_RECOVERY.md](docs/EMMC_RECOVERY.md) avant, pas après.

L'installateur eMMC n'est appelé par **aucun** script et par **aucun** workflow :
un test échoue si on l'y branche. Il ne se lance que si vous tapez son nom, et il
commence toujours par un `--dry-run` :

```sh
# 1. vérifier, sans rien écrire : cible, taille, montages, phrase demandée
sudo bash install/install-emmc.sh --dry-run

# 2. installer pour de vrai (la phrase à taper est affichée, ex. « ERASE mmcblk0 »)
sudo bash install/install-emmc.sh --target /dev/mmcblk0
```

Ce qu'il refuse, sans exception : un disque USB, un disque dont le nom n'est pas
`mmcblk*`, une cible absente (il ne devine jamais), plusieurs disques internes,
un disque qui porte `/` ou `/usr`, un disque monté, un disque utilisé par
device-mapper/RAID, un disque qui porte du swap. Il ne flashe pas le firmware :
il affiche les deux commandes `crossystem` à lancer vous-même.

Détail complet du déroulé : [docs/EMMC_INSTALLATION.md](docs/EMMC_INSTALLATION.md).

---

## Construire sans PC Linux

Le projet n'a plus de machine Linux derrière lui. Tout ce qui peut être calculé
l'est dans **GitHub Actions** (`.github/workflows/build.yml`) : tests, rootfs
Alpine aarch64, description FIT, image USB, vérification de l'image, sommes de
contrôle. Les artefacts se téléchargent depuis l'onglet *Actions* du dépôt.

Ce que CI ne peut pas fabriquer : **la partition noyau**. Sur cette machine,
Depthcharge ne lance pas « un fichier noyau » : il lance une partition noyau
ChromeOS, c'est-à-dire un *keyblock* vboot, un *préambule*, puis un blob qui
contient le noyau **et l'arbre de périphériques** de la carte. Le keyblock doit
être signé avec les devkeys de la machine, qui sont sur le Chromebook
(`/usr/share/vboot/devkeys/`) et nulle part ailleurs.

**Donc, sans blob fourni, aucune image n'est construite.** C'était le défaut de
la phase 10 : CI fabriquait 4 Mio de zéros avec la signature `ARMd` à l'offset
56 et publiait le résultat comme une image. Elle ne pouvait pas démarrer, et un
simple nombre magique suffisait à la faire passer pour plausible. La CI publie
maintenant le rootfs, la description FIT et sa validation ; l'image n'apparaît
que si un blob qu'elle a **vérifié** lui est fourni.

Voir [docs/PHASE11-VBOOT.md](docs/PHASE11-VBOOT.md) pour le format exact et ce
qui reste impossible ici.

## Sans PC Linux : installer depuis le Chromebook lui-même

La phase 12 supprime le PC Linux intermédiaire. Le noyau n'est **pas** dans ce
dépôt et n'est **pas** publié par la CI : il est lu sur le Chromebook, dans la
partition de noyau ChromeOS en cours d'exécution, puis re-signé sur place avec
les devkeys de la machine.

La procédure complète, en français, est ici :
**[docs/INSTALLATION-SANS-PC.md](docs/INSTALLATION-SANS-PC.md)**.
Le détail technique et le tableau des refus sont dans
[docs/PHASE12-ON-DEVICE.md](docs/PHASE12-ON-DEVICE.md), et les chemins exacts
cités dans [docs/PHASE12-REFERENCE-AUDIT.md](docs/PHASE12-REFERENCE-AUDIT.md).

Les quatre commandes, depuis un VT2 du CM1406 (pas depuis Crosh : Crosh n'a ni
`sudo` ni `futility`) :

```sh
sudo bash scripts/chromeos/extract-kernel.sh      # lit le noyau ChromeOS
sudo bash scripts/chromeos/repack-kernel.sh       # re-signe, --flags 0
sudo bash install/install-usb.sh --device /dev/sdX
sudo bash scripts/check-usb.sh --device /dev/sdX  # ne modifie rien
```

Voir [docs/PHASE9-BUILD.md](docs/PHASE9-BUILD.md) et, pour l'essai physique,
[docs/PHASE9-BOOT.md](docs/PHASE9-BOOT.md).

---

## Après le premier démarrage

```sh
sudo tarkin-wifi "NomDuRéseau"     # se connecter au Wi-Fi (mot de passe demandé)
sudo apk update && sudo apk upgrade
sudo tarkin-diag                   # diagnostic complet, à copier dans un rapport
sudo reboot
```

Le réseau enregistré à l'installation démarre tout seul. Pour le reste, c'est de
l'Alpine/postmarketOS standard : `apk add`, `rc-update`, `rc-service`.

---

## Si ça ne démarre pas

| Symptôme | À faire |
|---|---|
| Rien avec `Ctrl+U` | `sudo bash scripts/check-usb.sh --full` dans ChromeOS : signature du noyau et modules vérifiés |
| Logo figé, écran noir | Attendez 3 min ; sinon `sudo bash scripts/repair-boot.sh` dans ChromeOS |
| Le clavier écrit faux | Réinstallation avec `--keymap us`, ou éditez `XKB_DEFAULT_LAYOUT` dans `/etc/tarkin/console.env` |
| Plus de démarrage après une mise à jour ChromeOS | `sudo bash scripts/repair-boot.sh` : re-signe le nouveau noyau et recopie les modules |
| Pas de Wi-Fi | `sudo tarkin-wifi --list`, puis `sudo tarkin-wifi "Nom"` |
| Le firmware refuse la clé | `dev_boot_signed_only` doit valoir `0` ; l'installeur le met, `repair-boot.sh` le remet |

Le détail de chaque cas est dans [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

---

## Comment ça marche

```
GPT de la clé USB
┌──────────────────────────┬──────────────────────────────────────────┐
│ p1  « KERN-A »           │ p2  « PMOS »                             │
│ type ChromeOS kernel     │ ext4, label PMOS                         │
│ GUID fe3a2a5d-…          │ rootfs postmarketOS                      │
│ 64 Mo, noyau re-signé    │ /etc, /usr, /lib/modules, /lib/firmware  │
│ flags = 0                │ /home/user                               │
└──────────────────────────┴──────────────────────────────────────────┘
```

Le firmware ChromeOS accepte le noyau de la partition 1 parce qu'il est signé avec
les clés de développement (`/usr/share/vboot/devkeys/`) et que
`dev_boot_signed_only=0`. Ce noyau est celui de ChromeOS, reconditionné :

```
root=PARTUUID=<uuid de p2>/PARTNROFF=1 … init=/sbin/init
```

Il monte donc le rootfs de la clé et lance **OpenRC**, qui démarre `seatd` puis
`tarkin-console` (`cage` + `foot`) sur la dalle interne.

Le point non évident, et la raison du `--flags 0` : avec `--flags 0x1` le noyau part
puis la machine se fige juste après « jumping to kernel ». C'est documenté dans
[docs/REFERENCE.md](docs/REFERENCE.md).

---

## Contenu du dépôt

```
install.sh                    point d'entrée (→ install/go.sh)
install/go.sh                 point d'entrée compatible : passe à install-usb.sh
install/install-usb.sh        choix de la clé, noyau, écriture, vérification
install/install-usb.sh        tout le travail : GPT, rootfs, paquets, noyau
build.sh                      vérifications et archive de distribution (dist/)

verify.sh                     vérifier une clé, sans rien modifier  (ChromeOS)
diagnose.sh                   diagnostic matériel complet           (sur la clé)
repair.sh                     réparer le démarrage sans effacer      (ChromeOS)
update.sh                     mise à jour sûre, noyau protégé        (sur la clé)

scripts/lib-chromeos.sh       helpers ChromeOS (GUID noyau, drapeaux USB, sûreté)
scripts/lib-tarkin.sh         constantes du projet (GPT, cmdline, miroirs)
scripts/preflight-tarkin.sh   vérification avant installation (lecture seule)
scripts/check-usb.sh          rapport sur une clé (lecture seule)
scripts/repair-boot.sh        re-signer/réparer sans effacer
scripts/set-cmdline.sh        modifier la ligne de commande du noyau
scripts/install-session.sh    ajouter une session (console / sway / xfce / desk-min)
scripts/kernel-select.sh      armer / restaurer le noyau expérimental (p3)
scripts/hardware/inventory.sh inventaire matériel du CM1406 (lecture seule, JSON)
scripts/validate/kernel.sh    vérifier une Image arm64 / vmlinux / .config
scripts/validate/dtb.sh       vérifier un DTB (structure, identité, phandles)

kernel/mainline/              noyau mainline EXPÉRIMENTAL, isolé du reste
  lib-mainline.sh             constantes, cmdline, contrôles de config et de DTB
  series/                     série de patches, nommée, vide par défaut
  patches/                    patch RFC (compatible GPU), non appliqué
  config/                     fragment de config, avec la raison de chaque option
  scripts/                    build-kernel, fetch-series, package-fit,
                              fetch-board-dt, install-modules

packages/manifest.sh          listes de paquets (vérifiées contre aports)
packages/linux-tarkin/        pourquoi le noyau n'est pas un paquet (documentation)
packages/tarkin-tools/        inventaire des outils embarqués
packages/tarkin-config/       inventaire de la configuration embarquée

device/deviceinfo             description postmarketOS de la machine
device/kernel/                pourquoi aucun noyau n'est compilé ici
device/firmware/              firmwares copiés depuis ChromeOS
boot/cmdline.txt              la ligne de commande exacte
boot/layout.txt               la table de partitions, secteur par secteur

rootfs/                       ce qui est copié sur la clé
  etc/init.d/                 services OpenRC (console, wifi, audio, bootcheck…)
  etc/ucm2/…                  profil audio du codec RT5650
  usr/local/bin/              tarkin-wifi, tarkin-diag, tarkin-console…

scripts/build/                construction hors machine (GitHub Actions)
  rootfs-stage.sh             extrait une minirootfs Alpine et pose rootfs/ dessus
  fit-prepare.sh              écrit et valide la description FIT (noyau + DTB + overlays)
  assemble-usb-image.sh       construit l'image GPT et la relit pour la vérifier

install/install-emmc.sh       installation sur l'eMMC interne — manuelle, jamais automatique

tests/                        suite hors matériel (aucun droit root requis)
  run-all.sh                  lance tout (18 suites)
  test-structure.sh           arborescence, docs, UCM, services
  test-kernel-mainline.sh     slot p3, série, config, DTB, FIT, retours arrière
  test-sessions.sh            échelle graphique et verrou GL
  lib-dts.py                  validateur DTS (dtc absent ici)
  test-hardware.sh            19 cas, SUR LA MACHINE uniquement (exit 77 / 78)
  test-boot.sh                GPT, cmdline, signature, flags
  test-rootfs.sh              cohérence des services et des outils
  test-packages.sh            noms de paquets, dépôts, dégradation
  test-scripts.sh             refus des disques internes, options
  check-packages.sh           interroge aports/pmaports (réseau)

docs/ARCHITECTURE.md          comment les couches s'emboîtent
docs/HARDWARE.md              chaque composant, avec son niveau de preuve
docs/HARDWARE-AUDIT.md        l'audit complet : pilote, noyau 6.6, firmware, DT,
                              userspace, et l'état réel de chaque composant
docs/BOOT.md                  la chaîne de démarrage, pas à pas
docs/BUILD.md                 construire, tester, distribuer
docs/INSTALL.md               installation détaillée
docs/GRAPHICS.md              ce qui est possible (et pourquoi pas de GPU)
docs/GPU-PANFROST.md          Mali-G57 : chaîne de preuve, ce qu'il faudrait au noyau
docs/KERNEL-MAINLINE.md       MT8189 en amont : matrice de compatibilité, plan
docs/BOOT-SELECTION.md        amorçage expérimental : p3, signature, retour arrière
docs/SESSIONS.md              de la console à KDE : l'échelle et ses verrous
docs/VS-ARCH.md               comparaison avec le projet Arch, noyau vs userspace
docs/REPORT-PHASE3.md         rapport de phase 3
docs/QUIGON-ANALYSIS.md       le port de référence, patch par patch, et sa base
docs/GPU-COMPATIBILITY.md     verdict GPU : B (probable), avec ses manques
docs/TARKIN-DT-VALIDATION.md  quatre arbres comparés, différence par différence
docs/MAINLINE-BUILD.md        la chaîne de build, et l'échec qui la bloque
docs/GRAPHICS-MATRIX.md       fonctionnel / avec limites / expérimental / absent
docs/REPORT-PHASE4.md         rapport de phase 4
docs/HARDWARE_TESTING.md      procédure de test matériel : inventaire, artefacts, interdits
docs/BOOT_COMPATIBILITY.md    fichier vs noyau vs matériel : ce qui est connu, ce qui ne l'est pas
docs/REPORT-PHASE6.md         rapport de phase 6 : scripts de validation, aucun test matériel
docs/PHASE7-BOOT-ARCHITECTURE.md  phase 7 : deux architectures, le contrat depthcharge, la décision
docs/PHASE7-KERNEL-COMPATIBILITY.md  phase 7 : l'ensemble noyau, chemins, cmdline, initramfs, LSM
docs/PHASE7-USB-LAYOUT.md     phase 7 : GPT, signature, drapeaux, remplacement de la rootfs
docs/PHASE7-IMPLEMENTATION-PLAN.md  phase 7 : travaux W1-W7, verrous, risques
docs/REPORT-PHASE7.md         rapport de phase 7 : décision A, défaut de chemin trouvé
docs/REPORT-PHASE8.md         rapport de phase 8 : W1 corrigé, ensemble noyau vérifié
docs/PHASE9-BUILD.md          phase 9 : construire dans GitHub Actions, artefacts, limites
docs/PHASE9-BOOT.md           phase 9 : procédure d'essai de démarrage physique
docs/EMMC_INSTALLATION.md     phase 9 : les deux modes d'installation, et le pas-à-pas eMMC
docs/EMMC_RECOVERY.md         phase 9 : ce qui est récupérable, ce qui ne l'est pas
docs/REPORT-PHASE9.md         rapport de phase 9 : audit, pipeline, ce que rien ne prouve
docs/REPORT-PHASE10.md        rapport de phase 10 : le défaut qui effaçait la table, tests
docs/KERNEL.md                noyau, modules, firmware : mise à jour reproductible
docs/NETWORK.md               Wi-Fi MT7925 et Bluetooth : pilotes, firmwares, choix de pile
docs/AUDIO.md                 RT5650 : UCM, routage, diagnostics
docs/AUDIT.md                 comparaison ligne par ligne avec le projet Arch
docs/RAPPORT.md               rapport final : chaque correctif, son test, ses limites
docs/REFERENCE.md             référence technique complète
docs/TROUBLESHOOTING.md       dépannage détaillé
```

---

## Vérifier, tester, réparer

```sh
# dans ChromeOS, après avoir créé une clé
sudo bash verify.sh /dev/sdX          # tout contrôler, lecture seule
sudo bash repair.sh  /dev/sdX         # re-signer/réparer, sans effacer

# sur la clé
sudo bash diagnose.sh                 # rapport matériel d'une page
sudo bash update.sh --check           # ce que « apk upgrade » changerait
sudo bash update.sh                   # mettre à jour, noyau exclu

# n'importe où, sans matériel
bash tests/run-all.sh                 # 275 tests, aucun droit root
./build.sh --check                    # cohérence du dépôt
```

La suite de tests ne remplace pas un essai réel : elle vérifie ce qui est
vérifiable hors machine (structure, noms de paquets, cohérence des scripts,
refus des disques internes). Voir [docs/AUDIT.md](docs/AUDIT.md) pour la liste
exacte de ce qui reste à valider sur un CM1406 physique.

---

## Session graphique

L'installation donne un **terminal plein écran** (`cage` + `foot`). Au-delà :

```sh
sudo bash scripts/install-session.sh --list
sudo bash scripts/install-session.sh --session console   # défaut
sudo bash scripts/install-session.sh --session sway      # façon tuiles, logiciel
sudo bash scripts/install-session.sh --session desk-min  # X11 minimal, sans GL
sudo bash scripts/install-session.sh --session xfce      # expérimental
tarkin-session-info                                      # ce qui rend vraiment
```

**Il n'y a pas d'accélération GPU** sur cette machine aujourd'hui. La raison
n'est pas musl : le noyau ChromeOS 6.6 expose le GPU via l'interface KBase
propriétaire (`/dev/mali0`) et n'a pas `CONFIG_DRM_PANFROST`, donc aucun nœud de
rendu DRM ne peut servir Mesa. Tout rendu est logiciel (pixman). KDE et GNOME ne
sont pas proposés : ils démarrent mais sont inutilisables sans accélération.
Preuves, dépendances et chemin mainline : [docs/GRAPHICS.md](docs/GRAPHICS.md) ;
côté noyau : [docs/KERNEL.md](docs/KERNEL.md).

**KDE, GNOME et Hyprland ne sont pas « prévus » : ils sont refusés en code** tant
qu'aucun nœud de rendu DRM n'existe. Le refus est un test qui échoue si le verrou
disparaît. L'échelle complète, marche par marche, est dans
[docs/SESSIONS.md](docs/SESSIONS.md) ; la question du GPU (identifiant
`0x9093`, Panfrost, absence de Vulkan) est traitée dans
[docs/GPU-PANFROST.md](docs/GPU-PANFROST.md).

### Noyau expérimental (phase 3)

MT8189 n'est **pas** dans le noyau amont : aucun `mt8189*.dtb` au `Makefile` de
torvalds, le DT de cette board (`mt8189-skywalker-tarkin.dts`) n'existe que dans
l'arbre ChromeOS. Un portage mainline est donc un travail de device tree, pas de
compilation. Le dépôt prépare tout ce qui est préparable et **ne prétend pas**
avoir démarré un noyau :

```sh
sudo bash install/install-usb.sh --kernel-slot   # réserve p3 (64 Mio), rien de plus
sudo bash scripts/kernel-select.sh --status      # état des partitions noyau
kernel/mainline/scripts/build-kernel.sh --check  # dit ce qui manque, sans mentir
```

Le noyau stable n'est jamais remplacé, le firmware n'est jamais modifié, et
`--restore` remet les priorités d'origine. Matrice de compatibilité et plan :
[docs/KERNEL-MAINLINE.md](docs/KERNEL-MAINLINE.md) ; mécanisme d'amorçage :
[docs/BOOT-SELECTION.md](docs/BOOT-SELECTION.md).

## Sécurité et limites

- L'installeur **refuse** tout disque non identifié comme USB par `sysfs`, et tout
  disque qui porte le système ChromeOS en cours.
- Il vérifie le **SHA256** de la base téléchargée et **relit le noyau** écrit avant
  de dire que c'est fini.
- Le mot de passe Wi-Fi est stocké **haché** (PSK) dans un fichier en `0600` quand
  `wpa_passphrase` est disponible.
- Le mode développeur **désactive la vérification de démarrage** : c'est une
  machine de test, pas une machine de production.
- Le noyau n'est pas géré par `apk` : il vient de ChromeOS. Après une mise à jour
  ChromeOS, relancez `scripts/repair-boot.sh`.
- L'installateur eMMC, lui, **remplace** ChromeOS sur le stockage interne. Il ne
  touche pas au firmware, il demande une phrase tapée à la main, et il n'est
  appelé par aucun script ni par CI. Ce qu'il détruit ne revient qu'avec une clé
  de récupération ChromeOS : [docs/EMMC_RECOVERY.md](docs/EMMC_RECOVERY.md).
- **Aucun démarrage n'a encore été observé** avec postmarketOS sur un CM1406. Ce
  dépôt décrit une architecture prête à être essayée, pas un système prouvé.

## Licence

MIT — voir [LICENSE](LICENSE).
