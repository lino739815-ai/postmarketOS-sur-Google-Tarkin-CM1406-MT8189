# Référence technique — postmarketOS sur ASUS CM1406 (google-tarkin)

> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

Ce document décrit ce que fait chaque pièce du projet, pourquoi ces choix, et ce
qui est vérifié sur la machine. Il complète [../README.md](../README.md).

## 1. Le matériel

| Élément | Valeur |
|---|---|
| Nom commercial | ASUS Chromebook Detachable CM14 (CM1406) |
| Nom de code | Google **Tarkin** |
| Compatible DT | `google,tarkin` |
| SoC | MediaTek **MT8189** |
| GPU | Mali-G57 (pilote propriétaire **KBase**, pas de `panfrost`) |
| Stockage interne | eMMC |
| Firmware | coreboot + depthcharge, démarrage sur noyau **signé** |
| Noyau ChromeOS de référence | 6.6.147 (change à chaque mise à jour ChromeOS) |

Conséquence directe : **le noyau n'est pas remplaçable librement**. Le firmware
vérifie la signature du noyau. On ne peut donc pas « installer postmarketOS » au
sens habituel ; on peut faire démarrer un rootfs postmarketOS **avec le noyau
ChromeOS**.

## 2. Pourquoi cette méthode

Trois voies existent sur un Chromebook ARM :

1. **Flash du firmware** (MrChromebox / U-Boot) : impossible ici, aucun portage
   U-Boot n'existe pour le MT8189/Tarkin, et le démontage n'est pas acceptable.
2. **Installer dans le stockage interne** : refusé par la signature et par le
   partitionnement ChromeOS.
3. **Démarrer depuis un périphérique externe avec un noyau re-signé** : c'est la
   seule voie qui fonctionne, et c'est celle du projet de référence.

On utilise donc :

- la **partition 1** de la clé, de type *ChromeOS kernel*, qui contient le noyau
  ChromeOS **re-signé avec les clés de développement** présentes dans ChromeOS ;
- la **partition 2**, `ext4`, qui contient le rootfs postmarketOS.

Le firmware lance la partition 1 si :

- `dev_boot_external=1` (ou `dev_boot_usb=1` selon la version) ;
- `dev_boot_signed_only=0` ;
- la partition 1 est marquée **S=1 T=1 P=15** (succès, essai, priorité maximale) ;
- le noyau est signé par une clé **acceptée** (les clés de développement le sont
  quand `dev_boot_signed_only=0`).

## 3. Le piège à connaître : `--flags 0`

```
futility vbutil_kernel --repack <sortie> --oldblob <noyau d'origine> \
    --keyblock /usr/share/vboot/devkeys/kernel.keyblock \
    --signprivate /usr/share/vboot/devkeys/kernel_data_key.vbprivk \
    --config <fichier cmdline> --flags 0
```

Avec `--flags 0x1` (mode « recouvrement »), la machine affiche « jumping to
kernel » puis **se fige**. Le noyau est bon, la ligne de commande est bonne : c'est
le drapeau qui est refusé par ce firmware. `--flags 0` démarre.

C'est la découverte la plus importante du projet de référence, reprise ici telle
quelle et commentée dans `install/install-usb.sh`.

## 4. Ligne de commande du noyau

```
console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw \
noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo \
irqchip.gicv3_pseudo_nmi=1
```

- `root=PARTUUID=%U/PARTNROFF=1` : `%U` est le PARTUUID de la partition qui porte
  le noyau ; `PARTNROFF=1` désigne la suivante, c'est-à-dire le rootfs. La clé peut
  donc être branchée sur n'importe quel port, aucun nom de périphérique n'est figé.
- `noinitrd` : pas d'initramfs. Le noyau ChromeOS contient déjà les pilotes dont
  il a besoin pour lire la clé USB et monter ext4 ; un initramfs générique
  n'apporterait rien et ajouterait une cause de panne.
- `lsm=…` : la liste d'Alpine/postmarketOS n'inclut pas SELinux ; sans ceci, le
  noyau ChromeOS pourrait refuser de démarrer.
