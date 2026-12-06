#!/usr/bin/env bash
set -Eeuo pipefail

POOL="${POOL:-tank}"
SNAPSHOT="${1:-}"
BRANCH="${2:-}"
PORT="${3:-5433}"
# IMAGE=postgres:18 runs the branch in a container instead of host pg_ctl.
# Needs a self-contained PGDATA (seeded by the image, not a Debian-packaged
# cluster with config in /etc/postgresql). Major version must match.
IMAGE="${IMAGE:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SANITIZE_SQL="$HERE/sanitize.sql"

if [ -z "$SNAPSHOT" ] || [ -z "$BRANCH" ]; then
    echo "usage: [IMAGE=postgres:18] $0 <snapshot> <branch-name> [port]" >&2
    echo "  e.g. $0 pgdata@nightly mybranch 5433" >&2
    exit 1
fi

# shellcheck source=lib.sh
. "$HERE/lib.sh"

# Resolve the binaries before cloning: a missing pg_ctl must not leave a
# cloned dataset behind.
if [ -z "$IMAGE" ]; then
    PGBIN="$(detect_pgbin)" || true
    if [ ! -x "${PGBIN:-}/pg_ctl" ]; then
        echo "no pg_ctl found, set PGBIN" >&2
        exit 1
    fi
fi

zfs clone "$POOL/$SNAPSHOT" "$POOL/$BRANCH"
trap '"$(dirname "$0")/branch-destroy.sh" "$BRANCH" || true' ERR
rm -f "/$POOL/$BRANCH/postmaster.pid"

if [ -n "$IMAGE" ]; then
    # Explicit PGDATA: the default path moved in postgres:18
    # (/var/lib/postgresql/data -> /var/lib/postgresql/18/docker).
    # Bound to localhost: the branch is unsanitized until psql below runs.
    docker run -d --name "$BRANCH" -p "127.0.0.1:$PORT:5432" \
        -e PGDATA=/pgdata \
        -v "/$POOL/$BRANCH:/pgdata" \
        "$IMAGE" -c archive_mode=off -c "listen_addresses=*"
    # TCP check: the entrypoint's temporary init server only listens on the socket.
    docker_wait_ready "$BRANCH"
    docker exec -i -u postgres "$BRANCH" psql -v ON_ERROR_STOP=1 postgres < "$SANITIZE_SQL"
else
    # localhost, not the inherited listen_addresses: the branch is still
    # unsanitized until psql below runs. -w output goes to stderr so
    # callers can capture stdout.
    as_pg "$PGBIN/pg_ctl" start \
        -D "/$POOL/$BRANCH" \
        -o "-p $PORT -c archive_mode=off -c listen_addresses=localhost" \
        -w >&2
    as_pg "$PGBIN/psql" -v ON_ERROR_STOP=1 -p "$PORT" -U postgres -d postgres \
        -f "$SANITIZE_SQL"
fi

echo "branch $BRANCH running on port $PORT"
