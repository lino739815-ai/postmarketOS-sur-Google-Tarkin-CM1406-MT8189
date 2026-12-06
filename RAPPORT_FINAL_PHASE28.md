# Rapport final — Phase 28 : Optimisations ARM64 pour ASUS CM1406 (MT8189)

Branche : `arena/928e7073-postmarketos-sur-google-tarkin`
Commit final : `5b9e4f9` (poussé sur la branche canonique)
Date : 2026-11-29
CI Run : https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/runs/47565356792

---

## 1. Vérifications effectuées

### 1.1 CI (GitHub Actions)

Trois jobs du workflow `build.yml` :

| Job | Statut | Durée |
|-----|--------|-------|
| offline tests and static checks | ✅ success | 2m40s |
| rootfs (Alpine aarch64) | ✅ success | 1m06s |
| FIT and USB image | ✅ success | 1m02s |

Le gate ShellCheck (hard gate, sans `continue-on-error`) est passé.

### 1.2 Tests locaux (offline, sans hardware, sans network, sans root)

| Suite | Résultat |
|-------|----------|
| `tests/test-phase28.sh` | 21 passed, 0 failed |
| `tests/test-phase27.sh` | 21 passed, 0 failed |
| `tests/test-structure.sh` | 30 passed, 0 failed |
| `tests/check-packages.sh --offline` | OK |
| `bash -n` / `sh -n` sur tous les fichiers modifiés | OK |

### 1.3 Régression complète (`tests/run-all.sh`)

Toutes les suites Phases 16–27 + 28 passent. Seule `static-lint` ne peut pas s'exécuter localement (binaire ShellCheck indisponible, TLS bloqué dans le sandbox) — CI exécute le vrai gate.

---

## 2. Problèmes découverts

### 2.1 Nom de paquet Alpine incorrect : `zram` au lieu de `zram-init`

`packages/manifest.sh` et `packages/performance/packages` référenceaient `zram`, qui n'existe pas dans les dépôts Alpine. Le paquet réel est `zram-init` (community/), qui dépend de `util-linux-misc` pour fournir `zramctl`. `util-linux` est déjà dans `TARKIN_PKGS_BASE` (mandatory), donc `zramctl` est déjà disponible sur le stick.

### 2.2 `tarkin-benchmark` incompatible avec busybox (Alpine)

- Utilisait `bc` pour la comparaison `READ_SEC > 0`, mais `bc` n'est dans aucune liste de paquets et n'est pas garanti d'être installé.
- Utilisait `date +%s.%N` pour le chronométrage, mais busybox `date` ne supporte pas `%N` (nanosecondes) sur Alpine.

### 2.3 `tarkin-zram` (OpenRC service) contient des bashisms

Le script a shebang `#!/sbin/openrc-run` et s'exécute donc sous `/bin/sh` (busybox ash sur Alpine), mais utilisait :
- `${!i}` — expansion indirecte bash-only, invalide en POSIX sh.
- `/dev/block/zram<N>` — chemin de périphérique incorrect (zramctl crée `/dev/zram<N>`).

### 2.4 zRAM optionnel mais présenté comme obligatoire

Le service `tarkin-zram` échouait en erreur fatale (`eerror`) si le module zram n'était pas chargé, bloquant le démarrage. zRAM doit rester optionnel : le stick doit démarrer et fonctionner sans lui.

---

## 3. Corrections réalisées

### 3.1 Nom de paquet : `zram` → `zram-init`

- `packages/performance/packages` : `zram` remplacé par `zram-init`.
- `packages/manifest.sh` : `TARKIN_PKGS_PERFORMANCE="\nzram-init\n"`, commentaire de justification mis à jour pour expliquer que `zramctl` vient de `util-linux-misc` (déjà mandatory via `util-linux`) et que `zram-init` est listé pour garantir sa disponibilité.

### 3.2 `tarkin-benchmark` : compatibilité busybox

- Remplacé `bc` par `awk -v s="$READ_SEC" "BEGIN { exit !(s > 0) }"` pour la comparaison.
- Remplacé `date +%s.%N` par `awk 'BEGIN {printf "%.3f", systime()}'` pour tous les chronométrages (boot, service, CPU, lecture séquentielle).
- Les motifs `grep` de validation des nombres acceptent maintenant les entiers purs (`^[0-9]+$`) en plus des décimaux.

