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
| Stockage | clé USB uniquement ; les partitions ChromeOS ne sont jamais formatées |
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

Vérifiez que tout est prêt, sans rien modifier :

```sh
# dans ChromeOS, en mode développeur : Ctrl+Alt+T, tapez "shell"
cd ~/Downloads/postmarketOS-sur-Google-Tarkin-CM1406-MT8189
sudo bash scripts/preflight-tarkin.sh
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

```sh
sudo bash install.sh
```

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
install/go.sh                 choix de la clé, reprise, confirmation
install/install-usb.sh        tout le travail : GPT, rootfs, paquets, noyau
scripts/lib-chromeos.sh       helpers ChromeOS (GUID noyau, drapeaux USB, sûreté)
scripts/preflight-tarkin.sh   vérification avant installation (lecture seule)
scripts/check-usb.sh          rapport sur une clé (lecture seule)
scripts/repair-boot.sh        re-signer/réparer sans effacer
scripts/set-cmdline.sh        modifier la ligne de commande du noyau
rootfs/                       ce qui est copié sur la clé
  etc/init.d/                 services OpenRC (console, wifi, bootcheck…)
  usr/local/bin/              tarkin-wifi, tarkin-diag, tarkin-console…
docs/REFERENCE.md             référence technique complète
docs/TROUBLESHOOTING.md       dépannage détaillé
```

---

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

## Licence

MIT — voir [LICENSE](LICENSE).
