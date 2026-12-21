#!/usr/bin/env bash
# Publishes the platform ports (bound to 127.0.0.1 by docker) on this machine's tailnet address.
# The configuration persists across reboots. Usage: tailscale-expose.sh [on|off|status]
# Needs root, or run once: sudo tailscale set --operator=$USER
set -euo pipefail

ports=(
  5432   # postgres
  5050   # pgadmin
  6379   # redis
  1025   # mailpit smtp
  8025   # mailpit ui
  9000   # rustfs s3 api
  9001   # rustfs console
  11434  # ollama
  9094   # kafka (tailnet listener)
  8085   # kafka-ui
  8086   # schema-registry
  8083   # debezium
  9200   # elasticsearch
  26500  # camunda zeebe grpc
  8081   # camunda web
  9090   # prometheus
  3000   # grafana
  3100   # loki
  3200   # tempo
  4317   # otel grpc
  4318   # otel http
  12345  # alloy
)

case "${1:-on}" in
  on)
    for p in "${ports[@]}"; do
      tailscale serve --bg --yes --tcp="$p" "tcp://127.0.0.1:$p" >/dev/null
      echo "exposed :$p"
    done
    echo
    echo "Reachable from your tailnet at $(tailscale status --json | python3 -c 'import sys,json; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))'):<port>"
    ;;
  off)
    for p in "${ports[@]}"; do
      tailscale serve --tcp="$p" off >/dev/null 2>&1 || true
    done
    echo "Removed platform ports from tailscale serve."
    ;;
  status)
    tailscale serve status
    ;;
  *)
    echo "usage: $0 [on|off|status]" >&2
    exit 1
    ;;
esac
