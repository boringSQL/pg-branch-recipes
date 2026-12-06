#!/usr/bin/env bash
set -euo pipefail

# Nightly refresh: restore into a staging copy, mask, freeze, swap.
# Dump with pg_dump -Fd -j4 (or -Fc); parallel restore needs a file.

TEMPLATE_DB="${TEMPLATE_DB:-app_template}"
STAGING_DB="${STAGING_DB:-${TEMPLATE_DB}_new}"
SOURCE_DUMP="${SOURCE_DUMP:-/var/backups/app_latest.dump}"
ADMIN_DSN="${ADMIN_DSN:-postgresql://postgres@localhost/postgres}"
TEMPLATE_DSN="${TEMPLATE_DSN:-postgresql://postgres@localhost/$TEMPLATE_DB}"
# derived from TEMPLATE_DSN; override if the DSN has query params
STAGING_DSN="${STAGING_DSN:-${TEMPLATE_DSN%/*}/$STAGING_DB}"
MASK_SQL="${MASK_SQL:-}"
JOBS="${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)}"

# the rename goes by name, the restore goes by DSN. if they disagree the
# swap renames something else than the database that was just masked.
dsn_db() {
    local d="${1%%\?*}"
    printf '%s\n' "${d##*/}"
}
[ "$(dsn_db "$TEMPLATE_DSN")" = "$TEMPLATE_DB" ] || {
    echo "TEMPLATE_DSN=$TEMPLATE_DSN does not point at $TEMPLATE_DB" >&2; exit 1; }

# without this psql exits 0 on errors and a half-masked db goes live
PSQL=(psql -v ON_ERROR_STOP=1)

terminate_sessions() {
    "${PSQL[@]}" "$ADMIN_DSN" -c \
        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity
         WHERE datname = '$1' AND pid <> pg_backend_pid();" >/dev/null
}

drop_staging() {
    "${PSQL[@]}" "$ADMIN_DSN" -c \
        "DROP DATABASE IF EXISTS $STAGING_DB WITH (FORCE);" >/dev/null 2>&1 || true
}

trap drop_staging ERR

terminate_sessions "$STAGING_DB"
terminate_sessions "$TEMPLATE_DB"

drop_staging
"${PSQL[@]}" "$ADMIN_DSN" -c "CREATE DATABASE $STAGING_DB;"

pg_restore --no-owner --no-acl -j "$JOBS" -d "$STAGING_DSN" "$SOURCE_DUMP"

if [ -n "$MASK_SQL" ]; then
    "${PSQL[@]}" "$STAGING_DSN" -f "$MASK_SQL"
fi

# unfrozen, the first reader in each clone dirties pages for hint bits
"${PSQL[@]}" "$STAGING_DSN" -c "VACUUM FREEZE ANALYZE;"

# can't drop a template; the first run has none to clear
"${PSQL[@]}" "$ADMIN_DSN" -c "ALTER DATABASE $TEMPLATE_DB IS_TEMPLATE false;" 2>/dev/null || true
"${PSQL[@]}" "$ADMIN_DSN" -c "DROP DATABASE IF EXISTS $TEMPLATE_DB WITH (FORCE);"
"${PSQL[@]}" "$ADMIN_DSN" -c "ALTER DATABASE $STAGING_DB RENAME TO $TEMPLATE_DB;"
"${PSQL[@]}" "$ADMIN_DSN" -c "ALTER DATABASE $TEMPLATE_DB IS_TEMPLATE true;"
"${PSQL[@]}" "$ADMIN_DSN" -c "ALTER DATABASE $TEMPLATE_DB ALLOW_CONNECTIONS false;"

trap - ERR

# echo "refreshed in $((SECONDS))s"
