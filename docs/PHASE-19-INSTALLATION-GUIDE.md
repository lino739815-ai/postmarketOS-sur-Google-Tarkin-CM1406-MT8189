# Installer postmarketOS sur le CM1406 — le guide simple

Ce guide est écrit pour quelqu'un qui a le Chromebook devant lui et rien d'autre.
Pas de PC Linux, pas de SSH, pas de câble réseau spécial. Juste le Chromebook et
une clé USB.

Tout se tape sur le Chromebook.

---

## Ce qu'il faut

| | |
|---|---|
| Le Chromebook | allumé, en **mode développeur** |
| Une clé USB | **8 Go minimum**, 16 Go conseillé. Elle sera **entièrement effacée** |
| Une connexion Wi-Fi | il y en a besoin pendant l'installation, pas après |
| Du temps | environ 30 à 60 minutes, selon le Wi-Fi et la clé. **Ce n'est pas une mesure** : personne ne l'a encore chronométré sur cette machine |

Comment savoir si le Chromebook est en mode développeur : si vous voyez
« OS verification is OFF » au démarrage, il l'est. Sinon, il faut l'activer —
mais **ce guide ne le fait pas**, c'est une manipulation séparée.

---

## Première installation : la clé USB

### 1. Ouvrir un terminal (VT2)

Appuyez sur `Ctrl` + `Alt` + `F2`
(ou `Ctrl` + `Alt` + `→` selon le clavier).

Un écran noir avec `localhost login:` apparaît.

### 2. Se connecter

Tapez `chronos` puis Entrée. Il n'y a pas de mot de passe.

### 3. Lancer l'installation — une seule commande

```
bash bootstrap.sh
```

C'est tout. `bootstrap.sh` télécharge le projet à la révision épinglée,
vérifie l'archive, l'extrait dans un dossier temporaire, lance le vrai
installateur, puis efface le dossier temporaire. Il n'a **pas besoin de git** :
seulement de `curl` ou `wget`, qui sont déjà sur ChromeOS.

Trois garanties, et leurs limites :

- la révision est **figée** dans le fichier (un commit, pas une branche) ;
- l'archive vient de `codeload.github.com` en HTTPS, sous le nom exact du
  commit : une archive d'un autre commit est refusée ;
- l'empreinte SHA-256 **n'est pas** imposée par défaut, parce que GitHub
  régénère les octets des archives. Pour l'imposer quand même :
  `bash bootstrap.sh --sha256 <empreinte>`.

**Si `git` est présent et que le projet est déjà sur la machine**, la commande
`bash install-usb.sh` fonctionne toujours : le bootstrap n'est pas obligatoire,
il est le moyen de ne pas dépendre de `git`.

### 3 bis. Si le téléchargement ne marche pas

`bootstrap.sh` ne s'arrête jamais sur un message obscur. Trois cas, trois
conduites :

- **ni `curl` ni `wget`** : le script le dit **avant** de commencer et ne
  télécharge rien ;
- **le réseau échoue** : le message nomme l'URL et ce qui a échoué. Rien n'a
  été extrait, rien n'a été lancé ;
- **pas de réseau du tout sur le Chromebook** : téléchargez l'archive depuis un
  autre ordinateur, mettez-la sur la clé USB, puis :
  `bash bootstrap.sh --from /chemin/vers/archive.tar.gz`. Le fichier passe par
  exactement les mêmes vérifications (révision, fichiers requis) qu'un
  téléchargement.

Pour voir ce qui a été téléchargé sans être lancé : `bash bootstrap.sh --keep`.

### 4. Choisir la clé USB

Le programme affiche les clés qu'il a trouvées :

```
Detected USB drives:

[1] SanDisk Ultra       32 GB   /dev/sda
[2] Kingston DataTraveler 64 GB /dev/sdb

Select the USB drive:
>
```

Tapez le **numéro** de votre clé, puis Entrée.

Le disque interne (le eMMC) n'apparaît **jamais** dans cette liste, et le disque
sur lequel ChromeOS tourne non plus. C'est volontaire.

### 5. Choisir le bureau — et savoir lequel peut démarrer

Ce qui peut réellement démarrer sur le noyau actuel du CM1406 :

