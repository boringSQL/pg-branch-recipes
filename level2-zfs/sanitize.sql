-- Run on branch immediately after startup, before any other connection.
-- Branch inherits all settings from source, including archive destination.
-- It boots on the same timeline as production and generates identically
-- named WAL segments. I caught mine two segments into overwriting the
-- production archive. archive_mode=off is a must-have.

-- covers this boot; ALTER SYSTEM covers the next one
ALTER SYSTEM SET archive_mode = off;
ALTER SYSTEM SET synchronous_standby_names = '';

-- dotted name, so it is a no-op when pg_cron is not preloaded. do not
-- "fix" this with a DO ... EXCEPTION block: ALTER SYSTEM will not run in a
-- transaction, and you get a second error instead of none.
ALTER SYSTEM RESET cron.database_name;

-- nothing subscribes to a branch
SELECT pg_drop_replication_slot(slot_name) FROM pg_replication_slots;

SELECT pg_reload_conf();
