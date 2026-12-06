#!/usr/bin/env bash
# Creates file-backed ZFS pool. No spare device needed.
# For CI runners or dev machines without dedicated disk.
set -euo pipefail

POOL="${POOL:-tank}"
IMAGE="${IMAGE:-/zfs.img}"
SIZE="${SIZE:-20G}"
PGDATA="${PGDATA:-}"
if [ -z "$PGDATA" ]; then
    for d in /var/lib/postgresql/*/main; do
        [ -d "$d" ] && PGDATA="$d"
    done
fi

if ! command -v apt-get >/dev/null 2>&1; then
    echo "no apt-get here; install zfsutils-linux yourself" >&2
    exit 1
fi
apt-get update -q
apt-get install -y zfsutils-linux

if zpool list "$POOL" >/dev/null 2>&1; then
    echo "pool $POOL already imported"
else
    truncate -s "$SIZE" "$IMAGE"
    zpool create -f "$POOL" "$IMAGE"
    zfs set recordsize=8K "$POOL"
fi

# block cloning: off in 2.2.x after data-corruption bugs, on by default in
# OpenZFS 2.3+. without it FILE_COPY copies bytes: 3.3s/+468MiB instead of
# 0.56s/+0 on 6GB.
echo 1 | tee /sys/module/zfs/parameters/zfs_bclone_enabled
echo "options zfs zfs_bclone_enabled=1" | tee /etc/modprobe.d/zfs.conf

echo "pool $POOL ready at /$POOL"
if [ -n "$PGDATA" ]; then
    echo "move your PGDATA to /$POOL/pgdata or snapshot the existing one:"
    echo "  zfs create $POOL/pgdata"
    echo "  rsync -a $PGDATA/ /$POOL/pgdata/"
else
    echo "move your PGDATA to /$POOL/pgdata:"
    echo "  zfs create $POOL/pgdata"
    echo "  rsync -a <pgdata>/ /$POOL/pgdata/"
fi
