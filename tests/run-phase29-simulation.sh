#!/bin/bash
# tests/run-phase29-simulation.sh
#
# Exécute la simulation PHASE 29.4/29.5 de l'installation USB.
#
# Ce simulateur nécessite :
#   - sudo (pour créer des symlinks dans /dev et monter des devices simulés)
#   - un accès en écriture à /dev (pour créer /dev/sda, /dev/mmcblk0)
#
# Il NE PEUT PAS être intégré à tests/run-all.sh car ce dernier s'exécute
# dans un environnement CI sans privilèges root et sans accès à /dev.
#
# Usage:
#   sudo bash tests/run-phase29-simulation.sh
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

# Vérifier les prérequis
if [[ "$EUID" -ne 0 ]]; then
  echo "[!] Ce simulateur doit être exécuté avec sudo (accès à /dev requis)." >&2
  echo "    Utilisez : sudo bash $0" >&2
  exit 1
fi

if ! command -v truncate >/dev/null 2>&1; then
  echo "[!] 'truncate' est requis pour créer les fichiers sparse des disques simulés." >&2
  exit 1
fi

echo "=== PHASE 29.4/29.5 — Simulation de l'installation USB ==="
echo "Simulateur: $HERE/simulate-phase29-4-usb.sh"
echo "Dépôt: $ROOT"
echo ""

bash "$HERE/simulate-phase29-4-usb.sh"
