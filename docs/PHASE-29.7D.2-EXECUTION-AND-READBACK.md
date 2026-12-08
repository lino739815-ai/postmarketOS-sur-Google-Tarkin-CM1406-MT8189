# PHASE 29.7D.2 — Audit de la version exécutée et de la lecture du noyau (CM1406)

**Date:** 2026-11-29
**Branche de travail:** `arena/928e7073-postmarketos-sur-google-tarkin`
**Commit de base (main):** `e599e23`
**Cible:** ASUS Chromebook CM1406 (Google Tarkin, MT8189)
**Statut:** Audit en lecture seule — aucune modification fonctionnelle
**Suite de tests:** `tests/test-phase29-7d-kernel-root-cause.sh` (32/32, dont 10 nouveaux pour PHASE 29.7D.2)

---

## 0. Objet de l'audit

Déterminer pourquoi le comportement réel sur le CM1406 peut différer des simulations PHASE 29.7D.1, même si la détection KERN-A/KERN-B passe 22 tests.

Trois axes d'investigation :
1. **Provenance de l'installateur** — comment il charge ses bibliothèques, détermine son répertoire, sélectionne sa version ;
2. **Vérification de la récupération du noyau** — lecture de la partition, commandes `dd`, chemins temporaires, permissions, codes de retour, passage à futility ;
3. **Identification de version non intrusive** — mécanisme permettant à l'installateur de s'identifier sans modifier son comportement.

Aucune modification fonctionnelle n'est apportée à cette étape.

---

## 1. Provenance de l'installateur

### 1.1 Chaîne d'exécution

```
sudo bash install.sh
  → install/go.sh  (exec bash "$HERE/install-usb.sh" "$@")
    → install/install-usb.sh
```

Chaque maillon utilise `BASH_SOURCE[0]` pour déterminer son propre répertoire. `install/install-usb.sh` calcule `REPO_ROOT` comme `dirname(BASH_SOURCE[0])/..`, puis source **toutes** ses bibliothèques depuis `$REPO_ROOT/scripts/` :

| Bibliothèque | Chemin de sourcing | Ligne |
|-------------|-------------------|-------|
| `lib-kernel-recovery.sh` | `$REPO_ROOT/scripts/lib-kernel-recovery.sh` | 67 |
| `lib-chromeos.sh` | `$REPO_ROOT/scripts/lib-chromeos.sh` | 69 |
| `lib-usb-select.sh` | `$REPO_ROOT/scripts/lib-usb-select.sh` | 71 |
| `lib-preflight.sh` | `$REPO_ROOT/scripts/lib-preflight.sh` | 73 |
| `lib-tarkin.sh` | `$REPO_ROOT/scripts/lib-tarkin.sh` | 75 |
| `lib-modules.sh` | `$REPO_ROOT/scripts/lib-modules.sh` | 77 |
| `packages/manifest.sh` | `$REPO_ROOT/packages/manifest.sh` | 79 |
| `lib-desktop.sh` | `$REPO_ROOT/scripts/lib-desktop.sh` | 84 |

### 1.2 Détermination de REPO_ROOT

```bash
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
```

Cette résolution est **relative à l'emplacement du script exécuté**, pas à un emplacement fixe. Conséquences :

| Scénario | Résultat |
|----------|----------|
| Script exécuté depuis le dépôt (`install/install-usb.sh`) | `REPO_ROOT` = racine du dépôt, toutes les bibliothèques trouvées ✓ |
| Script copié dans un autre répertoire | `REPO_ROOT` pointe vers le répertoire parent de la copie, bibliothèques introuvables ✗ |
| Script exécuté via un lien symbolique | `BASH_SOURCE[0]` résout le lien, `REPO_ROOT` peut ne pas être le dépôt |

### 1.3 Sélection de la version

```bash
TARKIN_VERSION="$(cat "$REPO_ROOT/VERSION" 2>/dev/null || echo unknown)"
```

| Cas | Valeur de `TARKIN_VERSION` |
|-----|---------------------------|
| `VERSION` existe et est non vide | numéro de version (ex. `0.14.0`) |
| `VERSION` absent | `unknown` |
| `VERSION` vide | `unknown` (le `||` ne se déclenche pas sur une lecture vide) |

**Problème :** si `VERSION` est absent ou vide, l'installateur s'identifie comme `unknown`, ce qui rend le diagnostic impossible sur le terrain.

### 1.4 Peut-on exécuter une ancienne version ?

**Oui, et c'est un risque.** Rien ne empêche un utilisateur d'exécuter une copie ancienne de `install-usb.sh` (par exemple conservée dans `/var/tmp` depuis une install précédente). Comme `REPO_ROOT` est calculé à partir de l'emplacement du script, une ancienne copie sourcerait des bibliothèques anciennes situées à côté d'elle — ou aucune si elle a été copiée seule.

