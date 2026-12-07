# RAPPORT — Comparaison avec codebutnotnerd/boot-arch-linux-on-CM1406

## Fichiers de référence examinés

| Fichier | URL | Ce qui a été examiné |
|---------|-----|---------------------|
| `scripts/lib-chromeos.sh` | https://github.com/codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh/blob/main/scripts/lib-chromeos.sh | `KERNEL_TYPE_GUID`, `tarkin_part()`, détection du stick Tarkin |
| `install/install-usb.sh` | https://github.com/codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh/blob/main/install/install-usb.sh | Détection de la partition kernel (lignes 221-227), repack, GPT |
| `docs/PHASE12-REFERENCE-AUDIT.md` | Workspace local | Audit déjà réalisé lors de la phase 12 |
| `docs/PHASE12-ON-DEVICE.md` | Workspace local | Chaîne d'installation sur le Chromebook |

## Méthode exacte de codebutnotnerd

Le reference récupère la partition kernel du système en cours comme suit
(`install/install-usb.sh`, lignes 221-227) :

```sh
running_disk="$(rootdev -s -d)"
running_root="$(rootdev -s)"
root_num="${running_root##*[!0-9]}"
[[ "$root_num" == 3 || "$root_num" == 5 ]] || die "Unexpected ChromeOS root partition: $running_root (expected p3 or p5)."
kern_num=$((root_num - 1))
part_kern="$(tarkin_part "$running_disk" "$kern_num")"
[[ -b "$part_kern" ]] || die "Active ChromeOS kernel partition not found: $part_kern"
```

Points clés :

1. **rootdev** pour le disque et la partition racine, jamais de valeur en dur.
2. **Dernier chiffre** de la partition racine (`root_num`) : doit être 3 ou 5.
3. **Numéro kernel** = `root_num - 1` (p3 → p2, p5 → p4).
4. **`tarkin_part(disk, kern_num)`** construit le chemin :
   - Si le disque se termine par un chiffre (mmcblk0, loop0) → `diskpN`
   - Sinon (sda, vda) → `diskN`
5. **Vérification `-b`** seulement — il n'y a **pas** de vérification du type GUID
   sur la partition kernel en cours. Le GUID n'est vérifié que sur la clé USB
   fabriquée (`tarkin_is_tarkin_stick` utilise `grep -qi`, insensible à la casse).

Notre implémentation (`scripts/lib-kernel-recovery.sh`,
`tarkin_stock_kernel_partition`) fait exactement la même chose, **plus** une
vérification supplémentaire du type GPT via `cgpt show -i N -t disk`. Cette
vérification supplémentaire est une sauvegarde délibérée : elle empêche de
lire la partition STATE (p1) si le dérivage du numéro se trompait.

## Différences avec notre projet

