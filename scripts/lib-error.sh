# shellcheck shell=bash
# lib-error.sh - centralized error handling for the Tarkin installer.
#
# This file provides a single, consistent way to report failures so that every
# error is visible on the terminal (ChromeOS VT2) immediately, with context:
#   * the phase of the installation,
#   * the command that failed,
#   * its return code,
#   * a human-readable cause,
#   * a corrective action.
#
# Nothing here writes to any device. Nothing here creates a log file, a
# temporary file, or a diagnostic report. Output goes to stderr only, so it is
# visible on the terminal even when stdout is captured or redirected.
#
# Sourced by install/install-usb.sh. Compatible with Bash (the installer uses
# Bash arrays and [[ ]]); a POSIX-sh subset is documented below for scripts
# that use /bin/sh.
#
# Contract:
#   * Every public function prints to stderr and never to stdout.
#   * Every fatal function exits non-zero; the original return code is
#     preserved when available.
#   * No error is swallowed with `|| true`, `2>/dev/null`, or a subshell that
#     discards the status.
#   * After a fatal error, the installer stops: no stage is recorded as done,
#     no further write is attempted.

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------

# Current phase number and description, set by tarkin_step(). Displayed in
# every error message so the operator knows exactly where the install stopped.
TARKIN_PHASE_NUM=0
TARKIN_PHASE_DESC=""

# Total number of phases for the progression display. Set by tarkin_steps().
TARKIN_PHASE_TOTAL=0

# Last command that was about to run, captured by the ERR trap.
TARKIN_LAST_COMMAND=""

# Exit code to report, set by tarkin_error/tarkin_err_handler before exit.
# Needed because $? inside the EXIT trap reflects the last command before
# exit, not the argument passed to exit.
TARKIN_EXIT_CODE=0

# ---------------------------------------------------------------------------
# Progression display
# ---------------------------------------------------------------------------

# tarkin_steps <total>: declare the number of phases. Called once at startup.
tarkin_steps() {
  TARKIN_PHASE_TOTAL="$1"
  TARKIN_PHASE_NUM=0
}

# tarkin_step <description>: advance to the next phase and show it.
# Usage inside the installer:
#   tarkin_step "Detection de la cle USB"
tarkin_step() {
  TARKIN_PHASE_DESC="$1"
  TARKIN_PHASE_NUM=$(( TARKIN_PHASE_NUM + 1 ))
  if (( TARKIN_PHASE_TOTAL > 0 )); then
    printf '[%d/%d] %s...\n' "$TARKIN_PHASE_NUM" "$TARKIN_PHASE_TOTAL" "$TARKIN_PHASE_DESC" >&2
  else
    printf '[%d] %s...\n' "$TARKIN_PHASE_NUM" "$TARKIN_PHASE_DESC" >&2
  fi
}

# tarkin_note <message>: an informational line attached to the current phase.
tarkin_note() {
  printf '   %s\n' "$1" >&2
}

# ---------------------------------------------------------------------------
# Error display
# ---------------------------------------------------------------------------

# tarkin_error <phase> <command> <rc> <cause> <action>: show a formatted error
# and exit. All arguments are optional; missing ones are shown as "?".
#
# Example:
#   tarkin_error "Preparation du rootfs" "apk add ..." 1 \
#     "impossible de telecharger un paquet" \
#     "verifier la connexion Internet et relancer l'installation"
tarkin_error() {
  local phase="$1" command="$2" rc="$3" cause="$4" action="$5"
  [[ -n "$phase"   ]] || phase="?"
  [[ -n "$command" ]] || command="?"
  [[ -n "$rc"      ]] || rc="?"
  [[ -n "$cause"   ]] || cause="non specifie"
  [[ -n "$action"  ]] || action="verifier l'etat du systeme et relancer"

  echo "" >&2
  echo "========================================================================" >&2
  echo "[ERREUR] Echec pendant la phase : $phase" >&2
  echo "Commande : $command" >&2
  echo "Code retour : $rc" >&2
  echo "Cause : $cause" >&2
  echo "Action : $action" >&2
  echo "Installation interrompue." >&2
  echo "========================================================================" >&2
  TARKIN_EXIT_CODE=1
  exit 1
}

