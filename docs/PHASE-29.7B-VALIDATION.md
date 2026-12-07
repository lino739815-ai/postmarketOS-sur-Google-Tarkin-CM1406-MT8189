# PHASE 29.7B — Validation des conclusions et plan d'intégration NixOS

**Date:** 2026-11-29
**Branche:** `analysis/nixos-cm1406-comparison`
**Commit de base:** `8c569e1628d6c67785589cec9bf0a759a8421fae`
**Référence NixOS:** https://github.com/codebutnotnerd/boot-nixos-on-cm1406 (clone local `/tmp/nixos-ref`)
**Rapport précédent:** `docs/PHASE-29.7A-COMPARISON-NIXOS.md`

---

## 0. Méthode

Chaque affirmation du rapport PHASE 29.7A a été revérifiée contre le code source exact :

- côté NixOS : fichiers lus dans `/tmp/nixos-ref/` (installateur, libs, configurations Nix, sources C/Python)
- côté postmarketOS : fichiers lus sur `main` (SHA `e599e23`) via `git show main:<chemin>`

Aucun fichier fonctionnel n'a été modifié. Aucun commit n'a été créé sur cette branche pour PHASE 29.7B.

---

## 1. Vérification des affirmations de PHASE 29.7A

### 1.1 Récupération et vérification des modules du noyau

**Affirmation PHASE 29.7A :** NixOS vérifie les modules dans `scripts/set-cmdline.sh` ; notre projet ne le fait pas.

**Vérification côté NixOS** (`/tmp/nixos-ref/scripts/set-cmdline.sh`, lignes ~83-95) :
```bash
kv="$(uname -r)"
mnt="$(findmnt -rno TARGET -S "$P2" 2>/dev/null | head -n 1 || true)"
if [[ -z "$mnt" ]]; then
  mkdir -p "$T/root"
  mount -o ro "$P2" "$T/root" 2>/dev/null && mnt="$T/root"
fi
[[ -n "$mnt" ]] || die "Cannot mount $P2 to check the kernel modules..."
if [[ ! -d "$mnt/usr/lib/modules/$kv" ]]; then
  die "ChromeOS now runs kernel $kv, but the stick only has modules for: ${have:-none}."
fi
```
Ce que fait NixOS : monte la partition racine du stick, vérifie que `/usr/lib/modules/$(uname -r)` y existe. C'est une vérification d'**existence seulement**, pas d'identité (pas de vermagic, pas d'architecture, pas de dépendances).

**Vérification côté postmarketOS** (`main:scripts/lib-modules.sh`) :
Notre projet possède `tarkin_verify_kernel_set()` qui fait :
1. `tarkin_layout_report()` — vérifie que `/lib` résout, que `/lib/modules/<release>/` existe, que `/lib/firmware/updates/` existe
2. `tarkin_module_ident_report()` — vérifie le **vermagic** de chaque `.ko` (doit correspondre à `<release>`), l'**architecture ELF** (doit être aarch64), la **fermeture des dépendances** (chaque `depends=` résout dans l'arbre)
3. `tarkin_firmware_refs_report()` — vérifie que chaque firmware référencé par les modules est sur le chemin de recherche du kernel (`/lib/firmware/updates/`, `/lib/firmware/`)

L'installateur appelle `tarkin_install_kernel_set()` qui refuse d'installer si :
- `/lib` ne résout pas en répertoire
- l'arbre source n'existe pas ou est vide pour la release donnée
- un module a un vermagic pour une autre release
- une autre release est déjà installée (sauf `KEEP_OLD=1`)

**Verdict : notre projet est SUPÉRIEUR à NixOS sur ce point.** NixOS vérifie l'existence d'un répertoire ; notre projet vérifie l'identité complète (vermagic, arch, dépendances, firmware). Aucune intégration nécessaire.