- `net.ifnames=0` : l'interface s'appelle `wlan0`, ce qui correspond aux fichiers
  de configuration écrits par l'installeur.

`scripts/set-cmdline.sh` permet de modifier cette ligne sans tout réinstaller :

```sh
sudo bash scripts/set-cmdline.sh --show
sudo bash scripts/set-cmdline.sh --add "loglevel=8"
sudo bash scripts/set-cmdline.sh --reset
```

## 5. La couche postmarketOS

postmarketOS n'a pas d'image pour Tarkin (le portage `google-tarkin` n'est pas
amonté) et ne publie pas de rootfs générique aarch64. La construction se fait donc
en deux temps, exactement comme `pmbootstrap` :

1. **base** : minirootfs Alpine officielle `aarch64` (4 Mo), vérifiée par SHA256 ;
2. **paquets** : `apk add` dans un chroot isolé, avec les dépôts Alpine
   (`main` + `community`) et le dépôt postmarketOS
   (`https://mirror.postmarketos.org/postmarketos/master`).

Ensemble de paquets indispensables (l'installation échoue si l'un manque) :

```
openrc eudev cage foot foot-terminfo seatd wpa_supplicant dhcpcd sudo nano
mesa-dri-gallium mesa-egl mesa-gbm xkeyboard-config alsa-utils util-linux
pciutils iw
```

