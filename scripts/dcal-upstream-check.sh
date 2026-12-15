#!/usr/bin/env bash
# Revisa si Dapta publicó cambios en dCal que todavía no están en tu fork y,
# si hay algo nuevo, avisa con un resumen de lo que hay que mirar:
#   - migraciones nuevas (hay que correrlas en Railway antes de pushear)
#   - variables de entorno nuevas
#   - cambios en los contratos que usa kime-auth (login / calendario)
#   - Dockerfiles tocados, y mounts que Railway rechaza
#   - si el merge con tus parches va a tener conflictos
#
# Solo hace `git fetch`: no toca el working tree ni tu rama.
# Avisa una vez por cada commit nuevo de upstream (estado en data/dcal-upstream/).
#
#   bash scripts/dcal-upstream-check.sh            # chequeo + aviso
#   bash scripts/dcal-upstream-check.sh --print    # solo imprime, sin avisar
#   bash scripts/dcal-upstream-check.sh --force    # avisa aunque ya haya avisado
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

UPSTREAM_URL="https://github.com/Dapta-Tech/dapta-calendars-slate.git"
REPO="${DCAL_REPO:-$ROOT_DIR/../repositories/dcal}"
BRANCH="${DCAL_BRANCH:-main}"
STATE_DIR="$ROOT_DIR/data/dcal-upstream"
PRINT_ONLY=false
FORCE=false
for arg in "$@"; do
  case "$arg" in
    --print) PRINT_ONLY=true ;;
    --force) FORCE=true ;;
    *) echo "Uso: $0 [--print] [--force]"; exit 2 ;;
  esac
done

read_env() {
  local key="$1" value=""
  [[ -f .env ]] && value="$(grep -E "^${key}=" .env | tail -n1 | cut -d= -f2- || true)"
  value="${value%\"}"; value="${value#\"}"; value="${value%\'}"; value="${value#\'}"
  printf '%s' "$value"
}

if [[ ! -d "$REPO/.git" ]]; then
  echo "No encuentro el clon del fork en $REPO (DCAL_REPO para otra ruta)." >&2
  exit 1
fi

git -C "$REPO" remote get-url upstream >/dev/null 2>&1 \
  || git -C "$REPO" remote add upstream "$UPSTREAM_URL"
git -C "$REPO" fetch --quiet upstream "$BRANCH"
git -C "$REPO" fetch --quiet origin "$BRANCH"

OURS="origin/$BRANCH"        # lo que está en tu fork (lo que deploya Railway)
THEIRS="upstream/$BRANCH"
THEIRS_SHA="$(git -C "$REPO" rev-parse "$THEIRS")"
BEHIND="$(git -C "$REPO" rev-list --count "$OURS..$THEIRS")"

mkdir -p "$STATE_DIR"
if [[ "$BEHIND" -eq 0 ]]; then
  echo "dCal: tu fork está al día con upstream."
  exit 0
fi
if ! $PRINT_ONLY && ! $FORCE && [[ "$(cat "$STATE_DIR/last-notified" 2>/dev/null || true)" == "$THEIRS_SHA" ]]; then
  echo "dCal: $BEHIND commits nuevos en upstream (ya avisado)."
  exit 0
fi

BASE="$(git -C "$REPO" merge-base "$OURS" "$THEIRS")"
changed() { git -C "$REPO" diff --name-only "$BASE" "$THEIRS" -- "$@"; }
indent() { sed 's/^/    /'; }