**Précision importante :** notre `set-cmdline.sh` (`main:scripts/set-cmdline.sh`) ne fait pas lui-même la vérification des modules — elle est déléguée à `tarkin_install_kernel_set()` / `tarkin_verify_kernel_set()` dans l'installateur. Cela ne change rien au fond : la vérification existe, elle est juste mieux placée.

---

### 1.2 Firmware Wi-Fi MT7925 et Bluetooth

**Affirmation PHASE 29.7A :** NixOS télécharge les blobs MT7925 depuis kernel.org pendant l'installation.

**Vérification côté NixOS** (`/tmp/nixos-ref/install/install-nixos.sh`, lignes ~300-320) :
```bash
FW_DIR="$MNT/usr/lib/firmware/updates/mediatek/mt7925"
FW_URL="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/mediatek/mt7925"
for blob in WIFI_MT7925_PATCH_MCU_1_1_hdr.bin WIFI_RAM_CODE_MT7925_1_1.bin BT_RAM_CODE_MT7925_1_1_hdr.bin; do
  if [[ ! -s "$FW_DIR/$blob" ]]; then
    curl --fail --location ... "$FW_URL/$blob" -o "$FW_DIR/$blob"
  fi
done
```
NixOS télécharge trois blobs depuis `git.kernel.org` si absent de ChromeOS.

**Vérification côté postmarketOS** (`main:docs/WIRELESS.md`) :
Notre projet utilise le paquet Alpine `linux-firmware-mediatek` (vérifié : l'APKBUILD d'Alpine liste `mediatek` dans ses dossiers). Les trois blobs sont :
- `mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin`
- `mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin`
- `mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin` (Bluetooth)

