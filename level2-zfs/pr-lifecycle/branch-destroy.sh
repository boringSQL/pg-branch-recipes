#!/usr/bin/env bash
set -uo pipefail

POOL="${POOL:-tank}"
BRANCH="${1:-}"
STATE_DIR="${STATE_DIR:-/var/lib/pg-branch}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib.sh
. "$HERE/../lib.sh"

PGDATA="/$POOL/$BRANCH"
STATE="$STATE_DIR/$BRANCH.state"

if [ -z "$BRANCH" ]; then
    echo "usage: $0 <branch>" >&2
    exit 1
fi

if docker container inspect "$BRANCH" >/dev/null 2>&1; then
    docker rm -f "$BRANCH" >/dev/null 2>&1 || true
else
    PGBIN="$(detect_pgbin)" || true
    if [ -x "${PGBIN:-}/pg_ctl" ]; then
        as_pg "$PGBIN/pg_ctl" stop -D "$PGDATA" -m fast >/dev/null 2>&1 || true
        state=0
        as_pg "$PGBIN/pg_ctl" status -D "$PGDATA" >/dev/null 2>&1 || state=$?
        if [ "$state" -ne 3 ] && [ "$state" -ne 4 ]; then
            echo "postmaster still running in $PGDATA, not destroying" >&2
            exit 1
        fi
    fi
fi

zfs destroy "$POOL/$BRANCH" 2>/dev/null || zfs destroy -r "$POOL/$BRANCH" || true
rm -f "$STATE"
echo "branch $BRANCH destroyed"
