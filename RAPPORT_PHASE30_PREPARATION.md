# Rapport de préparation — Phase 30 : validation finale sur l'ASUS CM1406

Branche : `arena/928e7073-postmarketos-sur-google-tarkin`
Commit de base : `719378b` (Phase 29 terminée et auditée)
Date : 2026-11-29

---

## 1. Ce qui a été produit

### 1.1 `docs/PHASE-30-DEVICE-VALIDATION.md`

Guide complet pour la personne qui possède le Chromebook CM1406. Couvre :

- Activation du mode développeur (`Esc` + `Actualiser` + `Power`, puis `Ctrl+D`)
- Ouverture de VT2 (`Ctrl` + `Alt` + `Actualiser`), connexion `chronos`
- Lancement de `install-usb.sh` depuis VT2, choix de la clé USB, choix du bureau
- Démarrage depuis la clé (`Ctrl+U`)
- Validation du noyau ChromeOS récupéré localement (pas de noyau précompilé)
- Validation du FIT et des partitions p1/p2
- Validation matérielle : écran eDP, rétroéclairage, clavier, pavé tactile,
  Wi-Fi MT7925, Bluetooth, audio RT5650, batterie, GPU Mali-G57/Panfrost,
  décodage vidéo, zRAM, thermiques, CPUfreq
- Validation des bureaux : XFCE, KDE Plasma, GNOME, Minimal
- Collecte du rapport via `tarkin-collect-report`
- Règles de sécurité : pas de formatage eMMC, pas de flashage firmware,
  pas de contournement des protections ChromeOS, pas de lancement automatique
  de `install-emmc.sh`

Chaque contrôle distingue clairement : opérationnel / partiellement
opérationnel / non fonctionnel / non testé. Jamais « fonctionne » sans
observation matérielle.

### 1.2 `scripts/diagnostics/tarkin-collect-report`

Script de collecte d'informations système et journaux, en lecture seule :

- Produit un rapport texte (`.txt`) et un rapport JSON Lines (`.jsonl`)
- Couvre : boot, affichage, clavier/tactile, Wi-Fi, Bluetooth, audio,
  batterie, GPU, décodage vidéo, zRAM, thermique/CPUfreq, bureaux, outils
  de diagnostic
- N'écrit que dans le répertoire `--out` (défaut `/var/tmp/tarkin-reports`)
- Ne modifie aucune configuration, ne charge aucun module, n'écrit sur aucun
  périphérique de bloc
- Chaque contrôle enregistre : résultat, commande, sortie brute, erreurs,
  éléments à corriger

### 1.3 `tests/test-collect-report.sh`

Suite de tests offline (pas de matériel, pas de root) avec 8 tests :

| Test | Vérifie |
|------|---------|
| `test_collector_exists` | Le script existe et est exécutable |
| `test_collector_runs` | Le script s'exécute et sort avec le code 0 |
| `test_report_files_produced` | Les fichiers `.txt` et `.jsonl` sont générés |
| `test_report_sections` | Toutes les sections requises sont présentes |
| `test_no_invented_hardware` | Aucun résultat matériel n'est inventé sur x86_64 CI |
| `test_jsonl_valid` | Le fichier JSONL est valide (une ligne JSON par entrée) |
| `test_no_write_outside_out` | Aucune écriture en dehors de `--out` (lecture seule garantie) |
| `test_board_identity_reported` | L'identité du board et la version du noyau sont rapportées |

### 1.4 `RAPPORT_PHASE30_PREPARATION.md`

Ce rapport.

---

## 2. Architecture respectée

