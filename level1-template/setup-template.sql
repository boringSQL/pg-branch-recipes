-- run once; refresh-template.sh handles reloads after this

CREATE DATABASE app_template;

-- Load your data here, e.g.:
-- \! pg_restore -d app_template /path/to/dump.dump

-- VACUUM only sees the database you are connected to, hence the switch
\c app_template
VACUUM FREEZE ANALYZE;
\c postgres

-- masking happens in the refresh job; these rows land on CI runners
ALTER DATABASE app_template IS_TEMPLATE true;
ALTER DATABASE app_template ALLOW_CONNECTIONS false;

-- ALLOW_CONNECTIONS false blocks new connections. Sessions already
-- attached stay attached.

-- The zero-sessions rule exists because I once patched this error down to
-- a warning. The clone shares the cluster-wide pg_xact commit log, so a
-- transaction committing after the copy makes rows appear in the clone
-- that nobody wrote. The patch deserved to die. If you need a live
-- source, that's what level2-zfs/ is for.