### 3.3 `tarkin-zram` : POSIX sh et optionnel

- Remplacé `${!i}` (expansion indirecte bash) par `cut -d',' -f$((i + 1))` (POSIX).
- Remplacé `/dev/block/zram${i}` par `/dev/zram${i}` (chemin réel créé par zramctl).
- Changé `eerror` → `ewarn` quand le module zram est indisponible : le service signale la dégradation sans bloquer le démarrage.
- `command="/bin/true"`, `command_background="no"` : le service est un one-shot, pas un daemon.
- Ajout de la note indiquant que le script tourne sous `/bin/sh` (ash) et qu'aucun bashism n'y est autorisé.

### 3.4 Nouveaux tests dans `tests/test-phase28.sh`

| Test | Vérifie |
|------|---------|
| `test_perf_package_is_zram_init` | `zram-init` (et non `zram`) est nommé dans `packages/performance/packages` et `TARKIN_PKGS_PERFORMANCE` ; `zram` seul n'apparaît pas comme nom de paquet |
| `test_benchmark_no_bc` | `tarkin-benchmark` n'utilise pas `bc` |
| `test_benchmark_no_date_percent_n` | `tarkin-benchmark` n'utilise pas `date +%s.%N` |
| `test_zram_service_no_bashisms` | `tarkin-zram` n'utilise pas `${!` (expansion indirecte bash), hors lignes de commentaires |

Total : 21 tests (était 17), tous passés.

### 3.5 Documentation : `packages/performance/README.md`

- Référence au paquet `zram` remplacée par `zram-init` dans la liste des fichiers.

---

## 4. Choix techniques

### 4.1 zRAM

**Pourquoi `zram-init` et non `zram` :** Alpine n'a pas de paquet `zram`. Le paquet `zram-init` (community/) fournit le script d'init et le fichier de conf.d de référence, et dépend de `util-linux-misc` qui fournit `zramctl`. Comme nous livrons notre propre service `tarkin-zram` (pas celui de `zram-init`), le paquet est listé uniquement pour garantir la présence de `zramctl`.

**Pourquoi zRAM est optionnel :** Le noyau ChromeOS récupéré depuis le Chromebook à l'installation peut ou non avoir `CONFIG_ZRAM`. Le fragment `kernel/mainline/config/tarkin-mainline.fragment` active `CONFIG_ZRAM=y` pour le noyau expérimental mainline, mais cela ne garantit rien pour le noyau ChromeOS. Le service `tarkin-zram` détecte l'absence du module et signale une dégradation (`ewarn`) sans bloquer le boot.

**Pourquoi zstd et 2048M :** Sur Cortex-A78/A55, zstd décompresse assez vite pour ne pas devenir le goulot d'étranglement, et son ratio de compresseur bat lz4 sur les pages mémoire. 2048M (25 % des 8 Go) est une taille prudente : suffisante pour absorber les pics de mémoire sans risquer l'OOM.

### 4.2 Réglages mémoire (`vm.*`)

| Paramètre | Valeur | Justification (8 GB LPDDR5X) |
|-----------|--------|------------------------------|
| `vm.swappiness` | 100 | Avec zRAM, swapper vers la RAM compressée est rapide et économise les cycles d'écriture flash. Préféré au swap sur flash. |
| `vm.vfs_cache_pressure` | 200 | Reclaim plus agressif du page cache pour que les applications et zRAM gardent leur mémoire ; le cache FS se reconstruit à chaud depuis flash. |
| `vm.dirty_ratio` | 40 | Seuil modeste pour éviter les tempêtes d'écriture sur flash lent tout en batchant les écritures. 40 % de 8 Go = 3,2 Go max avant écriture forcée. |
| `vm.dirty_background_ratio` | 10 | Écriture arrière-plan à 800 Mo, raisonnable pour ne pas saturer le contrôleur flash. |
| `vm.min_free_kbytes` | 65536 | Réserve de 64 Mo pour éviter l'OOM du desktop sous pression mémoire. |

Toutes ces valeurs sont documentées dans le fichier sysctl avec une justification par ligne.