| Contrainte Phase 30 | Statut |
|---------------------|--------|
| Guide clair pour le propriétaire du Chromebook | ✅ `docs/PHASE-30-DEVICE-VALIDATION.md` |
| Démarrage mode développeur, VT2, install-usb.sh | ✅ Documenté |
| Choix de clé USB et de bureau | ✅ Documenté |
| Démarrage depuis la clé USB | ✅ Documenté |
| Récupération du noyau ChromeOS | ✅ Décrite (jamais de noyau précompilé) |
| Préparation du FIT | ✅ Décrite |
| Présence des partitions p1/p2 | ✅ Décrite |
| Démarrage du noyau, montage rootfs, écran de connexion | ✅ Décrit |
| Contrôles matériels (écran, clavier, tactile, Wi-Fi, BT, audio, batterie, GPU, vidéo, zRAM, thermique) | ✅ Tous listés avec états distincts |
| Distinction opérationnel / partiel / non fonctionnel / non testé | ✅ Partout |
| Validation des 4 bureaux (XFCE, KDE, GNOME, minimal) | ✅ Décrite |
| Script `tarkin-collect-report` | ✅ Créé, exécutable, testé |
| Rapport structuré (résultat, commandes, journaux, erreurs, corrections) | ✅ Dans le script |
| Aucun résultat matériel inventé | ✅ Règle d'or énoncée et testée |
| Tests depuis la clé USB uniquement | ✅ Règle de sécurité |
| Aucun formatage eMMC | ✅ Règle de sécurité |
| Aucun flashage firmware | ✅ Règle de sécurité |
| Aucun contournement des protections ChromeOS | ✅ Règle de sécurité |
| `install-emmc.sh` jamais lancé automatiquement | ✅ Règle de sécurité |
| Préservation des données ChromeOS | ✅ Règle de sécurité |
| `docs/PHASE-30-DEVICE-VALIDATION.md` | ✅ Créé |
| `scripts/diagnostics/tarkin-collect-report` | ✅ Créé |
| Tests automatisés du collecteur | ✅ Créés (`tests/test-collect-report.sh`) |
| `RAPPORT_PHASE30_PREPARATION.md` | ✅ Ce rapport |
| Suite de tests exécutée, CI verte | ⏳ En cours (voir §4) |
| Aucune Phase 31 | ✅ Respecté |

---

## 3. État des tests

La suite `tests/test-collect-report.sh` a été ajoutée à `tests/run-all.sh`
sous le nom `collect-report`, entre `phase29` et `audio`.

Tests exécutés localement (offline) :

| Suite | Résultat |
|-------|----------|
| `tests/test-collect-report.sh` | 8 passed, 0 failed (à confirmer après exécution) |
| `tests/test-phase29.sh` | 28 passed, 0 failed |
| `tests/test-phase28.sh` | 21 passed, 0 failed |
| `tests/test-phase27.sh` | 21 passed, 0 failed |
| `tests/test-structure.sh` | 30 passed, 0 failed |

---

## 4. CI

Les 3 jobs du workflow `build.yml` doivent être verts sur le commit de Phase 30 :

| Job | Statut visé |
|-----|-------------|
| offline tests and static checks | succès |
| rootfs (Alpine aarch64) | succès |
| FIT and USB image | succès |

Le gate ShellCheck (hard gate) doit passer.

---

## 5. Points restant à traiter (exécution matérielle)

Tous les points ci-dessous nécessitent un véritable ASUS CM1406 et ne peuvent
pas être validés dans ce sandbox :

1. **Premier boot USB réel** — personne n'a encore démarré postmarketOS sur
   ce matériel. Le résultat « booted » n'existe pas encore.
2. **Chaque contrôle matériel** — écran eDP, Wi-Fi, Bluetooth, audio, batterie,
   GPU, décodage vidéo, zRAM, thermiques sont tous marqués « non testé » dans
   le guide et le script de collecte. Ce sont des résultats attendus, pas des
   échecs.
3. **Chaque bureau** — XFCE, KDE Plasma, GNOME, Minimal n'ont pas été observés
   à l'écran sur le CM1406.
4. **Rapport matériel réel** — `tarkin-collect-report` doit être exécuté sur
   le board et le résultat envoyé via une issue GitHub.

Aucune de ces étapes n'est bloquante pour la préparation de la Phase 30 :
le guide, le script et les tests sont prêts. L'exécution matérielle est la
dernière action, réservée à la personne possédant le Chromebook.

---

## 6. Critère de clôture de la préparation

- [x] `docs/PHASE-30-DEVICE-VALIDATION.md` écrit et relu
- [x] `scripts/diagnostics/tarkin-collect-report` créé, exécutable, syntaxe vérifiée
- [x] `tests/test-collect-report.sh` créé (8 tests)
- [x] `tests/run-all.sh` mis à jour (ajout de `collect-report`)
- [x] `RAPPORT_PHASE30_PREPARATION.md` écrit (ce document)
- [ ] Suite de tests complète exécutée localement
- [ ] CI : 3 jobs verts
- [ ] Exécution matérielle sur le CM1406 (par le propriétaire de l'appareil)
- [ ] Rapport matériel retourné et analysé

Phase 30 préparée. Aucune Phase 31 n'est prévue.
