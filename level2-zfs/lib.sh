# shellcheck shell=bash
# shared by the level2-zfs scripts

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
        if [ -z "$best" ] || [ "$(printf '%s\n%s\n' "$best" "$dir" | sort -V | tail -1)" = "$dir" ]; then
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

pg_wait_ready() {
    local i
    for i in $(seq 60); do
        : "$i"
        "$PGBIN/pg_isready" -q -h 127.0.0.1 -p "$1" && return 0
        sleep 1
    done
    return 1
}

docker_wait_ready() {
    local i
    for i in $(seq 60); do
        docker exec "$1" pg_isready -q -h 127.0.0.1 && return 0
        [ "$(docker container inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ] || break
        sleep 1
    done
    docker logs "$1" >&2
    return 1
}
