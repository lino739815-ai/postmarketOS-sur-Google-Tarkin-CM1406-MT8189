# Rapport final — postmarketOS sur ASUS CM1406 (google-tarkin, MT8189)

> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

Commit : `788fd22` (branche `arena/928e7073-postmarketos-sur-google-tarkin`).
Base conservée : `20cdc4e` — rien n'a été supprimé ni réécrit à partir de zéro.

Niveaux de preuve utilisés partout dans ce rapport :

| Code | Sens |
|---|---|
| **Réel** | vérifié sur une machine CM1406 physique (par l'auteur du projet de référence) |
| **Code** | implémenté ici et décrit comme fonctionnel par la source de référence |
| **Impl.** | implémenté ici, **jamais exécuté sur le matériel** |
| **Non** | volontairement absent, avec la raison |
| **?** | inconnu |

Aucun démarrage réel n'a été effectué : ce qui suit ne prétend jamais le contraire.

---

## 1. Résultat de l'audit

Comparaison ligne par ligne (17 fonctions + suspend) entre
`codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh` (v1.60, Arch)
et ce dépôt : **[docs/AUDIT.md](AUDIT.md)**.

Deux constats ont dicté toutes les modifications :

1. **Le noyau n'est pas négociable.** Sur cette carte, seul le noyau ChromeOS
   sait piloter l'écran, le clavier, le codec et le GPU. Il n'existe pas de
   device tree MT8189 en amont. Donc : on garde le noyau signé d'origine, on le
   re-signe (`--flags 0`, jamais `0x1` qui fige la machine) et on ne le laisse
   **jamais** mettre à jour par `apk`.
2. **Pas d'accélération GPU aujourd'hui, et la raison n'est pas musl.** Le blob
   Mali de ChromeOS est compilé pour glibc, mais le vrai verrou est situé plus
   bas : le noyau ChromeOS 6.6 de cette carte a `CONFIG_MALI=y` (KBase,
   interface `/dev/mali0`) et **pas** `CONFIG_DRM_PANFROST`. Mesa `panfrost` et
   `panvk` ne parlent que l'ABI DRM : sans nœud `/dev/dri/renderD128`, aucune
   pile libre ne peut s'attacher. Alpine aarch64 fournit pourtant bien
   `panfrost` (gallium) et `mesa-vulkan-panfrost` dans `main/mesa`. Donc :
   rendu logiciel (pixman) aujourd'hui, KDE/GNOME non proposés, XFCE
   expérimental. Preuves, chemin mainline et ce qui reste à démontrer :
   **[docs/GRAPHICS.md](GRAPHICS.md)** ; côté noyau : **[docs/KERNEL.md](KERNEL.md)**.

---

## 2. Modifications, une par une

Format : **problème → fichier → correction → résultat attendu → validation**.

### 2.1 Installation et paquets

**1. Noms de paquets inventés**
- Problème : `mesa-dri-gallium`, `foot-terminfo`, `e2fsprogs-extra`, `mesa-utils`
  n'existent pas sur Alpine, et `cage`, `foot`, `seatd` vivent dans `community`,
  dépôt qui n'était pas garanti.
- Fichiers : `packages/manifest.sh` (nouveau), `install/install-usb.sh`.
- Correction : toutes les listes dans un seul fichier, chaque nom vérifié contre
  l'arbre aports ; `main` **et** `community` écrits dans `/etc/apk/repositories`.
- Attendu : `apk add` ne bute plus sur un nom inexistant ; le terminal s'installe.
- Validation : `tests/check-packages.sh` (« All package names resolve ») et
  `tests/test-packages.sh` (12/12).

**2. Une installation de paquet ratée tuait toute l'installation**
- Problème : `set -e` + une seule liste ⇒ un paquet optionnel absent = clé
  inutilisable.
- Fichier : `install/install-usb.sh`.
- Correction : trois couches — obligatoire / optionnel / postmarketOS ; un échec
  optionnel est signalé et l'installation continue.
- Attendu : une clé qui démarre même si `bluez` ou `alsa-ucm-conf` manque.
- Validation : `tests/test-packages.sh` (« a skipped optional package is
  reported », « a postmarketOS package failure keeps a bootable Alpine base »).

**3. Le noyau pouvait être remplacé par `apk upgrade`**
- Problème : `linux-lts` installé par mégarde ⇒ modules absents ⇒ plus de Wi-Fi,
  plus de son, écran noir.
- Fichiers : `install/install-usb.sh`, `rootfs/usr/local/bin/tarkin-update` (nouveau).
- Correction : `/etc/tarkin/kernel-release` + `/etc/tarkin/kernel-packages.conf`
  écrits à l'installation ; `tarkin-update` refuse les paquets noyau et vérifie
  `/lib/modules/$(uname -r)` **après** la mise à jour.
- Attendu : `apk upgrade` met à jour le système, jamais le noyau.
- Validation : `tests/test-rootfs.sh`, `tests/test-boot.sh` ; sur matériel :
  `sudo update.sh --check`.

**4. Reprise et simulation**
- Problème : une coupure réseau en cours d'installation laissait la clé à moitié
  faite sans moyen simple de continuer.
- Fichier : `install/install-usb.sh` (conservé et étendu, pas réécrit).
- Correction : fichier d'état + `--resume`, téléchargement reprenable (`curl -C -`),
  `--dry-run` qui affiche le plan complet sans rien écrire.
- Attendu : relancer la même commande reprend là où ça s'est arrêté.
- Validation : `tests/test-scripts.sh` (format d'état, options, plan).

### 2.2 Démarrage et réparation

**5. Pas de point d'entrée `verify` / `diagnose` / `repair` / `update`**
- Fichiers : `verify.sh`, `diagnose.sh`, `repair.sh`, `update.sh` (nouveaux).
- Correction : quatre enveloppes courtes qui délèguent à une seule implémentation
  (`scripts/check-usb.sh`, `tarkin-diag`, `scripts/repair-boot.sh`,
  `tarkin-update`) — aucune duplication de logique.
- Attendu : la personne qui clone trouve la commande sans lire les scripts.
- Validation : `--help` de chacun, `tests/test-scripts.sh`.

**6. `repair.sh` doit survivre à une mise à jour ChromeOS**
- Fichier : `scripts/repair-boot.sh` (conservé).
- Correction : re-signature du nouveau noyau, recopie des modules et firmwares,
  restauration des attributs GPT (`cgpt add -i 1 -S 1 -T 1 -P 15`), remise de
  `dev_boot_external=1` / `dev_boot_signed_only=0`. Aucun formatage.
- Attendu : la clé redémarre sans être recréée.
- Validation : `tests/test-scripts.sh` (« repair-boot.sh never reformats the
  stick »), à confirmer sur matériel après une vraie mise à jour ChromeOS.

**7. Une session graphique pouvait se superposer à la console**
- Fichiers : `scripts/install-session.sh` (nouveau).
- Correction : `screen_owner()` retire explicitement `tarkin-console`,
  `tarkin-session` et `lightdm` du runlevel avant d'en activer un.
- Attendu : un seul propriétaire de l'écran.
- Validation : `tests/test-packages.sh` (12/12).

### 2.3 Matériel

**8. Pavé tactile sans rebind ni quirk**
- Problème : l'Elan `04F3:31C6` se lie au mauvais pilote HID, pointeur qui saute,
  glisser-déposer impossible.
- Fichiers : `rootfs/usr/local/bin/tarkin-touchpad` (étendu), `rootfs/etc/libinput/local-overrides.quirks`,
  `rootfs/etc/modules-load.d/tarkin-input.conf`, service `tarkin-touchpad`.
- Attendu : pointeur stable, `tarkin-touchpad --status` annonce `hid-multitouch`.
- Validation : `tests/test-rootfs.sh` (auto) ; sur matériel `sudo tarkin-touchpad --status`.
- Niveau : **Impl.**

**9. Audio : profil UCM absent, aucun service**
- Fichiers : `rootfs/usr/share/alsa/ucm2/mt8189_rt5650/*`, `conf.d/`,
  `rootfs/usr/local/bin/tarkin-audio`, `rootfs/etc/init.d/tarkin-audio`,
  `rootfs/etc/tarkin/audio.conf`.
- Correction : profil repris de ChromeOS, chargé au démarrage (attente de la
  carte jusqu'à 20 s), outil de diagnostic et de test de haut-parleurs.
- Attendu : son sur haut-parleurs et casque.
- Validation : contenu UCM vérifié syntaxiquement par `tests/test-structure.sh` ;
  sur matériel `sudo tarkin-audio --test`. Niveau : **Impl.**

**10. Clavier rétroéclairé non exposé**
- Fichier : `rootfs/usr/local/bin/tarkin-kbd-backlight` (nouveau).
- Correction : bascule via `brightnessctl` si le LED existe, sinon ne fait rien.
- Validation : `tests/test-structure.sh` (outil exécutable, shebang) ; matériel.
  Niveau : **Impl.** (rapporté fonctionnel sous Arch par des testeurs).

**11. `panfrost` : raison corrigée en phase 2**
- Fichier : `rootfs/etc/modprobe.d/tarkin-blacklist.conf`.
- Correction : l'entrée `blacklist panfrost` reste, mais le commentaire dit
  maintenant la vérité : le noyau ChromeOS n'embarque pas `CONFIG_DRM_PANFROST`,
  donc le module ne peut pas se charger de toute façon ; l'entrée n'est là que
  pour rendre explicite, et réversible, une situation imposée par le noyau.
  Le jour où un noyau avec panfrost démarre sur la carte, cette ligne doit
  disparaître — et le fichier dit comment.
- Validation : `tests/test-gpu.sh` (cohérence fichier / documentation / noyau).

**12. Suspension non testée = suspension désactivée**
- Fichier : `rootfs/etc/elogind/logind.conf.d/10-tarkin-no-suspend.conf`.
- Correction : volet et inactivité n'endorment pas la machine.
- Validation : `tests/test-rootfs.sh` (« suspend is disabled »).

**13. Wi-Fi**
- Fichier : `rootfs/usr/local/bin/tarkin-wifi` (conservé, incohérence de nom
  d'interface corrigée), service `wpa_supplicant` + `dhcpcd`.
- Correction : PSK haché quand `wpa_passphrase` est disponible, fichier en `0600`.
- Validation : `tests/test-rootfs.sh` (« Wi-Fi files agree with the installer »).

### 2.4 Structure, outillage, documentation

**14. Dépôt sans tests ni entrée `build`**
- Fichiers : `build.sh`, `tests/lib-test.sh`, `tests/run-all.sh`,
  `tests/test-{structure,boot,rootfs,packages,scripts}.sh`.
- Correction : 69 contrôles hors matériel, sans root, sans réseau (sauf
  `check-packages.sh`, réseau assumé).
- Validation : `bash tests/run-all.sh` → *All 5 suite(s) passed*.

**15. Arborescence demandée incomplète**
- Fichiers : `device/deviceinfo`, `device/kernel/README.md`,
  `device/firmware/README.md`, `boot/{README.md,cmdline.txt,layout.txt}`,
  `packages/{linux-tarkin,tarkin-tools,tarkin-config}/README.md`.
- Choix assumé : ces trois `packages/` sont **documentaires**, pas des APKBUILD.
  Livrer un APKBUILD `linux-tarkin` qui ne peut pas produire de noyau démarrant
  serait plus trompeur que l'absence de paquet ; chaque README explique ce qu'un
  vrai port exigerait, dans l'ordre.
- Validation : `tests/test-structure.sh` (12/12).

**16. Documentation**
- Fichiers : `docs/ARCHITECTURE.md`, `docs/HARDWARE.md`, `docs/BOOT.md`,
  `docs/BUILD.md`, `docs/INSTALL.md`, `docs/GRAPHICS.md`, `docs/AUDIT.md` ;
  `README.md` mis à jour (nouveaux points d'entrée, section sessions).
- Correction : chaque affirmation porte son niveau de preuve ; la section
  graphique dit noir sur blanc qu'il n'y a pas d'accélération.
- Validation : `tests/test-structure.sh` (« documentation set is complete »).

**17. Qualité du shell**
- Correction : `shellcheck -S warning` propre sur les 22 scripts (trois défauts
  réels trouvés : variable morte, boucles à une seule itération, redirection
  fragile dans un test), `bash -n` sur tout, `sh -n` sur les outils du rootfs.
- Validation : commandes ci-dessus, sortie vide.

---

## 3. Tests exécutés (et résultat réel)

```
bash tests/run-all.sh
  structure    12/12
  boot         14/14
  rootfs       14/14
  packages     12/12
  scripts      17/17
  -------------------------------------------------
  total        69/69     → All 5 suite(s) passed.

shellcheck -S warning -x (22 scripts)   → exit 0
./build.sh --check                      → 69/69
./build.sh --release                    → dist/postmarketOS-CM1406-1.00.tar.gz (89.2 KiB)
```

Ce que ces tests **ne font pas** : ils n'écrivent sur aucun disque, ne montent
rien, ne signent rien. `futility`, `cgpt`, `mkfs.ext4` sont absents de
l'environnement de test, et l'installation réelle exige ChromeOS : elle n'a pas
pu être rejouée ici. Aucun test ne prouve un démarrage.

## 4. Ce qui exige un CM1406 physique

| À valider | Commande | Attendu |
|---|---|---|
| Signature et flags de la clé | `sudo bash verify.sh /dev/sdX --full` (ChromeOS) | noyau vérifié, `dev_boot_external=1` |
| Démarrage | `Ctrl+U` au firmware | terminal `foot` sur la dalle, 1–2 min |
| Modules/firmware | `sudo tarkin-bootcheck` | aucun manquant |
| Pavé tactile | `sudo tarkin-touchpad --status` | `hid-multitouch`, quirk chargé |
| Audio | `sudo tarkin-audio --test` | son sur haut-parleurs puis casque |
| Wi-Fi | `sudo tarkin-wifi --list` puis connexion | MT7925 associé, IP obtenue |
| GPU (attendu : aucun) | `sudo tarkin-gpu-check` puis `--json` | `render_node: none`, `kbase: present` |
| Batterie / thermique | `sudo tarkin-diag` | `sbs-10-000f`, zones thermiques |
| Veille | — | non supportée, non revendiquée |
| Bluetooth | `rc-service bluetooth start` | non testé, non revendiqué |
| Réparation après MAJ ChromeOS | `sudo bash repair.sh /dev/sdX` | redémarre sans réinstallation |

## 5. Ce qui n'a pas été fait, volontairement

- **Aucun bureau « accéléré »** : le noyau ChromeOS n'expose pas de nœud de
  rendu DRM pour Mesa (KBase uniquement) ; ce n'est pas un problème de libc.
- **Aucun noyau compilé**, aucun APKBUILD noyau factice.
- **Aucune conversion en Arch**, aucun fichier systemd/pacman réutilisé.
- **Aucune écriture sur l'eMMC** : tous les scripts refusent un disque non-USB
  (`tests/test-scripts.sh` le vérifie), y compris `repair.sh`.
- **Aucun résultat de test inventé** : tout ce qui n'a pas tourné est marqué
  **Impl.** dans ce rapport et dans [docs/AUDIT.md](AUDIT.md).
