# RAPPORT — Fix détection de la partition kernel ChromeOS (Tarkin CM1406)

## Contexte

Sur l'ASUS CM1406 (plateforme Tarkin, MT8189), la fonction `tarkin_stock_kernel_partition()`
dans `scripts/lib-kernel-recovery.sh` rejetait les partitions kernel valides
(`/dev/mmcblk0p2` pour ROOT-A sur p3, `/dev/mmcblk0p4` pour ROOT-B sur p5)
alors même que le système est bien sur un ChromeOS avec une table de partition
gérée par `cgpt`. Le préflight affichait : `cannot identify the running ChromeOS kernel partition`.

## Cause racine

Deux bugs dans `tarkin_stock_kernel_partition()` :

### 1. Pattern de correspondance avec guillemets littéraux

Le `case` utilisait le motif :

```bash
*\"${KERNEL_TYPE_GUID:-fe3a2a5d-4f32-41a7-b725-accc3285a309}\"*
```

Les `\"` sont des guillemets doubles échappés : le motif exige que la GUID
soit entourée de guillemets littéraux dans la sortie de `cgpt`. Or `cgpt` affiche
la GUID sans guillemets (ex. `FE3A2A5D-4F32-41A7-B725-ACCC3285A309`), donc le
motif ne correspondait jamais et la partition était systématiquement refusée.

### 2. Casse de la GUID non normalisée

`cgpt` affiche les GUID en majuscules (`FE3A2A5D-...`) tandis que la constante
`KERNEL_TYPE_GUID` est en minuscules (`fe3a2a5d-...`). La comparaison `case` de
bash est sensible à la casse, donc même sans les guillemets, l'égalité aurait
échoué.

### 3. Retour chariot non géré

Selon la build de `cgpt`, la sortie peut contenir des `\r` (retour chariot)
en plus des espaces et sauts de ligne, ce qui corrompt la comparaison même
après nettoiement des espaces.

## Correctif appliqué

Dans `scripts/lib-kernel-recovery.sh` :

1. Suppression des `\"` échappés autour de `${KERNEL_TYPE_GUID}` dans le motif
   `case`, remplacé par `*"${KERNEL_TYPE_GUID}"*`.
2. Ajout d'un `tr '[:upper:]' '[:lower:]'` sur la sortie de `cgpt` avant la
   comparaison, pour normaliser la GUID en minuscules.
3. Ajout d'un `guid="${guid%$'\r'}"` pour supprimer tout retour chariot
   résiduel après le nettoiement des espaces.
4. Amélioration du message d'erreur : il affiche désormais à la fois le GUID
   attendu (`KERNEL_TYPE_GUID`) et le GUID retourné par `cgpt`, afin qu'un
   opérateur puisse les comparer caractère par caractère sur le vrai matériel.

La validation stricte de la GUID est préservée : une GUID inconnue ou une
erreur de `cgpt` entraîne toujours un refus avec `rc_fail`.

## Intégration

Le correctif est dans `scripts/lib-kernel-recovery.sh`, qui est sourcé par :
- `install/install-usb.sh` (ligne 66)
- `scripts/chromeos/extract-kernel.sh` (ligne 48)

Les deux utilisent `tarkin_stock_kernel_partition()` depuis la bibliothèque,
donc le correctif s'applique automatiquement aux deux chemins d'installation.

## Tests ajoutés

Six tests dans `tests/test-phase12-recovery.sh`, tous utilisant des mocks
(`rootdev`, `cgpt`) et des fichiers réguliers dans `$TMP` — jamais de vrai
périphérique, jamais d'écriture sur l'eMMC :

| Test | Scénario | Résultat attendu |
|------|----------|-----------------|
| rootdev p3 → kernel p2 (KERN-A) | root p3, cgpt retourne la GUID kernel sur p2 | `/dev/mmcblk0p2` accepté |
| rootdev p5 → kernel p4 (KERN-B) | root p5, cgpt retourne la GUID kernel sur p4 | `/dev/mmcblk0p4` accepté |
| Mauvais type GUID rejeté | cgpt retourne une GUID non-kernel | Refus (rc != 0) |
| Partition root inconnue refusée | root sur p7 (ni p3 ni p5) | Refus (rc != 0) |
| Erreur cgpt interrompt | cgpt quitte en erreur (I/O) | Refus (rc != 0) |
| Message d'erreur affiche les deux GUID | cgpt retourne une mauvaise GUID | Message contient GUID attendu et GUID reçu |

Les tests reproduisent exactement la sortie observée sur le CM1406 :
- `rootdev -s` → `/dev/mmcblk0p3` (ou p5)
- `cgpt show -i 2 -t /dev/mmcblk0` → `FE3A2A5D-4F32-41A7-B725-ACCC3285A309`

## Résultat

Tous les 39 tests de `test-phase12-recovery.sh` passent, y compris les 6 nouveaux
tests de détection kernel. Les 6 suites de tests (structure, error-display,
usb-install-clean, usb-wipe-security, phase13-installer, phase12-recovery) passent
toutes (121 tests au total). Aucune écriture sur l'eMMC ni sur un vrai périphérique
n'est effectuée pendant les tests.
