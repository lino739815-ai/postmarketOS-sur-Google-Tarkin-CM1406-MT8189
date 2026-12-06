# Rapport — affichage immédiat et clair des erreurs d'installation

Branche : `arena/928e7073-postmarketos-sur-google-tarkin`
Commit : `1064eb6` (avant ce changement) + modifications affichage erreurs
Date : 2026-11-29

---

## 1. Objectif

Toute erreur survenant pendant l'installation USB (`install/install-usb.sh`) doit
s'afficher immédiatement dans le terminal ChromeOS VT2, avec :

- la phase de l'installation concernée,
- la commande qui a échoué,
- son code de retour,
- une cause lisible,
- une action corrective.

Aucune erreur ne doit être cachée dans un fichier log, et aucun fichier de
diagnostic ne doit être créé automatiquement.

---

## 2. Fichiers modifiés

| Fichier | Modification |
|---------|-------------|
| `scripts/lib-error.sh` | **Nouveau** — gestionnaire d'erreurs centralisé |
| `install/install-usb.sh` | Intégration de `lib-error.sh`, étapes numérotées, suppression du log automatique |
| `tests/test-error-display.sh` | **Nouveau** — 10 tests de validation |
| `tests/run-all.sh` | Enregistrement de la suite `error-display` |
| `RAPPORT_AFFICHAGE_ERREURS.md` | **Nouveau** — ce document |

---

## 3. Fonctionnement du gestionnaire d'erreurs

### 3.1 `scripts/lib-error.sh`

Ce module fournit une API unique pour signaler les erreurs. Toutes les
fonctions écrivent sur `stderr` uniquement (visible sur le terminal même si
`stdout` est capturé).

#### Fonctions publiques

| Fonction | Rôle |
|----------|------|
| `tarkin_steps <total>` | Déclare le nombre total d'étapes pour la progression |
| `tarkin_step <desc>` | Affiche `[n/N] <desc>...` et avance à l'étape suivante |
| `tarkin_note <msg>` | Affiche une note sous l'étape courante |
| `tarkin_error <phase> <cmd> <rc> <cause> <action>` | Affiche l'erreur formatée et sort avec code 1 |
| `tarkin_fatal <msg>` | Sort immédiatement en préservant le code de retour |
| `tarkin_warn <msg>` | Avertissement non bloquant |
| `tarkin_run <cmd...>` | Exécute une commande et appelle `tarkin_error` en cas d'échec |
| `tarkin_pipe <desc> <cmd...>` | Exécute un pipeline et rapporte l'échec (nécessite `pipefail`) |
| `tarkin_err_handler` | Gestionnaire de trap `ERR` — affiche phase, commande, code retour |

#### Contrat

- Aucun `|| true` ne masque une erreur critique.
- Aucun `2>/dev/null` ne cache une sortie utile sur les chemins critiques.
- Après une erreur fatale, l'installation s'arrête immédiatement.
- Le code de retour original est préservé lorsque possible.
- Aucun fichier de log, de rapport ou de diagnostic n'est créé automatiquement.
- Les rapports de diagnostic restent une fonctionnalité séparée, déclenchée
  uniquement sur demande explicite de l'utilisateur.

### 3.2 Intégration dans `install/install-usb.sh`

- `set -euo pipefail` est déjà en place (détecte les échecs dans fonctions,
  conditions et pipelines).
- Le trap `ERR` appelle `tarkin_err_handler` au lieu d'un simple `echo`.
- La fonction `die()` utilise désormais `tarkin_error` avec le contexte de
  phase.
- Huit étapes sont affichées :
  1. Verification pre-installation (preflight)
  2. Selection de la cle USB
  3. Preparation du rootfs postmarketOS
  4. Recuperation du noyau ChromeOS
  5. Confirmation avant effacement
  6. Partitionnement de la cle USB
  7. Installation des paquets postmarketOS
  8. Verification finale
- La redirection `exec > >(tee -a "$LOG") 2>&1` a été supprimée : aucun fichier
  de log n'est créé automatiquement.
