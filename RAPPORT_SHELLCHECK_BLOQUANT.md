# Rapport — Blocage ShellCheck (Phase 27)

## Ce qui est fait (validé localement, tout vert)

**Cause originelle de l'échec CI (run 47551371068, commit 63532dd) — RÉSOLUE :**
Ce n'était pas ShellCheck. C'était `test-structure.sh` (test `documented repo paths all exist`) car `docs/DESKTOPS.md` référence `tests/test-phase27.sh`, supprimé par erreur pendant le diagnostic. 29/30 passés, 1 échoué.

- Restauré `tests/test-phase27.sh` (21 tests) + les deux docteurs fonctionnels (`tarkin-desktop-doctor`, `tarkin-session-doctor`).
- Commit `c3e1889` puis `78d2ea1`, poussés sur `arena/928e7073-postmarketos-sur-google-tarkin`.
- Validation locale : `test-structure.sh` 30/30 ; `test-phase27.sh` 21/21 ; `check-packages.sh --offline` rc=0 ; `bash -n` / `sh -n` OK sur tous les fichiers.

## Le blocage restant : ShellCheck en CI

À partir du commit `c3e1889` (quando j'ai restauré `tests/test-phase27.sh` et les docteurs complets), le job `offline tests and static checks` échoue à l'étape **shellcheck** (step 4, hard gate, sans `continue-on-error`).

Preuve que ShellCheck passait avant : au run 47551371068 (63532dd), le step shellcheck était **success** (la suite offline s'est exécutée et a échoué ensuite). Les docteurs étaient alors des stubs `#!/bin/sh` vides et `test-phase27.sh` n'existait pas.

Les fichiers ShellCheck-checkés qui ont changé entre 63532dd (pass) et HEAD (fail) sont exactement 3 :
- `tests/test-phase27.sh` (nouveau)
- `rootfs/usr/local/bin/tarkin-desktop-doctor` (stub → implémentation complète)
- `rootfs/usr/local/bin/tarkin-session-doctor` (stub → implémentation complète)

## Ce que j'ai tenté (5 pushes, ShellCheck échoue à chaque fois)

1. `9aa059f` — Refactor `test-phase27.sh` : retiré `declare -A` + `${!var}` (associative array / expansion indirecte), retiré locaux inutilisés, séparé déclarations/assignations. → Échec.
2. `7601736` — Retiré la variable inutilisée `comp` (candidat SC2034). → Échec.
3. `67d41e1` — Réparé `is_tarkin()` : le `return 0` était à droite d'un pipe (sous-shell), donc `is_tarkin()` retournait toujours 1 sur les cartes device-tree. Mis dans un `if … then` (shell courant). → Échec.
4. `a2efc57` — Ajouté `# shellcheck source=scripts/lib-desktop.sh` adjacent à chaque `. "$LIBDESKTOP"` (candidat SC1090). → Échec.

## Ce que j'ai vérifié par inspection de code

- **SC2086 écarté** : scanner rigoureux des expansions `$` sur les 3 fichiers + tous les fichiers ShellCheck-checkés du repo — toutes les expansions des 3 fichiers sont entre doubles guillemets, dans des assignations (protégées), ou dans des heredocs (données).
- **SC2059 écarté** : chaînes de format `printf` toutes littérales (`%s` + args séparés).
- **SC1xxx écarté** : `bash -n` / `sh -n` OK, pas de syntaxe invalide.
- **SC2030/31 écartés** : ce sont des warnings (wiki ShellCheck), pas d'erreurs sous `-S error` ; les boucles `while … done <<HEREDOC` tournent dans le shell courant.
- **SC1090 écarté** : warning. Directives `source=` ajoutées correctement.
- **SC2034 écarté** : exclu via `-e SC2034` ; aucun reste d'inutilisé.
- **SC2155 écarté** : pas de `local var=$(cmd)`.

## Pourquoi je ne peux pas identifier l'erreur exacte

ShellCheck n'est pas exécutable localement et les logs CI sont inaccessibles :

- **Pas de binaire ShellCheck sur le système** : seul le wrapper npm (`/usr/local/bin/shellcheck`, Node.js) est présent ; il télécharge le binaire Haskell depuis GitHub releases.
- **Téléchargement bloqué** : l'URL GitHub releases redirige vers `release-assets.githubusercontent.com` (hôte non autorisé / TLS bloqué). `codeload.github.com` ne sert que les archives git, pas les assets de release.
- **apt-get** : dépôts Debian injoignables (`apt-get update` échoue, connexion refusée). `shellcheck` absent du cache apt.
- **pip/PyPI** : joignable mais il n'existe pas de ShellCheck Python natif ; le wrapper npm télécharge le binaire depuis GitHub (bloqué).
- **Go/Rust/Cargo** : indisponibles, pas de compilation Haskell possible.
- **Logs CI** : l'API `/actions/jobs/{id}/logs` redirige vers Azure Blob Storage (`productionresultssa5.blob.core.windows.net`, non autorisé). Les annotations du check-run ne contiennent que des messages plateforme (Node.js 20 déprécié, artifact manquant, exit code 1) — pas la sortie de ShellCheck.
- **Artifacts** : aucun artifact uploadé pour le run ShellCheck-échec.

## Demande

Pour corriger ShellCheck de façon ciblée (sans conjecture), il faut la **sortie exacte de ShellCheck**. Deux options :
1. Vous faire tourner ShellCheck localement sur le dépôt (commit `a2efc57`) et me communiquer le code d'erreur (fichier, ligne, message) ;
2. Ou me donner accès aux logs du job ShellCheck (l'URL du job est bloquée par le sandbox : `https://github.com/lino739815-ai/postmarketOS-sur-Google-Tarkin-CM1406-MT8189/actions/runs/47558858956/job/<job-id>`).

Dès que j'ai l'erreur exacte, je corrige le fichier concerné, je pousse, et j'attends le vert des 3 jobs CI avant de rédiger le rapport final (12 items).

État actuel : branche `arena/928e7073-postmarketos-sur-google-tarkin`, HEAD `a2efc57`, working tree propre, tout poussé.