| Bureau | Démarre aujourd'hui ? | Pourquoi |
|---|---|---|
| **XFCE** | oui, en X11 logiciel | X11 dessine sans EGL. **Non testé sur cette machine** : le projet de référence signale que l'écran de connexion SDDM n'a jamais été essayé ici |
| **Minimal X11** | oui, en X11 logiciel | aucun compositeur n'est impliqué |
| **KDE Plasma** | **non** | KWin 6 n'a plus de compositeur logiciel (le repli QPainter de Plasma 5 a été supprimé) |
| **GNOME** | **non** | mutter exige `EGL_KHR_platform_gbm`, que llvmpipe ne fournit pas |

Le noyau ChromeOS de cette machine n'expose **pas** de nœud de rendu
(`/dev/dri/renderD*`), donc Mesa ne peut pas dessiner pour un compositeur
OpenGL. Le choix n'est **pas** remplacé en silence : si vous choisissez KDE ou
GNOME, les paquets sont installés comme demandé, l'installateur vous dit que la
session ne démarrera pas, et la machine démarre sur la console avec
l'explication affichée. Le jour où un noyau avec nœud de rendu démarre,
`sudo tarkin-desktop --kde` bascule dessus sans rien réinstaller.

Taper `tarkin-desktop` sans argument affiche le choix actuel et son état.

```
========================================
       SELECT DESKTOP ENVIRONMENT
========================================

 [1] KDE Plasma (DEFAULT)
 [2] GNOME
 [3] XFCE       (renders in software today)
 [4] Minimal (no desktop)
```

Tapez un numéro, puis Entrée. **Entrée seule choisit KDE Plasma.**

À savoir avant de choisir :

- **KDE Plasma et GNOME ont besoin d'un GPU.** Sur le noyau ChromeOS, que cette
  clé utilise, il n'y a pas de nœud de rendu graphique. Ces deux bureaux
  s'installent mais **n'afficheront rien** tant qu'un noyau avec Panfrost ne
  tourne pas. Le choix n'est jamais changé sans vous le dire.
- **XFCE fonctionne aujourd'hui**, en rendu logiciel (le processeur dessine).
  C'est plus lent qu'un GPU mais ça s'affiche.
- **Minimal** installe X11 sans gestionnaire de connexion : le plus simple, le
  plus difficile à casser.

Si vous ne savez pas, choisissez **XFCE**.

### 6. Confirmer l'effacement

Le programme affiche la clé choisie et le bureau choisi, puis demande de taper
le chemin de la clé pour confirmer. Par exemple :

```
Type '/dev/sda' to continue:
```

Tapez exactement ce qui est demandé. Tout ce qui est sur la clé sera perdu.

### 7. Attendre

Ne débranchez rien, ne fermez pas le terminal. L'installation fait, dans l'ordre :

1. vérifier la machine (modèle, architecture, mode développeur) ;
2. récupérer le **noyau ChromeOS de votre machine** et le re-signer avec les clés
   de développement présentes sur le Chromebook — rien n'est téléchargé depuis
   GitHub pour cela ;
3. construire le système de fichiers postmarketOS ARM64 ;
4. installer le bureau choisi ;
5. copier les outils de diagnostic ;
6. écrire l'image sur la clé ;
7. **relire ce qui a été écrit et le vérifier**.

Si ça s'arrête, le message dit à quelle étape et pourquoi. Relancer la même
commande **reprend** là où ça s'est arrêté, sans tout refaire.

### 8. Redémarrer et démarrer sur la clé

```
sudo reboot
```

Laissez la clé branchée. Au message « OS verification is OFF », appuyez sur
`Ctrl` + `U` (ou choisissez « Boot from external disk »).

L'écran peut rester sur le logo une à deux minutes. C'est normal.

**C'est tout.** Vous êtes sur postmarketOS.

---

## Utiliser le système

Première connexion : utilisateur `tarkin`, avec le mot de passe choisi pendant
l'installation.

- Pour changer de bureau plus tard : `sudo tarkin-desktop`
  (et `sudo tarkin-desktop --status` dit ce qui démarre).
- Pour voir ce que le matériel fait vraiment : `tarkin-device-test gpu`,
  `tarkin-device-test video`, et `tarkin-device-test report` pour tout
  rassembler dans un dossier.
- Pour revenir à la console si le bureau ne s'affiche pas : `sudo tarkin-desktop --none`
  puis redémarrer. Les terminaux de secours restent sur `Ctrl`+`Alt`+`F2` à `F6`.

---

## Installation optionnelle : sur le eMMC interne

**À ne faire qu'après avoir vérifié que le système fonctionne depuis la clé.**

Ceci **efface ChromeOS et toutes les données du Chromebook**. Il n'y a pas de
retour en arrière sans une clé de récupération ChromeOS faite à l'avance.

### 1. Démarrer sur la clé USB

