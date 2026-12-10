#!/bin/bash
# Runs once, when the data directory is empty (docker-entrypoint-initdb.d).
# admin owns the schema and the tables (DDL); app_rw gets only DML; app_ro only SELECT.
# Passwords are read from the files that External Secrets mounts; they never appear in argv.
set -euo pipefail

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<'SQL'
\set admin_pw `cat /run/secrets/db/admin-password`
\set rw_pw `cat /run/secrets/db/app-rw-password`
\set ro_pw `cat /run/secrets/db/app-ro-password`

-- passwordcheck (min 15, letters + non-letters) checks these plain-text passwords
SET password_encryption = 'scram-sha-256';
CREATE ROLE admin  LOGIN PASSWORD :'admin_pw';
CREATE ROLE app_rw LOGIN PASSWORD :'rw_pw' CONNECTION LIMIT 50;
CREATE ROLE app_ro LOGIN PASSWORD :'ro_pw' CONNECTION LIMIT 10;
-- postgres-exporter: no password, reachable only through the pod's unix socket
CREATE ROLE metrics LOGIN IN ROLE pg_monitor;

REVOKE ALL ON DATABASE campus FROM PUBLIC;
GRANT CONNECT ON DATABASE campus TO admin, app_rw, app_ro, metrics;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
ALTER SCHEMA public OWNER TO admin;
GRANT USAGE ON SCHEMA public TO app_rw, app_ro;

SET ROLE admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO app_rw;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO app_ro;

-- same shape as app/db.py; the app sees the table and skips CREATE (it has no DDL rights)
CREATE TABLE items (
    id              SERIAL PRIMARY KEY,
    title           VARCHAR(200) NOT NULL,
    description     TEXT NOT NULL,
    language        VARCHAR(50) NOT NULL,
    created_at      TIMESTAMP WITHOUT TIME ZONE NOT NULL,
    attachment_key  VARCHAR(300),
    attachment_name VARCHAR(200),
    attachment_type VARCHAR(100)
);
RESET ROLE;
SQL
