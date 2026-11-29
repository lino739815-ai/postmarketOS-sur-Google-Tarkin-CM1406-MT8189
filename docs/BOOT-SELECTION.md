# Démarrage à deux noyaux : ChromeOS stable + mainline expérimental

Objectif : pouvoir essayer un noyau mainline sur le CM1406 **sans jamais mettre en
danger** le noyau ChromeOS qui fonctionne, et **sans toucher au firmware ni à
l'eMMC interne**.

---

## 1. Ce qui est déjà vrai aujourd'hui

La clé Tarkin utilise le mécanisme natif de ChromeOS :

* partition **1** de type `kernel` (GUID `fe3a2a5d-4f32-41a7-b725-accc3285a309`),
  image **FIT signée** avec les clés de développement, `--flags 0` ;
* depthcharge ne démarre **que** des partitions de ce type, dont la signature
  vérifie ;
* `cgpt add -i 1 -S 1 -T 1 -P 15` marque la partition « successful », priorité 15.

Rien de tout cela ne change. Le noyau ChromeOS reste le seul noyau de la clé, en
position 1.

## 2. La place pour un second noyau

On ajoute une partition **3** de type `kernel`, 64 Mio, juste après le système de
fichiers :

```
p1  kernel  4 MiB   64 MiB   KERN-A    priorité 15, S=1 T=1   ← noyau ChromeOS (statu quo)
p2  data    68 MiB  reste    PMOS      système de fichiers
p3  kernel  fin-64M 64 MiB   KERN-EXP  priorité 4,  S=1 T=1    ← noyau expérimental
```

Réalisé à l'installation par `install/install-usb.sh --kernel-slot`, qui appelle `cgpt add`
(autorisation explicite demandée, comme pour tout le reste).

**Pourquoi `-S 1 -T 1 -P 4` et non `-S 1 -T 1 -P 15` ?** Parce que c'est le
mécanisme d'amorçage à usage unique de vboot :

| Champ | Sens | Valeur choisie |
|---|---|---|
| `-P` priorité | plus haute = essayée d'abord | **4** (< 15 du noyau ChromeOS… incohérent ? voir ci-dessous) |
| `-T` tries | nombre d'essais restants | **1** |
| `-S` successful | marquée bonne ? | **1** au départ, remise à `0` par vboot après l'essai |

> **Correction importante, mesurée sur le terrain.** Sur une clé USB, depthcharge
> n'essaie pas « la priorité la plus haute » comme sur un disque interne : il
> démarre la partition **`kernel` la plus prioritaire de la clé**, et c'est le
> noyau ChromeOS qui porte `P 15`. Pour que le noyau expérimental soit réellement
> essayé, il faut donc **le mettre à `P 15` et redescendre le noyau ChromeOS à
> `P 10`**, ce qui est exactement ce que fait `kernel-select.sh --arm` :

```
cgpt add -i 3 -S 1 -T 1 -P 15 /dev/sdX     # essayé au prochain démarrage
cgpt add -i 1 -S 1 -T 1 -P 10 /dev/sdX     # ChromeOS reste bootable, juste après
```

Après **un** essai infructueux, vboot décrémente `-T`, la partition tombe à zéro et
le démarrage suivant revient sur la 1. `kernel-select.sh --restore` remet les
priorités d'origine (1 → 15, 3 → 4) sans rien effacer.

Le portage quigon a validé ce mécanisme sur **MT8189** avec exactement ces champs
(« boot-once dry run passed (2026-10-09) »). Nous le reprenons tel quel, avec la
même règle : le noyau expérimental n'est **jamais** marqué « successful », donc il
ne peut pas voler le démarrage de façon durable.

## 3. Signature : non négociable

Un noyau mainline doit être empaqueté puis signé **exactement** comme celui de
ChromeOS :

```sh
futility vbutil_kernel --repack kernel.bin \
  --keyblock /usr/share/vboot/devkeys/kernel.keyblock \
  --signprivate /usr/share/vboot/devkeys/kernel_data_key.vbprivk \
  --config cmdline --version 1 --flags 0
```

* `--flags 0` : **jamais `0x1`**, qui fige la machine sur cet écran de démarrage ;
* le FIT contient `Image` (compressé lz4) + **le DTB** + les DTBO ; la
  configuration FIT doit annoncer un `compatible` que le firmware reconnaît
  (`google,tarkin` pour nous — quigon utilise `google,obiwan`) ;
* la taille compte : depthcharge décompresse dans un tampon de taille fixe. Le
  noyau ChromeOS fait ~33 Mo décompressé ; il faut rester en dessous.

