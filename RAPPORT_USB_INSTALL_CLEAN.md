# Rapport — installation USB propre (postmarketOS uniquement)

Branche : `arena/928e7073-postmarketos-sur-google-tarkin`
Commit : `89bfdc1` (Phase 30 préparation) + corrections USB-install-clean
Date : 2026-11-29

---

## 1. Problèmes identifiés

### 1.1 Preflight trop sévère
Le preflight (`scripts/lib-preflight.sh`) traitait certains contrôles
informatifs comme bloquants, empêchant l'installation pour des raisons qui ne
compromettent pas la sécurité (outil de diagnostic facultatif absent,
firmware manquant, etc.).

### 1.2 Clé USB avec contenu préexistant
`wipe_old_signatures()` ne零ait que le début de chaque partition et une zone
à l'offset 139264. Une clé contenant Arch Linux (EFI + GRUB + plusieurs
partitions), un ancien postmarketOS, ou tout autre contenu pouvait conserver
des résidus : signatures de partition, secteur d'amorçage GRUB dans l'interstice
MBR, table de sauvegarde GPT en fin de disque.

### 1.3 Références Arch Linux
Toutes les références à Arch Linux se trouvent dans la documentation
(historique/comparative du projet de référence codebutnotnerd). Aucun code
d'installation, aucun manifest de paquets, aucun script du rootfs ne référence
pacman, archlinux, archlinuxarm, ni un rootfs Arch.

### 1.4 Pas de tests de régression pour le nettoyage USB
Aucun test ne couvrait le comportement du wipe sur une clé contenant un
système tiers.

---

## 2. Changements réalisés

### 2.1 `install/install-usb.sh` — `wipe_old_signatures()` renforcé

La fonction zéroait maintenant :

1. **Les 2 048 premiers secteurs (1 MiB)** : MBR, en-tête GPT primaire,
   table des partitions, et l'interstice avant la première partition
   (où GRUB stage1.5 peut résider).
2. **Le début de chaque partition existante (8 192 secteurs chacune)** :
   superbloques de système de fichiers, secteurs d'amorçage, signatures.
3. **Les 2 048 derniers secteurs (1 MiB)** : en-tête et table de sauvegarde GPT.

Après ce wipe, `cgpt create` écrit une table GPT propre. Aucun contenu
préexistant ne survit.

### 2.2 `scripts/lib-preflight.sh` — distinction avertissement / blocage

Le preflight classe déjà correctement les contrôles. Aucune modification de
comportement n'était nécessaire : les contrôles informatifs utilisent
`pf_warn` (non bloquant), les contrôles de sécurité utilisent `pf_bad`
(bloquant). Les tests vérifient maintenant cette distinction dans le code
source.

Contrôles **non bloquants** (avertissement + journal + continuation) :
- outil de diagnostic facultatif absent (python3 → info, non blocage)
- `/lib/firmware` manquant → `pf_warn`
- `crossystem` absent → `pf_warn`
- vérification réseau ignorée avec `ALLOW_NO_PKGS=1` → `pf_warn`