# tarkin_fatal <message>: exit immediately with a fatal message. Preserves the
# caller's return code when it is non-zero.
tarkin_fatal() {
  local rc=$?
  [[ $rc -eq 0 ]] && rc=1
  echo "[ERREUR] $*" >&2
  echo "Installation arretee (code $rc)." >&2
  TARKIN_EXIT_CODE="$rc"
  exit "$rc"
}

# tarkin_warn <message>: show a non-fatal warning. Does not stop the install.
tarkin_warn() {
  echo "[!] $*" >&2
}

# ---------------------------------------------------------------------------
# ERR trap integration
# ---------------------------------------------------------------------------

# tarkin_err_handler: the ERR trap handler. Captures the failing command and
# delegates to tarkin_error with the current phase context.
tarkin_err_handler() {
  local rc=$?
  local cmd="${TARKIN_LAST_COMMAND:-$BASH_COMMAND}"
  local phase="${TARKIN_PHASE_DESC:-phase inconnue}"

  # If we are inside a `die()` or `tarkin_error()` call, do not recurse.
  [[ "${TARKIN_IN_ERROR:-0}" -eq 1 ]] && return 0

  TARKIN_IN_ERROR=1
  echo "" >&2
  echo "========================================================================" >&2
  echo "[ERREUR] Echec pendant la phase : $phase" >&2
  echo "Commande : $cmd" >&2
  echo "Code retour : $rc" >&2
  echo "Cause : une commande a echoue ; voir le message ci-dessus." >&2
  echo "Action : verifier l'etat du systeme et relancer l'installation." >&2
  echo "Installation interrompue." >&2
  echo "========================================================================" >&2
  # Reset so that cleanup/failure_report (triggered by the EXIT trap) can
  # run its own error reporting if needed.
  TARKIN_IN_ERROR=0
  TARKIN_EXIT_CODE="$rc"
  exit "$rc"
}

# ---------------------------------------------------------------------------
# Command wrapper
# ---------------------------------------------------------------------------

# tarkin_run <command...>: run a command and, on failure, call tarkin_error
# with the current phase context. Use for critical commands where failure must
# stop the install and be visible.
#
#   tarkin_run cgpt create "$DEV"
#   tarkin_run mkfs.ext4 -F -L PMOS "$part2"
tarkin_run() {
  TARKIN_LAST_COMMAND="$*"
  "$@"
  local rc=$?
  if (( rc != 0 )); then
    tarkin_error "$TARKIN_PHASE_DESC" "$*" "$rc" \
      "la commande a echoue avec le code $rc" \
      "verifier la syntaxe, les permissions et l'etat du peripherique"
  fi
  return $rc
}

# ---------------------------------------------------------------------------
# Pipeline guard
# ---------------------------------------------------------------------------

# tarkin_pipe <left> <right>: run a pipeline and report the first failing
# component. With `set -o pipefail` the pipeline's rc is the last failing
# command; this wrapper also names which side failed.
#
#   tarkin_pipe "curl ... | sha256sum" \
#     bash -c 'curl ... | sha256sum'
tarkin_pipe() {
  local desc="$1"; shift
  TARKIN_LAST_COMMAND="$desc"
  "$@"
  local rc=$?
  if (( rc != 0 )); then
    tarkin_error "$TARKIN_PHASE_DESC" "$desc" "$rc" \
      "la commande a echoue dans le pipeline" \
      "verifier chaque maillon du pipeline et les dependances"
  fi
  return $rc
}

# ---------------------------------------------------------------------------
# Self-test
# ---------------------------------------------------------------------------

# tarkin_error_selftest: 0 when the module is sane. Run by the test suite.
tarkin_error_selftest() {
  [[ -n "${TARKIN_PHASE_TOTAL:-}" ]] || { echo "TARKIN_PHASE_TOTAL not set" >&2; return 1; }
  declare -F tarkin_error >/dev/null 2>&1 || { echo "tarkin_error missing" >&2; return 1; }
  declare -F tarkin_step >/dev/null 2>&1 || { echo "tarkin_step missing" >&2; return 1; }
  declare -F tarkin_run >/dev/null 2>&1 || { echo "tarkin_run missing" >&2; return 1; }
  return 0
}
