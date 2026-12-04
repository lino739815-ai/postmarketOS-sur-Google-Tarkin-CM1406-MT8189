# Rapport de phase 2 — validation matérielle et amélioration du portage

> **Historical document.** This records what was decided and built during
> phase 2. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


**Version 1.01** — suite de la phase 1 (`f0214e5`), qui reste intacte : aucun
correctif de phase 1 n'a été annulé, seulement corrigé quand sa justification
était fausse (cas du GPU, voir §1).

Ce rapport suit la même règle que le reste du dépôt : **chaque affirmation porte
son niveau de preuve**. Quatre niveaux, utilisés partout :

| Niveau | Signification |
|---|---|
| **Prouvé** | vérifié par une source qu'on peut citer (code, arbre amont, APKBUILD, DTS) |
| **Testé** | exécuté par les tests hors ligne du dépôt (124 tests) |
| **Attendu** | découle du matériel ou du code, mais n'a tourné sur aucun CM1406 |
| **Non fait** | explicitement hors périmètre, ou impossible aujourd'hui |

**Aucun test matériel n'a été exécuté : cette phase a été menée sans la carte.**
Tout ce qui dépend de la carte est donc **Attendu** — jamais « fonctionne ».
La suite prévue pour le jour où la carte est disponible existe et refuse de
s'exécuter ailleurs (`tests/test-hardware.sh`, code de sortie 77 hors carte).

---

## 1. GPU Mali-G57 : la conclusion de phase 1 était mal justifiée

C'est le point le plus important de cette phase, parce qu'il change la lecture du
portage entier.

**Phase 1 disait** : « pas d'accélération parce que le blob Mali est glibc et
Alpine est musl ». Le résultat pratique était juste, le raisonnement faux — et un
raisonnement faux condamne le projet à tort.

**Ce que montrent les sources** :

| Fait | Preuve |
|---|---|
| Le noyau ChromeOS 6.6 de cette carte compile `CONFIG_MALI=y`, `CONFIG_MALI_EXPERT=y`, `CONFIG_MALI_PLATFORM_NAME="mediatek"` | `chromeos/config/chromeos/arm64/chromiumos-mediatek.flavour.config`, branche `chromeos-6.6` |
| Le même fichier **ne définit pas** `CONFIG_DRM_PANFROST` | même fichier, recherche exhaustive du symbole |
| Le nœud DT est `gpu@13000000`, compatible `"mediatek,mt8189-mali", "arm,mali-valhall-jm"` | `arch/arm64/boot/dts/mediatek/mt8189.dtsi` |
| `arm,mali-valhall-jm` est exactement ce que `drivers/gpu/drm/panfrost` accepte | source du noyau amont |
| Alpine aarch64 **fournit** `panfrost` (gallium) et `mesa-vulkan-panfrost` dans `main/mesa` 26.3.1 | `main/mesa/APKBUILD`, variables `_gallium` / `_vulkan` par architecture |

**Conclusion** : le verrou est l'**interface pilote du noyau**, pas la libc.

- le noyau ChromeOS expose le GPU via KBase (`/dev/mali0`), une ABI propriétaire
  versionnée, et **pas** de nœud de rendu DRM ;
- Mesa `panfrost` et `panvk` ne parlent que l'ABI DRM (`/dev/dri/renderD128`) :
  sans ce nœud, ils ne peuvent pas s'attacher, quelle que soit la libc ;
- à l'inverse, un binaire KBase (le blob `libmali`) ne fonctionnerait pas non
  plus ici sans être adapté, et ce projet refuse d'installer un pilote
  propriétaire incompatible — la question ne se pose donc même pas.

Autrement dit : **musl n'interdit rien**. Un noyau avec `drm/panfrost` +
`mesa` d'Alpine donnerait GLES 3.1 (Mali-G57 est conformant) et, avec PanVK,
Vulkan. Ce qui manque, c'est le noyau.

### 1.1 Le chemin, et pourquoi il n'est pas pris

Deux routes existent, toutes deux documentées dans `docs/GRAPHICS.md` §4 :

