#!/usr/bin/env bash
# Aplica runners/limits.conf a un servicio systemd existente y lo reinicia.
# No modifica el drop-in de HOME.
# Uso: sudo bash scripts/limit-github-runner.sh <unidad>
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIMITS_SRC="${ROOT_DIR}/runners/limits.conf"

usage() {
  echo "Uso: sudo $0 <unidad>" >&2
  exit 1
}

if [[ $# -ne 1 ]]; then
  usage
fi

UNIT="$1"
if [[ ! "$UNIT" =~ ^actions\.runner\.[A-Za-z0-9._-]+\.service$ ]]; then
  echo "Unidad inválida: ${UNIT}" >&2
  echo "Tiene que coincidir con ^actions\\.runner\\.[A-Za-z0-9._-]+\\.service$" >&2
  exit 1
fi

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Este script se corre con sudo." >&2
  exit 1
fi

if [[ ! -f "$LIMITS_SRC" ]]; then
  echo "No encuentro ${LIMITS_SRC}" >&2
  exit 1
fi

if ! systemctl cat "$UNIT" >/dev/null 2>&1; then
  echo "No encuentro la unidad ${UNIT}." >&2
  exit 1
fi

DROPIN_DIR="/etc/systemd/system/${UNIT}.d"
install -d -m 0755 "$DROPIN_DIR"
install -m 0644 "$LIMITS_SRC" "${DROPIN_DIR}/limits.conf"

systemctl daemon-reload
systemctl restart "$UNIT"
systemctl --no-pager --full status "$UNIT"
