# Chaîne de démarrage : ce qui est vérifié, et ce qui ne peut pas l'être ici

Ce document accompagne [PHASE11-VBOOT.md](PHASE11-VBOOT.md) (en anglais, pour
les détails techniques). Il est écrit pour être lu avant de graver une clé.

---

## 1. Le point qui a changé

Jusqu'à la phase 10, la CI construisait une image contenant un faux noyau :
4 Mio de zéros avec la bonne signature (`ARMd`) à l'offset 56. Cette image avait
la bonne table de partitions, le bon type de partition et le bon nombre magique
au bon endroit — et elle ne pouvait pas démarrer. Un nombre magique ne
remplace pas une signature vboot, et Depthcharge vérifie la signature **avant**
de regarder le nombre magique.

C'est corrigé. Aujourd'hui :

- **sans partition noyau fournie, aucune image n'est construite.** La CI publie
  le rootfs, la description FIT et sa validation, plus un fichier
  `NO-IMAGE.txt` qui dit ce qui manque ;
- **avec une partition noyau fournie, elle est vérifiée avant tout le reste.**
  Si la vérification échoue, la CI s'arrête là. Il n'y a aucun moyen de la
  forcer à construire une image non signée.

## 2. Pourquoi la CI ne peut pas la fabriquer

Sur un Chromebook, le firmware ne lance pas « un noyau ». Il lance une
**partition noyau ChromeOS**, dans cet ordre :

1. il vérifie le *keyblock* avec une clé qu'il possède déjà ;
2. avec la clé de données que ce keyblock contient, il vérifie le *préambule* ;
3. avec la même clé, il vérifie le noyau lui-même ;
4. seulement ensuite il lit la ligne de commande et passe la main au noyau.

Le keyblock doit être signé par les devkeys de la machine. Elles sont sur le
Chromebook, dans `/usr/share/vboot/devkeys/`. Elles ne sont pas dans ce dépôt et
ne doivent pas y être. **Il n'existe donc aucun moyen, ici, de produire une
partition noyau que cette machine acceptera.**

## 3. Ce que vous avez à faire sur le Chromebook

En mode développeur, depuis VT2 :

```sh
# 1. récupérer la partition noyau d'origine (l'entrée du repack, pas la sortie)
sudo dd if=/dev/mmcblk0p2 of=/var/tmp/stock.bin bs=1M

# 2. la réemballer avec la nouvelle ligne de commande et la re-signer
#    ATTENTION : /dev/sdX est la clé USB, jamais le disque interne
sudo bash scripts/set-cmdline.sh /dev/sdX --normal
```

`--flags 0` est obligatoire. Avec `--flags 0x1`, cette carte se figent juste
après « jumping to kernel ».

Récupérez ensuite la partition vérifiée depuis la clé et donnez-la à la CI
(champ `kernel_blob`). C'est la seule entrée qui permet à la CI de produire une
image.

## 4. Ce que les tests prouvent, et ce qu'ils ne prouvent pas

**Prouvé, ici, hors matériel :** le format est celui du firmware ; le
vérificateur accepte les données de test officielles de vboot
(`kernel_part.bin`) et refuse 18 cas de figure différents, chacun ayant son
test ; l'installeur refuse de copier une partition p1 qui ne vérifie pas.

**Pas prouvé :** qu'un noyau démarre sur une CM1406. La phrase « postmarketOS
n'a jamais démarré sur une CM1406 » reste vraie, et aucun test hors matériel ne
la changera.

Un point subtil : même avec un blob parfaitement signé, aucun outil lancé hors
de la machine ne peut vérifier que le firmware de **votre** Chromebook fait
confiance à la clé qui a signé ce blob. C'est une propriété de la machine.
Si la clé n'est pas la bonne, tous les contrôles passent et la carte refuse
quand même de démarrer.

## 5. Où aller ensuite

- `PHASE9-BOOT.md` — la procédure physique complète, avec ce qu'il faut
  relever avant et après.
- `EMMC_INSTALLATION.md` — installer sur la mémoire interne, en sachant que
  c'est irréversible.
- `PHASE11-VBOOT.md` — le format exact, octet par octet, et pourquoi.
