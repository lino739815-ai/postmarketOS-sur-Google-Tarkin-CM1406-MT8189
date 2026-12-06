# REPORT-PHASE4 — de l'étude quigon au noyau expérimental

> **Historical document.** This records what was decided and built during
> phase 4. It is kept because the reasoning and the measurements are still
> worth reading, but it is **not** the current state of the project and its
> instructions may no longer work. For the current documentation start at
> [../README.md](../README.md) and [INSTALL.md](INSTALL.md).


> Version 1.02, phase 4. Date : 2026-11-29.
> Branche `arena/928e7073-postmarketOS-sur-google-Tarkin`, à partir de `8c569e1`.
>
> **Résultat en une phrase** : la chaîne qui va des sources MT8189 à un noyau
> expérimental est complète, vérifiable et **n'a pas abouti à un noyau**, parce
> que l'environnement de build n'a ni `flex` ni `bison` ; le device tree du
> CM1406 est écrit et validé structurellement, avec chaque valeur de câblage
> tracée au firmware de la machine ; et le GPU reste au verdict **B**.

## 1. Ce qui a été livré

| Livrable demandé | État | Où |
|---|---|---|
| Étude quigon fichier par fichier | **livré** | `docs/QUIGON-ANALYSIS.md` |
| Verdict GPU | **livré : B** | `docs/GPU-COMPATIBILITY.md` |
| Validation du device tree | **livré** | `docs/TARKIN-DT-VALIDATION.md` |
| Document de build | **livré** | `docs/MAINLINE-BUILD.md` |
| Matrice graphique | **livré** | `docs/GRAPHICS-MATRIX.md` |
| Scripts de build/validation | **livrés** (6) | `kernel/mainline/scripts/mainline-*.sh` |
| Tests automatisés | **livrés** (19 cas) | `tests/test-mainline-phase4.sh` |
| Noyau expérimental | **NON produit** — la compilation n'a pas été possible | — |
| Archive versionnée | **NON produite** — pas de noyau, donc rien à archiver | — |

Conformément au brief, aucun noyau n'est annoncé puisque rien n'a compilé, et
aucune archive n'est créée puisqu'il n'y a rien à archiver. Le dépôt ne contient
ni `Image`, ni `.dtb`, ni `.fit` ; un test le vérifie à chaque exécution.

## 2. L'audit initial, et ce qu'il a corrigé

L'audit a été fait avant toute modification, et il a trouvé trois choses que les
rapports précédents affirmaient différemment :

1. **Le GPU n'a pas d'identifiant connu.** `0x9093` est présenté ailleurs comme
   « Mali-G57 » ; le code mainline dit explicitement que les IDs des G57 ne sont
   pas documentés par ARM et varient selon la révision du même modèle. Ce nombre
   n'est donc pas une identité utilisable. Correction appliquée dans le verdict.
2. **Le patch GPU de quigon ne force aucun ID.** Il ajoute une ligne dans
   `dt_match[]`, pas dans la table des `GPU_ID`. La phase 3 décrivait cela comme
   « un compatible ajouté au driver » sans distinguer les deux tables ; la
   différence est maintenant la base du verdict et d'un test.
3. **Les patches quigon ne s'empilent pas.** Trois ruptures de chaîne, mesurables
   par les pré-images de blob git. La phase 3 les traitait comme une pile
   applicable. C'est faux, et c'est écrit.

## 3. Ce qui a été mesuré, et comment

Chaque affirmation de ce rapport a un outil qui la reproduit.

