#!/usr/bin/env bash
set -uo pipefail

STATE_DIR="${STATE_DIR:-/var/lib/pg-branch}"
STALE_DAYS="${STALE_DAYS:-0}"
HERE="$(cd "$(dirname "$0")" && pwd)"

# set -x  # turn this on when gh starts lying about PR states

log() { echo "$(date -u +%FT%TZ) $*"; }

[ -d "$STATE_DIR" ] || exit 0

for f in "$STATE_DIR"/*.state; do
    [ -e "$f" ] || continue
    branch="$(basename "$f" .state)"
    pr="$(sed -n 's/^PR=//p' "$f")"

    if [ -z "$pr" ]; then
        age=$(( ($(date +%s) - $(stat -c %Y "$f")) / 86400 ))
        if [[ "$STALE_DAYS" -gt 0 && "$age" -ge "$STALE_DAYS" ]]; then
            log "destroy $branch (no PR, ${age}d old)"
            "$HERE/branch-destroy.sh" "$branch" || true
        else
            log "keep $branch (no PR, ${age}d old)"
        fi
        continue
    fi

    state="$(gh pr view "$pr" --json state -q .state 2>/dev/null)" || {
        log "skip $branch: gh failed for PR $pr"
        continue
    }

    case "$state" in
        OPEN) log "keep $branch (PR $pr open)" ;;
        CLOSED | MERGED)
            log "destroy $branch (PR $pr $state)"
            "$HERE/branch-destroy.sh" "$branch" || true
            ;;
        *) log "skip $branch: unexpected state '$state'" ;;
    esac
done
