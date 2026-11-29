# Shared helpers for the deploy scripts. Source it from the repository root:  . deploy/lib.sh

# env_value KEY: the last KEY=value in .env, without surrounding quotes; empty (and success) if unset.
env_value() {
  { grep -E "^$1=" .env 2>/dev/null || true; } | tail -n1 | cut -d= -f2- | sed -e 's/^["'\'']//' -e 's/["'\'']$//'
}

# pick ZH EN: the text for the bot's DEFAULT_LANGUAGE (Chinese unless it is en).
pick() { if [[ "$(env_value DEFAULT_LANGUAGE)" == en ]]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }

# notify_admins TEXT: best-effort Telegram message to the support group, else to every admin.
# Server jobs (updates, backups) use it so problems reach a person without anyone reading logs.
# The token goes to curl on stdin, never on a command line other users could list.
notify_admins() {
  local token chats chat
  token="$(env_value BOT_TOKEN)"
  [[ -n "$token" ]] || return 0
  chats="$(env_value ADMIN_CHAT_ID)"
  [[ -n "$chats" ]] || chats="$(env_value ADMIN_IDS),$(env_value ADMIN_TELEGRAM_ID)"
  for chat in $(tr ', ' '\n\n' <<<"$chats" | grep -E '^-?[0-9]+$' | sort -u); do
    printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$token" |
      curl -fsS --max-time 20 -K - --data-urlencode "chat_id=$chat" --data-urlencode "text=$1" \
        -o /dev/null 2>/dev/null || true
  done
}

# compose ARGS...: docker compose for the production stack (bundled PostgreSQL, bot, worker).
compose() { docker compose --env-file .env -f deploy/compose.yaml "$@"; }

# db_query SQL: run one query on the bundled database, one value per line; empty when it cannot.
db_query() {
  compose exec -T postgres psql -U bot -d grammy_bot -XAtq -c "$1" 2>/dev/null || true
}

# applied_migrations: names of the migrations the bundled database has applied (empty if none).
applied_migrations() {
  db_query 'SELECT migration_name FROM _prisma_migrations WHERE finished_at IS NOT NULL AND rolled_back_at IS NULL'
}

# database_tables: how many tables the bundled database has (0 when new); empty when it cannot
# be read, which callers must not mistake for either answer.
database_tables() {
  local count
  count="$(db_query "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")"
  [[ "$count" =~ ^[0-9]+$ ]] && printf '%s' "$count"
  return 0
}

# dump_database FILE: a gzipped plain SQL dump of the bundled database, written atomically.
dump_database() {
  mkdir -p "$(dirname "$1")"
  compose exec -T postgres pg_dump -U bot -d grammy_bot --no-owner --clean --if-exists |
    gzip > "$1.partial" && mv "$1.partial" "$1"
}

# restore_database FILE: replace the bundled database with a dump_database file. The bot and
# worker are stopped first (Telegram keeps new messages until they start again) and stay stopped;
# the caller starts them. It runs as one transaction, so a failed restore changes nothing.
restore_database() {
  gzip -t "$1" || return 1
  compose stop bot worker >/dev/null 2>&1 || true
  compose up -d --wait postgres >/dev/null 2>&1 || return 1
  { echo 'SET client_min_messages = warning; DROP SCHEMA public CASCADE; CREATE SCHEMA public;'
    gunzip -c "$1"; } |
    compose exec -T postgres psql -U bot -d grammy_bot -X -q -v ON_ERROR_STOP=1 --single-transaction >/dev/null
}