Comme à l'étape 8 ci-dessus.

### 2. Ouvrir un terminal

Dans le bureau, ouvrez un terminal. Ou `Ctrl`+`Alt`+`F2` pour un terminal texte.

### 3. Lancer l'installateur eMMC

```
sudo install-emmc.sh
```

### 4. Lire ce qu'il a trouvé

Le programme affiche le disque interne qu'il a identifié, sa taille, son modèle,
et confirme que ce n'est **pas** la clé USB sur laquelle vous êtes en train de
travailler.

Si le disque interne n'est pas visible, ou si plusieurs disques internes
apparaissent, **il s'arrête**. C'est voulu : il ne devine jamais.

### 5. Confirmer

Il faut taper une phrase exacte, du genre `ERASE mmcblk0`. Tant que ce n'est pas
tapé, **rien n'est écrit**.

### 6. Attendre la vérification

À la fin il relit ce qu'il a écrit et vérifie : le noyau est une vraie partition
vboot2 signée, les modules correspondent, le système de fichiers est propre.

### 7. Redémarrer

Il affiche les instructions exactes. Au redémarrage, `Ctrl`+`D` démarre le
disque interne en mode développeur, `Ctrl`+`U` démarre la clé.

> **Limite honnête :** personne n'a encore démarré un CM1406 depuis son eMMC
> avec ce projet. L'installateur vérifie tout ce qui est vérifiable depuis la
> machine, mais **il ne peut pas prouver que le micrologiciel acceptera la
> signature**. C'est la dernière inconnue, et elle se lève en essayant.

---

## Ce qu'il faut savoir avant de commencer

### Réseau

L'installation a besoin d'Internet **depuis ChromeOS** : elle télécharge le
système de base et les paquets du bureau. Sans réseau, elle s'arrête proprement
et le dit — elle n'installe pas un système incomplet en silence.

### Ce qui n'est pas encore vérifié sur la machine

Ce projet est honnête sur ce point :

| | État |
|---|---|
| Détection de la machine, refus des mauvais disques | **testé, en CI** |
| Noyau ChromeOS récupéré et re-signé | **testé, en CI** ; la signature elle-même n'est vérifiable que par le micrologiciel |
| Image écrite et relue | **testé, en CI** |
| Le bureau s'affiche | **pas encore vérifié sur la machine** |
| L'accélération GPU | **pas encore vérifiée**, et impossible sur ce noyau |
| Démarrage depuis le eMMC | **pas encore vérifié** |

Une CI verte ne prouve pas qu'une machine démarre. Seule la machine le prouve.

### En cas de problème

- **La clé ne démarre pas** : au message « OS verification is OFF », réessayez
  `Ctrl`+`U` ; si rien, le port USB peut être en cause, essayez l'autre.
- **L'écran reste noir après le démarrage** : `Ctrl`+`Alt`+`F2` donne un terminal.
  `sudo tarkin-desktop --none` puis redémarrer ramène la console.
- **L'installation s'est arrêtée** : relancez la même commande. Elle reprend.
  Pour repartir de zéro : ajoutez `--fresh`.
- **Pour revenir à ChromeOS** : éteignez, débranchez la clé, `Ctrl`+`D`.

Le journal complet de l'installation est dans `/var/tmp/tarkin-install.log`, et
il survit à un redémarrage. Si quelque chose casse, c'est ce fichier qu'il faut
garder.

---

## Si le projet n'est pas sur le Chromebook

C'est le cas normal, et ce n'est plus un problème : voir l'étape 3,
`bash bootstrap.sh`. **`git` n'est pas nécessaire.**

Si vous préférez récupérer le projet à la main (par exemple pour lire le code
avant de l'exécuter), téléchargez l'archive du commit voulu depuis un autre
ordinateur, copiez-la sur la clé, et lancez `bash bootstrap.sh --from ...` : le
contrôle de révision reste fait.

## Si un bureau ne démarre pas

La machine ne reste pas bloquée : le gestionnaire d'affichage s'arrête après
cinq tentatives et la console reste utilisable sur `Ctrl`+`Alt`+`F1` à `F6`.

```
sudo tarkin-desktop --status      # ce qui est configuré, et si ça peut démarrer
cat /var/lib/tarkin/desktop-cannot-start   # pourquoi, en clair
sudo tarkin-desktop --xfce        # un bureau qui peut démarrer
sudo tarkin-desktop --none        # la console seulement
sudo reboot
```

Rien n'est supprimé : les paquets du bureau choisi restent installés.