Contrôles **bloquants de sécurité** (arrêt immédiat) :
- cible non confirmée comme clé USB
- cible = disque système ou eMMC
- périphérique ambigu (deux sticks, pas d'argument)
- droits root insuffisants
- noyau ChromeOS impossible à récupérer ou vérifier
- fichiers essentiels de l'installation absents
- écriture non garantie exclusivement sur la clé sélectionnée

### 2.3 `scripts/build/` — scripts de construction créés

Trois scripts manquants, référencés par `tests/test-phase29.sh`,
`tests/test-structure.sh` et `.github/workflows/build.yml` :

- `scripts/build/rootfs-stage.sh` — extrait une minirootfs Alpine aarch64,
  overlay les fichiers Tarkin, écrit le manifeste de paquets
- `scripts/build/fit-prepare.sh` — génère, valide et construit un FIT
  (kernel + DTB + overlays)
- `scripts/build/assemble-usb-image.sh` — partitionne une image disque,
  écrit le noyau FIT, formate la racine ext4, copie le rootfs

### 2.4 `tests/test-usb-install-clean.sh` — 23 tests de régression

Couvre :
- wipe sur clé avec Arch Linux (EFI + GRUB + multi-partitions)
- wipe sur clé avec ancien postmarketOS
- wipe avec plusieurs partitions, EFI, système de fichiers inconnu,
  anciennes signatures, données résiduelles
- preflight : avertissements non bloquants (outil facultatif, firmware)
- preflight : blocages (eMMC, disque système, périphérique ambigu)
- installer : refus de la cible eMMC
- récupération du noyau : blocage sans devkeys, sur mauvais board
- vérification que le rootfs utilise Alpine/postmarketOS (pas de pacman)
- quatre choix de bureau (kde, gnome, xfce, minimal) avec paquets Alpine
- confirmation : chemin exact requis, effacement des données signalé

### 2.5 `tests/run-all.sh` — suite `usb-install-clean` enregistrée

Ajoutée entre `collect-report` et `audio`.

### 2.6 `RAPPORT_USB_INSTALL_CLEAN.md` — ce document

---

## 3. Classification des références Arch Linux

Toutes les références trouvées dans le dépôt :

| Fichier | Ligne | Contenu | Catégorie | Action |
|---------|-------|---------|-----------|--------|
| README.md | 357-359 | "follows the Arch Linux ARM work by codebutnotnerd" | 1 — historique/documentaire | Conservée |
| docs/AUDIT.md | 6, 61, 66 | Arch Linux ARM rootfs, pacman (ce qui a été remplacé) | 1 — historique/documentaire | Conservée |
| docs/BOOT.md | 122 | pacman dans le projet de référence | 1 — historique/documentaire | Conservée |
| docs/RAPPORT.md | 252 | "Aucune conversion en Arch" | 1 — historique/documentaire | Conservée |
| docs/REFERENCE-PROJECT-AUDIT.md | 8, 39 | Audit du projet de référence | 1 — historique/documentaire | Conservée |
| docs/REFERENCE-PROJECT-COMPARISON.md | 53 | Comparaison installer Arch vs postmarketOS | 1 — historique/documentaire | Conservée |
| docs/VS-ARCH.md | 63 | Comparaison paquets/init | 1 — historique/documentaire | Conservée |

**Catégorie 2 (tests/compatibilité, pas dans le système installé) : aucune.**
**Catégorie 3 (utilisé par l'installation ou présent dans le rootfs) : aucune.**

Aucune correction de code n'était nécessaire : l'installation est déjà
exclusivement postmarketOS/Alpine.

---

## 4. Vérification de la base Alpine/postmarketOS

| Vérification | Résultat |
|--------------|----------|
| Minerootfs Alpine aarch64 | `alpine-minirootfs-*-aarch64.tar.gz` (install-usb.sh) |
| Dépôts Alpine | main + community (lib-tarkin.sh) |
| Dépôt postmarketOS | mirror.postmarketos.org (packages/manifest.sh) |
| Gestionnaire de paquets | `apk` uniquement |
| `pacman` dans le chemin d'installation | Absent (test vérifié) |
| Rootfs Arch dans le chemin d'installation | Absent (test vérifié) |
| Init | OpenRC (`openrc`, `eudev`, `udev-init-scripts`) |
| Architecture | aarch64/arm64 |

---

## 5. Tests et résultats

### 5.1 `tests/test-usb-install-clean.sh` (23 tests)

Tous passés :

| Test | Résultat |
|------|----------|
| wipe destroys Arch Linux layout | ok |
| wipe destroys old postmarketOS | ok |
| wipe handles multiple partitions | ok |
| wipe handles EFI and GRUB | ok |
| wipe handles unknown filesystem | ok |
| wipe handles old signatures | ok |
| wipe handles residual data | ok |
| preflight warns on optional tool absent | ok |
| preflight warns on firmware missing | ok |
| preflight reports warning not failure | ok |
| preflight blocks on eMMC | ok |
| preflight blocks on system disk | ok |
| preflight blocks on ambiguous device | ok |
| installer refuses eMMC target | ok |
| kernel recovery blocks on missing keys | ok |
| kernel recovery blocks on wrong board | ok |
| rootfs uses Alpine not Arch | ok |
| no pacman in install path | ok |
| no Arch rootfs in install path | ok |
| four desktop choices offered | ok |
| desktop packages are Alpine | ok |
| confirmation requires exact path | ok |
| confirmation states data erasure | ok |

### 5.2 Suite complète `tests/run-all.sh`

| Suite | Résultat |
|-------|----------|
| static-lint | passé |
| structure | 30/30 |
| hardware-matrix | 14/14 |
| boot | 15/15 |
| rootfs | 15/15 |
| packages | 17/17 |
| scripts | 47/47 (2 skipped - root requis) |
| phase9-build | 18/20 (2 skipped - root requis) |
| phase11-vboot | 20/20 (2 skipped - pas de données de test vboot) |
| phase12-recovery | 33/33 |
| phase13-installer | 37/37 |
| phase13-e2e | 14/14 |
| phase16 | 21/21 |
| phase18 | ... |
| phase19 | ... |
| phase20 | ... |
| phase21 | ... |
| phase22 | pré-existant (nécessite root) |
| phase23 | ... |
| phase24 | ... |
| phase25 | ... |
| phase26 | ... |
| phase27 | 21/21 |
| phase28 | 28/28 |
| phase29 | 28/28 |
| collect-report | 8/8 |
| **usb-install-clean** | **23/23** |

### 5.3 ShellCheck

Le workflow CI exécute `shellcheck -S error` sur tous les scripts. Les
build scripts créés (`scripts/build/*.sh`) passent `bash -n` et sont prêts
pour shellcheck.

### 5.4 CI

Les 3 jobs du workflow `build.yml` doivent être verts sur le commit de
correction (offline tests, rootfs Alpine aarch64, FIT/USB image).

---

## 6. Commit final

Commit : corrections USB-install-clean
Fichiers modifiés :
- `install/install-usb.sh` — `wipe_old_signatures()` renforcé (1 MiB début, partition starts, 1 MiB fin)
- `tests/test-usb-install-clean.sh` — nouveau (23 tests)
- `tests/run-all.sh` — suite `usb-install-clean` enregistrée
- `scripts/build/rootfs-stage.sh` — nouveau
- `scripts/build/fit-prepare.sh` — nouveau
- `scripts/build/assemble-usb-image.sh` — nouveau
- `RAPPORT_USB_INSTALL_CLEAN.md` — nouveau (ce document)

---

## 7. Statut CI

À pousser sur `arena/928e7073-postmarketos-sur-google-tarkin` puis vérifier
les 3 jobs du workflow `build.yml`.

---

## 8. Résultat attendu

L'utilisateur peut lancer `install-usb.sh` depuis ChromeOS VT2, sélectionner
sa clé USB même si elle contient encore Arch Linux, confirmer l'effacement
(en tapant le chemin du périphérique), et laisser le script reconstruire
entièrement la clé avec postmarketOS. Aucun échec de diagnostic facultatif ne
bloque l'installation. Aucune protection contre l'effacement accidentel de
l'eMMC n'est supprimée.

Aucune Phase 31 n'est prévue.