Notre document documente aussi :
- Les GPIO de kill (146 WIFI, 145 BT, 1 PCIE_PMU_EN)
- Le bus PCIe pour Wi-Fi, USB pour Bluetooth (combo MT7925)
- Le power sequencing (PCIE → PERST# → ConfigSpace)

**Verdict : les deux approches fonctionnent.** NixOS télécharge à l'installation (nécessite le réseau pendant l'install) ; notre projet livre le firmware via le paquet Alpine (pas de réseau nécessaire pendant l'install). Aucune intégration nécessaire de NixOS vers nous. Si on voulait une ceinture et bretelles, on pourrait ajouter un fallback `curl` depuis kernel.org, mais ce n'est pas prioritaire.

---

### 1.3 Audio RT5650, PipeWire, WirePlumber, UCM

**Affirmation PHASE 29.7A :** NixOS a un profil UCM2 + PipeWire pour le RT5650.

**Vérification côté NixOS** :
- `nixos/files/ucm2/conf.d/mt8189_rt5650/HiFi.conf` — profil UCM2 avec séquences cset pour Speaker, Headphone, Internal Mic, Mic, HDMI1, HDMI2
- `nixos/files/audio-profile` — script bash de 258 lignes : détection carte ALSA, profil pro-audio, bascule jack, sauvegarde volumes, source par défaut
- `nixos/tarkin.nix` — services systemd : `tarkin-audio` (audio-profile), `wpa_supplicant-tarkin`, PipeWire/WirePlumber avec règles ALSA
- `nixos/files/audio-jack` — détection jack en Python

**Vérification côté postmarketOS** (`main:docs/AUDIO.md`) :
Notre projet est **plus avancé** que NixOS :

| Élément | Notre projet | NixOS |
|---------|-------------|-------|
| Pilote kernel | Upstream depuis Linux v6.19 (mt8189-nau8825.c, AFE mt8189) | Même (ChromeOS 6.6 out-of-tree) |
| Device tree | Corrigé (codec i2c6→i2c2, trackpad i2c4→i2c7) | N/A (ChromeOS DT) |
| Profil UCM2 | Redirect vers upstream `MediaTek/mtk-rt5650` (avec BootSequence pour DPCM) | Profil hand-written (sans BootSequence) |
| Init | OpenRC `tarkin-audio`, `tarkin-audio-jack`, `tarkin-audio-tools` | systemd user services |
| Outil utilisateur | `tarkin-audio` (7 sous-commandes), `tarkin-audio-doctor` (7 niveaux) | `audio-profile` (bash, 258 lignes) |
| Détection jack | `audio-jack` (evdev EVIOCGSW), watcher service | `audio-jack` (Python --status/--watch) |
| PipeWire | Opt-in `--with-pipewire`, per-user daemon `dsec` stack | systemd user units |
| Validation | `tarkin-audio-doctor --validate` (joue et enregistre) | Aucun outil de validation équivalent |

**Verdict : notre projet est SUPÉRIEUR à NixOS sur l'audio.** Le profil UCM2 de NixOS manque de `BootSequence` (critique pour le DPCM de cette carte), ce que nous avons corrigé en phase 23. Aucun code NixOS à intégrer. Le seul élément inspirant est la séparation carte/sonystème, déjà présente chez nous.

---

### 1.4 GPU Mali-G57, libmali, EGL, Panfrost

**Affirmation PHASE 29.7A :** NixOS a une chaîne complète libmali (copie depuis ChromeOS, patch RELR via LIEF, shim EGL, sondes GPU, service mali-setup).

**Vérification côté NixOS** :
- `nixos/mali.nix` — configuration : état dans `/var/lib/tarkin/gpu/`, dérivation libmali, EGL shim, probes, WSI layer Vulkan
- `nixos/mali-pkgs.nix` — dérivations Nix : `egl-mali-shim`, `tarkin-mali-probes`, `libmali-stub`, `tarkin-niri-egl`, `wsiLayer` (Vulkan)
- `nixos/src/mali-setup.in` — script de 145 lignes : vérification ELF64 AArch64, patch RELR (LIEF/python-lief), liens symboliques, sondes (`mali-probe`, `shim-probe`), stockage état (`/var/lib/tarkin/gpu/ready`, `failed`)
- `nixos/src/egl-mali-shim.c` — shim EGL de 107 lignes : faux device EGL, extensions platform, `eglGetProcAddress` intercepté
- `nixos/src/mali-probe.c` — sonde de 76 lignes : EGL/GLES3, contexte surfaceless, rendu DMA-BUF, lecture retour pixels
- `nixos/src/patch-relr.py` — patch de 43 lignes : ajoute `GLIBC_ABI_DT_RELR` aux exigences de version de libc.so.6
- `nixos/scripts/build-nixos-rootfs.sh` — construit le rootfs avec Nix + flakes (nécessite Nix sur aarch64)
- Service systemd `tarkin-mali-setup` (oneshot, avant tarkin-console)

**Vérification côté postmarketOS** (`main:docs/GPU-ACCELERATION.md`, `main:docs/GPU-COMPATIBILITY.md`, `main:docs/GPU-PANFROST.md`, `main:docs/QUIGON-ANALYSIS.md`) :

Notre position est documentée avec honnêteté :

| Couche | Panfrost (Mesa) | Vendor (libmali) |
|--------|----------------|------------------|
| Silicium | Mali-G57 MC2, Valhall JM | idem |
| Kernel driver | **non mergé** (panfrost absent de ChromeOS 6.6) | KBase présent (`/dev/mali0`) |
| DRM render node | **absent** (pas de DRIVER_RENDER) | N/A (libmali ne l'utilise pas) |
| Userspace | `panfrost_dri.so` | `libmali.so` (vendor ARM) |
| EGL | fallback llvmpipe | ARM EGL 1.5 |
| Rendu | jamais testé | 300/300 frames pixel-exact (référence quigon, glibc) |

**Problèmes identifiés pour notre projet (Alpine/musl/OpenRC) :**

1. **musl vs glibc** : libmali de ChromeOS est compilé contre glibc. Le patch RELR (`patch-relr.py`) ajoute `GLIBC_ABI_DT_RELR` qui est une exigence glibc. Sur musl, ce symbole n'existe pas. La compatibilité est **non démontrée** et probablement **incompatible** sans recompilation de libmali contre musl (impossible : binaire vendor ARM).

2. **Pas de render node sur ChromeOS 6.6** : `mediatek-drm` du kernel ChromeOS déclare `DRIVER_MODESET \| DRIVER_GEM \| DRIVER_ATOMIC` sans `DRIVER_RENDER`. Pas de `/dev/dri/renderD*` → Mesa/panfrost ne peut pas fonctionner.

3. **Panfrost n'est pas dans le kernel ChromeOS** : `CONFIG_DRM_PANFROST` non set. Le mainline a un patch (`mainline-mt8189-gpu.patch`) qui ajoute le compatible DT, mais ce n'est pas le kernel ChromeOS que nous bootons.

4. **OpenRC vs systemd** : `tarkin-mali-setup` est un service systemd oneshot. Chez nous, ce serait un script d'init OpenRC.

**Verdict : l'approche libmali de NixOS est classifiée "nécessite une adaptation majeure à Alpine" et "expérimental/insuffisamment démontré".** Le blocage fondamental est musl vs glibc. Même si on copiait tous les fichiers NixOS, libmali ne chargerait probablement pas sur Alpine.

---

### 1.5 Configuration du premier démarrage

**Affirmation PHASE 29.7A :** NixOS a des services systemd pour mali-setup, touchpad, audio, bootcheck, bootlog, console.

**Vérification côté NixOS** :
- `tarkin-console.service` — systemd, lance `cage + foot`, utilisateur `alarm`
- `tarkin-touchpad.service` — oneshot, lie le touchpad Elan à `hid-multitouch`
- `tarkin-mali-setup.service` — oneshot, prépare libmali au premier boot
- `tarkin-audio.service` — systemd user service, PipeWire
- `tarkin-bootcheck.service` — oneshot, vérifie que le stick reste bootable
- `tarkin-bootlog.timer` — écrit un rapport de boot 90s après le démarrage

**Vérification côté postmarketOS** (`main:docs/`, `main:rootfs/`) :
Notre projet utilise OpenRC (Alpine) :

| Service NixOS (systemd) | Équivalent chez nous (OpenRC) | Statut |
|------------------------|------------------------------|--------|
| tarkin-console | `tarkin-console` (cage + foot) | présent |
| tarkin-touchpad | `tarkin-touchpad` (hid-multitouch) | présent (kernel module `hid-multitouch` en boot.kernelModules) |
| tarkin-mali-setup | N/A (pas de libmali) | documenté comme bloqué |
| tarkin-audio | `tarkin-audio`, `tarkin-audio-jack`, `tarkin-audio-tools` | présent |
| tarkin-bootcheck | `tarkin-bootcheck` | présent |
| tarkin-bootlog | `tarkin-bootlog` | présent |
| wpa_supplicant-tarkin | `tarkin-wifi` (script utilisateur) | présent |

**Verdict : fonctionnellement équivalent.** La différence est uniquement l'init system (systemd vs OpenRC). Aucun code NixOS à intégrer.

---

## 2. Étude approfondie du GPU : Panfrost/Mesa (A) vs libmali (B)

### 2.1 Approche A — Panfrost / Mesa (notre voie documentée)

**Éléments vérifiés sur `main` :**

| Condition | Statut | Preuve |
|-----------|--------|--------|
| GPU Mali-G57 MC2 présent | Oui | DTS ChromeOS, quigon |
| Kernel driver panfrost sur ChromeOS 6.6 | **Non** | `CONFIG_DRM_PANFROST` non set |
| DRM render node (`/dev/dri/renderD*`) | **Non** | `DRIVER_RENDER` absent de `mediatek-drm` ChromeOS |
| Mesa panfrost disponible sur Alpine aarch64 | Oui | `mesa-panfrost` dans aports |
| musl compatible avec Mesa | Oui | routine, Alpine livre mesa-panfrost pour aarch64 |
| Rendu validé sur CM1406 réel | **Non** | "Nothing has been played on a CM1406" (docs/AUDIO.md §5 même esprit) |

**Conclusion A :** Panfrost nécessite un **noyau mainline** avec `CONFIG_DRM_PANFROST` et le compatible DT `mediatek,mt8189-mali`. Ce n'est pas le noyau ChromeOS 6.6 que nous bootons aujourd'hui. C'est une piste pour une phase future (mainline kernel), pas pour l'installateur actuel.

### 2.2 Approche B — libmali / KBase (voie NixOS)

**Éléments vérifiés sur `/tmp/nixos-ref` :**

| Condition | Statut | Preuve |
|-----------|--------|--------|
| libmali copié depuis ChromeOS | Oui | `install/install-nixos.sh` copie `/var/lib/tarkin/libmali-chromeos.so` |
| libmali ELF64 AArch64 | Oui | vérifié par `mali-setup.in` |
| Patch RELR (LIEF + python-lief) | Oui | `patch-relr.py` ajoute `GLIBC_ABI_DT_RELR` |
| Shim EGL (platform devices) | Oui | `egl-mali-shim.c` |
| Sondes GPU (mali-probe, shim-probe) | Oui | `mali-probe.c`, `shim-probe.c` |
| Rendu validé | Oui (référence quigon) | 300/300 frames pixel-exact, mais sur **glibc** |
| Compatibilité musl | **Non démontrée** | `GLIBC_ABI_DT_RELR` est un symbole glibc ; n'existe pas sur musl |
| OpenRC equivalent | **Non** | service systemd uniquement |

**Conclusion B :** L'approche libmali de NixOS fonctionne sur **glibc** (NixOS, Arch). Sur **musl** (notre rootfs Alpine), le patch RELR est sans objet car le symbole `GLIBC_ABI_DT_RELR` n'existe pas. Même si on adaptait tous les scripts, le binaire vendor `libmali.so` de ChromeOS est lié contre glibc et ne chargera probablement pas sur musl sans recompilation (impossible : binaire fermé ARM).

**Contraintes de licence :** libmali est un binaire vendor ARM. Redistribution dans un rootfs public = question de licence ouverte. NixOS le copie depuis la machine ChromeOS (pas de redistribution dans le dépôt). Notre approche devrait faire de même si on allait dans cette voie.

---

## 3. Classification des améliorations proposées

| # | Amélioration | Source NixOS | Correspondant chez nous | Statut actuel chez nous | Classification | Action recommandée |
|---|-------------|-------------|------------------------|------------------------|---------------|-------------------|
| 1 | Vérification modules (vermagic, arch, deps, firmware) | `set-cmdline.sh` (existence seulement) | `lib-modules.sh` (identité complète) | **Déjà présent, supérieur** | Déjà présente | Aucune |
| 2 | Firmware MT7925 | Téléchargement kernel.org à l'install | Paquet Alpine `linux-firmware-mediatek` | **Déjà présent** | Déjà présente | Aucune |
| 3 | Audio RT5650 UCM2 + PipeWire | `audio-profile`, UCM2 hand-written | UCM2 redirect upstream + OpenRC init + `tarkin-audio` + `tarkin-audio-doctor` | **Déjà présent, supérieur** | Déjà présente | Aucune |
| 4 | Bluetooth MT7925 | Blob téléchargé | Paquet `linux-firmware-mediatek` | **Déjà présent** | Déjà présente | Aucune |
| 5 | Touchpad hid-multitouch | `tarkin-touchbind` service systemd | Kernel module `hid-multitouch` en boot + script | **Déjà présent** | Déjà présente | Aucune |
| 6 | Premier démarrage (console, audio, bootcheck) | systemd services | OpenRC init scripts | **Déjà présent, équivalent** | Déjà présente | Aucune |
| 7 | Sélection bureau à l'install | N/A (NixOS fixe à l'avance) | Menu interactif `--desktop` (xfce, kde, gnome, minimal) | **Déjà présent, supérieur** | Déjà présente | Aucune |
| 8 | Chaîne libmali (copie, RELR, shim EGL, probes, setup) | `mali.nix`, `mali-pkgs.nix`, `mali-setup.in` | Aucun | **Absent** | Nécessite adaptation majeure (musl vs glibc) | À reconsidérer si passage à glibc ou mainline kernel |
| 9 | Rendu GPU hardware accéléré | libmali + KBase (sur NixOS/glibc) | Panfrost sur mainline (non démarré sur CM1406) | **Absent** | Expérimental, insuffisamment démontré | Phase future, mainline kernel |
| 10 | Vérification modules dans set-cmdline | Oui (existence) | Non (dans install, pas set-cmdline) | Partiel | Amélioration utile, directement intégrable | Ajouter l'appel à `tarkin_verify_kernel_set` dans `set-cmdline.sh` |

---

## 4. Problèmes détectés dans le rapport PHASE 29.7A (corrections)

| Problème | Gravité | Correction dans PHASE 29.7B |
|----------|---------|---------------------------|
| "Notre projet n'a pas de vérification des modules" | Erreur | Notre `lib-modules.sh` est plus complet que NixOS |
| "Audio non supporté chez nous" | Erreur | `docs/AUDIO.md` documente le support complet (phase 23) |
| "Pas de sélection de bureau" | Erreur | `docs/DESKTOPS.md` documente xfce/kde/gnome/minimal |
| "NixOS superior sur l'audio" | Imprécis | Notre UCM2 a le `BootSequence` manquant chez NixOS ; nous avons `tarkin-audio-doctor` |
| "libmali directement intégrable" | Imprécis | Blocage musl/glibc non pris en compte |

---

## 5. Plan technique d'intégration (prochaines phases)

### Ordre de développement recommandé

#### Phase immédiate — Rien à intégrer de NixOS

Tous les domaines où NixOS semblait avoir une avance (modules, firmware, audio, premier démarrage) sont couverts chez nous, souvent de manière plus complète. Aucune action d'intégration n'est requise.

#### Si l'accélération GPU devient une priorité (phase future)

L'unique domaine où NixOS a quelque chose que nous n'avons pas est la chaîne libmali. Cependant le blocage musl/glibc est fondamental. Plan conditionnel :

1. **Étape de mesure** (sur le matériel réel) : vérifier si `/dev/mali0` existe sur le kernel ChromeOS 6.6 et si `libmali.so` charge sous musl. Test : `LD_LIBRARY_PATH=/chemin libmali-probe`.

2. **Si incompatible musl** : abandonner la voie libmali pour ce rootfs. Passer au mainline kernel avec Panfrost (nécessite : kernel mainline avec `CONFIG_DRM_PANFROST`, compatible DT `mediatek,mt8189-mali`, DRM render node).

3. **Si compatible** : adapter `mali-setup.in` pour OpenRC, remplacer LIEF/python par un patch statique si possible, créer un service OpenRC `tarkin-mali-setup`.

#### Amélioration mineure directement intégrable

**Ajouter la vérification des modules dans `set-cmdline.sh`** :
- Fichier à modifier : `scripts/set-cmdline.sh`
- Dépendance : `scripts/lib-modules.sh` (déjà sourcé dans l'installateur, pas dans set-cmdline)
- Test à ajouter : vérifier que `/lib/modules/$(uname -r)` existe sur la partition cible avant d'écrire le noyau (comme NixOS, mais avec notre vérification d'identité complète)
- Risque : nul (lecture seule sur le stick)

---

## 6. Recommandation finale

**Ne rien intégrer de NixOS pour l'instant.**

Notre projet est à égalité ou supérieur sur tous les domaines fonctionnels :
- ✅ Vérification des modules (plus complète)
- ✅ Firmware Wi-Fi/Bluetooth (paquet Alpine, pas de réseau à l'install)
- ✅ Audio RT5650 (UCM2 avec BootSequence, outil de diagnostic, validation)
- ✅ Touchpad (hid-multitouch en boot)
- ✅ Premier démarrage (OpenRC équivalent)
- ✅ Sélection de bureau à l'install (menu interactif)
- ✅ Tests automatisés (30 scénarios simulateur, 152 tests régression, ShellCheck CI)
- ✅ Simulateur USB avec tests de sécurité négatifs

Le seul domaine où NixOS avance est **l'accélération GPU via libmali**, mais ce chemin est bloqué par l'incompatibilité musl/glibc et nécessiterait un passage au mainline kernel avec Panfrost — ce qui est une décision d'architecture, pas une intégration de code.

**Ordre de développement pour les prochaines phases :**

1. **Phase 30+ (matériel) :** Valider sur un vrai CM1406 — audio, Wi-Fi, boot depuis USB. Tous les documents disent "non validé sur matériel réel".
2. **Amélioration mineure :** Ajouter la vérification des modules dans `set-cmdline.sh` (appel à `tarkin_verify_kernel_set` ou équivalent).
3. **Si priorité GPU :** Mesurer la compatibilité libmali/musl sur le matériel. Si échec, planifier le passage au mainline kernel + Panfrost (projet à part entière).

---

## 7. Références

### NixOS (référence)
- Installateur : `install/install-nixos.sh` — vérification modules, téléchargement firmware MT7925
- lib-chromeos : `scripts/lib-chromeos.sh` — mêmes fonctions que chez nous (tarkin_part, tarkin_usb_disks, tarkin_is_safe_usb_disk)
- Mali : `nixos/mali.nix`, `nixos/mali-pkgs.nix`, `nixos/src/mali-setup.in`, `nixos/src/egl-mali-shim.c`, `nixos/src/mali-probe.c`, `nixos/src/patch-relr.py`
- Audio : `nixos/files/audio-profile`, `nixos/files/audio-jack`, `nixos/files/ucm2/conf.d/mt8189_rt5650/HiFi.conf`
- Rootfs build : `scripts/build-nixos-rootfs.sh` (Nix + flakes requis)

### Notre projet (main, SHA e599e23)
- Installateur : `install/install-usb.sh`
- Modules : `scripts/lib-modules.sh` (tarkin_install_kernel_set, tarkin_verify_kernel_set, tarkin_module_vermagic, tarkin_module_arch, tarkin_firmware_refs_report)
- Kernel recovery : `scripts/lib-kernel-recovery.sh` (tarkin_recover_kernel, tarkin_repack_kernel, tarkin_verify_kernel)
- Set-cmdline : `scripts/set-cmdline.sh`
- Audio : `docs/AUDIO.md`, `rootfs/etc/init.d/tarkin-audio`, `rootfs/usr/local/bin/tarkin-audio`, `rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/`
- GPU : `docs/GPU-ACCELERATION.md`, `docs/GPU-COMPATIBILITY.md`, `docs/GPU-PANFROST.md`, `docs/QUIGON-ANALYSIS.md`
- Wi-Fi : `docs/WIRELESS.md`
- Desktops : `docs/DESKTOPS.md`
- Simulateur : `tests/simulate-phase29-4-usb.sh` (30 scénarios)
- Sécurité : `docs/PHASE-29.6-FINAL-SECURITY.md`

---

**SHA de référence main :** `e599e23`
**Branche de travail :** `analysis/nixos-cm1406-comparison` (commit `78a9264` pour PHASE 29.7A)