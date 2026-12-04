# Installer postmarketOS sur une clé USB, sans PC Linux

Ce document est la procédure complète pour une ASUS Chromebook CM1406
(Google Tarkin, MT8189) en mode développeur, **sans aucun autre ordinateur**.

Version anglaise et technique : [PHASE12-REFERENCE-AUDIT.md](PHASE12-REFERENCE-AUDIT.md)
(la procédure de référence et nos écarts) et [PHASE11-VBOOT.md](PHASE11-VBOOT.md)
(le format de la partition noyau).

---

## 1. Pourquoi le noyau vient du Chromebook

Le firmware de cette machine ne charge pas « un fichier noyau ». Il charge une
**partition noyau ChromeOS** : un *keyblock* vboot, un *préambule*, puis un
blob. Ce blob contient le noyau, **l'arbre de périphériques de la carte** et
les cinq *overlays* du CM1406 (écran tactile, clavier, rétroéclairage…).

Ce blob n'existe qu'à un seul endroit : dans la partition noyau que ChromeOS
utilise en ce moment sur votre machine. Il pèse environ 14 Mo, il est signé par
Google, et il n'est **pas** dans ce dépôt :

- il n'y est pas parce qu'il est propre à une machine et à une version de
  ChromeOS ;
- et surtout parce qu'il ne peut pas être fabriqué ailleurs : l'arbre de
  périphériques et les overlays sont compilés par Google pour ce modèle.

On ne peut donc pas le télécharger. On le **lit sur la machine**, on le
réemballe avec une nouvelle ligne de commande, et on le **re-signe avec les clés
de développeur qui sont déjà dans ChromeOS** (`/usr/share/vboot/devkeys/`).
C'est exactement ce que fait le projet de référence, et c'est la seule méthode
connue pour que cette carte démarre.

## 2. Ce qu'il faut télécharger avant

Sur le Chromebook, en mode développeur, connecté au Wi-Fi :

1. **Rien, en fait.** `bootstrap.sh` télécharge le dépôt lui-même, à la
   révision épinglée, et le vérifie : c'est la seule commande nécessaire en VT2
   (voir §5). Aucune étape n'a besoin de `git` sur ChromeOS.

   Si vous préférez relire le code avant de l'exécuter, ou si le Chromebook
   n'a pas de réseau, prenez l'archive depuis un autre ordinateur
   (`https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189`
   → *Code* → *Download ZIP*), posez-la sur la clé USB, puis
   `bash bootstrap.sh --from <archive>` : les mêmes contrôles de révision
   s'appliquent.
2. **Le rootfs** : le fichier `rootfs` du dernier run vert dans *Actions*.
   Il contient `tarkin-rootfs.tar.gz` et son `.sha256`.

Décompressez le ZIP dans `/usr/local` (c'est le seul endroit inscriptible et
non chiffré de ChromeOS) :

- ouvrez l'application *Files*, glissez le ZIP dans *Downloads*, puis dans
  le terminal : `sudo bsdtar -xf ~/Downloads/<le-zip> -C /usr/local`.

## 3. Crosh ou VT2 : qui fait quoi

| Endroit | Comment y aller | Ce qu'on y fait |
| --- | --- | --- |
| **Crosh** | `Ctrl+Alt+T` | Rien de ce document. Crosh n'est pas root et n'a pas `futility`. |
| **VT2** (*shell* root) | `Ctrl+Alt+Flèche droite` (ou `Ctrl+Alt+F2`), puis `chronos` / mot de passe si demandé | **Tout.** C'est le seul endroit où `sudo`, `futility`, `cgpt` et `rootdev` fonctionnent. On y retourne après chaque redémarrage. |

Règle simple : **toutes les commandes de ce document se tapent en VT2.**

## 4. La vérification préalable (ne modifie rien)

```sh
cd /usr/local/<le-dossier-du-projet>
sudo bash scripts/preflight-tarkin.sh
```

Elle vérifie, dans cet ordre, et s'arrête sur ce qui manque :

- la carte est bien `google,tarkin` ;
- `futility`, `cgpt`, `dd`, `bsdtar`, `mkfs.ext4` sont présents ;
- les clés de développeur sont là et lisibles ;
- la partition noyau est identifiée (à partir de `rootdev`, jamais supposée) ;
- les modules du noyau courant sont là, ainsi que le firmware ;
- l'espace disque et les droits de montage.

Elle **fait aussi un réemballage à blanc** : elle lit la partition noyau et la
re-signe dans `/var/tmp`, sans rien écrire sur une clé. Si cette étape passe,
l'installation passera.

Pour ne tester que la récupération du noyau :

```sh
sudo bash scripts/chromeos/extract-kernel.sh --check-only
```

### Ce que fait `extract-kernel.sh`, et ce qu'il refuse de faire

