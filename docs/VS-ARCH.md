# Comparaison : ce projet vs `codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh`

> **Document historique.** Ce document décrit un état passé du projet
> (analyse, comparaison ou rapport de phase). Il est conservé parce que le
> raisonnement et les mesures restent utiles, mais il **ne reflète pas** l'état
> actuel du projet et ses instructions peuvent ne plus fonctionner. Pour la
> documentation à jour, commencez par [../README.md](../README.md) et
> [INSTALL.md](INSTALL.md).

Deux projets, la même machine (ASUS CM1406, MediaTek MT8189 / Kompanio 540,
board `google,tarkin`), deux approches qui se ressemblent au départ et divergent
ensuite. Ce document fait le tri : **ce qui dépend du noyau, ce qui dépend de
l'espace utilisateur, et ce qui n'est qu'une méthode d'installation.**

Le projet de référence est cité par sa version au moment de l'étude (v1.60 du
dépôt, consulté en phase 3). Il n'est pas dénigré : il est **la seule autre
source publique qui démarre un Linux complet sur ce modèle**, et il prouve des
choses que ce dépôt ne prouve pas encore.

---

## 1. Ce que les deux projets font pareil

| Point | Les deux |
|---|---|
| Noyau | repartent du noyau ChromeOS livré, le re-signent, ne le recompilent pas |
| Amorçage | slot kernel ChromeOS, FIT signé par `futility`, Depthcharge comme chargeur |
| Firmware | ne touchent pas au firmware (RO/RW), n'écrivent pas l'eMMC interne |
| Cible | démarrer depuis une clé USB, en gardant ChromeOS intact |
| GPU | savent qu'il n'y a **pas** d'accélération utilisable en Mesa sur ce noyau |
| Réseau | MT7925 en PCIe, module du noyau ChromeOS |

## 2. Séparation noyau / espace utilisateur

C'est la demande explicite du point 5, et c'est aussi le tri qui manque le plus
souvent dans les rapports de bricolage. Chaque fonctionnalité tombe dans une
seule colonne.

### 2.1 Dépend du **noyau** (aucun changement d'espace utilisateur ne l'obtient)

| Fonctionnalité | Pourquoi c'est le noyau | État ici | État chez la référence |
|---|---|---|---|
| **GPU / GLES accéléré** | Mesa `panfrost` parle l'ABI DRM ; le noyau livré n'expose que KBase (`/dev/mali0`) | non, documenté (`GPU-PANFROST.md`) | non ; GL logiciel seulement |
| **Vulkan** | même raison, plus aucune implémentation v9 dans Mesa en amont | non, et non revendiqué | non |
| **Vidéo décodée en matériel** | dépend de `rkvdec`/VPU + noyau ; ChromeOS utilise un blob | non | non (« pas de vidéo HW ») |
| **Suspend / reprise** | dépend de l'EC, du `spm`, des domaines de puissance du noyau | non validé | non |
| **Audio (sortie HP)** | dépend du pilote machine `mt8189-rt5650` + UCM | **oui, validé phase 2** | oui |
| **Wi-Fi / BT** | pilote `mt7925e` + firmware | **oui, validé phase 2** | oui |
| **Clavier / EC** | `cros-ec` + `cros_ec_spi` | **oui, validé phase 2** | oui (indispensable, sinon clavier mort) |
| **Pavé tactile** | `i2c-hid` + `elan` | **oui, validé phase 2** | oui |
| **Batterie** | `sbs-battery` via I2C tunnel | **oui, validé phase 2** | oui |
| **Luminosité** | `pwm-backlight` média­tek | **oui** | oui |
| **USB-A** | VBUS GPIO 131, xHCI MediaTek | **oui** | oui |
| **Réinitialisation propre** | watchdog `mtk_wdt` | oui | oui |

### 2.2 Dépend de l'**espace utilisateur**

| Fonctionnalité | Dépendance réelle | Ici | Chez la référence |
|---|---|---|---|
| Session graphique | compositeur + `seatd` + `libinput` | cage/foot, sway, XFCE, desk-min | XFCE (ou équivalent Arch) |
| Audio applicatif | PipeWire/ALSA + UCM | profil UCM fourni et testé | PipeWire |
| Réseau géré | NetworkManager/wpa_supplicant | les deux modes fournis | NetworkManager |
| Paquets / init | apk + OpenRC vs pacman + systemd | **Alpine, OpenRC** | **Arch, systemd** |
| Outils de diagnostic | scripts du projet | `tarkin-diag`, `tarkin-gpu-check`, `tarkin-session-info` | notes manuelles |
| Bureau complet (KDE/GNOME) | compositeur + GL | **refusé** sans nœud de rendu | non traité |

