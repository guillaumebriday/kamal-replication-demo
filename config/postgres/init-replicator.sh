#!/bin/bash
# Runs once, on the primary's first boot, from docker-entrypoint-initdb.d.
# On a real server this is the `kamal accessory exec db --reuse "psql ... CREATE ROLE"`
# step from the README instead.
set -e

psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" <<-SQL
  CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD 'replication';
SQL