1. **Noyau principal + panfrost.** `mt8189.dtsi` n'est pas encore en amont (série
   en revue) ; la carte sœur MT8189 « quigon » (Lenovo IdeaPad Slim 3 Chromebook)
   tourne `linux-next` d'après le fil ALSA UCM ; `arm,mali-bifrost.yaml` n'a pas
   encore de compatible `mediatek,mt8189`. Sur MediaTek, depthcharge ne démarre
   pas d'UEFI : il faut empaqueter en image FIT et signer avec les clés de
   développement, donc **la même chaîne que le noyau ChromeOS**.
2. **Pilote KBase compilé pour ce noyau + blob adapté.** Cela suppose de
   recompiler le noyau ChromeOS avec son arbre KBase, puis d'adapter un blob
   propriétaire : à la fois lourd et contraire à la règle « pas de pilote
   propriétaire incompatible ».

Aucune des deux n'est appliquée. La raison est simple et tient en une phrase :
**remplacer le noyau qui marche par un noyau dont personne n'a prouvé qu'il
démarre sur un CM1406 est exactement ce que la consigne interdit.**

### 1.2 Ce qui a été changé malgré tout

Le code et la documentation disent maintenant la vérité, et les tests la
protègent :

- `docs/GRAPHICS.md` réécrit : chaîne de preuve noyau, ce que Mesa fournit, les
  deux routes, l'échelle des 5 étages, et deux colonnes « prouvé / non prouvé » ;
- `tarkin-gpu-check` gagne `--json` et distingue explicitement KBase
  (`/dev/mali0`) et nœud de rendu, plus une section Vulkan (ICD `panvk`) ;
- `rootfs/etc/modprobe.d/tarkin-blacklist.conf` : l'entrée reste, mais le
  commentaire explique qu'elle ne fait que rendre explicite une absence imposée
  par le noyau, et comment la retirer le jour où un noyau avec panfrost démarre ;
- `tests/test-gpu.sh` (12 tests) échoue si un document ou un script prétend à une
  accélération, ou si l'échelle des sessions est rompue.

### 1.3 L'échelle graphique livrée

| Étage | État | Ce que ça donne |
|---|---|---|
| 1. Console | **livré, par défaut** | `cage` + `foot`, rendu **pixman** (logiciel), `WLR_RENDERER` surchargeable dans `/etc/conf.d/tarkin-console` |
| 2. Serveur d'affichage | **livré, optionnel** | `scripts/install-session.sh --session sway`, logiciel |
| 3. Accélération matérielle | **indisponible** | pas de nœud de rendu DRM (§1) |
| 4. XFCE | **expérimental, livré** | `--session xfce` ; utilisable pour tester, pas recommandé |
| 5. KDE / GNOME | **non proposé** | leurs prérequis (étage 3) ne sont pas satisfaits ; les proposer serait mentir |

---

## 2. Noyau, modules, micrologiciels : la reproductibilité

Le noyau n'est pas construit ici. Ce qui manquait en phase 1, c'est la
**reproductibilité de ce qui voyage avec lui** : après une mise à jour de
ChromeOS, la clé gardait des modules d'une autre version et il fallait la
réinstaller « à la main ».

Nouveau, `scripts/lib-kernel.sh` + `scripts/kernel-sync.sh` :

| Mode | Où | Ce qu'il fait |
|---|---|---|
| `--manifest` | ChromeOS | enregistre `<sha256> <taille> <chemin>` trié en `LC_ALL=C`, chemins relatifs : deux machines produisent des manifestes comparables octet pour octet |
| `--diff` | ChromeOS | ce que `--update` changerait : fichiers nouveaux, tailles différentes, version de modules périmée |
| `--update` | ChromeOS | supprime les arbres `/lib/modules/*` périmés, copie la version courante, copie les firmwares dans `/lib/firmware/updates/` (prioritaire), écrit `/etc/tarkin/kernel-release`, régénère le manifeste **depuis la clé**, puis re-signe via `repair-boot.sh --kernel-only` |
| `--verify` | clé ou ChromeOS | version, modules et firmwares indispensables, puis SHA-256 fichier par fichier ; `--stick /dev/sdX` monte la partition 2 **en lecture seule** |

