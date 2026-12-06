#!/usr/bin/env bash
set -euo pipefail

BRANCH_DATA="${1:-}"

if [ -z "$BRANCH_DATA" ]; then
    echo "usage: $0 <branch-path>" >&2
    exit 1
fi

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
    echo "no pg_ctl found, set PGBIN; refusing to delete" >&2
    exit 1
fi

# if fast hangs on uncommitted transactions: swap -m fast for -m immediate
as_pg "$PGBIN/pg_ctl" stop -D "$BRANCH_DATA" -m fast >/dev/null 2>&1 || true

# never rm -rf a directory a postmaster still owns; 3/4 = not running
state=0
as_pg "$PGBIN/pg_ctl" status -D "$BRANCH_DATA" >/dev/null 2>&1 || state=$?
case "$state" in
    3|4) rm -rf "$BRANCH_DATA" ;;
    *)
        echo "postmaster still running or state unknown (pg_ctl status $state); not deleting" >&2
        exit 1
        ;;
esac

echo "branch $BRANCH_DATA destroyed"
