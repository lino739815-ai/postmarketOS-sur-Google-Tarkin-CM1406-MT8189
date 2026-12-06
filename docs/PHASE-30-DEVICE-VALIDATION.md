# Phase 30 — Validation finale sur l'ASUS Chromebook CM1406 (Google Tarkin)

Guide pour la personne qui possède le Chromebook et veut tester postmarketOS
sur une clé USB. Rien ici n'est destructif pour l'eMMC interne ni le firmware.

> ⚠️ **Aucun résultat matériel n'est inventé.** Chaque commande de ce guide est
> décrite avec ce qu'elle *devrait* afficher si tout fonctionne, mais seule une
> exécution réelle sur le CM1406 peut le confirmer. Ce qui n'a pas été observé
> sur le matériel est déclaré « non testé », jamais « fonctionne ».

## Sommaire

1. [Prérequis](#1-prérequis)
2. [Mode développeur et VT2](#2-mode-développeur-et-vt2)
3. [Installation sur clé USB](#3-installation-sur-clé-usb)
4. [Démarrage depuis la clé USB](#4-démarrage-depuis-la-clé-usb)
5. [Validation du noyau et du FIT](#5-validation-du-noyau-et-du-fit)
6. [Validation matérielle](#6-validation-matérielle)
7. [Validation des environnements de bureau](#7-validation-des-environnements-de-bureau)
8. [Collecte du rapport](#8-collecte-du-rapport)
9. [Règles de sécurité](#9-règles-de-sécurité)
10. [Envoi du rapport](#10-envoi-du-rapport)

---

## 1. Prérequis

| Élément | Détail |
|---------|--------|
| Chromebook | ASUS CM1406 (Google Tarkin, MT8189) |
| Mode développeur | activé (`Esc` + `Actualiser` + `Power`, puis `Ctrl+D`) |
| Clé USB | 8 Go minimum (16 Go recommandé). Elle sera **effacée**. |
| Temps | environ 10 minutes pour l'installation, puis le premier boot |

Aucun autre ordinateur n'est nécessaire. Toutes les commandes se tapent sur le
Chromebook lui-même.

---

## 2. Mode développeur et VT2

### Activer le mode développeur

1. Éteindre le Chromebook.
2. Maintenir `Esc` + `Actualiser` (la flèche `→` sur la rangée du haut) puis
   appuyer brièvement sur `Power`. Relâcher les trois touches.
3. À l'écran « OS verification is OFF », appuyer sur `Ctrl` + `D`.
4. Confirmer le passage en mode développeur. Le Chromebook redémarre et se
   reconfigure (quelques minutes).

### Ouvrir VT2

1. Au bureau ChromeOS, appuyer sur `Ctrl` + `Alt` + `Actualiser` (la flèche `→`).
2. Un écran noir avec `localhost login:` apparaît.
3. Se connecter comme `chronos` (pas de mot de passe).
4. Vous avez maintenant un shell root-capable. C'est ici que l'installateur
   s'exécute.

> Les deux shells ChromeOS ne sont pas équivalents : le terminal crosh
> (`Ctrl`+`Alt`+`T`, puis `shell`) a le bon clavier mais ne peut pas faire
> `sudo` ; VT2 peut faire `sudo` mais a un clavier QWERTY US. Téléchargez et
> décompressez dans l'un, installez depuis l'autre.

---

## 3. Installation sur clé USB

### Récupérer le projet

Dans ChromeOS (pas forcément VT2), télécharger le ZIP du dépôt depuis GitHub et
le décompresser :

```sh
cd ~/Downloads
# après avoir téléchargé le ZIP depuis le navigateur :
unzip postmarketOS-sur-Google-Tarkin-CM1406-MT8189-*.zip
cd postmarketOS-sur-Google-Tarkin-CM1406-MT8189-*
```

### Vérification sans écrire (recommandé avant tout)

```sh
sudo bash scripts/preflight-tarkin.sh
sudo bash install.sh --select-only
```

Le second liste tous les disques, dit lesquels sont utilisables et pourquoi
les autres ne le sont pas. **L'eMMC interne apparaît dans la liste avec un
motif de refus : elle n'est jamais proposée comme cible.**

### Installation

Brancher la clé USB, puis dans VT2 :

```sh
sudo bash install.sh
```

L'installeur :

1. Liste les disques USB uniquement (l'eMMC n'est jamais offerte).
2. Demande quelle clé effacer — **jamais de sélection automatique**.
3. Demande l'environnement de bureau : XFCE, KDE Plasma, GNOME, ou Minimal.
4. Récupère le noyau ChromeOS depuis la machine elle-même (jamais de noyau
   téléchargé, jamais de noyau précompilé dans le dépôt).
5. Le re-signe avec les clés de développement déjà présentes dans ChromeOS.
6. Télécharge et extrait le rootfs Alpine aarch64.
7. Installe le bureau choisi et ses services OpenRC.
8. Écrit le noyau signé sur la clé, active le boot USB, vérifie par lecture.

Une confirmation explicite (taper le chemin du disque) est demandée avant tout
formatage. Un `dry-run` écrit rien :

```sh
sudo bash install.sh --dry-run
```

### Choix de bureau et ce qui peut démarrer

Sur le noyau ChromeOS actuel (aucun nœud de rendu DRM) :

| Choix | Peut démarrer sur ce noyau |
|-------|---------------------------|
| XFCE | oui (rendu logiciel X11/pixman) |
| KDE Plasma | non (GL-only, aucun nœud de rendu) |
| GNOME | non (mutter requiert EGL_KHR_platform_gbm) |
| Minimal | oui (session X11, pas de gestionnaire de connexion) |

KDE et GNOME sont installés si demandés, mais leur session n'est pas activée.
La machine démarre sur la console avec un fichier
`/var/lib/tarkin/desktop-cannot-start` expliquant pourquoi, et
`sudo tarkin-desktop --xfce` bascule sur une session qui peut démarrer.

---

## 4. Démarrage depuis la clé USB

1. Laisser la clé branchée, éteindre le Chromebook, puis l'allumer.
2. À l'écran « OS verification is OFF », appuyer sur `Ctrl+U` (boot depuis un
   disque externe) ou utiliser le menu de boot du mode développeur.
3. Attendre 1 à 2 minutes : un terminal apparaît à l'écran (le logo firmware
   peut rester affiché un moment).
4. Se connecter comme `user` avec le mot de passe choisi à l'installation.
   Le compte root est verrouillé ; `sudo` est utilisé à la place.

Si l'écran reste noir ou figé sur le logo pendant 3 minutes : éteindre (bouton
Power maintenu), puis consulter la section « Dépannage » du README.

---

## 5. Validation du noyau et du FIT

Ces vérifications se font **depuis la clé USB**, une fois postmarketOS démarré.

### 5.1 Le noyau est bien celui de ChromeOS

```sh
uname -r
cat /etc/tarkin/kernel-release
```

Les deux doivent afficher la même version (le noyau ChromeOS en cours d'exécution
au moment de l'installation).

```sh
ls -l /usr/local/libexec/tarkin/emmc/kernel.bin 2>/dev/null
```

Ce fichier est la copie du noyau signé gardée par l'installeur USB.

### 5.2 Le FIT et la partition noyau

```sh
# p1 est la partition noyau ChromeOS (64 Mo, type vboot)
cgpt show /dev/sdX   # remplacer sdX par la clé
# ou, si cgpt absent :
sgdisk -p /dev/sdX
```

Attendu : p1 a le type GUID ChromeOS kernel, attributs S=1 T=1 P=15.

```sh
# Vérifier que p1 contient un vrai vblob (pas un Image nu)
python3 /usr/local/lib/tarkin/vboot/vboot_kernel.py verify \
    /dev/sdX1 --min-size 1048576
```

Attendu : le blob vérifie (signature OK, préambule, arm64, commande de ligne).

### 5.3 Le rootfs est monté

```sh
findmnt -no SOURCE,FSTYPE,OPTIONS /
```

Attendu : la partition p2 de la clé, ext4, label `PMOS`.

```sh
cat /etc/tarkin/version
cat /etc/tarkin/install-target   # doit dire 'usb'
```

### 5.4 Arrivée à l'écran de connexion

- Mode minimal : le terminal apparaît (cage + foot sur tty1).
- XFCE : le gestionnaire de connexion lightdm apparaît, puis la session XFCE.
- KDE Plasma / GNOME : ils sont installés mais ne démarrent pas sur ce noyau.
  Le fichier `/var/lib/tarkin/desktop-cannot-start` explique pourquoi.

> **Ne jamais déclarer « fonctionne » sans l'avoir observé.** Si l'écran reste
> noir, le résultat est « non testé sur ce boot », pas « cassé ».

---

## 6. Validation matérielle

Chaque contrôle ci-dessous se fait depuis la clé USB, en tant que `root`
(`sudo`). Les résultats sont classés :

| État | Signification |
|------|---------------|
| **Opérationnel** | Vérifié sur ce CM1406, la fonction est utilisable. |
| **Partiellement opérationnel** | La fonction est détectée et répond, mais avec une limitation connue. |
| **Non fonctionnel** | La fonction est absente ou ne répond pas. |
| **Non testé** | Pas encore observé sur le matériel. |

### 6.1 Écran eDP et rétroéclairage

```sh
# Le contrôleur DRM expose-t-il la carte et le connecteur ?
ls -l /sys/class/drm/
cat /sys/class/drm/card*/card*-eDP-1/status 2>/dev/null
cat /sys/class/drm/card*/card*-eDP-1/modes 2>/dev/null | head -5

# Le rétroéclairage est-il contrôlable ?
ls /sys/class/backlight/
cat /sys/class/backlight/*/brightness 2>/dev/null
cat /sys/class/backlight/*/max_brightness 2>/dev/null
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Carte DRM (card0) | détectée | Non testé |
| Connecteur eDP | connecté, modes listés | Non testé |
| Rétroéclairage | /sys/class/backlight/ présent, luminosité réglable | Non testé |

### 6.2 Clavier et pavé tactile

```sh
# Clavier (cros EC)
cat /sys/class/input/input*/name | grep -i -e cros -e ec -e keyboard

# Pavé tactile (Elan I2C-HID via hid-multitouch)
cat /sys/class/input/input*/name | grep -i -e elan -e touchpad -e multitouch
lsmod | grep -i -e hid_multitouch -e i2c_hid
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Clavier cros EC | détecté, layout appliqué | Non testé |
| Pavé tactile | hid-multitouch ou i2c_hid chargé | Non testé |
| Entrées listées | plusieurs `/sys/class/input/input*/name` | Non testé |

### 6.3 Wi-Fi MT7925

```sh
# Interfaces réseau
ip -brief addr
ls /sys/class/net/

# Firmware
ls /lib/firmware/updates/mediatek/mt7925/ 2>/dev/null
ls /lib/firmware/mediatek/mt7925/ 2>/dev/null

# Pilote
lsmod | grep mt7925
ls /sys/module/mt7925e 2>/dev/null
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Interface wlan0 | présente | Non testé |
| Firmware MT7925 | 3 blobs présents | Non testé |
| Pilote mt7925e | chargé ou built-in | Non testé |
| Connexion Wi-Fi | association à un SSID | Non testé |

### 6.4 Bluetooth

```sh
rfkill list bluetooth
ls /sys/class/bluetooth 2>/dev/null
lsmod | grep -i bluetooth
ls /sys/module/bluetooth 2>/dev/null
ls /lib/firmware/updates/mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin 2>/dev/null
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Contrôleur Bluetooth | détecté (hci) | Non testé |
| Firmware BT | présent | Non testé |
| rfkill | non bloqué | Non testé |

### 6.5 Audio RT5650

```sh
# Carte ALSA
cat /proc/asound/cards

# Pilote
lsmod | grep -i -e snd_soc_rt5650 -e mt8189
ls /sys/module/snd_soc_rt5650 2>/dev/null

# UCM
alsaucm -c mt8189_rt5650 list _verbs 2>/dev/null
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Carte audio | mt8189rt5650 listée | Non testé |
| Pilote RT5650 | chargé | Non testé |
| Verbe UCM HiFi | chargé | Non testé |
| Haut-parleurs | PCM ouvre et joue | Non testé |
| Prise micro/casque | détectée | Non testé |

### 6.6 Batterie et alimentation

```sh
# Alimentations
ls /sys/class/power_supply/
cat /sys/class/power_supply/*/type 2>/dev/null
cat /sys/class/power_supply/*/status 2>/dev/null
cat /sys/class/power_supply/*/capacity 2>/dev/null

# upower
command -v upower && upower -d 2>/dev/null
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Batterie | entrée dans /sys/class/power_supply | Non testé |
| Capacité | valeur lisible | Non testé |
| État charge/secteur | lisible | Non testé |

### 6.7 GPU Mali-G57 / Panfrost

```sh
# Nœud de rendu DRM ?
ls /dev/dri/renderD* 2>/dev/null || echo "aucun nœud de rendu"

# Pilote
lsmod | grep panfrost
ls /sys/module/panfrost 2>/dev/null

# Rapport GPU
sudo tarkin-gpu-report
sudo tarkin-gpu-check --json
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Nœud de rendu DRM | `/dev/dri/renderD*` présent | Non testé (absent sur le noyau ChromeOS) |
| Pilote Panfrost | chargé | Non testé |
| Rendu matériel | chaîne renderer non-llvmpipe | Non testé |

> Sur le noyau ChromeOS, il n'y a **aucun** nœud de rendu DRM. KDE Plasma et
> GNOME ne démarrent pas. Le rendu est logiciel (llvmpipe/pixman) via X11.

### 6.8 Décodage vidéo matériel

```sh
# Nœud décodeur V4L2
ls /dev/video* 2>/dev/null
for d in /sys/class/video4linux/*; do echo "$d : $(cat $d/name 2>/dev/null)"; done

# Co-processeur SCP
cat /sys/class/remoteproc/*/state 2>/dev/null
dmesg | grep -i -e scp -e vcodec -e remoteproc | tail -20
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Nœud décodeur | `/dev/video*` avec nom MT8189/mtk-vcodec | Non testé |
| SCP | state = running | Non testé |
| Décodage effectif | une frame sort | Non testé |

### 6.9 zRAM

```sh
# zRAM présent ?
ls /dev/zram* 2>/dev/null || echo "aucun périphérique zram"
lsmod | grep zram
ls /sys/module/zram 2>/dev/null

# Service zRAM
rc-status 2>/dev/null | grep tarkin-zram || true
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Périphérique zram | `/dev/zram0` présent | Non testé |
| Module zram | chargé | Non testé |
| Service | actif (ou dégradé si absent) | Non testé |

> zRAM est **optionnel** : le système démarre et fonctionne sans lui. Si le
> module n'est pas chargé, `tarkin-zram` signale une dégradation sans bloquer
> le boot.

### 6.10 Températures et gestion énergétique

```sh
# Zones thermales
find /sys/class/thermal/ -name 'temp*' -o -name 'type' 2>/dev/null | head -20
for t in /sys/class/thermal/thermal*/type; do echo "$t : $(cat $t)"; done
for t in /sys/class/thermal/thermal*/temp; do echo "$t : $(( $(cat $t) / 1000 ))°C"; done

# CPUfreq
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null
```

| Fonction | État attendu | Statut |
|----------|--------------|--------|
| Zones thermales | présentes, température lisible | Non testé |
| CPUfreq | gouverneur lisible, fréquence non nulle | Non testé |

---

## 7. Validation des environnements de bureau

| Bureau | Gestionnaire de connexion | Service OpenRC | Peut démarrer sur ce noyau |
|--------|---------------------------|----------------|---------------------------|
| XFCE | lightdm | tarkin-dm | oui (X11 logiciel) |
| KDE Plasma | sddm | tarkin-dm | non (aucun nœud de rendu DRM) |
| GNOME | gdm | tarkin-dm | non (pas d'EGL_KHR_platform_gbm) |
| Minimal | aucun | tarkin-x (startx + .xinitrc) | oui (X11) |

### Vérification pour chaque bureau choisi

```sh
# Quel bureau est configuré ?
cat /etc/tarkin/desktop 2>/dev/null
cat /etc/tarkin/console.env

# Quel service est actif ?
rc-status --all 2>/dev/null | grep -i -e dm -e console -e x

# Le gestionnaire de connexion est-il lancé ?
pgrep -a -e sddm -e gdm -e lightdm 2>/dev/null || echo "aucun DM lancé"

# Une session graphique affiche-t-elle quelque chose ?
# (observer l'écran ; ne pas déclarer sans avoir vu)
```

**Règle** : si le bureau choisi ne peut pas démarrer, la machine démarre sur la
console et le fichier `/var/lib/tarkin/desktop-cannot-start` explique pourquoi.
`sudo tarkin-desktop --xfce` bascule sur une session qui peut démarrer.

> **Ne jamais déclarer « fonctionne » pour un bureau qui n'a pas été observé à
> l'écran sur ce CM1406.**

---

## 8. Collecte du rapport

Le script `scripts/diagnostics/tarkin-collect-report` rassemble toutes les
informations système et journaux utiles **sans rien modifier**.

```sh
sudo bash scripts/diagnostics/tarkin-collect-report --out /tmp/tarkin-report
```

Il produit :
- `/tmp/tarkin-report/tarkin-report-<horodatage>.txt` — rapport texte complet
- `/tmp/tarkin-report/tarkin-report-<horodatage>.json` — même chose, lisible par machine

Le rapport contient pour chaque contrôle : résultat, commande exécutée, sortie
brute, erreurs, et éléments restant à corriger.

### Contenu minimum du rapport

```
board:           <compatible>
firmware:        <fwid>
kernel:          <uname -r>
stick version:   <cat /etc/tarkin/version>
install target:  <usb|emmc>
date:            <ISO 8601>

[boot] noyau ChromeOS récupéré : oui/non
[boot] FIT vérifié : oui/non
[boot] partitions p1/p2 présentes : oui/non
[boot] rootfs monté : oui/non
[écran] eDP détecté : oui/non/non testé
[clavier] détecté : oui/non/non testé
[pavé tactile] détecté : oui/non/non testé
[Wi-Fi] interface : oui/non/non testé
[Bluetooth] contrôleur : oui/non/non testé
[audio] carte RT5650 : oui/non/non testé
[batterie] détectée : oui/non/non testé
[GPU] nœud de rendu : oui/non/non testé
[vidéo] décodeur V4L2 : oui/non/non testé
[zRAM] périphérique : oui/non/non testé
[thermique] zones : oui/non/non testé
[bureau XFCE] démarré : oui/non/non testé
[bureau KDE] démarré : oui/non/non testé
[bureau GNOME] démarré : oui/non/non testé
[bureau minimal] démarré : oui/non/non testé
```

> **Règle d'or** : jamais « opérationnel » sans observation sur le matériel.
> « Non testé » est un résultat valide et honnête.

---

## 9. Règles de sécurité

| Règle | Justification |
|-------|---------------|
| Tous les premiers tests depuis la clé USB uniquement | L'eMMC reste intacte |
| Aucun formatage de l'eMMC (`mkfs`, `dd of=/dev/mmcblk0`) | Un écrit là-dessus brique la machine |
| Aucun `flashrom`, `cgpt repair`, modification du firmware | Le firmware n'est pas récupérable sans Suzy-Q |
| Aucun contournement des protections ChromeOS | Les protections restent actives |
| Ne jamais lancer `install-emmc.sh` automatiquement | L'eMMC install est un acte séparé et explicite |
| Préserver les données ChromeOS | L'eMMC n'est jamais touchée par ce guide |

---

## 10. Envoi du rapport

1. Copier `/tmp/tarkin-report/tarkin-report-<horodatage>.txt` sur une clé USB
   ou l'envoyer par tout moyen disponible.
2. Ouvrir une issue sur le dépôt GitHub avec le rapport en pièce jointe ou en
   contenu brut (pas de résumé, la sortie brute est ce qui compte).
3. Indiquer la version du stick (`cat /etc/tarkin/version`) et le firmware
   (`crossystem fwid`).

Une session sans résultat « booted » ne prouve rien sur le matériel — c'est un
résultat utile, qui indique ce qui reste à faire.