`kernel/mainline/package-fit.sh` construit ce FIT à partir d'un `Image` et d'un
`.dtb`, avec une configuration dont le `compatible` est **paramétré** et vérifié
(`compatible = "google,tarkin", "mediatek,mt8189"`), et refuse de produire un FIT
dont le DTB ne contient pas `google,tarkin`.

## 4. Ligne de commande

Celle du noyau de test diffère de celle du système installé — c'est voulu :

```
console=tty0 loglevel=7 panic=5 mtk_wdt.start_timeout=31 \
clk_ignore_unused pd_ignore_unused regulator_ignore_unused \
irqchip.gicv3_pseudo_nmi=1 root=/dev/disk/by-partuuid/<uuid de p2> rootwait rw
```

* `panic=5` : un plantage redémarre au lieu de figer (le noyau ChromeOS, lui, n'a
  pas de `panic=` — c'est un piège connu du portage quigon) ;
* `mtk_wdt.start_timeout=31` : le watchdog est armé tôt, donc un gel avant
  l'userspace provoque un reset propre, qui consomme l'unique essai et rend la main
  au noyau ChromeOS ;
* les trois `*_ignore_unused` : sans eux, le noyau coupe des horloges que le
  firmware a laissées actives et le SoC se fige (leçon quigon) ;
* la racine est désignée **par UUID de partition**, pas par `PARTNROFF` : le noyau
  expérimental n'est pas dans la même position que le noyau ChromeOS.

## 5. Le journal, quand il n'y a pas d'écran

Un noyau expérimental qui échoue n'affiche souvent rien. Deux filets :

1. **pstore/ramoops** : depthcharge décrit une région `reserved-memory/ramoops`
   dans le DT qu'il transmet, à *n'importe quel* noyau. Avec
   `CONFIG_PSTORE_RAM=y`, le journal du noyau expérimental est lisible **après** le
   retour sur le système stable, dans `/sys/fs/pstore/`. C'est le mécanisme que
   quigon utilise, et il fonctionne sur MT8189.
2. **L'écran** si l'affichage est déjà porté (étape 3 de `docs/KERNEL-MAINLINE.md`).

`scripts/kernel-select.sh --log` lit et vide `/sys/fs/pstore`.

## 6. Ce qui n'est jamais touché

| Élément | Statut |
|---|---|
| firmware (RO/GBB, mode développeur) | **jamais** modifié ; seul `crossystem dev_boot_usb=1` est déjà posé par l'installeur |
| eMMC interne / ChromeOS | **jamais** écrit ; `kernel-select.sh` refuse tout disque non-USB |
| partition 1 (noyau ChromeOS) | jamais réécrite ; seules ses priorités GPT changent, et `--restore` les remet |
| partition 2 (système) | jamais écrite par `kernel-select.sh` |

## 7. Procédure pour la carte

```sh
# une fois, à l'installation
sudo bash install/install-usb.sh --kernel-slot   # crée p3 (64 Mio), rien d'autre

# à chaque essai
sudo bash scripts/kernel-select.sh --status
sudo bash scripts/kernel-select.sh --install /chemin/vers/image.fit
sudo bash scripts/kernel-select.sh --arm      # p3 P15/T1, p1 P10
sudo reboot                                    # Ctrl+U, le noyau expérimental est essayé une fois

# si ça démarre : on note, puis on revient volontairement
sudo bash scripts/kernel-select.sh --restore

# si ça ne démarre pas : rien à faire, deux redémarrages suffisent
# (vboot épuise l'essai, ChromeOS reprend), puis :
sudo bash scripts/kernel-select.sh --status
sudo bash scripts/kernel-select.sh --log       # pstore du dernier essai

# abandon définitif
sudo bash scripts/kernel-select.sh --remove    # p3 supprimée, p1 restaurée
```

`--status` affiche, pour chaque partition `kernel` de la clé : index, taille,
priorité, essais, drapeau « successful », et le `compatible` lu dans le FIT quand
`dtc`/`fdtget` est disponible.

## 8. Sources

* Mécanisme boot-once / priorité / tries validé sur MT8189 : notes quigon, § « Stage 0
  progress » — https://github.com/zoan37/lenovo-slim3-chromebook-omarchy/blob/main/notes/mainline-20261009.md
* Empaquetage FIT et configuration `compatible` : `scripts/mainline-pack.sh` de quigon.
* Spécification des champs GPT ChromeOS (`-S`, `-T`, `-P`) : `cgpt(1)`, vboot_reference.
