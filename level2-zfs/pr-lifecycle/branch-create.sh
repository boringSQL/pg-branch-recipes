#!/usr/bin/env bash
set -Eeuo pipefail

POOL="${POOL:-tank}"
SNAPSHOT="${1:-}"
BRANCH="${2:-}"
PR="${3:-}"
IMAGE="${IMAGE:-}"
STATE_DIR="${STATE_DIR:-/var/lib/pg-branch}"
PG_HBA_LINE="${PG_HBA_LINE:-}"
EXTRA_OPTS="${EXTRA_OPTS:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib.sh
. "$HERE/../lib.sh"

SANITIZE_SQL="$HERE/../sanitize.sql"
STATE="$STATE_DIR/$BRANCH.state"
PGDATA="/$POOL/$BRANCH"

if [ -z "$SNAPSHOT" ] || [ -z "$BRANCH" ]; then
    echo "usage: [IMAGE=postgres:18] $0 <snapshot> <branch> [pr-number]" >&2
    exit 1
fi

mkdir -p "$STATE_DIR"
if [ -e "$STATE" ]; then
    echo "$BRANCH already has state at $STATE" >&2
    exit 1
fi

write_state() {
    {
        echo "BRANCH=$BRANCH"
        echo "SNAPSHOT=$SNAPSHOT"
        echo "PR=$PR"
        echo "PORT=$PORT"
        echo "PGDATA=$PGDATA"
        echo "CREATED=$(date -u +%FT%TZ)"
    } > "$STATE"
}

port_free() {
    # TODO: only probes 127.0.0.1; a listener on [::1] looks free
    ! timeout 1 bash -c "exec 3<>/dev/tcp/127.0.0.1/$1" 2>/dev/null
}

reserved_ports() {
    sed -n "s/^PORT=//p" "$STATE_DIR"/*.state 2>/dev/null
}

PORT=""
if [ -z "$IMAGE" ]; then
    # first version held the flock through the server start. that deadlocked
    # the day a branch died mid-start and nobody could create another one.
    # the state file is the reservation now, the lock only covers picking.
    exec 9>"$STATE_DIR/port.lock"
    flock 9
    for p in $(seq 5433 5533); do
        case " $(reserved_ports | tr '\n' ' ') " in
            *" $p "*) continue ;;
        esac
        if port_free "$p"; then
            PORT="$p"
            break
        fi
    done
    exec 9>&-
    if [ -z "$PORT" ]; then
        echo "no free port in 5433-5533" >&2
        exit 1
    fi
fi

write_state

cleanup() {
    rc=$?
    [ "$rc" -eq 0 ] || "$HERE/branch-destroy.sh" "$BRANCH" >&2 || true
}
trap cleanup EXIT

zfs clone "$POOL/$SNAPSHOT" "$POOL/$BRANCH"
rm -f "$PGDATA/postmaster.pid"

if [ -n "$IMAGE" ]; then
    # shellcheck disable=SC2086
    docker run -d --name "$BRANCH" -p "127.0.0.1::5432" \
        -e PGDATA=/pgdata -v "$PGDATA:/pgdata" \
        "$IMAGE" -c archive_mode=off -c "listen_addresses=*" $EXTRA_OPTS >&2
    docker_wait_ready "$BRANCH"
    PORT="$(docker port "$BRANCH" 5432/tcp | head -1 | sed 's/.*://')"
    write_state
    docker exec -i -u postgres "$BRANCH" psql -v ON_ERROR_STOP=1 postgres < "$SANITIZE_SQL" >&2
else
    PGBIN="$(detect_pgbin)" || true
    if [ ! -x "${PGBIN:-}/pg_ctl" ]; then
        echo "no pg_ctl found, set PGBIN" >&2
        exit 1
    fi
    if [ -n "$PG_HBA_LINE" ]; then
        grep -qxF "$PG_HBA_LINE" "$PGDATA/pg_hba.conf" ||
            as_pg sed -i "1i $PG_HBA_LINE" "$PGDATA/pg_hba.conf"
    fi
    as_pg "$PGBIN/pg_ctl" start -D "$PGDATA" \
        -o "-p $PORT -c archive_mode=off -c listen_addresses=localhost $EXTRA_OPTS" \
        -w >&2
    if ! pg_wait_ready "$PORT"; then
        echo "branch $BRANCH not ready on $PORT" >&2
        exit 1
    fi
    as_pg "$PGBIN/psql" -v ON_ERROR_STOP=1 -p "$PORT" -U postgres -d postgres \
        -f "$SANITIZE_SQL" >&2
fi

echo "$PORT"
