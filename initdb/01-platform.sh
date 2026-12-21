#!/bin/bash
# Runs once, when the Postgres volume is first initialised.
# Enables pgvector in template1 so every database created later has it, then creates
# one database per name listed in POSTGRES_EXTRA_DATABASES (comma or space separated).
set -euo pipefail

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname template1 <<-SQL
	CREATE EXTENSION IF NOT EXISTS vector;
	CREATE EXTENSION IF NOT EXISTS pg_trgm;
	CREATE EXTENSION IF NOT EXISTS pgcrypto;
SQL

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-SQL
	CREATE EXTENSION IF NOT EXISTS vector;
	CREATE EXTENSION IF NOT EXISTS pg_trgm;
	CREATE EXTENSION IF NOT EXISTS pgcrypto;
SQL

for db in $(echo "${POSTGRES_EXTRA_DATABASES:-}" | tr ',' ' '); do
	echo "Creating database: $db"
	psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
		-c "CREATE DATABASE \"$db\""
done
