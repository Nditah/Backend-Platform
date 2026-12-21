#!/bin/sh
# Pre-registers the platform Postgres server in pgAdmin (loaded on first start only).
set -eu

cat > /tmp/servers.json <<EOF
{
  "Servers": {
    "1": {
      "Name": "platform",
      "Group": "Servers",
      "Host": "postgres",
      "Port": 5432,
      "MaintenanceDB": "${POSTGRES_DB}",
      "Username": "${POSTGRES_USER}",
      "SSLMode": "prefer"
    }
  }
}
EOF

export PGADMIN_SERVER_JSON_FILE=/tmp/servers.json
exec /entrypoint.sh
