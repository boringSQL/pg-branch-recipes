#!/usr/bin/env bash
set -euo pipefail

POOL="${POOL:-tank}"
BRANCH="${1:-}"
# PORT="${2:-}" # kept for symmetry with create, but pg_ctl stops via -D

if [ -z "$BRANCH" ]; then
    echo "usage: $0 <branch-name>" >&2
    exit 1
fi

# Same two helpers as branch-create.sh: root owns zfs/docker, postgres owns
# the server, and `sudo` resets PATH, so pg_ctl is called by absolute path.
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