| Mesure | Outil | Résultat |
|---|---|---|
| base des patches quigon | `lib-patchcheck.py --base` | 3 fichiers identiques à master, 20 différents, et ce sont ceux des séries MT8189 → base = arbre avec séries, pas linux-next nu |
| ruptures de chaîne | `lib-patchcheck.py --chain` | **3** (`mtk_crtc.c`, `mtk_wdt.c`, `pcie-mediatek-gen3.c`) |
| provenance des copies | SHA-256 dans `PROVENANCE.txt` | 11/11 patches |
| DTS expérimental | `lib-dts2.py check` | 0 erreur, 3 notes (includes hors dépôt) |
| valeurs de câblage | `lib-dtcompare.py` | 11 faits de carte identiques au firmware, 7 faits SoC identiques à quigon, 8 GPIO vérifiés **par nom** |
| nœuds interdits | `lib-dtcompare.py` | eMMC refusé (testé en l'ajoutant) |
| fiabilité de la configuration | `mainline-config.sh --verify` | 20 symboles, accepte un `.config` complet, rejette s'il en manque un |
| build | `make defconfig` | **échec : `flex` absent** (cause exacte dans `docs/MAINLINE-BUILD.md` §3) |
| tests hors ligne | `tests/run-all.sh` | **13 suites, 0 échec** |

## 4. Le build : ce qui a échoué, précisément

```
$ make ARCH=arm64 CROSS_COMPILE=aarch64-none-linux-gnu- O=/tmp/kout defconfig
/bin/sh: flex: not found
```

`scripts/kconfig/lexer.l` a besoin de `flex`, `parser.y` de `bison`. Aucun des
deux n'est installé sur cette machine. Les contournements ont été examinés et
rejetés (`ply` pour régénérer le lexer, `.config` écrit à la main) : ils
produiraient une configuration qui n'est pas celle du noyau, donc une
reproductibilité de façade. Détail complet dans `docs/MAINLINE-BUILD.md` §3.

Un compilateur croisé a malgré tout été obtenu (`zig cc -target
aarch64-linux-gnu`) et vérifié : un objet compilé ainsi porte `e_machine = 183`.
Cela a permis de tester des hypothèses, pas de produire un noyau — et le document
de build le dit dans ces termes.

**Ce que cela signifie pour le critère de succès** : « une chaîne reproductible
des sources MT8189 jusqu'à un noyau expérimental » est **construite** (les six
scripts, l'ordre, les hashes, les refus) mais **non exercée jusqu'au bout**, et
la dernière étape bloquante n'est pas dans le dépôt : c'est un paquet manquant
sur l'hôte de build. Installer `flex` et `bison` suffit à lever ce blocage
précis ; les autres (rebases, séries vides) sont documentés, pas résolus.

## 5. Le device tree : ce qui est prouvé, ce qui ne l'est pas

**Prouvé** : le fichier est bien formé ; il déclare `google,tarkin` et
`mediatek,mt8189` comme le firmware ; onze faits de câblage (adresse et IRQ du
trackpad, adresse/IRQ/sleeve du codec, adresse de la batterie, rail et GPIO du
panneau, GPIO du rétroéclairage, numéros d'IRQ du GPU) sont identiques au DTS
ChromeOS de la machine ; huit numéros de GPIO portent **le nom que la carte leur
donne** dans sa propre table de 183 entrées ; et les nœuds qui ne doivent pas
être là — eMMC d'abord — sont refusés mécaniquement.

**Non prouvé** : il n'a jamais été compilé (`dtc` indisponible), jamais validé
par schéma (`dt-schema` non installable), jamais démarré. Les trois `#include`
du SoC ne sont pas résolus ici, donc les phandles ne sont pas vérifiés : le
linter le dit au lieu de le taire.

**Décisions assumées, détaillées dans `docs/TARKIN-DT-VALIDATION.md` §4** : pas
de nœud eMMC, pas de driver machine audio (`mt8189-rt5650` n'existe pas), pas de
keymap clavier (celui de quigon taperait faux sur cette matrice), pas de nœud
watchdog (le DTS du Tarkin ne le déclare pas non plus).

## 6. Le GPU : verdict B, et ce que B veut dire

**B — probable, éléments manquants.** La chaîne est complète sur le papier :
`mediatek,mt8189-mali` mappé vers une configuration de plateforme à 2 domaines,
`arm,mali-valhall-jm` en fallback, OPP de la carte, clock MFG avec runtime PM,
alimentation `buck_vgpu`. Quatre éléments manquent, et aucun ne peut être obtenu
sans la machine :

1. le `GPU_ID` réel n'a jamais été lu ;
2. il n'existe pas de binding upstream pour `mediatek,mt8189-mali` ;
3. aucun rendu n'a été testé (pas de noyau, donc pas de contexte Mesa) ;
4. le rail SRAM est figé à 900 mV au lieu d'être couplé — risque de corruption
   silencieuse à fréquence élevée, documenté.

Aucune table d'identifiant n'a été modifiée. Un test échoue si un patch touche
`panfrost_gpu.c`. Aucune promesse de Vulkan n'est faite nulle part.

## 7. Sécurité de démarrage : intacte

Rien n'a changé dans ce domaine, et trois tests le vérifient à chaque exécution :

* le noyau ChromeOS reste le choix par défaut ; le noyau expérimental reste
  désactivé, dans le slot 3 réservé, parqué à la priorité 4 ;
* `scripts/kernel-select.sh` ne peut pas écrire dans le slot 1, ne passe jamais
  `--flags 1`, n'écrit jamais dans un disque interne ;
* le firmware, l'eMMC et les partitions ChromeOS ne sont jamais touchés ; le
  retrait du DTS refuse de supprimer une copie éditée.

La procédure de retour en arrière reste celle de la phase 3
(`docs/BOOT-SELECTION.md`), réversible et documentée, et n'a pas été modifiée.

## 8. Ce qui reste à faire, dans l'ordre

| # | Action | Bloque quoi |
|---|---|---|
| 1 | `apt install flex bison` sur l'hôte de build | tout le build |
| 2 | remplir les 7 fichiers `series/*.series` depuis Patchwork | l'application de la pile |
| 3 | rebaser les 3 patches en rupture de chaîne | `--apply` |
| 4 | compiler, corriger ce que la compilation révèle | tout ce qui suit |
| 5 | booter sur un CM1406 par la procédure USB réversible | les mesures GPU et affichage |

Aucune de ces cinq étapes n'est faisable dans cet environnement, et aucune n'a
été simulée.

## 9. État du dépôt

* 5 commits cohérents sur la branche, du plus ancien au plus récent : patches
  épinglés et preuve de base, device tree + outils, scripts, tests, documents ;
* `tests/run-all.sh` : **13 suites, 0 échec** (dont la nouvelle
  `test-mainline-phase4.sh`, 19 cas) ;
* aucune fonctionnalité de la 1.02 retirée : les suites de structure, boot,
  rootfs, paquets, sessions, audio, réseau et kernel passent sans modification,
  et `VERSION` est inchangé ;
* `dist/` vide, aucun artefact de build dans le dépôt.
