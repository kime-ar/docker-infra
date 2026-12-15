#!/usr/bin/env bash
# Instala el chequeo diario de upstream de dCal (09:15, hora del servidor).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRON_LINE="15 9 * * * cd ${ROOT_DIR} && ./scripts/dcal-upstream-check.sh >> ${ROOT_DIR}/data/dcal-upstream/check.log 2>&1"
MARKER="scripts/dcal-upstream-check.sh"

mkdir -p "${ROOT_DIR}/data/dcal-upstream"
if crontab -l 2>/dev/null | grep -qF "$MARKER"; then
  echo "El cron ya está instalado:"
  crontab -l | grep -F "$MARKER"
  exit 0
fi
(crontab -l 2>/dev/null; echo "$CRON_LINE") | crontab -
echo "Cron instalado (diario 09:15):"
echo "  $CRON_LINE"
