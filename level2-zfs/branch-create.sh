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

# Postgres has to run as `postgres`, and `sudo` resets PATH, so the host
# path calls pg_ctl/psql by absolute path. Debian and Ubuntu keep them in
# /usr/lib/postgresql/<major>/bin, which is not on root's PATH.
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
        # highest major wins: 18 over 9.6, which a plain sort would invert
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

# Resolve the binaries before cloning: a missing pg_ctl must not leave a
# cloned dataset behind.
if [ -z "$IMAGE" ]; then
    PGBIN="$(detect_pgbin)" || true
    if [ -z "$PGBIN" ]; then
        echo "no PostgreSQL binaries found, set PGBIN (e.g. /usr/lib/postgresql/18/bin)" >&2
        exit 1
    fi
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