La lecture et la signature sont deux choses séparées, et c'est volontaire.
Lire la partition noyau et en garder une copie ne demande **aucune clé** ; la
copie est la seule chose de toute la procédure qui n'existe nulle part ailleurs.
Donc l'extraction a lieu même si les clés manquent.

| Code de sortie | Signification | Ce qui est écrit |
| --- | --- | --- |
| `0` | lu, le corps est bien le FIT Tarkin, signable ici | `stock.bin`, le rapport, `RECOVERY.txt` |
| `1` | impossible de trouver ou lire la source (carte, outils, partition racine) | rien |
| `2` | lu et sauvegardé, mais cette machine ne peut pas signer | `stock.bin` + rapport, vérifié contre la source |

Un code `2` n'est pas un échec de la lecture : c'est le cas, par exemple, d'un
build ChromeOS où `/usr/share/vboot/devkeys/` a disparu. Les octets sont sauvés
et vérifiés, et la signature est déclarée impossible **sans contournement** :
un noyau signé avec autre chose que les devkeys de cette carte est rejeté par le
firmware avant même qu'il regarde le noyau.

## 5. L'installation sur la clé USB

Branchez la clé. **Fermez l'application Files** : tant qu'elle a la clé
ouverte, ChromeOS ne relit pas sa table de partitions et l'installeur refuse.

La commande unique, depuis le dossier où se trouve `bootstrap.sh` :

```sh
bash bootstrap.sh
```

Elle télécharge et vérifie le projet, puis lance l'installeur. Si le projet est
déjà sur la machine, l'équivalent direct — avec un disque nommé pour sauter la
question, jamais les contrôles :

```sh
lsblk                                             # repérez la clé
sudo bash install/install-usb.sh --dry-run /dev/sdX   # facultatif : ne rien écrire
sudo bash install/install-usb.sh /dev/sdX
```

`/dev/sdX` est un exemple, pas une consigne : l'installeur refuse un disque
interne, un disque qui n'est pas en USB, et une clé occupée.

L'installeur refuse tout seul :

- un disque interne (`mmcblk*`, ou le disque qui porte ChromeOS) ;
- un disque qui n'est pas branché en USB ;
- une clé occupée (montée, ouverte, utilisée comme swap) ;
- l'absence de clés de développeur, de `futility` ou de `cgpt`.

Il refuse aussi de signer un blob qui ne contient pas l'arbre de périphériques
Tarkin et les cinq overlays : un réemballage ne peut pas les ajouter, donc le
signer ne produirait qu'une clé qui démarre sans écran, sans clavier et sans
eMMC.

Pendant l'installation, l'étape noyau affiche :

```
== Repacking the running ChromeOS kernel with the developer keys...
   stock : <sha256 de la partition d'origine>
   signed: <sha256 de ce qui a été signé> (verified: phase11)
```

## 6. Démarrer sur la clé

1. Clé branchée, éteignez puis rallumez la machine.
2. À l'écran « OS verification is OFF », tapez **Ctrl+U** (ou choisissez
   *Boot from external disk* dans le menu).
3. Patientez une à deux minutes : le logo peut rester affiché un moment avant
   qu'un terminal apparaisse.

Le premier objectif est **un terminal**, pas un bureau. Si le terminal
apparaît, la chaîne complète (firmware → blob → noyau → rootfs) fonctionne.

Pour revenir à ChromeOS : éteignez, retirez la clé, rallumez (ou **Ctrl+D**).

## 7. Si ça ne démarre pas

Retournez en VT2 **avec la clé branchée**, et lancez :

```sh
sudo bash scripts/check-usb.sh
```

Il vérifie, sans rien modifier :

- la table de partitions et le type de la partition 1 ;
- les attributs `S=1 T=1 P>=1` (sans eux le firmware ignore la partition) ;
- la signature et les drapeaux du noyau, avec le même vérificateur que
  l'installeur ;
- la ligne de commande telle qu'elle est **relue depuis le bloc signé** ;
- le contenu du blob (arbre de périphériques, overlays) ;
- le système de fichiers racine et son `fstab` ;
- la version des modules par rapport au noyau **actuellement en cours** sur la
  machine ;
- `/sys/fs/pstore` : le journal du dernier démarrage raté, s'il y en a un.

### Les trois causes, et ce qu'elles veulent dire

| Ce que dit `check-usb.sh` | Ce qui se passe | La correction |
| --- | --- | --- |
| `[PROBLEM] the firmware will refuse this kernel` | la partition 1 n'est pas une partition noyau vboot valide | reconstruire la clé |
| `the stick carries modules for X, but this machine now runs Y` | ChromeOS a été mis à jour ; le blob est le noyau **d'origine**, ses modules doivent suivre | reconstruire la clé |
| `none` dans la section pstore, et signature OK | le firmware a refusé la clé **avant** de lancer le noyau, ou l'écran est resté noir | vérifier les drapeaux firmware (§8) |

