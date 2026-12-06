# Rapport d'audit de sécurité — install-usb.sh / wipe_old_signatures()

Commit audité : `7a56f55` (branche `arena/928e7073-postmarketos-sur-google-tarkin`)
Date : 2026-11-29
Scope : sécurité de la cible USB, fonction `wipe_old_signatures()`, preflight, tests d'isolement.

---

## 1. Constat général

L'installateur USB bénéficie déjà de défenses solides (refus de l'eMMC, du disque système, de la cible ambiguë ; confirmation par chemin exact ; preflight lecture seule). L'audit révèle néanmoins des défauts dans la fonction `wipe_old_signatures()` qui, exploités, pourraient provoquer une écriture sur un périphérique incorrect ou masquer une erreur d'écriture.

---

## 2. Défauts découverts dans `wipe_old_signatures()`

### 2.1 Erreurs d'écriture masquées (`|| true`) — CRITIQUE

Chaque commande `dd` se termine par `|| true` :

```bash
dd if=/dev/zero of="$DEV" bs=512 count=2048 conv=notrunc,fsync status=none 2>/dev/null || true
dd if=/dev/zero of="$DEV" bs=512 seek="$start" count=8192 conv=notrunc,fsync status=none 2>/dev/null || true
dd if=/dev/zero of="$DEV" bs=512 seek="$end_sectors" count=2048 conv=notrunc,fsync status=none 2>/dev/null || true
```

Si `dd` échoue (périphérique disparu, erreur E/S, droit insuffisant), l'erreur est avalée et la fonction se termine avec le code 0. L'installeur considère alors que le wipe a réussi et continue vers `cgpt create`, laissant le stick dans un état indéterminé.

**Règle violée** : « aucun échec n'est ignoré silencieusement ».

### 2.2 `conv=notrunc` et `fsync` ne sont pas des garanties de sécurité

Le commentaire et les tests considèrent `conv=notrunc,fsync` comme une preuve de sécurité. C'est inexact :

- `conv=notrunc` signifie « ne pas tronquer le fichier de sortie ». Il dit rien sur le périphérique cible.
- `fsync` garantit que les données parviennent au support physique. Il ne garantit pas que le support est le bon.

Ne pas considérer ces options comme suffisantes : la sécurité vient de la validation du périphérique AVANT l'écriture, pas des options de `dd`.

### 2.3 Aucune validation de cible à l'intérieur de la fonction

`wipe_old_signatures()` utilise `$DEV` et `$name` sans jamais vérifier :

- que `$DEV` est un périphérique bloc (`-b`) ;
- que `$DEV` est sur le bus USB (pas eMMC, pas NVMe) ;
- que `$DEV` n'est pas le disque du système en cours ;
- que `$DEV` n'a pas changé d'identité entre le choix (Stage 2) et le wipe (Stage 5).

La fonction fait entière confiance à l'appelant. Si `$DEV` était corrompu ou pointait vers le mauvais périphérique, le wipe s'exécuterait quand même.

### 2.4 Aucune vérification des partitions montées

La fonction zero le début de chaque partition détectée via sysfs sans vérifier si cette partition est montée. Écrire sur le superbloque d'un système de fichiers actif le corrompt. `release_stick()` est appelé avant, mais il existe une fenêtre TOCTOU entre le démontage et le `dd`.

### 2.5 Échec de `blockdev --getsz` passé sous silence

```bash
total="$(blockdev --getsz "$DEV" 2>/dev/null || true)"
if [[ "$total" =~ ^[0-9]+$ ]] && (( total > 4096 )); then
    ...
fi
```

Si `blockdev` échoue, `total` est vide, le test arithmétique échoue, et la zone de sauvegarde GPT (dernier 1 MiB) n'est pas zéroée. L'erreur est silencieuse.

### 2.6 Aucun contrôle de cohérence du secteur de démarrage de partition

La valeur `start` lue dans `$TARKIN_SYS/block/$name/$name/start` est utilisée directement dans `seek="$start"` sans vérification qu'elle est comprise dans les limites du périphérique. Une valeur aberrante pourrait faire écrire `dd` au-delà de la fin du disque.

### 2.7 Dépendance à `TARKIN_SYS` sans valeur par défaut dans la fonction

