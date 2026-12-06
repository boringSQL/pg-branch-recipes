#!/usr/bin/env bash
set -euo pipefail

POOL="${POOL:-tank}"
BRANCH="${1:-}"
# PORT="${2:-}" # kept for symmetry with create, but pg_ctl stops via -D

if [ -z "$BRANCH" ]; then
    echo "usage: $0 <branch-name>" >&2
    exit 1
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

if docker container inspect "$BRANCH" >/dev/null 2>&1; then
    docker rm -f "$BRANCH" >/dev/null || true
else
    # if fast hangs on uncommitted transactions: swap -m fast for -m immediate
    PGBIN="$(detect_pgbin)" || true
    if [ -n "$PGBIN" ]; then
        as_pg "$PGBIN/pg_ctl" stop -D "/$POOL/$BRANCH" -m fast || true
    else
        echo "no PostgreSQL binaries found, set PGBIN; skipping pg_ctl stop" >&2
    fi
fi
zfs destroy "$POOL/$BRANCH"