| Aspect | codebutnotnerd | Notre projet |
|--------|---------------|--------------|
| Récupération root/disk | `rootdev -s` / `rootdev -s -d` direct | Idem via `tarkin_running_root_partition()` / `tarkin_running_disk()` |
| Calcul du numéro kernel | `root_num - 1` | Idem |
| Construction du chemin | `tarkin_part(disk, num)` | Idem (logique dupliquée dans `tarkin_kernel_partition_for_root`) |
| Vérification block device | `[[ -b "$part" ]]` | `tarkin_is_block()` (idem en production, accepte fichiers réguliers en test) |
| Vérification GUID type | **Aucune** sur la partition en cours | Oui, via `cgpt show -i N -t disk` (notre sauvegarde additionnelle) |
| Sensibilité casse GUID | `grep -qi` (insensible) | `case` bash (sensible à la casse — c'était le bug) |

## Cause racine

Notre fonction `tarkin_stock_kernel_partition()` refusait la partition kernel
valide (`/dev/mmcblk0p2` quand root est sur p3) à cause de **trois défauts**
dans la vérification du type GUID :

### 1. Guillemets littéraux dans le pattern `case`

Le motif était :

```bash
*\"${KERNEL_TYPE_GUID:-fe3a2a5d-4f32-41a7-b725-accc3285a309}\"*
```

Les `\"` sont des guillemets échappés : le motif exige que la GUID soit
entourée de guillemets littéraux. Or `cgpt show -i N -t disk` affiche la GUID
**sans** guillemets (ex. `FE3A2A5D-4F32-41A7-B725-ACCC3285A309`). Le motif ne
correspondait jamais → refus systématique.

### 2. Casse non normalisée

`cgpt` affiche la GUID en **majuscules** (`FE3A2A5D-...`) tandis que la
constante `KERNEL_TYPE_GUID` est en **minuscules**
(`fe3a2a5d-4f32-41a7-b725-accc3285a309`). Le `case` de bash est sensible à la
casse, donc même sans les guillemets, l'égalité aurait échoué.

### 3. Retour chariot non géré

Selon la build de `cgpt`, la sortie peut contenir `\r` (retour chariot) en plus
des espaces, corrompant la comparaison.

Le message d'erreur observé sur le matériel confirme ce diagnostic :

```
cannot identify the running ChromeOS kernel partition:
/dev/mmcblk0p2 is not a ChromeOS kernel partition
(type FE3A2A5D-4F32-41A7-B725-ACCC3285A309):
the derived number is wrong on this layout, so nothing is read
```

Le GUID `FE3A2A5D-4F32-41A7-B725-ACCC3285A309` est **exactement** celui attendu
pour une partition kernel ChromeOS. Le refus vient uniquement de l'incapacité
du pattern `case` à le faire correspondre.

## Correctif appliqué

Dans `scripts/lib-kernel-recovery.sh`, fonction
`tarkin_stock_kernel_partition()` :

1. **Suppression des `\"` échappés** autour de `${KERNEL_TYPE_GUID}` dans le
   motif `case` → `*"${KERNEL_TYPE_GUID}"*`.
2. **`tr '[:upper:]' '[:lower:]'`** sur la sortie de `cgpt` avant comparaison,
   pour normaliser en minuscules.
3. **`guid="${guid%$'\r'}"`** pour supprimer tout retour chariot résiduel.
4. **Message d'erreur amélioré** : affiche à la fois le GUID attendu et le
   GUID retourné par `cgpt`, pour permettre une comparaison caractère par
   caractère sur le vrai matériel.

La validation stricte du GUID est **préservée** : une GUID inconnue ou une
erreur de `cgpt` entraîne toujours un refus avec `rc_fail`.

## Intégration

Le correctif est dans `scripts/lib-kernel-recovery.sh`, sourcé par :
- `install/install-usb.sh` (ligne 66)
- `scripts/chromeos/extract-kernel.sh` (ligne 48)

Les deux utilisent `tarkin_stock_kernel_partition()` depuis la bibliothèque,
donc le correctif s'applique aux deux chemins.

## Tests ajoutés

Dans `tests/test-phase12-recovery.sh`, 6 tests avec mocks uniquement
(`rootdev`, `cgpt`), fichiers réguliers dans `$TMP` — jamais de vrai
périphérique, jamais d'écriture sur l'eMMC :

| Test | Scénario | Résultat |
|------|----------|----------|
| rootdev p3 → kernel p2 (KERN-A) | root p3, cgpt retourne la GUID kernel sur p2 | `/dev/mmcblk0p2` accepté |
| rootdev p5 → kernel p4 (KERN-B) | root p5, cgpt retourne la GUID kernel sur p4 | `/dev/mmcblk0p4` accepté |
| Mauvais type GUID rejeté | cgpt retourne une GUID non-kernel | Refus (rc ≠ 0) |
| Partition root inconnue refusée | root sur p7 (ni p3 ni p5) | Refus (rc ≠ 0) |
| Erreur cgpt interrompt | cgpt quitte en erreur (I/O) | Refus (rc ≠ 0) |
| Message affiche les deux GUID | cgpt retourne une mauvaise GUID | Message contient GUID attendu et reçu |

Les tests reproduisent les sorties réelles du CM1406 :
- `rootdev -s` → `/dev/mmcblk0p3` (ou p5)
- `cgpt show -i 2 -t /dev/mmcblk0` → `FE3A2A5D-4F32-41A7-B725-ACCC3285A309`

## Résultat des tests

- **39/39** tests dans `test-phase12-recovery.sh`
- **6/6** suites : structure, error-display, usb-install-clean, usb-wipe-security,
  phase13-installer, phase12-recovery — toutes passent
- Aucune écriture sur l'eMMC ni sur un vrai périphérique

## Commit

SHA : `c11152e` — branche `arena/928e7073-postmarketos-sur-google-tarkin`