Modules indispensables (liste partagée avec les tests) : `mt7925e`, `mtk_drm`,
`mtk_dsi`, `mtk_mutex`, `cros_ec_spi`, `cros_ec_keyb`, `i2c_hid`,
`hid_multitouch`, `snd_soc_rt5650`, `snd_soc_mt8189`. Firmwares : les trois blobs
MT7925 (`WIFI_MT7925_PATCH_MCU_1_1_hdr.bin`, `WIFI_RAM_CODE_MT7925_1_1.bin`,
`BT_RAM_CODE_MT7925_1_1_hdr.bin`).

`repair-boot.sh` gagne `--kernel-only` pour que la logique `futility` n'existe
qu'à un seul endroit. Aucun mode ne formate, ne repartitionne, ni n'écrit sur le
disque interne — `tests/test-kernel.sh` le vérifie, et refuse tout `dd`/`mkfs`
visant `mmcblk`/`nvme`.

**Ce que ça ne prouve pas** : que le noyau démarre. `docs/KERNEL.md` §5 impose
trois étapes après chaque `--update` (démarrage, `test-hardware.sh`, `--verify`) ;
tant qu'elles n'ont pas tourné sur la carte, la mise à jour est incomplète.

Piste mainline : documentée (`docs/KERNEL.md` §6) et **non appliquée**, pour la
même raison qu'au §1.1 : pas de preuve de démarrage.

---

## 3. Wi-Fi et Bluetooth

Comparaison avec le projet Arch, puis corrections de ce qui était réellement faux.

| Élément | Phase 1 | Phase 2 |
|---|---|---|
| Chipset | MT7925 (PCIe) | confirmé : `mt7925e`, MediaTek MT7925, Wi-Fi 6E |
| Firmware | copié « quelque part dans `/lib/firmware` » | copié dans `/lib/firmware/updates/mediatek/mt7925/`, chemin **prioritaire** sur le paquet Alpine |
| Interface | `wlan0` supposé | `net.ifnames=0` vérifié dans la ligne de commande noyau, `wlan0` partout (test) |
| Secret Wi-Fi | clair possible | `wpa_passphrase` + `umask 077` + `chmod 600`, test qui refuse un `psk=` en clair |
| Pile réseau | `wpa_supplicant` + `dhcpcd` | idem **par défaut** ; `--network nm` installe NetworkManager et **retire** les deux autres du runlevel (jamais les deux) |
| Bluetooth | `bluez` installé, rien d'autre | `bluez` + `bluez-deprecated` + service, et documentation honnête : **jamais validé sur cette carte** |
| Diagnostic | aucun | `tarkin-wifi --status` : pilote, firmware, rfkill, adresse, `wpa_state` |

Le Bluetooth reste le point faible : `13d3:3602` en USB est **attendu** (pas
confirmé), et les deux coupures matérielles `BT_KILL_1V8_L` (GPIO 145) /
`WIFI_KILL_1V8_L` (GPIO 146) ne sont pas pilotées par ce projet. C'est écrit
comme tel dans `docs/NETWORK.md` et dans les tests.

---

## 4. Audio : RT5650

Vérification de la carte son, puis des outils qui la pilotent.

| Élément | État | Preuve |
|---|---|---|
| Codec | Realtek RT5650 (seul codec : `mt6359codec` supprimé du DT, `rt9123` désactivé) | `mt8189-skywalker-tarkin.dts` |
| Carte | `mt8189_rt5650`, id `mt8189rt5650`, BEs `I2SOUT0_BE` / `I2SIN0_BE` | même fichier, `&sound` |
| Jack | GPIO 30 (`cbj-sleeve-gpio`) + IRQ GPIO 4, `realtek,jd-mode=<2>` | même fichier |
| Micro | DMIC via codec, `realtek,dmic1-data-pin=<2>` | même fichier |
| UCM | profil `mt8189_rt5650` livré, `Syntax 4`, verbes `HiFi` | `rootfs/usr/share/alsa/ucm2/` |

Ajouts :

- `rootfs/usr/local/libexec/tarkin/audio-route` : traduit un événement jack en
  route (`HP`/`MIC`) — c'était la cible manquante de `--watch` en phase 1 ;
