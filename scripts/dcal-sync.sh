#!/usr/bin/env bash
# Integra upstream de dCal en tu fork LOCAL, rebuildea y levanta dCal en Kime
# Infra para probarlo. No pushea: eso es el último paso, a mano, cuando lo
# probaste (el push es lo que deploya Railway).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
REPO="${DCAL_REPO:-$ROOT_DIR/../repositories/dcal}"
BRANCH="${DCAL_BRANCH:-main}"
G=(git -C "$REPO")

[[ -d "$REPO/.git" ]] || { echo "No encuentro el clon del fork en $REPO"; exit 1; }
if [[ -n "$("${G[@]}" status --porcelain)" ]]; then
  echo "El clon de dCal tiene cambios sin commitear. Resolvelos antes de sincronizar."
  exit 1
fi

"${G[@]}" remote get-url upstream >/dev/null 2>&1 \
  || "${G[@]}" remote add upstream https://github.com/Dapta-Tech/dapta-calendars-slate.git
"${G[@]}" checkout -q "$BRANCH"
"${G[@]}" pull -q --ff-only origin "$BRANCH"
"${G[@]}" fetch -q upstream "$BRANCH"

if [[ "$("${G[@]}" rev-list --count "HEAD..upstream/$BRANCH")" -eq 0 ]]; then
  echo "Ya estás al día con upstream."
else
  bash "$ROOT_DIR/scripts/dcal-upstream-check.sh" --print || true
  echo
  if ! "${G[@]}" merge --no-edit "upstream/$BRANCH"; then
    cat <<EOF

⚠️  Conflictos en el merge (quedó a medias en $REPO):
    - Dockerfiles: quedate con TU versión de las líneas RUN (sin --mount=type=secret
      y sin --mount=type=cache,id=pnpm); aceptá el resto de lo de upstream.
    - Resolvé, \`git add\` y \`git commit\`; después \`make dcal-up\`.
    - Para abortar: git -C $REPO merge --abort
EOF
    exit 1
  fi
  # Red de seguridad: un mount que Railway rechaza no debe llegar al push.
  if grep -nE -- '--mount=type=(secret|ssh)|--mount=type=cache,id=[^s]' "$REPO"/apps/{api,web}/Dockerfile; then
    echo "⚠️  Quedaron mounts que Railway rechaza (arriba). Corregilos y commiteá antes de seguir."
    exit 1
  fi
fi

echo "==> Build + up de dCal local"
docker compose --env-file .env up -d --build kime-auth dcal-migrate dcal-api dcal-web

cat <<EOF

✅ dCal local actualizado ($("${G[@]}" log -1 --format='%h %s')).

Antes de pushear:
  1. Smoke test en https://cal.garatortiz.xyz: login, reserva en el evento oculto,
     evento en Google con Meet, cancelar.
  2. Si hubo cambios de contrato (🔐/📅): en kime-auth → npm run integration
  3. Si hubo migraciones nuevas: make dcal-migrate-prod
  4. git -C $REPO push origin $BRANCH     ← esto deploya Railway
EOF