Il n'existe aucun mécanisme de vérification de cohérence entre :
- le script et ses bibliothèques ;
- le script et le dépôt source ;
- la version affichée et le code réellement exécuté.

---

## 2. Vérification de la récupération du noyau

### 2.1 Chaîne complète `tarkin_recover_kernel`

```
tarkin_recover_kernel(workdir, cmdline)
  ├─ tarkin_board_is_tarkin                 → /proc/device-tree/compatible
  ├─ tarkin_stock_kernel_partition           → rootdev -s, rootdev -s -d, root_num - 1
  ├─ tarkin_vboot_ready                      → futility, dd, cgpt + devkeys
  ├─ tarkin_cmdline_problem                  → validation de la commande ligne
  ├─ mkdir -p "$work/chromeos"               → création du répertoire de travail
  ├─ tarkin_read_stock_kernel(part, dest)    → dd if=$part of=$dest bs=1M
  ├─ tarkin_repack_kernel(stock, out, cmdline) → futility vbutil_kernel --repack --flags 0
  ├─ tarkin_verify_kernel(blob)              → python3 vboot_kernel.py ou futility --verify
  └─ écriture de recovery.txt, cmdline.txt, stock.bin, kernel.bin
```

### 2.2 `tarkin_read_stock_kernel` — lecture de la partition

```bash
tarkin_read_stock_kernel() {
  local part="$1" dest="$2" size
  tarkin_is_block "$part" || { rc_fail "$part is not a block device"; return 1; }
  [[ -n "$dest" ]] || { rc_fail "no destination for the stock kernel"; return 1; }
  dd if="$part" of="$dest" bs=1M status=none 2>/dev/null \
    || { rc_fail "cannot read $part"; return 1; }
  [[ -s "$dest" ]] || { rc_fail "read of $part produced an empty file"; return 1; }
  size="$(stat -c %s "$dest" 2>/dev/null || echo 0)"
  if (( size < VBOOT_MIN_SIZE )); then
    rc_fail "$part yielded $size bytes, less than a kernel partition holds: the read was truncated"
    return 1
  fi
  printf '%s\n' "$size"
}
```

**Points de contrôle :**

| Étape | Commande | Échec possible | Message |
|-------|----------|----------------|---------|
| Vérification block device | `[[ -b "$part" ]]` | partition absente ou pas un bloc | `$part is not a block device` |
| Destination | `[[ -n "$dest" ]]` | chemin vide | `no destination for the stock kernel` |
| Lecture | `dd if="$part" of="$dest"` | permissions, disque absent, I/O error | `cannot read $part` |
| Fichier vide | `[[ -s "$dest" ]]` | dd a écrit 0 octets | `read of $part produced an empty file` |
| Taille minimale | `size < VBOOT_MIN_SIZE` (1 MiB) | lecture tronquée | `the read was truncated` |

**Ne jamais supposer que la détection correcte garantit la lecture correcte.** La partition peut être correctement identifiée (p2 depuis p3) mais illisible en raison de permissions, d'une erreur I/O ou d'un système de fichiers corrompu.

### 2.3 `tarkin_recover_kernel` — flux complet

```bash
tarkin_recover_kernel() {
  local work="$1" cmdline="${2:-$TARKIN_DEFAULT_CMDLINE}"
  local dir="$work/chromeos" size p c

  tarkin_board_is_tarkin || return 1
  p="$(tarkin_stock_kernel_partition)" || return 1
  tarkin_vboot_ready || return 1

  c="$(tarkin_cmdline_problem "$cmdline")"
  [[ -z "$c" ]] || { rc_fail "the command line is unusable: $c"; return 1; }

  mkdir -p "$dir" || { rc_fail "cannot create $dir"; return 1; }
  size="$(tarkin_read_stock_kernel "$p" "$dir/stock.bin")" || return 1
  tarkin_repack_kernel "$dir/stock.bin" "$dir/kernel.bin" "$cmdline" >/dev/null || return 1

  VBOOT_MIN_SIZE=1 tarkin_verify_kernel "$dir/kernel.bin"
  local rc=$?
  case $rc in
    0) TARKIN_VERIFY_METHOD="phase11+vboot-key" ;;
    2) TARKIN_VERIFY_METHOD="futility-only" ;;
    *) rc_fail "the repacked kernel did not verify: $RC_MSG"; return 1 ;;
  esac

  # ... écriture des fichiers de sortie et de recovery.txt ...
  return 0
}
```

**Points de défaillance et leur propagation :**