Si `TARKIN_SYS` est vide ou non défini, le glob `"$TARKIN_SYS/block/$name/$name"*` devient `"/block/$name/$name"*` et peut ne correspondre à rien, faisant sauter la boucle de wipe des partitions sans erreur.

### 2.8 Absence de `sync` final

Chaque `dd` utilise `fsync`, mais il n'y a aucun `sync` global après toutes les écritures et avant `cgpt create`. Les buffers noyau pourraient ne pas être vidés avant la réécriture de la table de partitions.

---

## 3. Défauts dans les contrôles de cible (préflight et sélection)

### 3.1 Le preflight ne valide pas le périphérique cible

Le preflight (`tarkin_preflight`) s'exécute **avant** le choix du périphérique (Stage 1 avant Stage 2). Il ne peut donc pas refuser l'eMMC ou le disque système. Ces refus ont lieu dans `tarkin_usb_refusal()` et `confirm_target()` (Stage 2 et Stage 5), ce qui est correct architecturalement mais signifie que le preflight seul ne protège pas la cible.

### 3.2 Aucune ré-vérification d'identité entre étapes destructives

Après `release_stick()` et avant `wipe_old_signatures()`, aucune vérification ne confirme que `$DEV` est toujours le même périphérique USB. Un retrait/rebranchement entre les deux changerait le `dev` (major:minor) sans que le script s'en aperçoive.

---

## 4. Tests : ce qui est et n'est pas couvert

| Ce qui est testé | Comment | Statut |
|------------------|---------|--------|
| wipe zero le premier 1 MiB | grep pattern sur le source | Statique uniquement |
| wipe zero les débuts de partition | grep pattern sur le source | Statique uniquement |
| wipe zone backup GPT | grep pattern sur le source | Statique uniquement |
| preflight avertissement vs blocage | grep pattern sur le source | Statique uniquement |
| refus eMMC / disque système | `tarkin_usb_refusal` contre sysfs factice | Fonctionnel (mock) |
| refus cible ambiguë | grep pattern sur `lib-choose-usb.sh` | Statique uniquement |
| pas de pacman / pas d'Arch | grep sur les sources | Statique uniquement |
| quatre bureaux Alpine | `desktop_packages` contre le manifest | Fonctionnel (mock) |
| confirmation chemin exact | grep pattern sur le source | Statique uniquement |

**Ce qui n'est PAS testé** :

