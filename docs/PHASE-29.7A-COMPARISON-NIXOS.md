# PHASE 29.7A — Analyse comparative : NixOS CM1406 vs postmarketOS Tarkin

**Date:** 2026-11-29
**Branche de travail:** `analysis/nixos-cm1406-comparison`
**Commit de départ (main):** `e599e23`
**Projet de référence (NixOS):** https://github.com/codebutnotnerd/boot-nixos-on-cm1406 (commit HEAD, shallow clone)
**Autre référence:** https://github.com/codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh

---

## 0. Contraintes respectées

- Aucun fichier modifié dans le dépôt principal.
- Aucun commit créé sur `main`.
- Aucune fusion de dépôts.
- Alpine/postmarketOS reste la distribution cible.
- Aucun noyau précompilé intégré.
- La récupération du noyau ChromeOS depuis le CM1406 est préservée.
- Aucun code recopié sans compréhension de ses dépendances et de sa licence (MIT pour le projet NixOS).

---

## 1. Différences architecturales

| Domaine | Projet NixOS (référence) | Notre projet postmarketOS |
|---------|-------------------------|--------------------------|
| **Distribution** | NixOS (Nixpkgs nixos-26.11, flakes activés) | postmarketOS (Alpine Linux, APK) |
| **Gestionnaire de paquets** | Nix (déclaratif, atomic, rollbacks) | APK (impératif, traditionnel) |
| **Construction du rootfs** | Tarball avec magasin Nix embarqué (`nix-store --dump-db`) | Image Alpine classique (`google-tarkin.img`, 1.4 Go) |
| **Système d'init** | systemd | OpenRC |
| **Chargeur de démarrage** | Aucun sur l'USB (Depthcharge lit le noyau directement depuis la partition GPT) | Aucun sur l'USB (identique) |
| **Système de fichiers racine** | ext4, label `NIXOS`, option `noatime` | ext4 (sur partition root de l'image) |
| **Utilisateur par défaut** | `alarm` (uid 1000, root verrouillé, sudo) | `lino` (décrit dans `descrip`) |
| **Clavier VT2** | QWERTY ; restriction à `b c d e f g h i j k l n o p r s t u v x` | Non documenté dans `descrip` |
| **Licence** | MIT | Non spécifiée dans `descrip` |

### 1.1 Fichiers du projet NixOS examinés

| Fichier | Rôle |
|---------|------|
| `flake.nix` | Déclaration des inputs (nixpkgs nixos-26.11) et des modules NixOS |
| `nixos/cm1406.nix` | Configuration spécifique CM1406 : pas de bootloader, kernel modules `i2c-hid hid-multitouch`, filesystem par label, sysctl, logind |
| `nixos/tarkin.nix` | Cœur de la configuration : utilisateurs, seatd, PipeWire/RT5650, services systemd, scripts Tarkin |
| `nixos/mali.nix` | Préparation du pilote Mali-G57 : libmali, EGL shim, probes, vulnélaire WSI, réparation RELR via LIEF |
| `nixos/mali-pkgs.nix` | Dérivations Nix pour libmali stub, EGL shim, probes, WSI layer |
| `nixos/plasma.nix` | Session KDE Plasma 6 avec bascule GPU/logiciel |
| `nixos/configuration.nix` | Configuration utilisateur : keymap `fr`, desktop `plasma`, fuseau `Europe/Paris` |
| `nixos/extras/default.nix` | Services système Tarkin : bootcheck, bootlog, smooth, audio-test, outils divers |
| `scripts/build-nixos-rootfs.sh` | Construction du rootfs tarball NixOS (nécessite Nix + flakes sur aarch64) |
| `scripts/lib-chromeos.sh` | Bibliothèque ChromeOS : détection USB, sécurité eMMC, cgpt, crossystem, mountinfo |
| `scripts/set-cmdline.sh` | Réécriture de la ligne de commande du noyau ChromeOS avec vérification des modules |
| `install/install-nixos.sh` | Installeur NixOS USB : préflight, partitionnement, extraction, signature du noyau |
| `nixos/src/mali-setup.in` | Script de préparation libmali au premier boot (RELR patch, sondes GPU, dépendances) |
| `nixos/src/egl-mali-shim.c` | Shim ECL pour Hyprland/Aquamarine (faux device EGL, extensions platform) |
| `nixos/src/mali-probe.c` | Sonde GPU Mali : EGL/GLES, rendu DMA-BUF, lecture retour |
| `nixos/files/audio-profile` | Gestion audio RT5650 : PipeWire, UCM2, bascule casque/haut-parleur, sauvegarde des volumes |
| `nixos/files/audio-jack` | Détection du jack (Python) |
| `nixos/files/ucm2/.../mt8189_rt5650/HiFi.conf` | Configuration UCM2 détaillée du codec RT5650 |
| `nixos/files/touchpad-bind` | Liaison du touchpad Elan à hid-multitouch |
| `nixos/extras/files/tarkin-diag` | Outil de diagnostic matériel |

---

## 2. Points communs du démarrage

Les deux projets partagent exactement la même approche de démarrage ChromeOS, ce qui confirme que notre architecture est alignée sur la référence :

| Point | Projet NixOS | Notre projet (main) |
|-------|-------------|---------------------|
| **Détection du disque système** | `rootdev -s -d` | `rootdev -s -d` (lib-kernel-recovery.sh) |
| **Détection de la racine** | `rootdev -s` | Identique |
| **Dérivation de la partition noyau** | `root_num - 1` (p3→p2, p5→p4) | Identique |
| **Valeurs valides de root_num** | 3 ou 5 uniquement | Identique |
| **Nom de partition** | `tarkin_part()` (gère `sdX` → `sdXpN`, `mmcblkX` → `mmcblkXpN`) | `resolve_dev()` / `tarkin_part()` équivalent |
| **Vérification bloc** | `[[ -b "$part_kern" ]]` | Identique (block device check) |
| **Signature du noyau** | `futility vbutil_kernel --repack ... --flags 0` | Identique (lib-kernel-recovery.sh) |
| **Clés de signature** | `/usr/share/vboot/devkeys/kernel.keyblock` + `kernel_data_key.vbprivk` | Identique (Developer Mode requis) |
| **Vérification après signature** | `futility vbutil_kernel --verify` | Identique |
| **Vérification après écriture** | Lecture retour (dd read-back) + md5 + futility verify | Identique |
| **Drapeaux cgpt** | `-S 1 -T 1 -P 15` (priorité, succès, tentatives) | Identique |
| **Partitionnement GPT USB** | `cgpt create`, `cgpt boot -p`, `cgpt add -i 1 -t kernel`, `cgpt add -i 2 -t data` | Identique |
| **Protection eMMC** | Refus si `*mmcblk*` dans le chemin cible | Identique (tarkin_usb_refusal) |
| **Détection USB** | `readlink -f /sys/block/$name` contient `/usb/` | `tarkin_disk_iface()` équivalent |
| **Confirmation utilisateur** | `CONFIRM_ERASE=$DEV` + saisie interactive | `confirm_target()` (lib-choose-usb.sh) |
| **Mode dry-run** | `--dry-run` (affiche le plan, écrit rien) | `--dry-run` (simulateur) |
| **Vérification modules noyau** | `set-cmdline.sh` compare `uname -r` avec `/lib/modules/$KVER` sur le stick | Non présent (amélioration possible) |
| **Ligne de commande noyau** | `console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo irqchip.gicv3_pseudo_nmi=1` | Similaire (à vérifier sur main) |
| **Note --flags 0** | Commenté : "0x1 froze this board" | Non documenté (à vérifier) |

### 2.1 Comportement identique

Les deux projets :
1. S'exécutent depuis ChromeOS en Developer Mode (VT2).
2. Exigent `rootdev`, `cgpt`, `futility`, `blockdev`, `mkfs.ext4`, `bsdtar`, `sha256sum`, `blkid`, `dd`, `findmnt`, `mountpoint`, `chroot`, `crossystem`, `unshare`, `awk`, `od`, `curl`, `mknod`, `find`, `sort`.
3. Exigent les clés de signature Developer Mode dans `/usr/share/vboot/devkeys/`.
4. Ne touchent jamais à l'eMMC interne.
5. Signent le noyau ChromeOS existant avec les clés développeur et une nouvelle ligne de commande.
6. Écrit le noyau signé sur la partition KERN-A de la clé USB.
7. Active le boot USB développeur via `crossystem` (`dev_boot_external`/`dev_boot_usb = 1`, `dev_boot_signed_only = 0`).

---

## 3. Améliorations matérielles dans le projet NixOS

### 3.1 Mali-G57 et libmali (le point le plus avancé)

Le projet NixOS implémente une chaîne complète pour le pilote graphique Mali-G57 du MT8189 :

1. **Copie de libmali depuis ChromeOS** : l'installateur copie `/var/lib/tarkin/libmali-chromeos.so` depuis le système ChromeOS en cours d'exécution.
2. **Patch RELR via LIEF** : `patch-relr.py` ajoute `GLIBC_ABI_DT_RELR` aux exigences de version de libc.so.6 dans le binaire libmali (nécessaire car le glibc de NixOS est plus récent que celui de ChromeOS).
3. **Shim EGL** : `egl-mali-shim.c` fournit `eglQueryDevicesEXT`, `eglGetPlatformDisplayEXT`, etc. pour permettre à Hyprland/Aquamarine de détecter le GPU Mali via un faux device EGL.
4. **Sondes GPU** : `mali-probe` teste EGL/GLES3, création de contexte surfaceless, rendu DMA-BUF dans un buffer DRM dumb, et lecture retour des pixels.
5. **Service systemd `tarkin-mali-setup`** : oneshot qui prépare libmali au premier boot (vérification ELF64 AArch64, patch RELR, liens symboliques, sondes, stockage de l'état dans `/var/lib/tarkin/gpu/`).
6. **Vérification GPU** : `tarkin-gpu-check` rapporte pourquoi le GPU n'est pas prêt.
7. **Bascule GPU/logiciel** : le desktop (Hyprland, Niri, KWin) essaie le GPU puis bascule sur le rendu logiciel (llvmpipe) si échec.

**Fichiers source :** `nixos/mali.nix`, `nixos/mali-pkgs.nix`, `nixos/src/mali-setup.in`, `nixos/src/egl-mali-shim.c`, `nixos/src/mali-probe.c`, `nixos/src/patch-relr.py`, `nixos/src/shim-probe.c`, `nixos/src/gpu-check.in`, `nixos/src/mali-setup.in`.

### 3.2 Audio RT5650 via PipeWire + ALSA UCM2

Configuration audio complète pour le codec Realtek RT5650 :

- **UCM2** : `nixos/files/ucm2/mt8189_rt5650/HiFi.conf` avec séquences d'activation/désactivation pour Speaker, Headphone, Internal Mic, Mic, HDMI1, HDMI2.
- **PipeWire + WirePlumber** : règles de monitor ALSA (format S16LE, 48000 kHz, rates restreints), priorité Bluetooth ajustée.
- **Script `audio-profile`** : détection de la carte ALSA (`mt8189rt5650`), sélection du profil `pro-audio`, bascule automatique casque/haut-parleur via détection du jack, sauvegarde/restauration des volumes, source par défaut (mic interne ou casque).
- **Détection du jack** : `audio-jack` (Python) lit l'état du headset jack.
- **Variables d'environnement** : `TARKIN_AUDIO_PROFILE=pro-audio`, `TARKIN_SPEAKER_VOLUME=60`, `TARKIN_HEADPHONE_VOLUME=40`, `TARKIN_JACK_SWITCH=1`.

**Fichiers source :** `nixos/files/audio-profile`, `nixos/files/audio-jack`, `nixos/files/ucm2/conf.d/mt8189_rt5650/HiFi.conf`, `nixos/files/ucm2/mt8189_rt5650/HiFi.conf`, `nixos/tarkin.nix` (section PipeWire).

### 3.3 Wi-Fi MediaTek MT7925

- Firmware téléchargé depuis `git.kernel.org` si absent de ChromeOS (`WIFI_MT7925_PATCH_MCU_1_1_hdr.bin`, `WIFI_RAM_CODE_MT7925_1_1.bin`, `BT_RAM_CODE_MT7925_1_1_hdr.bin`).
- Les blobs sont placés dans `/usr/lib/firmware/updates/mediatek/mt7925/`.

**Fichiers source :** `install/install-nixos.sh` (bloc de téléchargement firmware).

### 3.4 Touchpad Elan

- `hid-multitouch` chargé au démarrage (`boot.kernelModules` dans `cm1406.nix`).
- Script `touchpad-bind` pour lier le touchpad à hid-multitouch.
- Service systemd `tarkin-touchpad` (oneshot, avant `tarkin-console`).

### 3.5 Clavier et disposition

- `console.keyMap = cfg.keymap` (défaut `fr`).
- Le VT2 de ChromeOS est en QWERTY ; le mot de passe ne doit contenir que les lettres typables en QWERTY : `b c d e f g h i j k l n o p r s t u v x`.
- La keymap est stockée dans le rootfs (`var/lib/tarkin/keymap`) et vérifiée par l'installateur.

### 3.6 Démarrage graphique

- `seatd` avec `SEATD_VTBOUND=0`.
- `cage` + `foot` pour le mode terminal uniquement.
- Options de bureau : `none`, `hyprland`, `niri`, `kwin`, `plasma`.
- Bascule automatique GPU → logiciel si le Mali n'est pas prêt.
- Pas de consoles virtuelles (`Ctrl+Alt+F2` non disponible) — documenté comme limitation.

### 3.7 Gestion de l'alimentation

- `logind` ignore toutes les touches de veille/arrêt et le capot (`HandleSuspendKey=ignore`, etc.).
- `IdleAction=ignore`.

---

## 4. Fonctions déjà mieux implémentées dans notre projet

D'après les travaux PHASE 29.2–29.6 effectués sur `main`, notre projet possède plusieurs fonctionnalités que le projet NixOS n'a pas :

| Fonctionnalité | Notre projet | Projet NixOS |
|---------------|-------------|--------------|
| **Simulateur USB avec tests** | 30 scénarios (install, échec, sécurité négatifs) | Aucun simulateur ; test manuel uniquement |
| **Tests de régression automatisés** | 152 tests (phase12, phase13-installer, phase13-e2e, structure, scripts, kernel) | Aucun test automatisé |
| **ShellCheck en CI** | Workflow GitHub avec shellcheck comme gate | Non mentionné |
| **Vérification des codes de sortie** | Propagation vérifiée dans tous les tests | Non testé |
| **Protection eMMC testée** | Tests dédiés (eMMC jamais écrit, CONFIRM_ERASE refusé) | Refus dans le code, pas de test |
| **Mocks isolés et vérifiés** | Mocks cgpt/mkfs/futility vérifiés comme n'étant pas les vraies commandes | Pas de mécanisme de mock |
| **Tests d'interruption** | Partitionnement interrompu par SIGTERM | Non testé |
| **Tests d'espace insuffisant** | Stick 1 GB refusé | Taille min 8 GiB vérifiée dans le code |
| **Preflight gate exhaustive** | `tarkin_pf_tools` incluant futility, rootdev, etc. | Vérification des commandes au démarrage |
| **Structure des tests** | Chaque suite enregistrée dans `run-all.sh`, bits exécutables cohérents | Non applicable (pas de suite de tests) |
| **RAPORTs d'audit** | PHASE 29.5 audit simulation, PHASE 29.6 sécurité finale | Aucun |

---

## 5. Améliorations recommandées, classées par priorité

### Priorité 1 — Support graphique Mali-G57

| Élément | Fichier source (NixOS) | Fichier cible (notre projet) | Fonctionnement actuel | Amélioration possible | Compatibilité Alpine | Dépendances | Risques |
|---------|----------------------|----------------------------|---------------------|---------------------|---------------------|-------------|---------|
| Copie libmali depuis ChromeOS | `install/install-nixos.sh` (lignes ~230-260) | `install/install-usb.sh` | Pas de copie libmali ; pas de support GPU | Copier libmali depuis `/lib/modules` ou `/usr/lib` de ChromeOS vers le rootfs | Oui (fichier binaire) | None | Version de glibc incompatible (voir RELR ci-dessous) |
| Patch RELR (LIEF) | `nixos/src/patch-relr.py` | Nouveau script | N/A | Ajouter `GLIBC_ABI_DT_RELR` à libmali pour compatibilité avec le glibc Alpine | Oui | Python + lief | Dépendance Python+lief à ajouter |
| Shim EGL | `nixos/src/egl-mali-shim.c` | Nouveau fichier | N/A | Shim EGL pour Wayland compositors | Oui | None | À comprendre et adapter |
| Sondes GPU | `nixos/src/mali-probe.c` | Nouveau script | N/A | Tester EGL/GLES/DMA-BUF au premier boot | Oui | libEGL, libGLESv2 | Peut échouer si pas de pilote kernel |
| Service mali-setup | `nixos/src/mali-setup.in` | Nouveau service OpenRC | N/A | Préparer libmali au premier boot | Oui | bash, readelf, sha256 | Complexité d'intégration OpenRC |

**Recommandation :** Intégrer le support Mali-G57 en s'inspirant de l'approche NixOS, mais adapter à OpenRC et Alpine. Commencer par la copie de libmali et les sondes, puis le patch RELR si nécessaire.

### Priorité 2 — Audio RT5650 (PipeWire + UCM2)

| Élément | Fichier source (NixOS) | Fichier cible (notre projet) | Fonctionnement actuel | Amélioration possible | Compatibilité Alpine | Dépendances | Risques |
|---------|----------------------|----------------------------|---------------------|---------------------|---------------------|-------------|---------|
| UCM2 RT5650 | `nixos/files/ucm2/.../HiFi.conf` | Nouveau fichier | Audio non supporté (d'après `descrip`) | Ajouter les séquences UCM2 pour Speaker/Headphone/Mic | Oui | alsa-ucm-conf | Dépend du pilote kernel ALSA mt8189 |
| Script audio-profile | `nixos/files/audio-profile` | Nouveau script | N/A | Gestion des routes, volumes, jack | Oui | PipeWire, alsa-utils, alsaucm | Dépend de PipeWire sur Alpine |
| Détection jack | `nixos/files/audio-jack` | Nouveau script | N/A | Détection du headset jack | Oui | python3 | Dépend de l'input device jack |

**Recommandation :** L'audio est marqué "❌ Non supporté" dans `descrip`. L'adaptation des configs UCM2 et du script audio-profile de NixOS apporterait une valeur immédiate.

### Priorité 3 — Wi-Fi MT7925

| Élément | Fichier source (NixOS) | Fichier cible (notre projet) | Fonctionnement actuel | Amélioration possible | Compatibilité Alpine | Dépendances | Risques |
|---------|----------------------|----------------------------|---------------------|---------------------|---------------------|-------------|---------|
| Firmware MT7925 | `install/install-nixos.sh` (lignes ~300-320) | `install/install-usb.sh` ou rootfs | Wi-Fi "À identifier" | Télécharger les blobs firmware depuis kernel.org si absents | Oui | curl, connexion réseau | Dépend de la connectivité pendant l'install |

**Recommandation :** Intégrer le téléchargement des blobs MT7925 dans le processus d'installation ou les inclure dans le rootfs.

### Priorité 4 — Touchpad Elan

| Élément | Fichier source (NixOS) | Fichier cible (notre projet) | Fonctionnement actuel | Amélioration possible | Compatibilité Alpine | Dépendances | Risques |
|---------|----------------------|----------------------------|---------------------|---------------------|---------------------|-------------|---------|
| hid-multitouch | `nixos/cm1406.nix` (`boot.kernelModules`) | Configuration noyau | Clavier et trackpad déjà fonctionnels (d'après `descrip`) | S'assurer que hid-multitouch est chargé | Oui | Noyau ChromeOS | Déjà fonctionnel, faible valeur ajoutée |
| Script touchpad-bind | `nixos/files/touchpad-bind` | Nouveau script | N/A | Lier le touchpad à hid-multitouch | Oui | libinput | À tester |

**Recommandation :** Le trackpad est déjà fonctionnel selon `descrip`. L'ajout du script touchpad-bind est une amélioration mineure.

### Priorité 5 — Vérification des modules noyau (set-cmdline.sh)

| Élément | Fichier source (NixOS) | Fichier cible (notre projet) | Fonctionnement actuel | Amélioration possible | Compatibilité Alpine | Dépendances | Risques |
|---------|----------------------|----------------------------|---------------------|---------------------|---------------------|-------------|---------|
| Vérification modules | `scripts/set-cmdline.sh` | Nouveau script ou intégration dans installer | Pas de vérification des modules après écriture du noyau | Vérifier que `/lib/modules/$(uname -r)` existe sur le stick avant d'écrire le noyau | Oui | Aucun | Aucun |

**Recommandation :** Ajouter une vérification que les modules du noyau ChromeOS correspondent à ceux sur le stick USB, comme dans `set-cmdline.sh` de NixOS. Cela évite de démarrer sans Wi-Fi ni son.

### Priorité 6 — Gestion du clavier VT2

| Élément | Fichier source (NixOS) | Fichier cible (notre projet) | Fonctionnement actuel | Amélioration possible | Compatibilité Alpine | Dépendances | Risques |
|---------|----------------------|----------------------------|---------------------|---------------------|---------------------|-------------|---------|
| Restriction caractères mot de passe | `install/install-nixos.sh` (`read_password`) | `install/install-usb.sh` | Pas de restriction documentée | Interdire les caractères non typables en QWERTY sur VT2 | Oui | Aucun | Aucun |

**Recommandation :** Ajouter la restriction de caractères pour les mots de passe définis depuis VT2 (QWERTY), comme documenté dans le README NixOS.

---

## 6. Problèmes détectés dans le projet NixOS

| Problème | Gravité | Contexte |
|----------|---------|----------|
| **Nix requis pour construire le rootfs** | Bloquant pour l'adoption | `scripts/build-nixos-rootfs.sh` nécessite Nix + flakes sur aarch64. ChromeOS ne fournit pas Nix par défaut. |
| **Pas de consoles virtuelles** | Limitant | `Ctrl+Alt+F2` non disponible ; pas de moyen basculer vers un TTY depuis l'interface graphique. |
| **libmali et glibc** | Risque technique | libmali de ChromeOS compilé avec un glibc plus ancien ; nécessite le patch RELR via LIEF (Python + lief requis). |
| **Plasma sur Mali expérimental** | Risque | KWin/Plasma sur le GPU Mali via EGL shim est marqué comme non entièrement testé. |
| **gpuapp non testé** | Risque | `gpuapp` (Zink sur Vulkan via libmali) n'a pas été testé. |
| **Widevine non porté** | Limitant | Pas de support DRM/Widevine pour le streaming vidéo protégé. |
| **Smooth mode non porté** | Limitant | Le mode "smooth" (performance governor, GPU 526 MHz) n'est pas implémenté. |
| **Vitrum Plus non porté** | Limitant | Composant graphique supplémentaire non implémenté. |

---

## 7. Liens vers les fichiers et commits sources

### Projet NixOS (référence)
- Dépôt : https://github.com/codebutnotnerd/boot-nixos-on-cm1406
- Installateur : `install/install-nixos.sh` (457 lignes)
- lib-chromeos : `scripts/lib-chromeos.sh` (213 lignes)
- Construction rootfs : `scripts/build-nixos-rootfs.sh` (53 lignes)
- set-cmdline : `scripts/set-cmdline.sh` (97 lignes)
- Configuration Mali : `nixos/mali.nix` (162 lignes), `nixos/mali-pkgs.nix` (81 lignes)
- Setup Mali : `nixos/src/mali-setup.in` (145 lignes)
- EGL shim : `nixos/src/egl-mali-shim.c` (107 lignes)
- Probe Mali : `nixos/src/mali-probe.c` (76 lignes)
- Patch RELR : `nixos/src/patch-relr.py` (43 lignes)
- Audio : `nixos/files/audio-profile` (258 lignes), `nixos/files/ucm2/conf.d/mt8189_rt5650/HiFi.conf` (177 lignes)
- UCM device : `nixos/files/ucm2/mt8189_rt5650/mt8189_rt5650.conf` (7 lignes)
- Configuration CM1406 : `nixos/cm1406.nix` (61 lignes)
- Configuration Tarkin : `nixos/tarkin.nix` (309 lignes)
- Plasma : `nixos/plasma.nix` (146 lignes)
- README : `README.md` (66 lignes)

### Autre référence (Arch Linux)
- Dépôt : https://github.com/codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh
- Déjà cloné à `/tmp/arch-ref`
- Aucun contrôle GUID pour la détection du noyau en cours d'exécution ; uniquement vérification `-b` (block device) après dérivation `root_num - 1` (confirmé dans l'analyse PHASE 29.2)

### Notre projet (main, SHA e599e23)
- Installateur : `install/install-usb.sh` (1830 lignes, lu lors des PHASES 29.2–29.6)
- lib-preflight : `scripts/lib-preflight.sh` (249 lignes)
- lib-kernel-recovery : `scripts/lib-kernel-recovery.sh`
- lib-choose-usb : `scripts/lib-choose-usb.sh` (`resolve_dev()` ligne 136, `confirm_target()` ligne 175)
- lib-target : `scripts/lib-target.sh` (`tarkin_is_whole_disk()` ligne 77)
- Simulateur : `tests/simulate-phase29-4-usb.sh` (30 scénarios)
- Runner simulateur : `tests/run-phase29-simulation.sh`
- Audit simulation : `docs/PHASE-29.5-SIMULATION-AUDIT.md`
- Audit sécurité : `docs/PHASE-29.6-FINAL-SECURITY.md`

---

## 8. Recommandation finale

### Améliorations à intégrer dans les prochaines phases

**Phase immédiate (haute valeur, faible risque) :**

1. **Vérification des modules noyau** — Ajouter dans `install/install-usb.sh` (ou un nouveau `scripts/set-cmdline.sh`) une vérification que `/lib/modules/$(uname -r)` existe sur le stick USB avant d'écrire le noyau signé. Inspiré de `scripts/set-cmdline.sh` du projet NixOS.

2. **Restriction caractères mot de passe VT2** — Ajouter dans `install/install-usb.sh` la restriction à l'ensemble de caractères typables en QWERTY (`b c d e f g h i j k l n o p r s t u v x`) pour les mots de passe définis depuis le VT2 de ChromeOS.

3. **Firmware MT7925** — Inclure les blobs firmware MediaTek MT7925 dans le rootfs ou ajouter un mécanisme de téléchargement depuis kernel.org lors de l'installation.

**Phase moyenne (valeur élevée, risque moyen) :**

4. **Support audio RT5650** — Adapter `nixos/files/audio-profile`, `nixos/files/audio-jack` et les configs UCM2 (`nixos/files/ucm2/.../HiFi.conf`) pour postmarketOS avec PipeWire + ALSA. Cela adresserait directement la lacune "Audio ❌ Non supporté" documentée dans `descrip`.

5. **Support Mali-G57** — Adapter la chaîne libmali (copie depuis ChromeOS, patch RELR via LIEF, shim EGL, sondes GPU) en tant que service OpenRC. Commencer par la copie et les sondes, puis le patch RELR si le glibc Alpine est incompatible.

**Phase ultérieure (valeur modérée, risque élevé) :**

6. **Serveur de vérification boot** — Ajouter un service équivalent à `tarkin-bootcheck` qui vérifie au démarrage que la partition kernel est toujours valide (drapeaux cgpt, modules présents).

### Ce qui ne doit PAS être importé

- **Nix lui-même** : notre projet utilise Alpine/APK, pas Nix.
- **systemd** : notre projet utilise OpenRC.
- **Plasma/KDE** : notre projet cible une installation console (d'après `descrip`).
- **gpuapp / Zink / Vulkan** : trop expérimental, non testé dans le projet NixOS.

### Conclusion

Le projet NixOS de référence confirme que notre architecture de démarrage (récupération du noyau ChromeOS via `rootdev`, dérivation `root_num - 1`, signature `futility --flags 0`, partitionnement GPT USB, protection eMMC) est **alignée sur l'approche de référence**. Les principales lacunes de notre projet par rapport à NixOS concernent le **support graphique Mali-G57** et l'**audio RT5650**, qui sont des domaines d'amélioration identifiés pour les prochaines phases. Notre projet possède en revanche des avantages significatifs en matière de **tests automatisés** (simulateur USB, 30 scénarios, 152 tests de régression, ShellCheck en CI) qui n'existent pas dans le projet NixOS.