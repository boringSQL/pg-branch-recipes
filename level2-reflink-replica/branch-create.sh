#!/usr/bin/env bash
set -euo pipefail

REPLICA_HOST="${REPLICA_HOST:-replica}"
REPLICA_DATA="${REPLICA_DATA:-/mnt/xfs/replica}"
BRANCH_DATA="${1:-/mnt/xfs/branch}"
PORT="${2:-5436}"
SANITIZE_SQL="$(dirname "$0")/../level2-zfs/sanitize.sql"

if [ -z "$BRANCH_DATA" ]; then
    echo "usage: $0 <branch-path> [port]" >&2
    exit 1
fi

if [ -e "$BRANCH_DATA" ]; then
    echo "$BRANCH_DATA already exists; cp would nest inside it" >&2
    exit 1
fi

# root for the copy, postgres for the server; sudo resets PATH
detect_pgbin() {
    if [ -n "${PGBIN:-}" ]; then
        printf '%s\n' "$PGBIN"
        return 0
    fi
    if command -v pg_config >/dev/null 2>&1; then
        pg_config --bindir
        return 0
    fi
    local dir best=""
    for dir in /usr/lib/postgresql/*/bin; do
        [ -x "$dir/pg_ctl" ] || continue
        if [ -z "$best" ] ||
            [ "$(printf '%s\n%s\n' "$best" "$dir" | sort -V | tail -1)" = "$dir" ]; then
            best="$dir"
        fi
    done
    [ -n "$best" ] && printf '%s\n' "$best"
}

as_pg() {
    if [ "$(id -u)" -eq 0 ]; then
        sudo -u postgres -- "$@"
    else
        "$@"
    fi
}

PGBIN="$(detect_pgbin)" || true
if [ ! -x "${PGBIN:-}/pg_ctl" ]; then
    echo "no pg_ctl found, set PGBIN" >&2
    exit 1
fi

# pause replay and wait for the confirmed pause before checkpointing.
# if anything fails below, don't leave the replica paused forever.
resume_replay() {
    psql -h "$REPLICA_HOST" -U postgres -c "SELECT pg_wal_replay_resume();" >/dev/null 2>&1 || true
}
trap resume_replay ERR

psql -h "$REPLICA_HOST" -U postgres -c "SELECT pg_wal_replay_pause();"
until psql -h "$REPLICA_HOST" -U postgres -tAc \
    "SELECT pg_get_wal_replay_pause_state();" | grep -q "^paused$"; do
    sleep 0.1
done
# nothing new applies while paused; checkpoint gets replayed pages onto
# disk so the branch has less to recover
psql -h "$REPLICA_HOST" -U postgres -c "CHECKPOINT;"

# -a not -r: -r silently drops ownership, Postgres then refuses to start.
# Cost me an hour. --reflink=always not =auto: auto silently does a full
# byte-for-byte copy on a 1TB data directory.
cp -a --reflink=always "$REPLICA_DATA" "$BRANCH_DATA"

trap - ERR
resume_replay

rm -f "$BRANCH_DATA/postmaster.pid"
# sed -i on linux; mac sed needs -i '' but this targets linux replicas anyway
as_pg sed -i \
    's/^primary_conninfo/#primary_conninfo/;s/^primary_slot_name/#primary_slot_name/' \
    "$BRANCH_DATA/postgresql.auto.conf"

as_pg "$PGBIN/pg_ctl" start -D "$BRANCH_DATA" \
    -o "-p $PORT -c archive_mode=off -c listen_addresses=localhost" -w >&2
as_pg "$PGBIN/pg_ctl" promote -D "$BRANCH_DATA" -w >&2

as_pg "$PGBIN/psql" -v ON_ERROR_STOP=1 -p "$PORT" -U postgres -d postgres \
    -f "$SANITIZE_SQL"

# sanity check during testing:
# psql -p "$PORT" -U postgres -c "SELECT pg_is_in_recovery();"

echo "branch ready on port $PORT"
