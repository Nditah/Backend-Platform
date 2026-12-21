#!/usr/bin/env bash
# Creates .env from .env.example. Every "change-me" becomes a random secret, except values that
# already exist in a previous .env (kept so existing volumes keep working). The old file is backed up.
set -euo pipefail
cd "$(dirname "$0")/.."

old=""
if [[ -f .env ]]; then
  old=".env.backup.$(date +%Y%m%d-%H%M%S)"
  cp .env "$old"
  chmod 600 "$old"
  echo "Backed up existing .env to $old"
fi

old_value() {
  [[ -n "$old" ]] || return 1
  local line
  line=$(grep -E "^$1=" "$old" | tail -n1) || return 1
  local value="${line#*=}"
  [[ -n "$value" && "$value" != "change-me" ]] || return 1
  printf '%s' "$value"
}

tmp=$(mktemp)
while IFS= read -r line || [[ -n "$line" ]]; do
  if [[ "$line" =~ ^([A-Z_][A-Z0-9_]*)=(.*)$ ]]; then
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    case "$key" in
      POSTGRES_USER|POSTGRES_PASSWORD|POSTGRES_DB|PGADMIN_DEFAULT_PASSWORD|GRAFANA_ADMIN_PASSWORD|REDIS_PASSWORD|GEMINI_API_KEY)
        if kept=$(old_value "$key"); then value="$kept"; fi ;;
      TAILNET_IP)
        if kept=$(old_value "$key"); then value="$kept"
        elif ip=$(tailscale ip -4 2>/dev/null | head -n1) && [[ -n "$ip" ]]; then value="$ip"; fi ;;
      TAILNET_HOST)
        if kept=$(old_value "$key"); then value="$kept"
        elif name=$(tailscale status --json 2>/dev/null | python3 -c 'import sys,json; print(json.load(sys.stdin)["Self"]["DNSName"].split(".")[0])' 2>/dev/null) && [[ -n "$name" ]]; then value="$name"; fi ;;
      LITELLM_MASTER_KEY)
        if kept=$(old_value "$key"); then value="$kept"; else value="sk-$(openssl rand -hex 32)"; fi ;;
      STORAGE_ACCESS_KEY)
        if kept=$(old_value MINIO_ROOT_USER || old_value STORAGE_ACCESS_KEY); then value="$kept"; fi ;;
      STORAGE_SECRET_KEY)
        if kept=$(old_value MINIO_ROOT_PASSWORD || old_value STORAGE_SECRET_KEY); then value="$kept"; fi ;;
    esac
    if [[ "$value" == "change-me" ]]; then
      value=$(openssl rand -hex 16)
    fi
    echo "$key=$value"
  else
    echo "$line"
  fi
done < .env.example > "$tmp"

mv "$tmp" .env
chmod 600 .env
echo "Wrote .env (secrets generated where needed). View them with: grep -E 'PASSWORD|SECRET' .env"