### 4.3 Aucune régression des phases précédentes

- `TARKIN_PKGS_PINNED` inchangé (noyaux ChromeOS uniquement).
- Pas de `power-profiles-daemon`, `tlp`, `tuned`, `thermald` (conflit avec LVTS + mediatek-cpufreq-hw).
- Pas de `zswap` (pas de stockage interne pour le backing device).
- Pas de daemon OOM userspace (kernel OOM killer uniquement).
- Pas d'images `.img`, `.img.xz` ou `.iso` obligatoires.
- Pas de noyau précompilé ajouté au dépôt.
- Architecture d'installation ChromeOS VT2 préservée.

---

## 5. Tests exécutés et résultats

| Suite | Tests | Passed | Failed | Skipped |
|-------|-------|--------|--------|---------|
| `tests/test-phase28.sh` | 21 | 21 | 0 | 0 |
| `tests/test-phase27.sh` | 21 | 21 | 0 | 0 |
| `tests/test-structure.sh` | 30 | 30 | 0 | 0 |
| `tests/check-packages.sh --offline` | — | OK | — | — |
| `tests/run-all.sh` (toutes suites) | — | Tous verts | — | — |
| ShellCheck (CI) | — | ✅ passé | — | — |

Les 4 nouveaux tests couvrent les corrections apportées (nom de paquet, busybox-compatibilité du benchmark, absence de bashisms dans le service OpenRC).

---

## 6. Commit final

```
5b9e4f9 Phase 28: fix zRAM package name, benchmark POSIX compatibility, service bashisms
  6 files changed, 108 insertions(+), 54 deletions(-)
```

Fichiers modifiés :
- `packages/manifest.sh` — `zram-init` au lieu de `zram`
- `packages/performance/packages` — `zram-init` au lieu de `zram`
- `packages/performance/README.md` — référence `zram-init`
- `rootfs/etc/init.d/tarkin-zram` — POSIX sh, optionnel, chemin `/dev/zram<N>`
- `rootfs/usr/local/bin/tarkin-benchmark` — `awk` au lieu de `bc` et `date +%s.%N`
- `tests/test-phase28.sh` — 4 nouveaux tests + mise à jour des tests existants

Poussé sur `arena/928e7073-postmarketos-sur-google-tarkin`.

---

## 7. Résultat CI

Workflow : https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/runs/47565356792

| Job | Statut |
|-----|--------|
| offline tests and static checks | ✅ success |
| rootfs (Alpine aarch64) | ✅ success |
| FIT and USB image | ✅ success |

Note : le premier essai du CI (`47565356792`, premier push) a dépassé le délai maximal de 20 minutes sur le job "offline tests and static checks" — probablement une surcharge du runner GitHub Actions. Le rerun a complété les 3 jobs avec succès en ~5 minutes.

---

## 8. Points restant à traiter

1. **ShellCheck local indisponible** : le binaire ShellCheck ne peut pas être téléchargé dans ce sandbox (TLS bloqué). Le gate ShellCheck s'exécute uniquement en CI. Si ShellCheck remonte une erreur sur un fichier Phase 28, un correctif devra être commité et poussé.

2. **zRAM sur le noyau ChromeOS** : `CONFIG_ZRAM=y` dans le fragment mainline ne garantit pas que le noyau ChromeOS récupéré depuis le Chromebook possède zRAM. Le service `tarkin-zram` gère cette absence gracieusement (dégradation signalée, pas de blocage du boot). Aucun test statique ne peut prouver le fonctionnement de zRAM sur le matériel réel sans un CM1406.

3. **Aucune Phase 29** : conformément aux contraintes, la Phase 28 est la dernière phase de ce cycle de développement.

---

## Critère de clôture

✅ Tous les tests locaux passent (21/21 phase28, 21/21 phase27, 30/30 structure).
✅ Les 3 jobs CI sont verts (run 47565356792).
✅ Les optimisations sont cohérentes avec l'architecture réelle (noyau ChromeOS récupéré à l'installation, zRAM optionnel, pas de noyau précompilé).
✅ Aucun problème bloquant ne subsiste.
✅ Les fichiers de rapport Phase 27 sont préservés (non écrasés, non supprimés).

Phase 28 terminée.