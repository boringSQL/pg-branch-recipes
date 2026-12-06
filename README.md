# pg-branch-recipes

Companion repo for my talk **DIY Database Branching** and the
[How PostgreSQL branching works](https://boringsql.com/posts/how-postgresql-branching/)
article on instant clones in PostgreSQL 18. Everything here I've run myself.

> **Warning:** talk material, not a product. These scripts snapshot,
> clone and delete Postgres data directories, mostly without asking.
> I run them on machines I own and still read them first. Don't point
> them at data you can't lose; if you do, the `zfs destroy` in
> `branch-destroy.sh` won't save you.

There are two ways to clone a PostgreSQL database, and the industry
picked one.

- **Level 1: database-level.** `CREATE DATABASE ... TEMPLATE ... STRATEGY=FILE_COPY`.
  One database cloned inside a running cluster. ~200ms on PostgreSQL 18
  with `file_copy_method = clone`. The source needs zero sessions, not
  zero queries: one idle pool connection is enough to fail. I tried to
  patch the check out; the patch deserved to die. The clone shares the
  cluster-wide `pg_xact` commit log, so a transaction committing *after*
  the copy makes rows appear in the clone that nobody wrote. That's why
  Level 2 exists.
- **Level 2: cluster-level.** Snapshot the whole data directory, start a
  new Postgres per branch. Works on a live source, any version, since
  about 2005. Neon, Xata and DbLab all do this. They don't get around
  the zero-sessions rule either; they work below it.

## Recipes

| Your situation | Recipe |
|---|---|
| CI test isolation, you own the box | `level1-template/` |
| Branch a live database, you have ZFS | `level2-zfs/` |
| Same, Postgres in Docker | `level2-zfs/` with `IMAGE=postgres:18` |
| Branch a live database, XFS/Btrfs replica | `level2-reflink-replica/` |
| Kubernetes | Not covered here. CSI `VolumeSnapshot` (OpenEBS ZFS, LVM): branch = PVC from snapshot. |
| RDS / Cloud SQL (no filesystem access) | None of these work. That's what managed vendors sell. |

## Docker

ZFS stays on the host; each branch is a container that mounts its own
cloned dataset:

```bash
IMAGE=postgres:18 ./level2-zfs/branch-create.sh pgdata@nightly mybranch 5433
./level2-zfs/branch-destroy.sh mybranch   # docker stop + rm, zfs destroy
```

Run as root (`zfs`, `docker`). The host path also needs `PGBIN` and
`sudo -u postgres`: `sudo` resets `PATH`, `pg_ctl` lives in
`/usr/lib/postgresql/18/bin` on Debian, and `peer` auth rejects a root
`psql`. `IMAGE=postgres:18` has neither problem.

The snapshot needs a self-contained PGDATA, ideally one seeded by the
same image. A Debian-packaged cluster keeps its config in
`/etc/postgresql` and won't start in a container.
The port is bound to `127.0.0.1`; the branch is unsanitized until the
script finishes. On failure the script tears the branch down.

`level2-zfs/ci-branch.yaml` does the same in GitHub Actions, seed
included. Containers are too slow to start for *per-test* isolation
(seconds, versus 212ms for a template clone): one container per
run, one cloned database per test.

For a shared CI box, `level2-zfs/pr-lifecycle/` wraps the same clone:
a `flock`-guarded port from 5433, a state file per branch, sanitize
before the port is printed, and a nightly sweep that leaves branches
alone when `gh` fails.

```bash
port=$(sudo IMAGE=postgres:18 ./level2-zfs/pr-lifecycle/branch-create.sh \
  pgdata@nightly pr-42 42)
sudo ./level2-zfs/pr-lifecycle/branch-destroy.sh pr-42
```

`test-migration.sh` boots a clone, runs a migration file, prints the
slowest statements from the log, and destroys the branch.

Not sure what your filesystem can do:

```bash
./compat/check-filesystem.sh
```

## Gotchas

The scripts handle these. If you write your own, don't skip the list.

- **`archive_mode=off` is a must-have.** A branch of production boots up
  believing it *is* production: same timeline, same archive destination.
  It generates identically named WAL segments and ships them over your
  production archive. I caught mine after two segments. Every recipe here
  starts the branch with `-c archive_mode=off` and then runs
  `level2-zfs/sanitize.sql`.
- **Delete `postmaster.pid`** before starting a cloned data directory, or
  Postgres refuses to start.
- **`cp -a`, not `cp -r`.** `-r` silently drops file ownership; Postgres
  checks that it owns its data directory and won't start. Burned an hour
  on this.
- **`--reflink=always`, not `--reflink=auto`.** `auto` silently falls back
  to a full byte-for-byte copy. `always` fails loudly.
- **ZFS block cloning is off on Ubuntu 24.04** (ZFS 2.2.x, disabled after
  data-corruption bugs; back on by default in OpenZFS 2.3). Without it
  FILE_COPY "works" but copies bytes: 3.3s and +468MiB instead of 0.56s
  and +0. `level2-zfs/setup-pool.sh` flips it.
- **`postgres:18` moved `PGDATA`** from `/var/lib/postgresql/data` to
  `/var/lib/postgresql/18/docker`. The recipes pass `-e PGDATA=/pgdata`
  and mount there, so it doesn't matter. The image's major version must
  match the data directory.
- **The image chowns the data directory to uid 999** when started as
  root. On a fresh branch that's harmless, but don't mount a dataset you
  also start with host `pg_ctl`.
- **Masking goes in the refresh job, not the template.** A clone lands on
  a CI runner in 200ms. `ALTER DATABASE ... ALLOW_CONNECTIONS false`
  blocks new connections but leaves attached sessions running.

## Numbers

Measured on my machines:

| What | Before | After |
|---|---|---|
| `CREATE DATABASE` on 6GB, WAL_LOG → FILE_COPY+clone | 67s | 212ms |
| FILE_COPY on ZFS, bclone off → on | 3.3s, +468MiB | 0.56s, +0 |
| Reflink branch of 1,025MB data dir | n/a | +1MB disk |
| 500 isolated tests × 212ms clone | n/a | ~2min total overhead |

## Layout

```
compat/                 filesystem capability check
level1-template/        template DB + pytest fixture for per-test clones
level2-zfs/             pool setup, branch create/destroy (host or Docker), CI workflow
level2-zfs/pr-lifecycle/ per-PR wrapper: port lock, state files, sweep, migration dry-run
level2-reflink-replica/ pause replica, reflink copy, promote
```

It's plain bash and SQL: no framework to install, nothing to
authenticate. Read the scripts first; they touch Postgres and ZFS as
root.

## TODOs

- [ ] Share presentation
- [ ] Strengthen managed solutions (like anonymization options)

## Links

- [How PostgreSQL branching works](https://boringsql.com/posts/how-postgresql-branching/)
- [Instant database clones](https://boringsql.com/posts/instant-database-clones/)


## License

BSD 2-Clause, see [LICENSE](LICENSE).
