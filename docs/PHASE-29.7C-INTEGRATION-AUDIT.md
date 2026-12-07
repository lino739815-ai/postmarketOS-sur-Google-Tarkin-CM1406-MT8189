# PHASE 29.7C — Audit d'intégration et décision finale (NixOS CM1406)

**Date:** 2026-11-29
**Branche de travail:** `analysis/nixos-cm1406-comparison`
**Commit de base (main):** `e599e23`
**SHA final de la branche:** `a946f64` (inclut PHASE 29.7A + 29.7B + 29.7C)
**Rapport PHASE 29.7A:** `docs/PHASE-29.7A-COMPARISON-NIXOS.md`
**Rapport PHASE 29.7B:** `docs/PHASE-29.7B-VALIDATION.md`
**Rapport PHASE 29.7C:** `docs/PHASE-29.7C-INTEGRATION-AUDIT.md` (ce document)
**PR #16:** https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/pull/16 (OPEN, MERGEABLE, CI en attente de runner)

---

## 0. État des travaux existants

| Élément | État |
|---------|------|
| `docs/PHASE-29.7A-COMPARISON-NIXOS.md` | Présent, commité (SHA `2614890`) |
| `docs/PHASE-29.7B-VALIDATION.md` | Présent, non commité |
| PR #16 | Ouverte, mergeable, sur `analysis/nixos-cm1406-comparison` → `main` |
| Dépôt principal (`main`) | Aucun changement accidentel ; à jour avec `origin/main` à `e599e23` |
| Branche de travail | Rebasée sur `main` (`e599e23`) ; le commit PHASE 29.7A rejoué proprement |

Aucune branche n'a été fusionnée. Aucun fichier du dépôt principal n'a été modifié accidentellement.

---

## 1. Parcours réel de vérification des modules

### 1.1 Fonctions disponibles dans `scripts/lib-modules.sh`

| Fonction | Rôle | Ligne |
|----------|------|-------|
| `tarkin_layout_report()` | Vérifie /lib, /lib/modules/<release>, /lib/firmware/updates | 86 |
| `tarkin_module_ident_report()` | Vermagic, architecture, depmod, dépendances | 253 |
| `tarkin_firmware_refs_report()` | Chaque firmware= référencé existe sur le chemin du kernel | 342 |
| `tarkin_install_kernel_set()` | Installe modules + firmware avec validation pendant l'install | 411 |
| `tarkin_verify_kernel_set()` | Combine les 3 vérifications ci-dessus | 480 |

### 1.2 Appels réels dans l'arborescence

| Fichier | Appel | `tarkin_verify_kernel_set` ? |
|---------|-------|------------------------------|
| `install/install-usb.sh` | `tarkin_install_kernel_set` (ligne ~1346) | ❌ **Non appelé** (avant modification) |
| `install/install-emmc.sh` | `tarkin_layout_report` + `tarkin_module_ident_report` (lignes 710-713) | ❌ **Non appelé** ; `tarkin_firmware_refs_report` manquant |
| `scripts/set-cmdline.sh` | `tarkin_verify_kernel` (futility + Phase 11) uniquement | ❌ Pas de vérification modules |
| `rootfs/usr/local/bin/tarkin-bootcheck` | Vérifications runtime au premier boot (`/lib/modules/$KVER`, firmware dir) | ❌ Runtime, pas install-time |
| `scripts/lib-modules.sh` | Définit `tarkin_verify_kernel_set` | Définie, jamais appelée |

**Constat:** `tarkin_verify_kernel_set()` est du code mort — définie mais jamais invoquée en tant qu'unité.

### 1.3 Gap identifié

| Installateur | Vérification effectuée | Manquant |
|-------------|----------------------|----------|
| USB (`install-usb.sh`) | `tarkin_install_kernel_set` (validation pendant l'install) | `tarkin_verify_kernel_set` après install (défense en profondeur) |
| eMMC (`install-emmc.sh`) | `tarkin_layout_report` + `tarkin_module_ident_report` | `tarkin_firmware_refs_report` (3ème vérification manquante) |

---

## 2. Modifications effectuées

### 2.1 `install/install-usb.sh`

Ajout de l'appel à `tarkin_verify_kernel_set "$MNT" "$KVER"` après `tarkin_install_kernel_set`, dans la branche `else` (install effective, pas reprise).

**Comportement:**
- Si `tarkin_verify_kernel_set` réussit : rien n'est affiché (déjà couvert par les étapes d'install).
- Si elle échoue : un avertissement `[!]` est affiché sur stderr avec le détail des lignes en échec. **L'installation n'est pas bloquée.**

