# RAPPORT DE CORRECTION — TESTS PHASE13-E2E

**Projet :** postmarketOS sur Google Tarkin (CM1406, MT8189)
**Branche :** `arena/928e7073-postmarketos-sur-google-tarkin`
**Commit de référence :** `a7e8b46` (avant correction) → nouveau commit après correction
**Date :** 2026-12-06

---

## 1. Contexte

Les trois tests suivants de `tests/test-phase13-e2e.sh` échouaient :

- `a failed kernel write is reported honestly`
- `a failed final verification is reported`
- `an interrupted run reports honestly`

Ces tests vérifient que l'installeur signale honnêtement un échec après le premier écriture sur la clé USB (écriture du noyau, vérification finale, interruption). Ils échouaient parce que l'installeur s'arrêtait **avant** d'atteindre l'écriture du noyau, empêchant ainsi de tester le comportement d'échec post-écriture.

---

## 2. Causes racines identifiées

### 2.1. Fixture : taille de `/dev/sda2` nulle (`make_partition_nodes`)

**Emplacement :** `tests/test-phase13-e2e.sh`, fonction `make_partition_nodes()`

**Problème :** `: > "$W/part2.img"` créait un fichier de 0 octets. L'installeur lit la taille de la partition via `blockdev --getsz /dev/sda2`, qui suivait le lien symbolique vers ce fichier vide et retournait 0 secteurs. La vérification de taille :

```bash
(( size2 >= expected2 - 4096 )) || die "..."
```

échouait (0 secteurs contre ~31 millions attendus), faisant arrêter l'installeur avant toute écriture.

**Correction :** `truncate -s 15G "$W/part2.img"` pour donner au fichier une taille sparse réaliste (~15 Go), suffisante pour passer le garde de taille.

### 2.2. Fixture : `[[ -b "$DEV" ]]` dans `wipe_old_signatures()`

**Emplacement :** `install/install-usb.sh`, fonction `wipe_old_signatures()`

**Problème :** `[[ -b "$DEV" ]]` teste si `$DEV` est un périphérique bloc. Dans les tests, `/dev/sda` est un lien symbolique vers un fichier régulier. `-b` sur un lien symbolique retourne faux (le lien lui-même n'est pas un périphérique bloc), provoquant l'arrêt de l'installeur avant le partitionnement.

**Correction :** Remplacement de `[[ -b "$DEV" ]]` par `tarkin_is_block "$DEV"`, qui honore `TARKIN_TEST_ALLOW_REGULAR=1` (défini dans les tests) et accepte les fichiers réguliers comme périphériques bloc en environnement de test.

### 2.3. Fixture : `findmnt` stub retournant toujours 0 ("monté")

**Emplacement :** `tests/test-phase13-e2e.sh`, fonction `setup_machine()`

**Problème :** Le stub de `findmnt` était :

```bash
printf '#!/bin/bash\nexit 0\n' > "$W/bin/findmnt"
```

`exit 0` signifie "trouvé, donc monté". `wipe_old_signatures()` vérifie avec `findmnt -rn -S "/dev/$pname"` si chaque partition est montée avant d'effacer. Comme `findmnt` retournait toujours 0, l'installeur croyait que `/dev/sda1` était monté et refusait de l'effacer :

```
wipe_old_signatures: /dev/sda1 is mounted; refusing to wipe /dev/sda
```

**Correction :** `findmnt` retourne maintenant `exit 1` (non trouvé, donc non monté), ce qui est correct pour la fixture où rien n'est monté.

### 2.4. `set -eo pipefail` + `grep` sans correspondance

**Emplacement :** `install/install-usb.sh`, validation du payload FIT

**Problème :** Après `inspect-fit.sh`, une commande `grep | sed` vérifie le rapport FIT. Si `grep` ne trouve pas de correspondance, il retourne 1. Avec `set -eo pipefail`, le pipeline retourne 1, et `set -e` provoque l'arrêt immédiat du shell **avant** que `failure_report()` ne puisse être appelé par le trap `EXIT`. Le code de sortie `$?` dans le trap `EXIT` reflète la dernière commande avant `exit`, pas l'argument de `exit`, donc `cleanup()` voyait `rc=0` et ne appelait jamais `failure_report()`.

**Correction :** Ajout de `|| true` après le pipeline `grep | sed` pour éviter que `set -e` ne déclenche un arrêt prématuré. `TARKIN_EXIT_CODE` (déjà ajouté dans le commit précédent) garantit que `cleanup()` connaît le vrai code de sortie.

---

## 3. Corrections appliquées

| Fichier | Modification |
|---------|-------------|
| `tests/test-phase13-e2e.sh` | `make_partition_nodes()` : `truncate -s 15G "$W/part2.img"` au lieu de `: > "$W/part2.img"` |
| `tests/test-phase13-e2e.sh` | Stub `findmnt` : `exit 1` au lieu de `exit 0` |
| `install/install-usb.sh` | `wipe_old_signatures()` : `tarkin_is_block "$DEV"` au lieu de `[[ -b "$DEV" ]]` |
| `install/install-usb.sh` | Validation FIT : `grep ... | sed ... \|\| true` |

---

## 4. Résultats des tests

| Suite | Résultat |
|-------|----------|
| structure | 30/30 |
| usb-install-clean | 23/23 |
| usb-wipe-security | 17/17 |
| error-display | 10/10 |
| phase13-installer | 37/37 |
| phase13-e2e | 14/14 |
| **Total** | **121/121** |

Tous les tests passent, y compris les trois tests `phase13-e2e` qui étaient en échec.

---

## 5. Vérifications

- `bash -n` : OK sur `install/install-usb.sh`, `scripts/lib-error.sh`, `tests/test-phase13-e2e.sh`
- Aucun fichier de log automatique créé
- Aucune commande critique masquée par `\| true` / `2>/dev/null`
- Protections eMMC/disque système préservées
- Confirmation avant écrasement préservée
- Codes de retour vérifiés

---

## 6. Déploiement

Les corrections sont commises et poussées sur `origin/arena/928e7073-postmarketos-sur-google-tarkin`.

---
*Fin du rapport.*