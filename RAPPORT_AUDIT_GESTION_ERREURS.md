# RAPPORT D'AUDIT FINAL — GESTION DES ERREURS

**Projet :** postmarketOS sur Google Tarkin (CM1406, MT8189)
**Branche :** `arena/928e7073-postmarketos-sur-google-tarkin`
**Commit de référence :** `bdc2b46`
**Date de l'audit :** 2026-11-29
**Statut :** Toutes les erreurs trouvées ont été corrigées et poussées.

---

## 1. Contexte

Cet audit fait suite à la mise en place de l'affichage immédiat des erreurs dans l'installeur USB (`install/install-usb.sh`) via le gestionnaire d'erreurs centralisé (`scripts/lib-error.sh`). L'objectif de l'audit était de vérifier qu'aucune erreur n'est cachée, masquée ou ignorée, et que chaque échec est affiché immédiatement sur le terminal VT2 de ChromeOS avec : nom de la phase, commande échouée, code de retour, cause et action corrective.

---

## 2. Défauts trouvés et corrigés

### 2.1. Variable `$LOG` orpheline dans `failure_report()`

**Emplacement :** `install/install-usb.sh`, fonction `failure_report()`

**Problème :** La fonction `failure_report()` faisait référence à la variable `$LOG` (`[[ -f "$LOG" ]] && echo "Full log: $LOG"`), mais cette variable avait été supprimée lors de la mise en place de l'absence de fichier de log automatique. Sous `set -u`, une variable non définie provoque l'arrêt immédiat du shell, empêchant `failure_report()` d'afficher quoi que ce soit.

**Conséquence :** En cas d'échec critique, le rapport d'erreur n'était jamais affiché. L'utilisateur voyait seulement le message générique de `cleanup()` sans les détails sur l'état du stick (écrit partiellement ou non touché).

**Correction :** Suppression de la référence à `$LOG` dans `failure_report()`. Aucun fichier de log n'est créé par défaut, conformément à la contrainte "no auto log files".

---

### 2.2. Code de sortie perdu dans le trap EXIT

**Emplacement :** `install/install-usb.sh`, fonction `cleanup()` ; `scripts/lib-error.sh`, fonctions `tarkin_error()`, `tarkin_err_handler()`, `tarkin_fatal()`

**Problème :** Lorsqu'une fonction d'erreur appelle `exit N`, le code `$?` à l'intérieur du trap `EXIT` ne reflète pas `N` mais le code de retour de la dernière commande exécutée avant `exit` (souvent `0` pour un `echo`). Conséquence : `cleanup()` voyait `rc=0` et n'appelait jamais `failure_report()`, même en cas d'échec critique.

**Exemple concret :** `tarkin_error()` affiche son message puis fait `exit 1`. Dans le trap EXIT, `local rc=$?` capture `0` (le code du dernier `echo` de `tarkin_error`), pas `1`. `cleanup()` pensait donc que tout allait bien.

**Correction :** Ajout d'une variable globale `TARKIN_EXIT_CODE` dans `scripts/lib-error.sh`, initialisée à `0`. Chaque fonction d'erreur (`tarkin_error`, `tarkin_err_handler`, `tarkin_fatal`) définit `TARKIN_EXIT_CODE` avant d'appeler `exit`. `cleanup()` lit `TARKIN_EXIT_CODE` au lieu de `$?` pour connaître le véritable code de sortie.

---

### 2.3. `set -e` dans `cleanup()` empêchant l'affichage du rapport

**Emplacement :** `install/install-usb.sh`, fonction `cleanup()`

**Problème :** `cleanup()` est le gestionnaire du trap `EXIT`. Avec `set -e` actif, toute commande de nettoyage qui échoue (même de façon non critique) provoquerait l'arrêt immédiat du shell avant que `failure_report()` ne soit appelée.

**Correction :** Ajout de `set +e` en début de `cleanup()` pour garantir que le nettoyage et le rapport d'erreur s'exécutent jusqu'au bout, même si une sous-commande de nettoyage échoue.

---

### 2.4. Erreurs masquées sur les commandes `cgpt` critiques

**Emplacement :** `install/install-usb.sh`, section de partitionnement

**Problème :** Les commandes `cgpt create`, `cgpt boot -p` et `cgpt add` étaient appelées sans vérification explicite de leur code de retour. Un échec silencieux de `cgpt` laisserait le système dans un état incohérent sans message d'erreur clair.

**Correction :** Ajout de `|| die "..."` sur chaque appel `cgpt` critique avec un message décrivant précisément l'opération qui a échoué (création de la table, priorité de boot, ajout de partition p1, p2, p3).

---

### 2.5. Erreur masquée sur l'extraction `bsdtar`

**Emplacement :** `install/install-usb.sh`, extraction du rootfs

**Problème :** `bsdtar -xpf "$ARCHIVE" -C "$MNT"` était appelé sans vérification de son code de retour. Une échec d'extraction laisserait un rootfs incomplet sans message d'erreur.

**Correction :** Ajout de `|| die "bsdtar extraction ... failed"` avec message descriptif.

---

## 3. Vérifications effectuées (toutes réussies)

| Vérification | Résultat |
|-------------|----------|
| `set -e`/`set -E`/`trap ERR` compatibles avec fonctions et sous-shells | OK |
| Codes de retour des scripts enfants propagés vers `install-usb.sh` | OK |
| `tarkin_pipe` détecte chaque défaillance de pipeline | OK (déjà implémenté) |
| Aucune commande critique masquée par `\| true` / `2>/dev/null` | OK |
| Chaque étape correspond à une opération réelle | OK |
| Erreurs `apk`, `dd`, `cgpt`, `futility`, `mkfs`, extraction rootfs remontées | OK |
| Aucun fichier de log ou de rapport automatique créé | OK |
| Aucun message de succès trompeur en cas d'échec | OK |
| Tests d'affichage d'erreur (10 tests) | 10/10 |
| Tests d'installation USB propre (23 tests) | 23/23 |
| Tests de sécurité d'effacement (17 tests) | 17/17 |
| Tests de structure (30 tests) | 30/30 |
| Tests de l'installeur (phase13, 37 tests) | 37/37 |
| Syntaxe bash (`bash -n`) sur tous les scripts modifiés | OK |

---

## 4. Contraintes respectées

- Erreurs affichées immédiatement sur le terminal VT2 de ChromeOS
- Aucun fichier de log créé par défaut
- Aucun fichier de diagnostic temporaire
- Aucun `|| true` pour masquer les erreurs
- Aucun échec de pipeline silencieux
- Refus des disques eMMC et système préservé
- Confirmation avant opérations destructrices préservée
- Aucun erreur critique transformée en avertissement
- Tests utilisent des mocks et fichiers temporaires (pas de vrais disques)
- Progression `[N/8]` affichée pour chaque étape

---

## 5. Fichiers modifiés

- `install/install-usb.sh` : suppression de `$LOG`, ajout de `TARKIN_EXIT_CODE` dans `cleanup()`, `set +e` dans `cleanup()`, `|| die` sur `cgpt` et `bsdtar`
- `scripts/lib-error.sh` : ajout de `TARKIN_EXIT_CODE`, définition dans `tarkin_error()`, `tarkin_err_handler()`, `tarkin_fatal()`

---

## 6. Preuve de déploiement

Le commit contenant ces corrections a été poussé sur `origin/arena/928e7073-postmarketos-sur-google-tarkin`. Tous les tests de validation passent sur le code déployé.

---

*Fin du rapport d'audit.*