| Étape | Si échec | Effet |
|-------|----------|-------|
| Board check | retour 1 | arrêt, message RC |
| Partition discovery | retour 1 | arrêt, message RC |
| vboot ready | retour 1 | arrêt, message RC (outils ou clés manquantes) |
| Cmdline check | rc_fail + retour 1 | arrêt, message RC |
| mkdir workdir | rc_fail + retour 1 | arrêt, espace insuffisant ou permissions |
| Read stock | retour 1 | arrêt, pas de écriture sur ChromeOS |
| Repack | retour 1 | arrêt, aucun kernel.bin laissé derrière |
| Verify | retour 1 | arrêt, `the repacked kernel did not verify` |

### 2.4 Passage à futility

`tarkin_repack_kernel` appelle :

```bash
futility vbutil_kernel --repack "$out" --oldblob "$stock" \
    --keyblock "$KB" --signprivate "$SK" --config "$cfg" --flags 0
```

| Argument | Source | Criticité |
|----------|--------|-----------|
| `--repack "$out"` | paramètre `out` | chemin de sortie |
| `--oldblob "$stock"` | paramètre `stock` | partition lue en lecture seule |
| `--keyblock "$KB"` | `$DEVKEYS_DIR/kernel.keyblock` | clé de signature |
| `--signprivate "$SK"` | `$DEVKEYS_DIR/kernel_data_key.vbprivk` | clé privée |
| `--config "$cfg"` | fichier temporaire avec la commande ligne | cmdline du noyau |
| `--flags 0` | **hardcodé** | 0x1 fige le board (PHASE 11) |

**--flags 0 est hardcodé, sans surcharge possible.** Un appelant qui passerait `--flags 0x1` produirait un bâton qui se fige silencieusement après "jumping to kernel".

---

## 3. Identification de version non intrusive (proposition)

### 3.1 Ce qui manque actuellement

L'installateur ne peut pas répondre à ces questions sur le terrain :

| Question | Réponse actuelle |
|----------|-----------------|
| Quel SHA/commit exécute-t-on ? | inconnu (pas de SHA embarqué) |
| Quel est le chemin du script exécuté ? | `BASH_SOURCE[0]` (non affiché) |
| Quelle bibliothèque a été chargée ? | non affiché |
| Quelle version de `tarkin_recover_kernel` ? | non versionnée individuellement |

### 3.2 Mécanisme proposé (lecture seule, aucun changement de comportement)

Ajouter une fonction `tarkin_report_identity()` dans `scripts/lib-kernel-recovery.sh`, appelée uniquement quand une variable d'environnement est positionnée (ex. `TARKIN_DEBUG_IDENTITY=1`) :

```bash
tarkin_report_identity() {
  [[ "${TARKIN_DEBUG_IDENTITY:-0}" == 1 ]] || return 0
  cat <<EOF
[tarkin-identity]
script        : ${BASH_SOURCE[0]:-(non disponible)}
repo_root     : ${REPO_ROOT:-indéterminé}
tarkin_version: ${TARKIN_VERSION:-inconnu}
kernel_recovery: lib-kernel-recovery.sh
devkeys_dir   : $DEVKEYS_DIR
vboot_py      : $TARKIN_VBOOT_PY
rootdev_cmd   : $ROOTDEV
EOF
}
```

**Propriétés :**
- **Non intrusive** : désactivé par défaut (`TARKIN_DEBUG_IDENTITY=0`)
- **Lecture seule** : n'écrit sur aucun périphérique
- **Pas de téléchargement** : aucune exécution de script distant
- **Appelable depuis l'installateur** : une seule ligne après les `source`

### 3.3 Où l'appeler

Dans `install/install-usb.sh`, après le bloc de sourcing des bibliothèques (ligne ~85), ajouter :

```bash
tarkin_report_identity
```

Cela s'afficherait au début de l'exécution, avant toute opération, permettant à un utilisateur de confirmer quelle version est réellement exécutée.

---

## 4. Résultats des tests PHASE 29.7D.2

Suite `tests/test-phase29-7d-kernel-root-cause.sh` — 32 tests, tous passés :

### Groupe 11 — Exécution et readback (10 tests)

| Test | Résultat | Ce qui est vérifié |
|------|----------|-------------------|
| Installer sources libraries from repo root | ok | Toutes les bibliothèques existent aux chemins calculés par REPO_ROOT |
| REPO_ROOT resolved from script location | ok | `dirname(BASH_SOURCE[0])/..` résout à la racine du dépôt |
| Version from VERSION file | ok | `VERSION` existe et contient une version non-"unknown" |
| dd failure on kernel partition | ok | Lecture impossible → refus avec message nommé |
| Empty stock file refused | ok | Fichier 0 octet → `produced an empty file` |
| Truncated stock refused (VBOOT_MIN_SIZE) | ok | Fichier < 1 MiB → `the read was truncated` |
| Insufficient temp space refused | ok | `mkdir` échoue → `cannot create` |
| Futility repack failure leaves no kernel | ok | Échec repack → aucun `kernel.bin` résiduel |
| Missing futility reported | ok | `futility` absent → `tarkin_vboot_tool_problem` le nomme |
| Version identification available | ok | `TARKIN_VERSION` lisible depuis `VERSION` |