report="$(
  echo "dCal upstream: $BEHIND commits nuevos sin integrar en tu fork"
  echo
  git -C "$REPO" log --no-merges --format='  • %s (%ad)' --date=short "$OURS..$THEIRS" | head -n 15
  [[ "$BEHIND" -gt 15 ]] && echo "  … y $((BEHIND - 15)) más"
  echo

  attention=0

  migrations="$(changed packages/db/migrations/postgres | grep '\.sql$' || true)"
  if [[ -n "$migrations" ]]; then
    attention=1
    echo "🗄  MIGRACIONES NUEVAS — correrlas en Railway antes de pushear el fork:"
    echo "$migrations" | indent
  fi

  newvars="$(git -C "$REPO" diff "$BASE" "$THEIRS" -- .env.example \
    | grep -E '^\+#? ?[A-Z][A-Z0-9_]+=' | sed -E 's/^\+#? ?([A-Z0-9_]+)=.*/\1/' | sort -u || true)"
  if [[ -n "$newvars" ]]; then
    attention=1
    echo "⚙️  Variables nuevas en .env.example (revisar si aplican a api/web):"
    echo "$newvars" | indent
  fi

  auth="$(changed apps/web/lib/auth-session.ts apps/web/lib/iam.ts apps/web/app/api/auth \
    apps/api/src/auth.provider.workos.ts apps/api/src/jwt.ts || true)"
  if [[ -n "$auth" ]]; then
    attention=1
    echo "🔐 Cambió el contrato de login que implementa kime-auth:"
    echo "$auth" | indent
  fi

  cal="$(changed apps/api/src/calendar.backend.generic.ts apps/api/src/calendar.http-provider.ts \
    packages/calendar || true)"
  if [[ -n "$cal" ]]; then
    attention=1
    echo "📅 Cambió el contrato de calendario que implementa kime-auth:"
    echo "$cal" | indent
  fi

  docker="$(changed apps/api/Dockerfile apps/web/Dockerfile || true)"
  if [[ -n "$docker" ]]; then
    attention=1
    echo "🐳 Dockerfiles modificados (ahí están tus parches para Railway):"
    echo "$docker" | indent
    bad="$(git -C "$REPO" show "$THEIRS:apps/api/Dockerfile" "$THEIRS:apps/web/Dockerfile" 2>/dev/null \
      | grep -nE -- '--mount=type=(secret|ssh)|--mount=type=cache,id=[^s]' || true)"
    [[ -n "$bad" ]] && echo "    ⚠️  upstream trae mounts que Railway rechaza: tu versión parcheada tiene que ganar en el merge"
  fi

  if git -C "$REPO" merge-tree --write-tree --name-only --no-messages "$OURS" "$THEIRS" >/dev/null 2>&1; then
    echo "✅ El merge con tu fork entra sin conflictos."
  else
    attention=1
    echo "⚠️  El merge va a tener CONFLICTOS en:"
    git -C "$REPO" merge-tree --write-tree --name-only --no-messages "$OURS" "$THEIRS" 2>/dev/null \
      | tail -n +2 | grep -v '^$' | indent || true
  fi

  [[ "$attention" -eq 0 ]] && echo "Nada que toque migraciones, variables, contratos ni Dockerfiles: actualización tranquila."
  echo
  echo "Siguiente: cd ~/projects/docker-infra && make dcal-sync"
)"

printf '%s\n' "$report" | tee "$STATE_DIR/last-report.txt"

$PRINT_ONLY && exit 0

NOTIFY_URL="${DCAL_NOTIFY_URL:-$(read_env DCAL_NOTIFY_URL)}"
[[ -z "$NOTIFY_URL" ]] && NOTIFY_URL="$(read_env WATCHTOWER_NOTIFICATION_URL)"
if [[ -n "$NOTIFY_URL" ]]; then
  docker run --rm containrrr/shoutrrr:latest send \
    --url "$NOTIFY_URL" --title "dCal: $BEHIND commits nuevos en upstream" --message "$report" >/dev/null
  echo "Aviso enviado."
else
  echo "Sin DCAL_NOTIFY_URL ni WATCHTOWER_NOTIFICATION_URL en .env: solo quedó en $STATE_DIR/last-report.txt"
fi
echo "$THEIRS_SHA" > "$STATE_DIR/last-notified"
