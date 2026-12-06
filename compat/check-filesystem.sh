#!/usr/bin/env bash
# Check filesystem support for Level 1 (reflinks) and Level 2 (snapshots).
set -uo pipefail

# The directory Postgres will clone into: $1, else $PGDATA, else the first
# Debian cluster found.
PGDATA="${1:-${PGDATA:-}}"
if [ -z "$PGDATA" ]; then
    for d in /var/lib/postgresql/*/main; do
        [ -d "$d" ] && PGDATA="$d"
    done
fi
if [ -z "$PGDATA" ]; then
    echo "usage: $0 <dir Postgres will clone into>   (or set PGDATA)" >&2
    exit 2
fi

if [ "$(uname)" = "Darwin" ]; then
    # macOS df has no -T; ask diskutil about the device instead
    dev=$(df "$PGDATA" 2>/dev/null | awk 'NR==2{print $1}')
    fs=$(diskutil info "$dev" 2>/dev/null | awk '/File System Personality/{print tolower($NF)}')
else
    fs=$(df -T "$PGDATA" 2>/dev/null | awk 'NR==2{print $2}')
fi
echo "filesystem: $fs"

if [ -z "$fs" ]; then
    echo "cannot read the filesystem for $PGDATA" >&2
    exit 2
fi

case "$fs" in
    xfs)
        echo "Level 1 reflinks: supported"
        echo "Level 2 ZFS snapshot: not available (not ZFS)"
        echo "Level 2 reflink replica: supported (cp --reflink=always)"
        ;;
    zfs)
        bclone=$(cat /sys/module/zfs/parameters/zfs_bclone_enabled 2>/dev/null || echo "unknown")
        case "$bclone" in
            1)
                echo "Level 1 reflinks: supported"
                ;;
            0)
                echo "Level 1 reflinks: supported, but FILE_COPY copies bytes"
                echo "  Fix: echo 1 | sudo tee /sys/module/zfs/parameters/zfs_bclone_enabled"
                ;;
            *)
                echo "Level 1 reflinks: unknown (zfs_bclone_enabled unreadable)"
                ;;
        esac
        echo "Level 2 ZFS snapshot: supported"
        case "$bclone" in
            0) echo "Level 2 reflink replica: NOT supported (bclone off)" ;;
            *) echo "Level 2 reflink replica: supported (cp --reflink=always)" ;;
        esac
        ;;
    btrfs)
        echo "Level 1 reflinks: supported"
        echo "Level 2 ZFS snapshot: not available (not ZFS)"
        echo "Level 2 reflink replica: supported (cp --reflink=always)"
        ;;
    apfs)
        echo "Level 1 reflinks: supported (macOS)"
        echo "Level 2 ZFS snapshot: not available"
        echo "Level 2 reflink replica: supported"
        ;;
    ext4)
        echo "Level 1 reflinks: NOT supported"
        echo "Level 2 ZFS snapshot: not available (not ZFS)"
        echo "Level 2 reflink replica: NOT supported"
        echo ""
        echo "Options: move PGDATA to XFS/ZFS volume, or use Neon/Xata."
        ;;
    *)
        echo "unknown filesystem: $fs, cannot determine support"
        ;;
esac