Tous les tests utilisent des mocks uniquement. Aucun vrai bloc, aucune écriture sur eMMC.

---

## 5. Ce qui est démontré, probable et non démontré

| Aspect | Classification | Preuve |
|--------|---------------|--------|
| Bibliothèque chargée depuis le bon emplacement | **Démontré** | Tests passent, chemins vérifiés |
| REPO_ROOT résolu correctement depuis l'emplacement du script | **Démontré** | Test `REPO_ROOT resolved from script location` |
| Version lisible depuis VERSION | **Démontré** | Test `Version from VERSION file` |
| Lecture du noyau (dd) protégée contre les échecs | **Démontré** | Tests dd failure, empty file, truncated stock |
| Espace temp insuffisant géré | **Démontré** | Test `Insufficient temp space refused` |
| Échec futility ne laisse pas de kernel résiduel | **Démontré** | Test `Futility repack failure leaves no kernel` |
| Futility absent détecté et nommé | **Démontré** | Test `Missing futility reported` |
| --flags 0 hardcodé | **Démontré** | Inspection source + test |
| Ancienne version exécutable | **Démontré (risque)** | Rien ne empêche d'exécuter une copie ancienne |
| Script et bibliothèque peuvent diverger | **Démontré (risque)** | Aucun mécanisme de vérification de cohérence |
| Lecture du noyau fonctionne sur le CM1406 réel | **Non démontré** | Seulement testé avec mocks, jamais sur le matériel |
| Cause exacte de l'erreur utilisateur sur CM1406 | **Non démontrée** | Aucune preuve du comportement réel sur l'appareil |

---

## 6. Réponses aux questions finales

**Peut-on exécuter une ancienne version ?**

Oui. Rien dans l'installateur n'empêche d'exécuter une copie ancienne de `install-usb.sh`. Comme `REPO_ROOT` est calculé depuis l'emplacement du script, une ancienne copie sourcerait des bibliothèques anciennes situées à côté d'elle. Il n'existe aucun mécanisme de vérification de cohérence entre le script et ses bibliothèques.

**Le script et sa bibliothèque correspondent-ils ?**

Dans le dépôt actuel, oui — ils font partie du même arbre et sont sourcés par chemin absolu depuis `REPO_ROOT`. Mais si un utilisateur copie `install-usb.sh` séparément (sans `scripts/lib-kernel-recovery.sh`), le sourcing échouera et l'installateur s'arrêtera avant toute écriture.

**La lecture du noyau fonctionne-t-elle dans les scénarios testés ?**

Oui, avec des mocks : tous les chemins de lecture (dd, vérification de taille, vérification de vide) sont protégés et refusent proprement en cas d'échec. Cependant, cela n'a été testé qu'en simulation, jamais sur un CM1406 réel.

**Quelles preuves manquent pour expliquer l'erreur réelle ?**

- Aucun log d'installation réel du CM1406 n'a été examiné
- La commande `rootdev -s` et `rootdev -s -d` n'ont pas été observées sur le matériel réel
- Les permissions de lecture sur la partition du noyau n'ont pas été vérifiées sur l'appareil
- L'espace disponible dans `/var/tmp` sur le CM1406 n'est pas connu
- La présence et la lisibilité des devkeys (`/usr/share/vboot/devkeys/`) n'ont pas été confirmées sur le matériel

**Aucune conclusion ne peut être tirée sur la cause exacte de l'erreur utilisateur sans ces observations terrain.**

---

## 7. Références

- `install/install-usb.sh` — installeur USB, sourcing des bibliothèques (lignes 64-84)
- `install/go.sh` — point d'entrée compatibilité, exécute `install-usb.sh`
- `install.sh` — point d'entrée principal, exécute `install/go.sh`
- `scripts/lib-kernel-recovery.sh` — `tarkin_read_stock_kernel`, `tarkin_recover_kernel`, `tarkin_repack_kernel`
- `scripts/lib-preflight.sh` — `tarkin_pf_kernel_source`, `tarkin_pf_keys`
- `tests/test-phase29-7d-kernel-root-cause.sh` — suite de tests (32/32)
- `docs/PHASE-29.7D-KERNEL-ROOT-CAUSE.md` — PHASE 29.7D.1, détection de partition
- `docs/PHASE-29.7C-INTEGRATION-AUDIT.md` — audit d'intégration final
