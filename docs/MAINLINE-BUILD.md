# MAINLINE-BUILD — construire, et échouer proprement

> Ce document décrit la chaîne de build expérimentale : ce qu'elle exige, ce
> qu'elle vérifie, et **tous** les échecs rencontrés, avec leur cause exacte.
>
> Rien dans ce dépôt ne contient de noyau compilé : aucun build n'a abouti sur la
> machine où ce travail a été fait. Ce n'est pas une omission, c'est un résultat.

## 1. Les cinq scripts, dans l'ordre

| Script | Rôle | Échoue quand |
|---|---|---|
| `kernel/mainline/scripts/mainline-fetch.sh` | clone la base épinglée, télécharge les séries, hache tout | la version de la base n'est pas celle annoncée ; git.kernel.org injoignable |
| `kernel/mainline/scripts/mainline-patch.sh` | applique la pile dans l'ordre de `patches/ORDER.md` | hash ≠ provenance ; rupture de chaîne ; hunk interdit |
| `kernel/mainline/scripts/mainline-config.sh` | `defconfig` + fragment, puis vérification | `flex`/`bison` absents ; symbole requis absent |
| `kernel/mainline/scripts/mainline-dts-install.sh` | copie le DTS Tarkin dans l'arbre et l'ajoute au Makefile | le DTS local a été modifié après installation (refus de supprimer) |
| `kernel/mainline/scripts/mainline-build.sh` | `Image` + `dtbs`, journal complet | config incomplète ; erreur de compilation (cause citée) ; artefact absent malgré un rc 0 |
| `kernel/mainline/scripts/mainline-check.sh` | accepte ou rejette la chaîne et les artefacts | un artefact n'est pas ce qu'il prétend être |

Le parcours nominal :

```sh
export TARKIN_ML_BUILD_ROOT=$HOME/tarkin-kernel
kernel/mainline/scripts/mainline-fetch.sh   --fetch      # base + séries
kernel/mainline/scripts/mainline-patch.sh   --check      # ce qui manque, ce qui casse
kernel/mainline/scripts/mainline-patch.sh   --apply -y   # refuse tant que la chaîne casse
kernel/mainline/scripts/mainline-config.sh  --prepare
kernel/mainline/scripts/mainline-dts-install.sh --install
kernel/mainline/scripts/mainline-build.sh   --build
kernel/mainline/scripts/mainline-check.sh   --all
```

À tout moment, `--check` répond sans rien modifier. C'est la commande à lancer
avant de croire un état.

## 2. Prérequis, et comment ils sont vérifiés

| Outil | Pourquoi | Vérifié par |
|---|---|---|
| `git` | clone de la base, `git am` des séries | `mainline-fetch.sh` |
| `flex`, `bison` | `scripts/kconfig` | `mainline-config.sh`, nommés s'ils manquent |
| `curl` | séries Patchwork | `mainline-fetch.sh` |
| `patch` | pile locale, avec `--forward` | `mainline-patch.sh` |
| un compilateur croisé `aarch64-*-gcc` | compiler l'arm64 | `mainline-config.sh` (préflight) |
| `python3` | les trois vérificateurs | tous les scripts |
| disque | ~2 Go pour l'arbre + ~3 Go pour `out/` | — |

Sur un hôte arm64 natif : `TARKIN_ML_CROSS_COMPILE=''`.
Sur x86_64 : `TARKIN_ML_CROSS_COMPILE=aarch64-none-linux-gnu-` (ou
`aarch64-linux-gnu-`, les deux sont acceptés puisque c'est la variable qui fait
foi).

## 3. L'échec qui bloque tout ici : `flex`

Commande, reproduite sur un arbre Linux 6.6 complet puis sur la cible 7.3 :

```
$ make ARCH=arm64 CROSS_COMPILE=aarch64-none-linux-gnu- O=/tmp/kout defconfig
  HOSTCC  scripts/kconfig/conf.o
  ...
/bin/sh: flex: not found
make[2]: *** [scripts/Makefile.host:114: scripts/kconfig/lexer.lex.c] Error 127
make[1]: *** [Makefile:664: /tmp/kout/.config] Error 2
```

**Cause exacte** : `scripts/kconfig/lexer.l` est traduit par `flex` et
`parser.y` par `bison` ; ni l'un ni l'autre n'est présent sur cette machine, et le
générateur de kconfig n'a pas d'alternative.

**Ce qui a été tenté, et pourquoi ça ne suffit pas** :

| Tentative | Résultat |
|---|---|
| `pip download ply`, régénérer `lexer.lex.c` et `parser.tab.c` | écarté : produire un kconfig non standard invaliderait la reproductibilité ; un `.config` engendré par un parseur réécrit n'est pas le `.config` du noyau |
| utiliser un `.config` fourni à la main | rejeté : `olddefconfig` ne peut pas tourner, donc les dépendances (`depends on`) ne sont pas résolues et la config est un mensonge |
| compiler sans `defconfig` (`make Image` sur une config existante) | impossible sans `syncconfig`, qui appelle le même binaire |