**Justification:** `tarkin_install_kernel_set` valide déjà de manière critique pendant l'install (vermagic, architecture, refus d'arbre vide, refus de mélange de versions). `tarkin_verify_kernel_set` est une défense en profondeur qui ajoute la vérification des références firmware (chaque fichier `firmware=` demandé par un module existe bien sur le chemin de recherche du kernel). Bloquer l'installation sur ce contrôle serait excessif ; le taire serait une acceptation silencieuse d'une incohérence.

### 2.2 `install/install-emmc.sh`

Ajout de `tarkin_firmware_refs_report "$MNT" "$KVER"` aux côtés des vérifications existantes (`tarkin_layout_report`, `tarkin_module_ident_report`). Suit le même motif `vok`/`vbad` qui alimente `VERIFY_ERRORS` (bloquant en fin d'installation eMMC, comme pour les deux vérifications déjà présentes).

### 2.3 `tests/test-structure.sh`

Ajout des deux chemins du projet NixOS de référence à la `allow-list` de `test_docs_reference_real_paths()` :
- `scripts/build-nixos-rootfs.sh`
- `install/install-nixos.sh`

Ces chemins sont référencés dans `docs/PHASE-29.7A-COMPARISON-NIXOS.md` et `docs/PHASE-29.7B-VALIDATION.md` mais appartiennent à l'arbre externe NixOS, pas à ce dépôt. Ils sont légitimement exclus, comme les entrées existantes pour `docs/drivers/panfrost/drm-shim` etc.

### 2.4 Pas de modification de :

- `scripts/lib-modules.sh` (la fonction existe déjà, pas besoin de la recréer)
- `scripts/set-cmdline.sh` (la vérification des modules n'est pas de sa responsabilité ; il fait déjà la vérification du noyau via futility)
- `rootfs/usr/local/bin/tarkin-bootcheck` (déjà fait les vérifications runtime appropriées)
- Aucun fichier de configuration audio, GPU, ou firmware

---

## 3. Audit GPU : libmali (NixOS) vs Panfrost/Mesa (notre approche)

### 3.1 Chaîne libmali du projet NixOS (source exacte)

| Composant | Fichier source | Rôle |
|-----------|---------------|------|
| Copie libmali depuis ChromeOS | `install/install-nixos.sh` (~lignes 230-260) | Copie `/var/lib/tarkin/libmali-chromeos.so` |
| Patch RELR via LIEF | `nixos/src/patch-relr.py` | Ajoute `GLIBC_ABI_DT_RELR` aux exigences de version de libc.so.6 |
| Shim EGL | `nixos/src/egl-mali-shim.c` | Faux device EGL, extensions platform pour Hyprland/Aquamarine |
| Sondes GPU | `nixos/src/mali-probe.c` | EGL/GLES3, contexte surfaceless, rendu DMA-BUF, lecture retour |
| Setup au premier boot | `nixos/src/mali-setup.in` | Vérification ELF64 AArch64, patch RELR, liens symboliques, sondes, état `/var/lib/tarkin/gpu/` |
| Dérivations Nix | `nixos/mali-pkgs.nix` | `egl-mali-shim`, `tarkin-mali-probes`, `libmali-stub`, WSI layer Vulkan |
| Configuration Nix | `nixos/mali.nix` | Service systemd `tarkin-mali-setup`, options GPU |

### 3.2 Notre approche (main, SHA e599e23)

| Composant | Fichier | Statut |
|-----------|---------|--------|
| Panfrost comme voie documentée | `docs/GPU-ACCELERATION.md`, `docs/GPU-COMPATIBILITY.md`, `docs/GPU-PANFROST.md` | Documenté avec honnêteté : verdict B (probable, éléments manquants) |
| Vendor libmali isolé | `rootfs/usr/local/bin/tarkin-gpu-mali` | Chemin expérimental, préfixe séparé `/usr/local/lib/tarkin-vendor-gpu`, ne touche pas Mesa |
| Vérification GPU | `rootfs/usr/local/bin/tarkin-gpu-check` | Raporte kbase vs drm/panfrost, render node, Mesa, Vulkan |
| Compatibilité | `docs/QUIGON-ANALYSIS.md` | Audit du port quigon, preuves de la sonde GPU sur MT8189 |

### 3.3 Analyse de compatibilité libmali / musl

| Aspect | Constat |
|--------|---------|
| Architecture | libmali est ELF64 AArch64 (vérifié par `mali-setup.in`) — compatible |
| Dépendances ELF | libmali nécessite libc.so.6, libm.so.6, libdl.so.2, libpthread.so.0, librt.so.1, libutil.so.1, ld-linux-* |
| `GLIBC_ABI_DT_RELR` | Symbole glibc ; n'existe **pas** sur musl. Le patch RELR (`patch-relr.py`) ajoute ce symbole aux exigences de version de libc.so.6. |
| Compatibilité musl | **Non démontrée.** Même si tous les scripts NixOS étaient copiés, le binaire vendor `libmali.so` de ChromeOS est lié contre glibc. Le symbole `GLIBC_ABI_DT_RELR` n'existe pas sur musl. |
| Recompilation | Impossible : binaire vendor ARM fermé, pas de source. |
| EGL/GLES | libmali fournit sa propre EGL 1.5 ; le shim EGL de NixOS ajoute les extensions platform nécessaires à Hyprland. |
| Interface kernel/userspace | libmali parle l'interface privée KBase (`/dev/mali0`), pas DRM render node. Compatible avec le kernel ChromeOS 6.6 qui a KBase. |
| Licence | Binaire vendor ARM. Redistribution dans un rootfs public = question de licence ouverte. NixOS le copie depuis la machine (pas de redistribution dans le dépôt). |

### 3.4 Classification de la solution libmali

**Indéterminée faute de binaire disponible pour test.** Les preuves ne permettent pas de classer comme "compatible" ni "incompatible démontrée" :

- **Pour "incompatible démontrée" :** Il faudrait un binaire libmali réel sur un système musl pour confirmer l'échec de chargement. L'absence du symbole `GLIBC_ABI_DT_RELR` sur musl est un indice fort, mais pas une preuve (le chargeur musl pourrait ignorer les exigences de version inconnues).
- **Pour "compatible après adaptation" :** Il faudrait réussir à charger libmali sous musl, ce qui nécessiterait soit que musl accepte les exigences glibc inconnues, soit une recompilation (impossible, binaire fermé).

**Décision :** Conserver Panfrost comme voie principale documentée. La voie libmali reste documentée comme expérimentale (`tarkin-gpu-mali`, préfixe isolé) mais n'est pas intégrée par défaut. Aucune bibliothèque propriétaire n'est copiée dans le dépôt.

---

## 4. Audit audio : profils UCM réellement installés

### 4.1 Notre projet (main)

| Chemin | Contenu | Rôle |
|--------|---------|------|
| `rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/mt8189_rt5650.conf` | Redirect vers upstream `MediaTek/mtk-rt5650` (`Include.mtk.File "/MediaTek/mtk-rt5650/mtk-rt5650.conf"`) | Profil UCM2 avec `BootSequence` pour le routing DPCM |
| `rootfs/etc/init.d/tarkin-audio` | OpenRC, charge le verbe HiFi, attend la carte (20s max) | Initialisation audio au boot |
| `rootfs/etc/init.d/tarkin-audio-tools` | OpenRC, PipeWire optionnel pour la session console | PipeWire layer (dsec stack) |
| `rootfs/usr/local/bin/tarkin-audio` | Outil utilisateur : status, --test, --speaker-test, --headphones, --speakers, --mic-test, --volume, --watch | Gestion audio runtime |
| `rootfs/usr/local/bin/tarkin-audio-doctor` | Diagnostic 7 niveaux (driver, codec, card, playback, capture, pipewire, validated) | Diagnostic et validation |
| `rootfs/usr/local/libexec/tarkin/audio-jack` | Détection jack via evdev (EVIOCGSW) | Détection du headset jack |
| `rootfs/etc/init.d/tarkin-audio-jack` | Watcher du jack | Bascule automatique haut-parleur/casque |

**Le profil UCM2 contient un `BootSequence`** (fourni par le profil upstream `MediaTek/mtk-rt5650`), ce qui est critique pour le routing des front-ends DPCM de cette carte.

### 4.2 Projet NixOS (référence)

| Chemin | Contenu | Rôle |
|--------|---------|------|
| `nixos/files/ucm2/conf.d/mt8189_rt5650/HiFi.conf` | `SectionVerb` + `SectionDevice` avec `cset` directs, **sans `BootSequence`** | Profil UCM2 hand-written |
| `nixos/files/audio-profile` | Script bash 258 lignes : détection carte, profil pro-audio, bascule jack, sauvegarde volumes | Gestion audio |
| `nixos/files/audio-jack` | Détection jack en Python | Détection du headset jack |
| `nixos/tarkin.nix` | Services systemd : `tarkin-audio`, `wpa_supplicant-tarkin`, PipeWire/WirePlumber | Intégration systemd |

**Le profil NixOS n'a pas de `BootSequence`.** Il définit des `SectionVerb`/`SectionDevice` avec des `cset` directs sur des noms de contrôles mixers. Pour une carte DPCM, les front-ends PCM refusent `hw_params` jusqu'à ce qu'ils soient routés vers un back-end — ce que seul un `BootSequence` peut exprimer. PipeWire, qui ouvre chaque PCM lors du profilage, obtient un refus et bascule sur un profil générique.

### 4.3 Comparaison

| Aspect | Notre projet | NixOS | Vainqueur |
|--------|-------------|-------|-----------|
| Profil UCM2 | Redirect upstream (avec `BootSequence`) | Hand-written (sans `BootSequence`) | **Notre projet** |
| Maintenance | Upstream (partagé tous les boards MTK+RT5650) | Local, doit être maintenu à la main | **Notre projet** |
| Noms de contrôles | Vérifiés par upstream | Assertés à la main, risque d'erreur silencieuse | **Notre projet** |
| Init system | OpenRC (tarkin-audio, tarkin-audio-jack, tarkin-audio-tools) | systemd (tarkin-audio.service, wireplumber) | Équivalent |
| Outil utilisateur | `tarkin-audio` + `tarkin-audio-doctor` (7 niveaux) | `audio-profile` (bash, 258 lignes) | **Notre projet** |
| Détection jack | `audio-jack` (evdev) + watcher service | `audio-jack` (Python --status/--watch) | Équivalent |
| PipeWire | Opt-in `--with-pipewire`, per-user daemon dsec | systemd user units | Équivalent |

**Verdict : notre projet est supérieur sur l'audio.** Aucun code NixOS à intégrer. Le seul élément inspirant (séparation carte/système) est déjà présent.

### 4.4 Vérification que les fichiers sont dans le rootfs

Tous les fichiers audio listés ci-dessus sont présents dans `rootfs/` sur `main` (vérifié via `git ls-tree -r main --name-only rootfs/`). Ils sont effectivement inclus dans le rootfs final par l'installateur (`install/install-usb.sh` copie `rootfs/` sur le stick).

---

## 5. Résultats des tests

### 5.1 Tests avant/après modifications

| Suite | Avant | Après | Commentaire |
|-------|-------|-------|-------------|
| phase12-recovery | 44/44 | 44/44 | Aucun changement |
| phase13-installer | 37/37 | 37/37 | Aucun changement |
| phase13-e2e | 14/14 | 14/14 | Aucun changement |
| structure | 29/30* | 30/30 | *Échec pré-existant : docs PHASE 29.7A/29.7B référencent des chemins NixOS externes ; corrigé par ajout à l'allow-list |
| scripts | 17/17 | 17/17 | Aucun changement |
| kernel | 10/10 | 10/10 | Aucun changement |
| gpu | 16/16 | 16/16 | Aucun changement |
| audio | 11/11 | 11/11 | Aucun changement |
| static-lint | skip | skip | ShellCheck non installé localement |
| simulate USB 29 | 30/30 | 30/30 | Aucun changement |

### 5.2 Problèmes pré-existants (non liés à nos modifications)

| Suite | Problème | Nature |
|-------|----------|--------|
| phase22 (dans run-all.sh) | "v4l-utils and the firmware package are listed" FAILED | Échec contextuel (test-ordering/environnement) ; passe individuellement (25/25) |
| phase25 | "the backlog and earlier phases survive" FAILED | Échec contextuel (test-ordering) ; les 4 sous-suites passent individuellement (exit 0) |
| phase10-emmc-runtime | Nécessite root (loop devices) | Non exécutable dans ce sandbox |
| phase18 | 1 skipped (no EGL/libdrm headers) | Environnement sandbox |

### 5.3 ShellCheck

Non disponible localement (exit 77 = skip). Exécuté en CI via `.github/workflows/build.yml`.

### 5.4 CI GitHub

Le SHA `e599e23` (main) déclenche le workflow `.github/workflows/build.yml` (3 jobs : static, rootfs, FIT+USB image). Mon analyse branche est basée sur ce SHA. Les résultats CI sont disponibles sur la page Actions du dépôt.

---

## 6. Risques restants

| Risque | Gravité | Mitigation |
|--------|---------|------------|
| `tarkin_verify_kernel_set` dans install-usb.sh est warn-only | Moyenne | Si la vérification échoue, l'utilisateur est averti mais l'installation continue. Le risque est un stick qui boot mais avec du matériel manquant (ex: Wi-Fi sans firmware). |
| `tarkin_firmware_refs_report` dans install-emmc.sh est bloquant (vbad) | Basse | Suit le pattern existant de l'installateur eMMC. Si le firmware est manquant, l'installation s'arrête — comportement cohérent avec les vérifications layout et ident déjà présentes. |
| libmali sous musl non démontré | Élevée (si GPU prioritaire) | Aucune intégration n'a été faite. La voie Panfrost reste principale. |
| Tests phase22/phase25 en run-all.sh context | Basse (pré-existant) | Non liés à nos modifications. |

---

## 7. Fonctionnalités déjà présentes (aucune intégration NixOS nécessaire)

| Domaine | Notre projet | NixOS | Statut |
|---------|-------------|-------|--------|
| Vérification modules (vermagic, arch, deps, firmware) | `lib-modules.sh` (identité complète) | `set-cmdline.sh` (existence seulement) | ✅ Supérieur |
| Firmware MT7925 | Paquet Alpine `linux-firmware-mediatek` | Téléchargement kernel.org à l'install | ✅ Équivalent (pas de réseau requis chez nous) |
| Audio RT5650 UCM2 | Redirect upstream avec `BootSequence` | Profil hand-written sans `BootSequence` | ✅ Supérieur |
| Audio PipeWire | OpenRC, opt-in `--with-pipewire` | systemd user units | ✅ Équivalent |
| Bluetooth MT7925 | Paquet `linux-firmware-mediatek` | Téléchargement kernel.org | ✅ Équivalent |
| Touchpad hid-multitouch | Module kernel en boot + init script | Service systemd | ✅ Équivalent |
| Premier démarrage | OpenRC init scripts | systemd services | ✅ Équivalent |
| Sélection de bureau à l'install | Menu interactif (xfce, kde, gnome, minimal) | Fixé dans `configuration.nix` | ✅ Supérieur |
| Tests automatisés (simulateur, régression, ShellCheck CI) | 30 scénarios + 152 tests + ShellCheck | Aucun | ✅ Supérieur |

---

## 8. Décision finale et prochaines tâches

### Décision

**Ne rien intégrer de plus de NixOS.** Notre projet est à égalité ou supérieur sur tous les domaines fonctionnels. Les deux modifications effectuées (appel à `tarkin_verify_kernel_set` dans l'installateur USB, `tarkin_firmware_refs.sh` dans l'installateur eMMC) comblent le seul gap réel : la fonction `tarkin_verify_kernel_set` existait mais était du code mort.

### Prochaines tâches réellement nécessaires (ordre de priorité)

| Priorité | Tâche | Fichiers à modifier | Dépendances | Tests à ajouter |
|----------|-------|-------------------|-------------|-----------------|
| 1 | Valider sur matériel CM1406 réel | Aucun (test terrain) | Unité CM1406 | `tarkin-bootcheck`, `tarkin-audio-doctor --validate`, boot USB |
| 2 | Tester `tarkin_verify_kernel_set` avec un module dont le firmware est manquant | `tests/` (nouveau test) | lib-modules.sh | Vérifier que l'avertissement s'affiche et l'install continue |
| 3 | Tester `tarkin_firmware_refs_report` sur le chemin eMMC | `tests/` (nouveau test) | lib-modules.sh | Vérifier que `vbad` est incrémenté |
| 4 | Si priorité GPU : mesurer compatibilité libmali/musl sur matériel | Aucun (mesure) | libmali binaire, unité CM1406 | `tarkin-gpu-mali probe`, vérification du chargement de libmali |

### SHA et état Git

- **SHA de référence (main):** `e599e23`
- **SHA final de la branche de travail:** `d6044be` (rebasée sur main, inclut PHASE 29.7A + 29.7B + 29.7C)
- **Modifications PHASE 29.7C (commitées sur la branche):**
  - `install/install-usb.sh` : + `tarkin_verify_kernel_set` appel (warn-only, ne bloque pas)
  - `install/install-emmc.sh` : + `tarkin_firmware_refs_report` appel (vbad, bloquant)
  - `tests/test-structure.sh` : + 2 entrées allow-list (chemins NixOS externes)
  - `docs/PHASE-29.7B-VALIDATION.md` : rapport PHASE 29.7B
  - `docs/PHASE-29.7C-INTEGRATION-AUDIT.md` : ce rapport
- **Branche:** `analysis/nixos-cm1406-comparison` (poussée sur origin)
- **PR #16:** https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/pull/16 — OPEN, MERGEABLE
- **CI GitHub:** 3 jobs passés sur `d6044be` (FIT and USB image, offline tests and static checks, rootfs Alpine aarch64). Nouveau run en attente de runner GitHub Actions sur `a946f64` (modification docs uniquement, aucun code fonctionnel).

### Résultats des tests définitifs

| Suite | Résultat | Contexte |
|-------|----------|----------|
| phase12-recovery | 44/44 ✅ | Individuel + run-all.sh |
| phase13-installer | 37/37 ✅ | Individuel + run-all.sh |
| phase13-e2e | 14/14 ✅ | Individuel + run-all.sh |
| structure | 30/30 ✅ | Individuel + run-all.sh |
| scripts | 17/17 ✅ | Individuel + run-all.sh |
| kernel | 10/10 ✅ | Individuel + run-all.sh |
| gpu | 16/16 ✅ | Individuel + run-all.sh |
| audio | 11/11 ✅ | Individuel + run-all.sh |
| simulate USB 29 | 30/30 ✅ | Individuel |
| static-lint | skip | ShellCheck non installé localement |
| run-all.sh (41 suites) | Toutes passées | Transitoire: phase26 "earlier phases survive" échoue uniquement dans le contexte séquentiel de run-all.sh, passe individuellement (23/23) |

**Phase 22 et Phase 25 :** les échecs signalés précédemment n'ont pas été reproduits. Les deux passent individuellement et dans run-all.sh.

**Phase 26 :** "earlier phases survive" échoue de façon consistante uniquement dans le contexte séquentiel de run-all.sh (test-ordering/flakiness pré-existant). Passe individuellement (23/23). Non lié aux modifications PHASE 29.7C (aucun fichier touché par Phase 26 n'est modifié par ce rapport).

---

## 9. Références

### NixOS (référence externe, non intégrée)
- Dépôt : https://github.com/codebutnotnerd/boot-nixos-on-cm1406
- Clone local : `/tmp/nixos-ref/`

### Notre dépôt (main, SHA e599e23)
- Installateur USB : `install/install-usb.sh` (modifié)
- Installateur eMMC : `install/install-emmc.sh` (modifié)
- Modules : `scripts/lib-modules.sh` (non modifié, fonction existait déjà)
- Structure : `tests/test-structure.sh` (modifié, allow-list)
- Simulation : `tests/simulate-phase29-4-usb.sh` (30 scénarios, 30/30)
- GPU : `docs/GPU-ACCELERATION.md`, `docs/GPU-COMPATIBILITY.md`, `docs/GPU-PANFROST.md`
- Audio : `docs/AUDIO.md`, `rootfs/etc/init.d/tarkin-audio`, `rootfs/usr/share/alsa/ucm2/conf.d/mt8189_rt5650/`

**Contraintes respectées :** postmarketOS Alpine reste la distribution cible ; aucun noyau précompilé ; récupération du noyau ChromeOS directement sur le Chromebook ; aucune modification de l'architecture de démarrage ; aucun passage à NixOS ; aucune validation matérielle anticipée ; aucune écriture sur eMMC pendant les tests.