#!/usr/bin/env bash
# Gives a project its own slice of the shared platform: a Postgres database + login role (with pgvector)
# and an S3 bucket. Optional Kafka topics if the kafka profile is running.
# Usage: new-project.sh <name> [topic ...]
set -euo pipefail
cd "$(dirname "$0")/.."

name="${1:?usage: $0 <project-name> [kafka-topic ...]}"
shift
[[ "$name" =~ ^[a-z][a-z0-9_-]*$ ]] || { echo "Use lowercase letters, digits, - or _" >&2; exit 1; }
db="${name//-/_}"
password=$(openssl rand -hex 16)

set -a
# shellcheck disable=SC1091
source .env
set +a

docker exec -i postgres psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$db') THEN
    CREATE ROLE "$db" LOGIN PASSWORD '$password';
  ELSE
    ALTER ROLE "$db" PASSWORD '$password';
  END IF;
END \$\$;
SELECT 'CREATE DATABASE "$db" OWNER "$db"' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '$db')\gexec
SQL
docker exec -i postgres psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$db" -c 'CREATE EXTENSION IF NOT EXISTS vector'

docker compose run --rm -e STORAGE_BUCKETS="$name" rustfs-init >/dev/null

for t in "$@"; do
  docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:29092 \
    --create --if-not-exists --topic "$t" --partitions 3 --replication-factor 1
done

host="${TAILNET_HOST:-localhost}"
cat <<EOF

Project "$name" is ready. Save these settings in the project's own .env:

  # From containers on the 'platform' docker network      # From any tailnet machine
  DB_URL=postgresql://$db:$password@db:5432/$db           # ...@$host:5432/$db
  REDIS_URL=redis://:\$REDIS_PASSWORD@cache:6379          # redis://:...@$host:6379
  S3_ENDPOINT=http://storage:9000                         # http://$host:9000
  S3_BUCKET=$name
  OLLAMA_URL=http://ai:11434                              # http://$host:11434
  SMTP_HOST=mail  SMTP_PORT=1025                          # $host:1025
  KAFKA_BOOTSTRAP=kafka:29092                             # $host:9094
  OTEL_EXPORTER_OTLP_ENDPOINT=http://otel:4318            # http://$host:4318

The DB password is shown only once (re-run this script to reset it).
EOF