Ensemble postmarketOS (au mieux ; en cas d'échec la clé reste Alpine, elle
démarre mais ce n'est pas un userland postmarketOS) :

```
postmarketos-base postmarketos-base-openrc
```

La clé publique du dépôt (`build.postmarketos.org.rsa.pub`, SHA512 vérifié) est
fournie dans `rootfs/etc/apk/keys/`, sinon `apk` refuserait les paquets signés.

### Services OpenRC activés

| Niveau | Services |
|---|---|
| `sysinit` | `devfs`, `dmesg`, `hwdrivers`, `udev`, `udev-trigger`, `udev-settle` |
| `boot` | `modules`, `sysctl`, `hostname`, `bootmisc`, `swap` |
| `default` | `networking`, `wpa_supplicant`, `dhcpcd`, `seatd`, `tarkin-touchpad`, `tarkin-bootcheck`, `tarkin-firstboot`, `tarkin-console` |
| `shutdown` | `killprocs`, `mount-ro`, `savecache` |

`mdev` n'est **pas** activé : `eudev` le remplace (`udev`), et activer les deux
provoque un conflit sur `/dev`.

`rc-update` peut échouer dans un chroot (il a besoin de `/run` et `/proc`) : le
script d'installation crée alors les liens de `runlevels` à la main, ce qui est le
résultat attendu.

## 6. Ce que fait chaque fichier

### `install/install-usb.sh`

| Étape | Détail |
|---|---|
| Garde-fous | board `google,tarkin`, disque USB confirmé par `sysfs`, refus de l'eMMC et du disque ChromeOS, refus si un programme utilise la clé |
| Rootfs | minirootfs Alpine, résolue dynamiquement (la version change), SHA256, reprise de téléchargement (`curl -C -`), 3 miroirs |
| GPT | `cgpt create` + `cgpt boot`, p1 type kernel `8192..139263`, p2 `139264..fin` |
| Vérification | la taille de p2 lue par le noyau doit correspondre à la table ; sinon on s'arrête sans écrire |
| Rootfs | `mkfs.ext4 -L PMOS`, extraction `bsdtar`, marqueur `install-extracted` |
| Réglages | `fstab` par PARTUUID, `hostname`, `/etc/tarkin/*`, presse-papier des droits |
| Noyau | modules `/lib/modules/<uname -r>` + `/lib/firmware` copiés depuis ChromeOS |
| Wi-Fi | profil `wpa_supplicant`, SSID en hexadécimal, PSK haché si possible, `chmod 600` |
| Compte | `user` (1000), groupes `video input render audio seat wheel`, `sudoers.d/10-wheel` |
| Mot de passe | `chpasswd` dans le chroot, `root` verrouillé si `sudo` est opérationnel |
| Noyau | re-signature `--flags 0`, écriture, **relecture et comparaison**, `vbutil_kernel --verify`, `cgpt add -S 1 -T 1 -P 15` |
| Reprise | état dans `/var/tmp/tarkin-install/state`, étapes `partition extract packages password wifi complete` |

### Outils sur la clé (`rootfs/usr/local/bin`)

| Outil | Rôle |
|---|---|
| `tarkin-console` | choisit le nœud DRM MediaTek, exporte `LIBSEAT_BACKEND=seatd`, lance `cage -- foot` ; rendu logiciel (`WLR_RENDERER=pixman`) car le noyau n'expose pas de pilote Mesa Mali utilisable |
| `tarkin-wifi` | `--list`, `--forget`, ou connexion à un réseau WPA2 (mot de passe haché) |
| `tarkin-bootcheck` | vérifie modules, firmware MT7925, `/dev/dri/card0`, origine du rootfs |
| `tarkin-firstboot` | `resize2fs`, ré-active les liens de services, écrit un mémo dans `/var/log/tarkin-firstboot.log` |
| `tarkin-touchpad` | configuration libinput du pavé tactile (tap, défilement deux doigts) |
| `tarkin-diag` | rapport d'une page : DRM, modules, entrées, réseau, audio, services, `dmesg` filtré |

### Scripts côté ChromeOS (`scripts/`)

| Script | Rôle |
|---|---|
| `preflight-tarkin.sh` | lecture seule ; vérifie board, mode développeur, outils, clés vboot, espace disque, clé USB, Internet |
| `check-usb.sh` | monte la clé en lecture seule et rapporte signature du noyau, modules, firmware, terminal, comptes |
| `repair-boot.sh` | re-signe le noyau en cours et recopie les modules sur la clé, sans effacer le rootfs |
| `set-cmdline.sh` | modifie la ligne de commande du noyau (re-signature incluse) |
| `lib-chromeos.sh` | helpers partagés (GUID du type kernel, drapeaux `dev_boot_*`, détection sûre des disques, blocages d'une clé) |

## 7. Affichage : pourquoi `cage` en rendu logiciel

Le noyau ChromeOS pilote le Mali-G57 via **KBase**, un pilote propriétaire. Il
n'existe pas de `panfrost` sur ce noyau, donc pas de pile Mesa qui utiliserait la
GPU. `cage` en `WLR_RENDERER=pixman` fait le rendu sur le CPU : suffisant pour un
terminal plein écran, et sans dépendance à une pile graphique absente.

`tarkin-console` attend `/dev/dri/card*` et choisit le nœud dont le pilote contient
`mediatek`. `SEATD_VTBOUND=0` est nécessaire : le noyau n'a pas de VT exploitable
par Wayland.

## 8. Wi-Fi et Bluetooth

Le module est un **MT7925** (Wi-Fi 6 + BT 5). Le noyau ChromeOS fournit déjà les
firmwares ; l'installeur les copie dans `/lib/firmware`. Si un fichier manque, il
tente de le récupérer depuis `linux-firmware` :

```
WIFI_MT7925_PATCH_MCU_1_1_hdr.bin
WIFI_RAM_CODE_MT7925_1_1.bin
BT_RAM_CODE_MT7925_1_1_hdr.bin
```

Wi-Fi : `wpa_supplicant` (nl80211) + `dhcpcd` sur `wlan0`. WPA2-PSK uniquement
(8 à 63 caractères) ; les réseaux entreprise ne sont pas gérés.

## 9. Aller plus loin

Le terminal fonctionne ; la suite se fait avec `apk` :

```sh
sudo apk add hyprland waybar foot     # session Wayland (rendu logiciel)
sudo apk add pipewire wireplumber alsa-ucm-conf-cros
sudo apk add firefox
```

Attention : un second compositeur ne doit pas démarrer en même temps que
`tarkin-console` (un seul propriétaire de l'écran à la fois). Pour essayer un
bureau, désactivez d'abord le service :

```sh
sudo rc-update del tarkin-console default
```

Et gardez à l'esprit que le noyau ChromeOS n'expose ni VT complet ni DRM KMS
« standard » : certaines piles graphiques échouent là où le terminal passe.
