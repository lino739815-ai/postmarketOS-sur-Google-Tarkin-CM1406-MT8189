# Dépannage — postmarketOS sur ASUS CM1406

Toujours dans cet ordre :

1. `sudo bash scripts/preflight-tarkin.sh` (avant l'installation) ;
2. `sudo bash scripts/check-usb.sh --full` (après, ou quand ça ne démarre plus) ;
3. `sudo tarkin-diag` (une fois le système démarré, depuis la clé).

Ces trois commandes ne modifient rien.

---

## L'installation

### « No USB stick detected »

La clé n'est pas vue comme un périphérique USB.

```sh
dmesg | tail -20
ls /sys/block
```

- Débranchez, attendez 5 s, rebranchez **sans** ouvrir l'application Fichiers.
- Changez de port (pas de hub), essayez une autre clé.
- Une clé « USB 3 » dans un port USB 2 fonctionne, plus lentement.

### « /dev/sda is in use »

ChromeOS a monté la clé. Le message liste les processus et les montages.

- Fermez les fenêtres du gestionnaire de fichiers ;
- « Éjecter » dans l'application Fichiers, puis débranchez/rebranchez ;
- relancez : le script réessaie l'installation là où elle en était.

### « The kernel still sees the OLD partition table »

Après un repartitionnement, le noyau garde parfois l'ancienne table en cache.

```sh
sudo partx -u /dev/sda ; sudo blockdev --rereadpt /dev/sda
```

Le plus simple reste : débrancher, rebrancher, relancer `sudo bash install.sh`.

### Téléchargement interrompu

Relancez la même commande : le téléchargement reprend (`curl -C -`) et les étapes
déjà terminées sont sautées. L'état est dans
`/var/tmp/tarkin-install/state`, le journal dans `/var/tmp/tarkin-install.log`.

### « The postmarketOS package set could not be installed »

La clé démarre quand même, mais avec un userland Alpine simple. Vérifiez :

```sh
curl -sSI https://mirror.postmarketos.org/postmarketos/
```

Puis relancez l'installation : elle ne refait que l'étape des paquets.

### « apk update failed »

- ChromeOS n'a pas Internet, ou le réseau filtre les miroirs ;
- essayez un partage de connexion depuis un téléphone ;
- relancez : l'étape reprend.

---

## Le démarrage

### `Ctrl+U` ne fait rien

Le drapeau de démarrage USB n'est pas actif, ou la clé n'est pas vue.

```sh
crossystem dev_boot_external dev_boot_usb dev_boot_signed_only devsw_boot
```

`devsw_boot` doit valoir `1` (mode développeur), `dev_boot_signed_only` doit valoir
`0`, et l'un des drapeaux USB doit valoir `1`. Sinon :

```sh
sudo bash scripts/repair-boot.sh
```

Certaines versions du firmware n'affichent pas l'option : utilisez la touche `Ctrl+U`
directement à l'écran « OS verification is OFF ».

### Logo figé, écran noir, ou « jumping to kernel » puis rien

1. Attendez **3 minutes**.
2. Éteignez (appui long), déconnectez la clé, `Ctrl+D` pour revenir dans ChromeOS.
3. `sudo bash scripts/check-usb.sh --full` : regardez la **signature** et les
   **modules**.

Causes connues :

| Constat dans le rapport | Cause |
|---|---|
| `signature: INVALID` | le noyau n'a pas été (re)signé : `scripts/repair-boot.sh` |
| `modules dirs :` vide | l'étape « modules » a échoué : refaites l'installation |
| `kernel : 6.6.x` ≠ modules `6.6.y` | mise à jour ChromeOS : `scripts/repair-boot.sh` |
| `terminal : MISSING` | les paquets n'ont pas été installés : relancez l'installation |

Si vous avez modifié la ligne de commande, repartez de la ligne de référence :

```sh
sudo bash scripts/set-cmdline.sh --reset
```

### Ça démarre mais l'écran reste noir après le terminal

```sh
journalctl -b            # si systemd n'est pas là : cat /var/log/tarkin-console.log
```

Le journal de la console est aussi écrit sur la clé :
`/var/log/tarkin-console.log`, lisible depuis ChromeOS avec
`sudo bash scripts/check-usb.sh --full`.

---

## Une fois démarré

### Le clavier écrit faux

La disposition par défaut est `fr` (AZERTY). Pour du QWERTY :

```sh
sudo sed -i 's/^XKB_DEFAULT_LAYOUT=.*/XKB_DEFAULT_LAYOUT=us/' /etc/tarkin/console.env
sudo rc-service tarkin-console restart
```

(Au moment de l'installation, `--keymap us` fait la même chose.)

Le mot de passe choisi à l'installation est saisi sur un écran en QWERTY puis
utilisé sur un système en `fr` : c'est pourquoi l'installeur recommande de
n'utiliser que des lettres dont la touche est identique sur les deux
dispositions (`b c d e f g h i j k l n o p r s t u v x`).

### Pas de Wi-Fi

```sh
sudo tarkin-wifi --list                 # réseaux visibles
sudo tarkin-wifi "MonRéseau"            # connexion (mot de passe demandé)
ip -brief addr                          # une IPv4 doit apparaître sur wlan0
sudo wpa_cli -i wlan0 status            # wpa_state=COMPLETED
dmesg | grep -i mt7925                  # firmware manquant ?
```

Si `dmesg` signale un firmware absent, relancez depuis ChromeOS :

```sh
sudo bash scripts/kernel-sync.sh --diff      # ce qui manque sur la clé
sudo bash scripts/kernel-sync.sh --update    # recopie modules + firmware, re-signe
```

`--update` est préférable à `repair-boot.sh` seul : il écrit aussi le manifeste
d'empreintes, ce qui rend la clé vérifiable ensuite (`--verify`) et permet de
savoir si elle est bien à jour. Détail : [docs/KERNEL.md](KERNEL.md).

### Plus de son, ou son sur la mauvaise sortie

```sh
sudo tarkin-audio                      # état : carte, verbe UCM, route, volumes
sudo tarkin-audio --test               # haut-parleurs
sudo tarkin-audio --test --headphones  # casque
sudo tarkin-audio --mic-test           # micro interne (ou micro du casque)
python3 /usr/local/libexec/tarkin/audio-jack --status   # détection du jack
dmesg | grep -i "rt5650\|mt8189"        # codec non sondé ?
```

Si le verbe UCM ne se charge pas, le routage est faux même quand la carte
apparaît : `alsaucm -c mt8189_rt5650 list _verbs` doit afficher `HiFi`. Voir
[docs/AUDIO.md](AUDIO.md) pour la carte des PCM et les limites connues.

### Le Bluetooth ne trouve rien

```sh
rfkill list bluetooth
sudo rc-service bluetooth status
sudo bluetoothctl show                 # un contrôleur doit répondre
lsusb | grep 13d3                      # 13d3:3602 attendu (non confirmé)
```

Le Bluetooth n'a **jamais** été validé sur cette carte. `BT_KILL_1V8_L` (GPIO 145)
et `WIFI_KILL_1V8_L` (GPIO 146) sont les deux coupures matérielles ; elles ne sont
pas pilotées par ce projet. Voir [docs/NETWORK.md](NETWORK.md).

### Mise à jour du noyau après une mise à jour de ChromeOS

```sh
sudo bash scripts/kernel-sync.sh --diff
sudo bash scripts/kernel-sync.sh --update
```

Puis, sur la clé : `sudo bash scripts/kernel-sync.sh --verify`. Tant que les trois
étapes de [docs/KERNEL.md](KERNEL.md) §5 n'ont pas tourné sur la carte, la mise à
jour est incomplète.

### Le terminal ne redémarre pas après l'avoir fermé

```sh
sudo rc-service tarkin-console status
sudo tail -n 50 /var/log/tarkin-console.log
sudo rc-service tarkin-console restart
```

### Plus de place sur la clé

```sh
df -h /
sudo apk cache clean
```

Une clé de 8 Go suffit pour le système ; 16 Go est plus confortable.

---

## Revenir en arrière

- **Retour à ChromeOS** : éteindre, débrancher la clé, rallumer, `Ctrl+D`.
- **Rendre la clé** : `sudo mkfs.ext4 -L VIDE /dev/sda` (ou n'importe quel outil de
  formatage) ; rien d'important n'est stocké ailleurs.
- **Désactiver le mode développeur** : c'est une réinitialisation complète de
  ChromeOS (`Ctrl+D` dans le menu de récupération). À ne pas faire si vous voulez
  réutiliser la clé plus tard.