**Conséquence, à assumer** : aucun `.config` n'a été produit, aucun `Image`,
aucun DTB. Les scripts le disent au lieu de le contourner :
`mainline-config.sh --prepare` échoue avec le message ci-dessus, et
`mainline-check.sh --artifacts` retourne **78** (skip), jamais 0.

**Pour aller plus loin** : `apt-get install flex bison` sur l'hôte de build, puis
relancer. Rien d'autre ne change.

## 4. Le compilateur croisé

Aucun `aarch64-*` n'était installé. Un jeu d'outils AArch64 a été obtenu autrement
— le `ziglang` de PyPI fournit `zig cc -target aarch64-linux-gnu` et un `lld` —
et un wrapper a été posé (`/tmp/bin/aarch64-none-linux-gnu-gcc` → `zig cc ...`).
Ce qui a été **mesuré** : un objet compilé ainsi porte `e_machine = 183`
(`EM_AARCH64`). Ce qui n'a **pas** été mesuré : que ce jeu d'outils produise un
noyau lié comme le ferait une toolchain GNU (sysroot, `libgcc`, attributs de
section). Ce n'est donc pas une recommandation : c'est ce qui a permis de
vérifier des hypothèses de compilation, et c'est documenté parce que c'est vrai.

Pour la chaîne officielle : `aarch64-linux-gnu-gcc` d'une distribution, ou LLVM
avec `CROSS_COMPILE=llvm-` et `LLVM=1` (à documenter quand ça aura été essayé).

## 5. Ce qu'il faut s'attendre à voir casser, et où

Ce sont des prédictions fondées sur la lecture des patches, pas des observations.
Elles sont là pour que le premier build ne soit pas une surprise.

| # | Symptôme attendu | Cause | Signal |
|---|---|---|---|
| 1 | `patch` refuse `mainline-mtk-crtc-route-priv.patch` | rupture de chaîne mesurée (`docs/QUIGON-ANALYSIS.md` §2) | `mainline-patch.sh --check` le dit **avant** |
| 2 | idem pour `wdt-stop-in-sleep` | idem | idem |
| 3 | conflit sur `pcie-mediatek-gen3.c` | deux patches, deux bases | idem |
| 4 | `mt8189-quigon-*.dts` en échec | hunks d'une autre carte | `--no-dts` les exclut |
| 5 | `mtk-smi.c` introuvable | chemin déplacé (`drivers/memory/mediatek/`) | le patch doit être rebasé sur le nouveau chemin |
| 6 | `CLK_MFG_BG3D` non défini | série 20-clocks absente | `ORDER.md` : elle est avant |
| 7 | `mt8189.dtsi` introuvable | série 10-dtsi absente | `mainline-dts-install.sh` l'annonce |
| 8 | `dtc` : `google,tarkin` pas dans un schéma | conforme : le binding n'existe pas | `dtbs_check` seulement, pas `dtbs` |

## 6. Reproductibilité : ce qui est épinglé, et ce qui ne l'est pas

| Objet | Épinglé par | Limite |
|---|---|---|
| les 11 patches locaux | SHA-256 dans `PROVENANCE.txt`, vérifié à chaque `--check` | — |
| les DTS de référence | SHA-256 dans l'en-tête + blob git | — |
| les séries upstream | URL dans `series/*.series` + `SHA256SUMS` généré au téléchargement | les URL Patchwork pointent une révision ; si elle est retirée, le hash échoue et le build s'arrête — c'est voulu |
| la base | nom de tag + contrôle de version dans le `Makefile` | un tag linux-next quotidien peut disparaître ; **ce cas doit être traité comme une erreur, pas contourné** |
| le DTS Tarkin | SHA-256 enregistré dans l'arbre à l'installation | — |

Ce qui n'est pas reproductible et qu'il faut savoir : les séries sont **vides**
dans ce dépôt (`series/*.series`, 0 URL). Elles doivent être remplies depuis
Patchwork, et ce choix est délibéré : figer une URL de révision donne une fausse
impression de stabilité, alors que la liste des séries, elle, est stable. Voir
`kernel/mainline/series/00-upstream.README.md`.

## 7. Journalisation

Chaque script écrit un journal horodaté dans
`$TARKIN_ML_ART/logs/`, et `mainline-build.sh --log` affiche le dernier. En cas
d'échec de compilation, le script extrait **la première ligne d'erreur réelle**
du journal (pas un résumé), et la cite sur la sortie d'erreur avec le chemin du
journal complet. C'est la règle du brief : documenter la cause exacte, ne pas la
masquer.
