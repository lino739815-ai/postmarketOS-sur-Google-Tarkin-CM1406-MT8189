# RAPPORT — Fix détection de la partition kernel ChromeOS (Tarkin CM1406)

## Contexte

Sur l'ASUS CM1406 (plateforme Tarkin, MT8189), la fonction `tarkin_stock_kernel_partition()`
dans `scripts/lib-kernel-recovery.sh` rejetait les partitions kernel valides
(`/dev/mmcblk0p2` pour ROOT-A sur p3, `/dev/mmcblk0p4` pour ROOT-B sur p5)
alors même que le système est bien sur un ChromeOS avec une table de partition
gérée par `cgpt`.

## Cause racine

Deux bugs dans `tarkin_stock_kernel_partition()` :

### 1. Pattern de correspondance avec guillemets littéraux

Le `case` utilisait le motif :

```bash
*\"${KERNEL_TYPE_GUID:-fe3a2a5d-4f32-41a7-b725-accc3285a309}\"*
```

Les `\"` sont des guillemets doubles échappés : le motif exige que la GUID
soit entourée de guillemets littéraux dans la sortie de `cgpt`. Or `cgpt` affiche
la GUID sans guillemots (ex. `FE3A2A5D-4F32-41A7-B725-ACCC3285A309`), donc le
motif ne correspondait jamais et la partition était systématiquement refusée.

### 2. Casse de la GUID non normalisée

`cgpt` affiche les GUID en majuscules (`FE3A2A5D-...`) tandis que la constante
`KERNEL_TYPE_GUID` est en minuscules (`fe3a2a5d-...`). La comparaison `case` de
bash est sensible à la casse, donc même sans les guillemets, l'égalité aurait
échoué.

## Correctif appliqué

Dans `scripts/lib-kernel-recovery.sh` :

1. Suppression des `\"` échappés autour de `${KERNEL_TYPE_GUID}` dans le motif
   `case`, remplacé par `*"${KERNEL_TYPE_GUID}"*`.
2. Ajout d'un `tr '[:upper:]' '[:lower:]'` sur la sortie de `cgpt` avant la
   comparaison, pour normaliser la GUID en minuscules.
3. Conservation du nettoyage des espaces blancs (déjà présent) autour de la
   sortie de `cgpt`.

La validation stricte de la GUID est préservée : une GUID inconnue ou une
erreur de `cgpt` entraîne toujours un refus avec `rc_fail`.

## Tests ajoutés

Cinq tests dans `tests/test-phase12-recovery.sh`, tous utilisant des mocks
(`rootdev`, `cgpt`) et des fichiers réguliers dans `$TMP` — jamais de vrai
périphérique, jamais d'écriture sur l'eMMC :

| Test | Scénario | Résultat attendu |
|------|----------|-----------------|
| rootdev p3 → kernel p2 (KERN-A) | root p3, cgpt retourne la GUID kernel sur p2 | `/dev/mmcblk0p2` accepté |
| rootdev p5 → kernel p4 (KERN-B) | root p5, cgpt retourne la GUID kernel sur p4 | `/dev/mmcblk0p4` accepté |
| Mauvais type GUID rejeté | cgpt retourne une GUID non-kernel | Refus (rc != 0) |
| Partition root inconnue refusée | root sur p7 (ni p3 ni p5) | Refus (rc != 0) |
| Erreur cgpt interrompt | cgpt quitte en erreur (I/O) | Refus (rc != 0) |

Les tests reproduisent exactement la sortie observée sur le CM1406 :
- `rootdev -s` → `/dev/mmcblk0p3` (ou p5)
- `cgpt show -i 2 -t /dev/mmcblk0` → `FE3A2A5D-4F32-41A7-B725-ACCC3285A309`

## Résultat

Tous les 38 tests de `test-phase12-recovery.sh` passent, y compris les 5 nouveaux
tests de détection kernel. Aucune écriture sur l'eMMC ni sur un vrai périphérique
n'est effectuée pendant les tests.