- La variable `LOG` a été supprimée.

### 3.3 Exemple d'affichage d'erreur

```text
========================================================================
[ERREUR] Echec pendant la phase : Preparation du rootfs postmarketOS
Commande : apk add ...
Code retour : 1
Cause : impossible de telecharger un paquet
Action : verifier la connexion Internet et relancer l'installation.
Installation interrompue.
========================================================================
```

Exemple via le trap `ERR` :

```text
========================================================================
[ERREUR] Echec pendant la phase : Partitionnement de la cle USB
Commande : cgpt create /dev/sda
Code retour : 1
Cause : une commande a echoue ; voir le message ci-dessus.
Action : verifier l'etat du systeme et relancer l'installation.
Installation interrompue.
========================================================================
```

Exemple de progression :

```text
[1/8] Verification pre-installation (preflight)...
[2/8] Selection de la cle USB...
[3/8] Preparation du rootfs postmarketOS...
[4/8] Recuperation du noyau ChromeOS...
[5/8] Confirmation avant effacement...
[6/8] Partitionnement de la cle USB...
[7/8] Installation des paquets postmarketOS...
[8/8] Verification finale...
```

---

## 4. Sécurité (non affaiblie)

- Les protections contre l'eMMC et le disque système sont intactes
  (`scripts/lib-target.sh`, `scripts/lib-usb-select.sh`).
- Aucun contournement des confirmations avant opération destructive
  (`confirm_target`, `CONFIRM_ERASE`).
- Les erreurs de partitionnement, formatage, extraction du rootfs et écriture
  du FIT arrêtent l'installation (`die` / `tarkin_error`).
- Une erreur de détection ou de validation du disque cible ne permet jamais de
  continuer.

---

## 5. Tests executés

### Suite `error-display` (10 tests, tous passés)

| # | Test | Résultat |
|---|------|----------|
| 1 | Une commande simulée qui échoue affiche immédiatement son erreur | ok |
| 2 | Le code de retour est correctement conservé | ok |
| 3 | Le nom de la phase est affiché dans le message d'erreur | ok |
| 4 | Le script s'arrête après une erreur critique | ok |
| 5 | Les erreurs des pipelines ne sont pas ignorées | ok |
| 6 | Aucun fichier de log n'est créé automatiquement | ok |
| 7 | Aucun fichier temporaire ne reste après une erreur | ok |
| 8 | Une erreur de partitionnement arrête l'installation | ok |
| 9 | Une erreur de récupération du noyau arrête l'installation | ok |
| 10 | Une erreur d'écriture du FIT arrête l'installation | ok |

### Autres suites (inchangées, toutes passées)

| Suite | Résultat |
|-------|----------|
| usb-install-clean | 23/23 |
| usb-wipe-security | 17/17 |
| structure | 30/30 |

### Tests impossibles dans l'environnement

| Suite | Raison |
|-------|--------|
| phase22, phase9-build | Nécessitent root et des loop devices (préexistant) |
| Tests avec vrai périphérique USB | Interdiction d'écrire sur un disque physique |

Aucun test nécessitant root n'a été déclaré réussi sans avoir été exécuté.

---

## 6. Limites restantes

1. Certaines opérations de meilleure effort (nettoyage de `cleanup()`,
   réglage sysctl dans `throttle_writeback()`, lecture optionnelle de
   `recovery.txt`) conservent des `|| true` ou `2>/dev/null` — ces échecs
   ne sont pas critiques pour l'installation.
2. Le trap `ERR` ne peut pas intercepter les échecs dans les substitutions de
   commande `$(...)` qui réussissent mais produisent une sortie vide ; ces cas
   sont gérés par des vérifications explicites (`[[ -n ... ]]` ou `|| die`).
3. `tarkin_pipe` nécessite `set -o pipefail` dans l'appelant (déjà présent
   via `set -euo pipefail` dans l'installateur).

---

## 7. Commit et push

Les modifications sont commises et poussées sur
`arena/928e7073-postmarketos-sur-google-tarkin`.
