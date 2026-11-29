#!/usr/bin/env bash
# Build and (re)start the production stack, then verify it. Safe to re-run for upgrades:
# migrations run first, bot and worker restart only after they succeed.
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -f .env ]] || { echo 'Missing .env: cp .env.example .env and fill it in.' >&2; exit 1; }
. deploy/lib.sh # compose, env_value and the database helpers
value() { env_value "$1"; }

mode="$(value BOT_MODE)"; mode="${mode:-polling}"
[[ -n "$(value BOT_TOKEN)" ]] || { echo 'Set BOT_TOKEN in .env.' >&2; exit 1; }
[[ -n "$(value POSTGRES_PASSWORD)" ]] ||
  { echo 'Set POSTGRES_PASSWORD in .env (e.g. openssl rand -hex 24).' >&2; exit 1; }
[[ -n "$(value ADMIN_IDS)$(value ADMIN_CHAT_ID)$(value ADMIN_TELEGRAM_ID)" ]] ||
  echo 'WARN: no ADMIN_IDS / ADMIN_CHAT_ID: tickets are stored but nobody is notified.' >&2

profiles=()
if [[ "$mode" == webhook ]]; then
  [[ -n "$(value DOMAIN)" ]] || { echo 'Webhook mode needs DOMAIN (and PUBLIC_URL=https://DOMAIN) in .env.' >&2; exit 1; }
  [[ "$(value PUBLIC_URL)" == "https://$(value DOMAIN)"* ]] ||
    { echo 'PUBLIC_URL must be https://DOMAIN in webhook mode.' >&2; exit 1; }
  profiles=(--profile webhook)
fi

export GRAM_IMAGE_TAG="${GRAM_IMAGE_TAG:-$(git rev-parse --short HEAD 2>/dev/null || echo local)}"
export GRAM_VERSION="${GRAM_VERSION:-$(git log -1 --format='%h %cs' 2>/dev/null || echo "$GRAM_IMAGE_TAG")}"
echo "==> Building images ($GRAM_IMAGE_TAG)"
compose build
# Going back to the old image cannot undo a migration (and a failed one blocks every later
# start), so save the database exactly as the running version left it before migrating: stop
# bot and worker (Telegram keeps new messages meanwhile), then dump. deploy/auto-update.sh
# puts this copy back when the update fails. Skipped for a new or an external database.
if [[ -z "$(value EXTERNAL_DATABASE_URL)" ]]; then
  compose up -d --wait postgres
  tables="$(database_tables)"
  [[ -n "$tables" ]] || { echo 'Could not read the database, so nothing was changed.' >&2; exit 1; }
  applied='' pending=''
  [[ "$tables" == 0 ]] || applied="$(applied_migrations)"
  for dir in prisma/migrations/*/; do
    name="$(basename "$dir")"
    grep -qxF "$name" <<<"$applied" || pending+=" $name"
  done
  if [[ -n "$applied" && -n "$pending" ]]; then
    echo "==> New database migrations:$pending; saving the database first"
    compose stop bot worker
    if ! dump_database deploy/backups/pre-update.sql.gz; then
      compose start bot worker || true
      echo 'Could not save the database, so nothing was changed.' >&2
      exit 1
    fi
    git rev-parse HEAD > deploy/backups/pre-update.commit 2>/dev/null || echo local > deploy/backups/pre-update.commit
  fi
fi

echo '==> Starting database, migrations, bot and worker'
compose "${profiles[@]}" up -d --wait --remove-orphans

if [[ "$mode" == webhook ]]; then
  echo '==> Registering the Telegram webhook'
  compose run --rm --no-deps bot node dist/cli/set-webhook.js
else
  # Polling and a registered webhook exclude each other; the bot removes it on start.
  :
fi
echo '==> Publishing the command menu'
compose run --rm --no-deps bot node dist/cli/sync-commands.js || echo 'WARN: command menu sync failed (bot still works).' >&2

echo '==> Self-check'
compose run --rm --no-deps bot node dist/cli/doctor.js
compose ps
echo
echo 'Done. Send /start to the bot, then /ticket and /status as an admin.'
echo "Logs: docker compose --env-file .env -f deploy/compose.yaml logs -f bot worker"