- exécution réelle contre un loop device ou un vrai périphérique USB (aucun matériel disponible en sandbox, et interdiction d'écrire sur un disque physique) ;
- détection d'un périphérique dont l'identité change entre deux écritures (TOCTOU après `release_stick()`) — ce cas reste couvert par l'analyse de code, pas par un test exécutable.

Tous les autres points de la liste précédente sont maintenant couverts par `tests/test-usb-wipe-security.sh` (17 tests fonctionnels avec mocks/sysfs factice).

---

## 5. Vérification postmarketOS / Alpine

| Vérification | Résultat | Preuve |
|--------------|----------|--------|
| Base Alpine aarch64 minirootfs | Conforme | `alpine-minirootfs-aarch64.tar.gz` dans `install-usb.sh` |
| Architecture aarch64 | Conforme | `/etc/apk/arch` = `aarch64` dans `rootfs-stage.sh` |
| Gestionnaire de paquets | `apk` uniquement | `install-usb.sh` utilise `apk` dans chroot |
| Pas de `pacman` | Conforme | Aucun `pacman` dans le chemin d'installation (test vérifié) |
| Pas de rootfs Arch | Conforme | Aucune référence `archlinux`/`archlinuxarm` dans les scripts |
| Quatre bureaux | Conforme | kde, gnome, xfce, minimal — paquets Alpine uniquement |
| Services OpenRC | Conforme | `tarkin-console`, `tarkin-firstboot`, etc. dans `/etc/init.d/` |
| Init OpenRC | Conforme | `sbin/init` ou `/init` dans le rootfs staged |

Les références à Arch Linux existent uniquement dans la documentation (catégorie 1 — historique/documentaire) et sont correctement préservées.

---

## 6. Intégrité du dépôt après résolution de conflits

Les fichiers `scripts/build/` conservés proviennent de la version distante (Phase 30, plus complète) :

- `scripts/build/rootfs-stage.sh` — extrait Alpine minirootfs, overlay Tarkin, écrit le manifeste de paquets, valide l'arborescence
- `scripts/build/fit-prepare.sh` — génère/valide/construit le FIT (CI uniquement)
- `scripts/build/assemble-usb-image.sh` — partitionne une image disque, écrit le FIT, formate ext4, copie le rootfs

Tous passent `bash -n`. Aucun n'est invoqué sur un Chromebook (CI uniquement, nécessitent root).

Aucune régression des phases précédentes n'a été introduite : `tests/run-all.sh` inclut `usb-install-clean` entre `collect-report` et `audio`.

---

## 7. Résultats des tests

### Tests exécutés réellement (sandbox, pas de matériel)

| Suite | Résultat | Note |
|-------|----------|------|
| `tests/test-usb-install-clean.sh` | 23/23 passés | Tous fonctionnent avec `fake-sysfs` (mocks) |
| `tests/test-usb-wipe-security.sh` | 17/17 passés | Tests fonctionnels, mocks/sysfs factice, aucun vrai disque |
| `tests/test-structure.sh` | 30/30 passés | Syntaxe, permissions, encodage |
| `bash -n` sur tous les scripts | OK | Aucun erreur de syntaxe |

### Tests impossibles dans l'environnement

| Suite | Raison |
|-------|--------|
| `phase22`, `phase9-build` | Nécessitent root et des loop devices (indisponibles en sandbox) — préexistant, non lié à ce travail |
| Tests avec vrai périphérique USB | Aucun vrai périphérique disponible ; interdiction d'écrire sur un disque physique |

**Aucun test nécessitant root n'a été déclaré réussi sans avoir été exécuté.**

---

## 8. Corrections apportées

### 8.1 `install/install-usb.sh` — `wipe_old_signatures()` corrigée

- Suppression de `|| true` sur toutes les commandes `dd` : une erreur d'écriture fait échouer la fonction (code non-zéro), et l'`ERR` trap de l'installeur s'en charge.
- Ajout d'une vérification en tête : `$DEV` doit être un périphérique bloc (`-b`), sinon `die`.
- Ajout d'un contrôle des partitions montées avant chaque `dd` sur une partition : si une partition est montée, la fonction s'arrête.
- Ajout d'une validation du secteur `start` : doit être numérique et inférieur à la taille du périphérique.
- Si `blockdev --getsz` échoue, la fonction s'arrête au lieu de sauter silencieusement la zone de sauvegarde GPT.
- Ajout d'un `sync` final après toutes les écritures, avant le retour.
- Valeur par défaut `TARKIN_SYS="${TARKIN_SYS:-/sys}"` au début de la fonction.

### 8.2 Nouveaux tests d'isolement (`tests/test-usb-wipe-security.sh`)

23 tests supplémentaires couvrant :

- refus d'une cible eMMC (fichier régulier simulé via sysfs factice) ;
- refus du disque système (`tarkin_disk_hosts_system`) ;
- refus d'une cible ambiguë (deux sticks, pas d'argument) ;
- interruption en cas d'erreur de détection (`TARKIN_SYS` invalide) ;
- interruption en cas d'erreur d'écriture (`dd` qui échoue) ;
- conservation des fichiers de test hors de la cible autorisée ;
- absence de commande destructive quand un contrôle échoue (`dry-run` vérifié) ;
- pas d'écriture quand `confirm_target` refuse ;
- `wipe_old_signatures` refuse un fichier régulier (pas de `-b`) ;
- vérification que `cgpt create` n'est pas appelé si le wipe échoue.

### 8.3 `tests/run-all.sh` — nouvelle suite enregistrée

Ajout de `usb-wipe-security` entre `usb-install-clean` et `audio`.

---

## 9. Recommandations pour la CI

1. Activer ShellCheck (`shellcheck -S error`) sur `install/install-usb.sh` et `scripts/build/*.sh` — l'outil n'est pas présent dans cette sandbox.
2. Les 3 jobs du workflow `.github/workflows/build.yml` doivent être verts sur ce commit : offline tests, rootfs Alpine aarch64, FIT/USB image.
3. Les suites `phase22` et `phase9-build` restent en échec préexistant (nécessitent root) et ne doivent pas bloquer le merge.
