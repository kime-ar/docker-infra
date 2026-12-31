#!/usr/bin/env bash
# Instala o reconfigura un runner de GitHub Actions como servicio systemd.
# Uso: sudo RUNNER_VERSION=x.y.z RUNNER_SHA256=<sha256> bash scripts/install-github-runner.sh <número>
# RUNNER_GROUP es opcional (--runnergroup). El token se pide por teclado y no se guarda.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIMITS_SRC="${ROOT_DIR}/runners/limits.conf"
RUNNER_USER="gh-runner"
ORG_URL="https://github.com/kime-ar"
ORG_NAME="kime-ar"

usage() {
  echo "Uso: sudo RUNNER_VERSION=<versión> RUNNER_SHA256=<sha256> $0 <número>" >&2
  echo "Opcional: RUNNER_GROUP=<grupo> para --runnergroup." >&2
  exit 1
}

require_root() {
  if [[ "$(id -u)" -ne 0 ]]; then
    echo "Este script se corre con sudo." >&2
    exit 1
  fi
}

require_cmds() {
  local cmd
  for cmd in curl tar sha256sum systemctl runuser; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "Falta el comando requerido: ${cmd}" >&2
      exit 1
    fi
  done
}

normalize_unit() {
  local unit="$1"
  if [[ "$unit" != *.service ]]; then
    unit="${unit}.service"
  fi
  printf '%s' "$unit"
}

unit_from_install_dir() {
  local install_dir="$1"
  local runner_name="$2"
  if [[ -f "${install_dir}/.service" ]]; then
    normalize_unit "$(tr -d '[:space:]' < "${install_dir}/.service")"
  else
    normalize_unit "actions.runner.${ORG_NAME}.${runner_name}"
  fi
}

apply_dropins() {
  local unit="$1"
  local runner_home="$2"
  local dropin_dir="/etc/systemd/system/${unit}.d"

  install -d -m 0755 "$dropin_dir"
  install -m 0644 "$LIMITS_SRC" "${dropin_dir}/limits.conf"
  cat > "${dropin_dir}/home.conf" <<EOF
[Service]
Environment=HOME=${runner_home}
EOF
  chmod 0644 "${dropin_dir}/home.conf"
}

reload_and_restart() {
  local unit="$1"
  systemctl daemon-reload
  systemctl restart "$unit"
  systemctl --no-pager --full status "$unit"
}

cleanup_tmp() {
  if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR}" ]]; then
    rm -rf "$TMP_DIR"
  fi
}

download_and_extract() {
  local install_dir="$1"
  local archive="actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz"
  local url="https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/${archive}"

  TMP_DIR="$(mktemp -d)"
  trap cleanup_tmp EXIT

  echo "==> Descargando ${archive}"
  curl -fsSL -o "${TMP_DIR}/${archive}" "$url"
  echo "==> Verificando SHA-256"
  (
    cd "$TMP_DIR"
    printf '%s  %s\n' "$RUNNER_SHA256" "$archive" | sha256sum -c -
  )

  echo "==> Extrayendo en ${install_dir}"
  tar -xzf "${TMP_DIR}/${archive}" -C "$install_dir"
  chown -R "${RUNNER_USER}:${RUNNER_USER}" "$install_dir"
}

