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
SANITIZE_SQL="$(dirname "$0")/sanitize.sql"

if [ -z "$SNAPSHOT" ] || [ -z "$BRANCH" ]; then
    echo "usage: [IMAGE=postgres:18] $0 <snapshot> <branch-name> [port]" >&2
    echo "  e.g. $0 pgdata@nightly mybranch 5433" >&2
    exit 1
fi

wait_ready() {
    for _ in $(seq 60); do
        docker exec "$1" pg_isready -q -h 127.0.0.1 && return 0
        [ "$(docker container inspect -f '{{.State.Running}}' "$1")" = true ] || break
        sleep 1
    done
    docker logs "$1" >&2
    return 1
}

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
    wait_ready "$BRANCH"
    docker exec -i -u postgres "$BRANCH" psql -v ON_ERROR_STOP=1 postgres < "$SANITIZE_SQL"
else
    sudo -u postgres pg_ctl start \
        -D "/$POOL/$BRANCH" \
        -o "-p $PORT -c archive_mode=off" \
        -w
    psql -v ON_ERROR_STOP=1 -p "$PORT" -U postgres postgres -f "$SANITIZE_SQL"
fi

echo "branch $BRANCH running on port $PORT"