- `rootfs/etc/init.d/tarkin-audio-jack` : surveille le jack (pidfile, dépend de
  `tarkin-audio`) ;
- `rootfs/etc/init.d/tarkin-audio-tools` : PipeWire **optionnel**, par
  utilisateur (OpenRC n'a pas de services utilisateur), sort en succès si
  `pipewire` est absent ;
- `tarkin-audio` : routes, jack, volumes, et bascule consciente de PipeWire.

Tests `tests/test-audio.sh` (10) : cohérence du nom de carte, équilibre des
accolades UCM (une accolade manquante fait rejeter tout le profil), appareils
utilisés par l'outil présents, aucun PCM déclaré deux fois, les deux copies du
profil identiques, accord helper/route/UCM sur les numéros de switch
(`JackSwitch "2"` / `"4"`), échec propre hors carte, PipeWire réellement
optionnel, service de démarrage qui attend la carte sans bloquer le boot.

**Limites connues, écrites et non masquées** (`docs/AUDIO.md`) : le
`BootSequence` DPCM n'est pas fourni — PipeWire peut retomber sur `pro-audio` ;
`DspName "speaker_eq"` est déclaré sans `SectionEffect` ; le nom du contrôle
`HPOVOL` n'est pas vérifié ; HDMI/DP et audio Bluetooth ne sont pas revendiqués.

---

## 5. Tests : 124 hors ligne, 14 physiques, séparés

| Suite | Tests | Contenu |
|---|---|---|
| structure | 15 | syntaxe de tous les scripts, permissions, CRLF, docs, UCM, **et** : la suite physique est verrouillée, chaque suite est enregistrée dans `run-all.sh`, chaque script répond à `--help` |
| boot | 14 | géométrie GPT, UUID, ligne de commande, `--flags 0` |
| rootfs | 15 | services livrés, chaîne console, entrées, UCM, **et** les nouveaux fichiers de phase 2 |
| packages | 15 | manifeste, listes sans doublon, pas de noyau, cohérence des trois nouveaux ensembles, `alsa-plugins` (inexistant dans Alpine) absent |
| scripts | 17 | refus des disques internes, idempotence, `--dry-run` |
| gpu | 12 | pas de revendication d'accélération, échelle respectée, `gpu-check` en lecture seule |
| audio | 10 | voir §4 |
| network | 8 | `wlan0`, PSK haché, firmwares, **une seule pile réseau**, doc honnête |
| kernel | 10 | manifeste déterministe, détection d'un fichier modifié, aucune écriture interne |
| install-phases | 8 | substitution `@TARKIN_USER@` **exécutée**, services audio livrés, options validées, groupes du compte |

Total : **124 tests hors ligne, tous verts** (`tests/run-all.sh`, 10 suites),
plus `shellcheck -S warning -x` sur les 27 scripts (exit 0).

La séparation logiciel/matériel est structurelle, pas déclarative :

- `tests/run-all.sh` ne lance **jamais** la suite physique par défaut ;
- `tests/test-hardware.sh` vérifie `/proc/device-tree/compatible` et **sort en 77**
  (« skipped ») si ce n'est pas `google,tarkin`, ou si on n'est pas root ;
- le lanceur traite 77 comme un *skip* et l'annonce : « nothing was tested » ;
- `tests/test-structure.sh` échoue si ce verrou disparaît.

### La suite physique (14 contrôles, à exécuter sur la carte)

`boot`, `modules`, `firmware`, `gpu`, `display`, `touchpad`, `keyboard`, `audio`,
`wifi`, `bluetooth`, `battery`, `thermal`, `usb`, `sessions`.

```sh
sudo bash tests/test-hardware.sh                          # tout
sudo bash tests/test-hardware.sh --list                   # la liste
sudo bash tests/test-hardware.sh --only audio             # un groupe
sudo bash tests/test-hardware.sh --report /tmp/hw.json     # rapport JSON
```

Chaque contrôle écrit sa **preuve brute** (sortie de `dmesg`, de `alsaucm`, de
`tarkin-gpu-check --json`…) dans `/var/log/tarkin/hardware-<date>.log`. Le
rapport JSON permet de comparer deux mises à jour. Un `PASS` signifie « ce chemin
de code a fonctionné sur cette machine », pas « la carte est prête au quotidien ».

---

## 6. Modifications, fichier par fichier

**Nouveaux fichiers (12)**

| Fichier | Rôle |
|---|---|
| `scripts/lib-kernel.sh` | définition partagée de « l'ensemble noyau » |
| `scripts/kernel-sync.sh` | manifeste / diff / update / verify |
| `rootfs/usr/local/libexec/tarkin/audio-route` | événement jack → route ALSA + `alsaucm _enadev` |
| `rootfs/etc/init.d/tarkin-audio-jack` | surveillance du jack |
| `rootfs/etc/init.d/tarkin-audio-tools` | PipeWire optionnel, par utilisateur |
| `docs/GRAPHICS.md` (réécrit) | preuves GPU, routes, échelle |
| `docs/KERNEL.md` | noyau/modules/firmware reproductibles |
| `docs/NETWORK.md` | MT7925, Bluetooth, piles réseau |
| `docs/AUDIO.md` | RT5650, UCM, diagnostics |
| `docs/REPORT-PHASE2.md` (ce fichier) | rapport |
| `tests/test-{gpu,audio,network,kernel,install-phases,hardware}.sh` | 6 suites |
| `rootfs/etc/conf.d/tarkin-console` | surcharges documentées du rendu |

**Fichiers modifiés (18)** — les plus significatifs :

| Fichier | Changement |
|---|---|
| `install/install-usb.sh` | `--network wpa\|nm`, `--with-pipewire`, `--experimental-gpu` (validés avant toute écriture) ; `TARKIN_USER` + substitution `@TARKIN_USER@` ; groupes `video input render audio seat wheel plugdev` ; bascule de runlevel exclusive ; ouverture des services `tarkin-audio-jack` / `tarkin-audio-tools` |
| `packages/manifest.sh` | `TARKIN_PKGS_NETWORK_NM`, `_AUDIO_PIPEWIRE`, `_GPU_EXPERIMENTAL` ; `alsa-plugins` retiré (n'existe pas dans Alpine) |
| `tarkin-wifi` | `--status` complet (pilote, firmware, rfkill, adresse, `wpa_state`) |
| `tarkin-audio` | routes, jack, volumes, bascule PipeWire/ALSA |
| `tarkin-gpu-check` | `--json`, distinction KBase / nœud de rendu, section Vulkan, correction POSIX `(( rc == 0 ))` |
| `tarkin-console` + `etc/conf.d` | rendu logiciel par défaut (`:-pixman`), surcharges documentées |
| `tarkin-diag` | sections GPU/réseau/audio ajoutées |
| `repair-boot.sh` | `--kernel-only` pour `kernel-sync.sh` |
| `check-usb.sh`, `preflight-tarkin.sh` | `--help` (testé) |
| `build.sh` | `--check` passe par `run-all.sh` (une nouvelle suite ne peut plus être oubliée) ; le release écrit un `.sha256` |
| `README.md`, `AUDIT.md`, `RAPPORT.md`, `INSTALL.md`, `TROUBLESHOOTING.md` | GPU corrigé, nouvelles options, liens vers les quatre nouveaux documents |

**Dépendances ajoutées** (toutes optionnelles, aucune dans l'ensemble obligatoire) :

| Ensemble | Paquets | Pourquoi optionnel |
|---|---|---|
| `TARKIN_PKGS_NETWORK_NM` | `networkmanager`, `networkmanager-openrc` | non testé sur cette carte ; `wpa_supplicant` reste le défaut |
| `TARKIN_PKGS_AUDIO_PIPEWIRE` | `pipewire`, `wireplumber`, `pipewire-alsa`, `pipewire-tools` | plain ALSA suffit pour la console ; PipeWire est pour plus tard |
| `TARKIN_PKGS_GPU_EXPERIMENTAL` | `mesa-vulkan-panfrost`, `vulkan-loader` | ne peut rien faire sans nœud de rendu DRM |

Aucun paquet propriétaire, aucun blob, aucun noyau fantôme.

---

## 7. Ce qui reste impossible ou non vérifié

| Sujet | État | Ce qu'il faudrait |
|---|---|---|
| Accélération GPU | **impossible aujourd'hui** (noyau, pas libc) | noyau mainline MT8189 + panfrost, démarrage prouvé, image FIT signée |
| KDE / GNOME | **non proposé** | étage 3 |
| Noyau alternatif | **non tenté** | preuve de démarrage sur un CM1406, chemin de retour prêt |
| Bluetooth | **configuré, jamais validé** | carte + `tests/test-hardware.sh --only bluetooth` |
| Son, jack, micro | **attendu** | `--only audio`, écoute réelle |
| Pavé tactile, suspend | **pavé attendu, suspend non supporté** | `--only touchpad` ; le suspend reste désactivé |
| Écran tactile | désactivé dans le DT | hors périmètre |
| Tout le reste | **attendu** | les 14 contrôles du §5 |

**Rien de tout cela ne permet de dire « utilisable au quotidien ».** La
formulation exacte, valable aujourd'hui, est : *portage structuré, testé hors
ligne, prêt à être validé sur la carte* — ni plus, ni moins.

---

## 8. Protocole de test sur le CM1406

À exécuter dans cet ordre. Chaque étape qui échoue doit être notée avec sa sortie
brute ; le JSON est fait pour ça.

1. **Avant** : ChromeOS en mode développeur, clé USB ≥ 8 Go.
   `sudo bash scripts/preflight-tarkin.sh` → code de sortie 0.
2. **Installation** : `sudo bash install.sh --dry-run` (plan), puis `sudo bash install.sh`.
3. **Premier démarrage** : `Ctrl+U`, connexion.
   `sudo tarkin-bootcheck` → aucun module ni firmware manquant.
4. **Suite physique complète** :
   ```sh
   sudo bash tests/test-hardware.sh --report /var/log/tarkin/hw-$(date +%F).json
   ```
   Les 14 contrôles, avec la preuve brute dans `/var/log/tarkin/`.
5. **Audio à l'oreille** : `sudo tarkin-audio --test`, `--test --headphones`,
   `--mic-test` ; brancher et débrancher un casque pour vérifier la bascule.
6. **Wi-Fi persistant** : redémarrer deux fois, vérifier l'association sans
   intervention.
7. **Reproductibilité du noyau** : `sudo bash scripts/kernel-sync.sh --verify` sur
   la clé → doit répondre `[ok]` pour les quatre contrôles.
8. **Après une mise à jour de ChromeOS** :
   `--diff`, `--update`, redémarrage, puis à nouveau les étapes 3, 4 et 7.
9. **Retour arrière** : éteindre, débrancher la clé, rallumer, `Ctrl+D`.

Consignes à ne jamais contourner : `--flags 0` (jamais `0x1`), jamais d'écriture
sur l'eMMC interne, SHA256 uniquement.

---

## 9. Artefact

`dist/postmarketOS-CM1406-1.01.tar.gz` + `dist/postmarketOS-CM1406-1.01.tar.gz.sha256`
(empreinte donnée en fin de commit et dans le fichier `.sha256`). Contenu :
tout le dépôt sauf `.git`, `dist/`, journaux et images. Aucun binaire, aucun blob,
aucun noyau.

## 10. Conclusion

Trois choses ont réellement changé dans cette phase :

1. **La cause de l'absence de GPU est enfin la bonne** — le noyau, pas la libc — et
   elle est documentée avec ses preuves et son chemin de sortie. C'est ce qui
   distingue un portage honnête d'un portage qui se condamne lui-même.
2. **Les mises à jour de noyau sont devenues vérifiables** : un manifeste
   d'empreintes, quatre modes, une seule logique de signature.
3. **Les tests séparent enfin le logiciel du matériel de façon structurelle** :
   124 tests hors ligne qui tournent partout, 14 contrôles physiques qui
   refusent de mentir.

Le portage n'est **pas** un daily-driver, et ce rapport ne le prétend pas. Il est
prêt pour la seule chose qui compte maintenant : être mesuré sur un CM1406.