### 2.3 N'est qu'une **méthode d'installation** (ni noyau, ni espace utilisateur)

| Sujet | Ici | Chez la référence |
|---|---|---|
| Accès à la machine | clé USB construite depuis une autre machine, pas de SSH | « sans SSH » : tout se fait depuis une console série/ChromeOS |
| Partitionnement | p2 `PMOS` + p3 `KERN-EXP` optionnel, `cgpt`, GPT intact | partition sur la clé |
| Signature | `futility vbutil_kernel`, devkeys ChromeOS | identique |
| Mise à jour du noyau | `kernel-sync.sh` (ChromeOS) / `kernel-select.sh` (expérimental) | re-signature manuelle après update |

**Conclusion du tri :** les deux projets sont d'accord sur tout ce qui est
noyau, et diffèrent sur tout ce qui est distribution. Autrement dit : la
frontière technique de cette machine est le noyau ChromeOS, pas le choix
d'Alpine ou d'Arch. C'est pour cela que la phase 3 n'attaque que le noyau.

## 3. Ce que la référence prouve et que ce dépôt ne prouve pas

À écrire tel quel, parce que c'est vrai :

1. **Un Linux complet, installé et utilisé** sur cette machine, avec un bureau,
   un navigateur, et un usage quotidien rapporté. Ce dépôt s'arrête à la console
   et à des sessions non validées.
2. **La survie aux mises à jour ChromeOS** sur la durée, avec une procédure
   rodée de re-signature.
3. **Le clavier EC** en conditions réelles, y compris les combinaisons de
   touches du clavier ChromeOS.

## 4. Ce que ce dépôt prouve et que la référence ne publie pas

1. **Le profil audio UCM** et la vérification des routes HP/jack/micro, avec un
   test matériel reproductible.
2. **Une suite de tests hors-ligne** (12 suites aujourd'hui) qui échoue quand le
   code et la documentation divergent.
3. **La séparation stricte** entre tests hors-ligne et tests matériels
   (`exit 77` hors de la machine) : aucun succès simulé n'est possible.
4. **Un mécanisme de retour arrière** (`kernel-select.sh --restore`) qui remet
   les priorités ChromeOS d'origine, vérifiable par `--status`.
5. **La chaîne de preuve GPU** : identifiant `0x9093`, table Mesa, raisons
   précises de l'absence de Vulkan, et le fait qu'un nœud DT ne compte pas.

## 5. Ce que la phase 3 ajoute, et qui n'existe dans aucun des deux

| Apport | Fichier |
|---|---|
| Matrice de compatibilité 4 noyaux (ChromeOS 6.6 / mainline / linux-next / expérimental) | `docs/KERNEL-MAINLINE.md` |
| Inventaire du DT de la board et plan de bring-up en 7 étapes | `docs/KERNEL-MAINLINE.md` |
| Verdict GPU avec chaîne de preuve et 3 conditions mesurables | `docs/GPU-PANFROST.md` |
| Mécanisme de sélection d'amorçage sans toucher au noyau stable | `docs/BOOT-SELECTION.md`, `scripts/kernel-select.sh` |
| Échelle de sessions avec verrouillage en code | `docs/SESSIONS.md`, `scripts/install-session.sh` |
| Squelette de compilation noyau + série de patches + packaging FIT | `kernel/mainline/` |

## 6. Ce qu'il ne faut pas conclure

- « La référence fait tourner Arch donc Arch est meilleur » : non. Elle prouve
  qu'**un** espace utilisateur complet fonctionne sur ce noyau. Le choix de la
  distribution reste indépendant.
- « L'autre projet a un GPU qui marche » : non. Il indique explicitement le
  rendu logiciel, et utilise le GPU seulement pour l'affichage du bureau, jamais
  pour GL dans les applications.
- « Re-signer le noyau ChromeOS est une modification du firmware » : non. Le
  firmware RO/RW n'est pas touché ; seule la partition kernel de la **clé** est
  écrite par `futility`.