### Le journal de la dernière tentative

`/sys/fs/pstore/console-ramoops-0` est la seule trace qu'un démarrage raté
laisse derrière lui. Elle survit à un **redémarrage à chaud** (bouton power
court), mais **pas** à une extinction forcée en maintenant le bouton. C'est la
méthode de diagnostic du projet de référence, et elle fonctionne.

## 8. Les drapeaux firmware

Ils se lisent, ils ne sont pas modifiés par l'installeur :

```sh
crossystem dev_boot_usb dev_boot_external dev_boot_signed_only
```

Ce qu'il faut voir : `dev_boot_usb=1` (ou `dev_boot_external=1` selon le
firmware) et `dev_boot_signed_only=0`.

`scripts/lib-chromeos.sh` contient une fonction qui les règle et relit la
valeur, mais **aucun script de ce dépôt ne l'appelle automatiquement** : ce
projet ne modifie pas l'état du firmware sans que vous le demandiez.

> Le NVRAM de cette machine est perdu quand la batterie se vide : les drapeaux
> reviennent à zéro. Un Chromebook resté éteint longtemps peut donc « oublier »
> le démarrage USB. Ce n'est pas une régression de la clé.

## 9. Revenir en arrière

Rien n'a été écrit sur le disque interne. Pour revenir à ChromeOS : éteignez,
retirez la clé, rallumez. ChromeOS n'a pas changé.

Pour conserver une copie de la partition noyau d'origine (utile si vous
expérimentez), `scripts/chromeos/extract-kernel.sh` en garde une copie
**non modifiée** :

```sh
sudo bash scripts/chromeos/extract-kernel.sh --out /usr/local/tarkin-kernel
# → /usr/local/tarkin-kernel/stock.bin, octet pour octet
# → /usr/local/tarkin-kernel/RECOVERY.txt, avec la procédure de restauration
```

## 10. Ce qui a été testé, et ce qui ne l'a pas été

Il faut être précis, parce que c'est la partie qui compte. Deux défauts ont été
trouvés en écrivant ces tests, et ils sont décrits ici parce qu'ils disent
quelque chose sur ce qui a été réellement vérifié :

- **`grep -abo`** ne fait pas partie de busybox. Sur une CM1406, la recherche du
  FIT échouait donc systématiquement, et un noyau parfaitement valide était
  annoncé « No FIT found ». Corrigé en calculant l'offset avec `od`, et un test
  relance `inspect-fit.sh` avec les seuls outils busybox.
- **`rc_fail` ne refusait rien.** La fonction affichait le motif puis la
  fonction appelante retournait 0 : `tarkin_board_is_tarkin` disait « ce n'est
  pas une carte google,tarkin » et répondait « succès ». Sur une autre carte,
  l'installeur aurait continué. Corrigé, et un test vérifie chaque refus.


**Vérifié par les tests du dépôt** (reproductible, hors matériel) :

- le format de la partition noyau, contre les données de test signées de vboot
  lui-même ;
- 33 cas, dont 20 refus, chacun avec un test négatif (mauvaise carte, clé absente,
  `futility` absent, image arm64 nue, FIT sans l'arbre de périphériques, FIT
  sans un overlay, signature invalide, ligne de commande inutilisable…) ;
- la récupération complète du noyau et le réemballage, exécutés pour de vrai
  contre un faux Chromebook (clé de test) ;
- les gardes de l'installeur : disque interne, clé USB, clé occupée ;
- **les outils réellement présents sur ChromeOS** : `inspect-fit.sh` est relancé
  avec un `PATH` qui ne contient que les applets busybox, sans `python3` ni
  `git`, et doit encore trouver le FIT et les cinq overlays. Ce test existe
  parce qu'il a trouvé un vrai défaut : la recherche du FIT utilisait
  `grep -abo`, que busybox ne connaît pas. Sur une vraie CM1406, le script
  aurait répondu « No FIT found » sur un noyau parfaitement valide.

**Vérifié avec une vraie partition signée** : le vérificateur accepte
`tests/futility/data/kernel_part.bin`, la partition signée livrée par vboot, et
l'installeur la refuse quand on la corrompt.

**Testé sur le matériel** : **rien.** Ce document décrit une procédure qui
repose sur une méthode publiée et éprouvée sur cette carte par un autre projet
([le projet de référence](../README.md)), mais **postmarketOS n'a jamais démarré
sur une CM1406**. Tant qu'un terminal n'est pas apparu sur un écran physique,
cette phrase reste vraie.

**Non vérifié, et invérifiable hors de la machine** : que le firmware de
*votre* Chromebook fasse confiance à la sous-clé qui a signé le blob. C'est une
propriété de la machine, pas du fichier. Tous les contrôles de ce dépôt peuvent
passer et la carte refuser quand même.