if [[ $# -ne 1 ]]; then
  usage
fi

RUNNER_NUM="$1"
if [[ ! "$RUNNER_NUM" =~ ^[1-9][0-9]*$ ]]; then
  echo "El número de runner tiene que ser un entero positivo." >&2
  exit 1
fi

require_root
require_cmds

if [[ ! -f "$LIMITS_SRC" ]]; then
  echo "No encuentro ${LIMITS_SRC}" >&2
  exit 1
fi

if [[ -z "${RUNNER_VERSION:-}" ]]; then
  echo "Definí RUNNER_VERSION (por ejemplo 2.339.1)." >&2
  exit 1
fi
if [[ ! "$RUNNER_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "RUNNER_VERSION tiene que tener forma x.y.z" >&2
  exit 1
fi

if [[ -z "${RUNNER_SHA256:-}" ]]; then
  echo "Definí RUNNER_SHA256 con el checksum del paquete linux-x64." >&2
  exit 1
fi
if [[ ! "$RUNNER_SHA256" =~ ^[A-Fa-f0-9]{64}$ ]]; then
  echo "RUNNER_SHA256 tiene que ser un SHA-256 hexadecimal de 64 caracteres." >&2
  exit 1
fi

if ! id -u "$RUNNER_USER" >/dev/null 2>&1; then
  echo "No existe el usuario ${RUNNER_USER}." >&2
  exit 1
fi

RUNNER_NAME="kime-infra-${RUNNER_NUM}"
INSTALL_DIR="/home/${RUNNER_USER}/runners/${RUNNER_NAME}"
RUNNER_HOME="/home/${RUNNER_USER}/homes/${RUNNER_NAME}"

install -d -o "$RUNNER_USER" -g "$RUNNER_USER" -m 0750 \
  "/home/${RUNNER_USER}/runners" \
  "/home/${RUNNER_USER}/homes" \
  "$INSTALL_DIR" \
  "$RUNNER_HOME"

already_configured=0
if [[ -f "${INSTALL_DIR}/.runner" ]]; then
  already_configured=1
fi

if (( already_configured )); then
  UNIT="$(unit_from_install_dir "$INSTALL_DIR" "$RUNNER_NAME")"
  if [[ -f "/etc/systemd/system/${UNIT}" ]]; then
    echo "==> ${RUNNER_NAME} ya está configurado; actualizo drop-ins y reinicio."
    apply_dropins "$UNIT" "$RUNNER_HOME"
    reload_and_restart "$UNIT"
    exit 0
  fi
  echo "==> ${RUNNER_NAME} ya está configurado; falta la unidad systemd, sigo desde svc.sh install."
else
  if [[ ! -x "${INSTALL_DIR}/config.sh" ]]; then
    download_and_extract "$INSTALL_DIR"
  fi

  if [[ ! -x "${INSTALL_DIR}/config.sh" ]]; then
    echo "No encuentro config.sh en ${INSTALL_DIR}." >&2
    exit 1
  fi

  echo "Pegá el token de registro de GitHub (no se muestra)."
  printf 'Token: '
  read -rs RUNNER_TOKEN
  printf '\n'
  if [[ -z "$RUNNER_TOKEN" ]]; then
    echo "El token de registro está vacío." >&2
    exit 1
  fi

  config_args=(
    --unattended
    --url "$ORG_URL"
    --token "$RUNNER_TOKEN"
    --name "$RUNNER_NAME"
    --labels kime
  )
  if [[ -n "${RUNNER_GROUP:-}" ]]; then
    config_args+=(--runnergroup "$RUNNER_GROUP")
  fi

  echo "==> Configurando ${RUNNER_NAME} como ${RUNNER_USER}"
  (
    cd "$INSTALL_DIR"
    runuser -u "$RUNNER_USER" -- env \
      HOME="$RUNNER_HOME" \
      USER="$RUNNER_USER" \
      LOGNAME="$RUNNER_USER" \
      ./config.sh "${config_args[@]}"
  )
  unset RUNNER_TOKEN
  config_args=()
fi

echo "==> Instalando servicio systemd"
(
  cd "$INSTALL_DIR"
  ./svc.sh install "$RUNNER_USER"
)

UNIT="$(unit_from_install_dir "$INSTALL_DIR" "$RUNNER_NAME")"
echo "==> Aplicando drop-ins a ${UNIT}"
apply_dropins "$UNIT" "$RUNNER_HOME"

echo "==> Recargando systemd e iniciando ${UNIT}"
systemctl daemon-reload
systemctl start "$UNIT"
systemctl --no-pager --full status "$UNIT"
