#!/usr/bin/env bash
set -euo pipefail

POOL="${POOL:-tank}"
SNAPSHOT="${1:-}"
MIGRATION="${2:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib.sh
. "$HERE/../lib.sh"

if [ -z "$SNAPSHOT" ] || [ ! -f "${MIGRATION:-}" ]; then
    echo "usage: $0 <snapshot> <migration.sql>" >&2
    exit 1
fi

# host mode only. in docker the log lives inside the container, and the
# durations are not worth a second code path yet.
BRANCH="migrate-$(date +%s)"
EXTRA_OPTS="-c log_min_duration_statement=0 -c logging_collector=on -c log_directory=log -c log_filename=migration.log"
export EXTRA_OPTS

PORT="$("$HERE/branch-create.sh" "$SNAPSHOT" "$BRANCH")"
trap '"$HERE/branch-destroy.sh" "$BRANCH" || true' EXIT

PGBIN="$(detect_pgbin)" || true
as_pg "$PGBIN/psql" -v ON_ERROR_STOP=1 -p "$PORT" -U postgres -d postgres -f "$MIGRATION"

LOG="/$POOL/$BRANCH/log/migration.log"
echo
echo "slowest statements:"
awk '/duration:/ {
    for (i = 1; i <= NF; i++) if ($i == "ms") { print $(i-1), $0 }
}' "$LOG" | sort -rn | head -10 | cut -d' ' -f2-
echo
echo "branch disk:"
zfs list -o name,used,refer "$POOL/$BRANCH"
