# Platform – shared infrastructure on the tailnet

[![CI](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
![Docker Compose](https://img.shields.io/badge/Docker_Compose-2496ED?logo=docker&logoColor=white)
![Tailscale](https://img.shields.io/badge/Tailscale-242424?logo=tailscale&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-18-4169E1?logo=postgresql&logoColor=white)
![pgvector](https://img.shields.io/badge/pgvector-pg18-336791?logo=postgresql&logoColor=white)
![pgAdmin](https://img.shields.io/badge/pgAdmin-9.12-336791?logo=postgresql&logoColor=white)
![Redis](https://img.shields.io/badge/Redis-8.4-FF4438?logo=redis&logoColor=white)
![RustFS](https://img.shields.io/badge/RustFS-1.1_S3-CE422B?logo=rust&logoColor=white)
![Mailpit](https://img.shields.io/badge/Mailpit-1.29-2B6CB0?logo=maildotru&logoColor=white)
![Ollama](https://img.shields.io/badge/Ollama-0.40-000000?logo=ollama&logoColor=white)
![LiteLLM](https://img.shields.io/badge/LiteLLM-1.114-6C47FF)
![Apache Kafka](https://img.shields.io/badge/Apache_Kafka-4.4-231F20?logo=apachekafka&logoColor=white)
![Debezium](https://img.shields.io/badge/Debezium-3.4-FF6B35)
![Apicurio](https://img.shields.io/badge/Apicurio_Registry-3.0-1E88E5)
![Camunda](https://img.shields.io/badge/Camunda-8.9-FC5D0D?logo=camunda&logoColor=white)
![Elasticsearch](https://img.shields.io/badge/Elasticsearch-8.18-005571?logo=elasticsearch&logoColor=white)
![Prometheus](https://img.shields.io/badge/Prometheus-3.15-E6522C?logo=prometheus&logoColor=white)
![Grafana](https://img.shields.io/badge/Grafana-13.2-F46800?logo=grafana&logoColor=white)
![Tempo](https://img.shields.io/badge/Tempo-3.0-F46800?logo=grafana&logoColor=white)
![Loki](https://img.shields.io/badge/Loki-3.7-F46800?logo=grafana&logoColor=white)
![Alloy](https://img.shields.io/badge/Alloy-1.22-F46800?logo=grafana&logoColor=white)
![OpenTelemetry](https://img.shields.io/badge/OpenTelemetry-0.145-425CC7?logo=opentelemetry&logoColor=white)

One set of services on this machine (`geforce-1`), reused by every project at home and school.
Containers bind to `127.0.0.1` only; Tailscale publishes them to your tailnet, so nothing is open
on whatever Wi-Fi/LAN the machine or your laptop is on.

**Live dashboard: <https://nditah.github.io/Backend-Platform/>** (links to every service UI; open it on a computer that is on the tailnet)

## Dashboard

Open [`index.html`](index.html) in a browser for a clickable page with every web UI
(pgAdmin, Mailpit, RustFS console, Grafana, Prometheus, Kafka UI, Camunda, ...), a live up/down dot per
service, and copy buttons for the non-web connection strings (Postgres, Redis, Kafka, OTLP, ...).
It builds the links from a host field (default `geforce-1`; switch to `localhost` on this machine), so the
same file works on any computer on the tailnet. Services in optional profiles show as offline until started.

It is also published with GitHub Pages at **[nditah.github.io/Backend-Platform](https://nditah.github.io/Backend-Platform/)**
(`.github/workflows/pages.yml`, on every change to `index.html`). Enable it once after the first push:
repo **Settings > Pages > Build and deployment > Source: GitHub Actions**.
Its links work from any computer on your tailnet, but browsers block https pages from
probing `http://` services, so the green/grey status dots only work when the file is opened locally.
Anyone on the internet can read the page (host names and ports only, no credentials); the services themselves stay private.

## 1. One-time host setup

```bash
# Let your user run docker without sudo (log out/in, or `newgrp docker`, afterwards)
sudo usermod -aG docker $USER

# Elasticsearch (workflow/search profiles) needs this kernel setting
echo 'vm.max_map_count=262144' | sudo tee /etc/sysctl.d/99-elasticsearch.conf && sudo sysctl --system

# Let your user manage `tailscale serve` without sudo
sudo tailscale set --operator=$USER

# Containers start on boot via `restart: unless-stopped`
sudo systemctl enable docker
```

Ollama runs directly on the host (systemd service `ollama`, GPU without container setup).
Keep only one model in memory at a time:

```bash
sudo systemctl edit ollama    # add the two lines below, save, then:
#   [Service]
#   Environment="OLLAMA_MAX_LOADED_MODELS=1"
sudo systemctl restart ollama
```

## LLM gateway (LiteLLM)

The `litellm` container fronts the host Ollama with one OpenAI-compatible endpoint on
`http://geforce-1:4000` (also `http://100.68.46.35:4000`, which works from containers too).
Models are defined in `litellm/config.yaml`; several entries can share one Ollama model with
different settings (e.g. `qwen-think` with `think: true`, `qwen-fast` with `think: false`) at no extra memory.
Every request needs the key from `.env` (`grep LITELLM_MASTER_KEY .env`):

```bash
curl http://geforce-1:4000/v1/chat/completions -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H 'Content-Type: application/json' -d '{"model":"qwen-fast","messages":[{"role":"user","content":"hi"}]}'
```

After editing `litellm/config.yaml`: `docker compose restart litellm`.

## 2. Configure and start

```bash
./scripts/init-env.sh        # only if .env doesn't exist yet / to regenerate; keeps existing secrets
docker compose up -d         # core + whatever COMPOSE_PROFILES in .env enables
docker compose ps
./scripts/tailscale-expose.sh   # publish ports on the tailnet (persists across reboots)
```

`COMPOSE_PROFILES` in `.env` picks the optional groups. This machine has 15 GB RAM, so don't run
everything at once with a large model loaded.

| Group | Services | Approx. RAM |
|---|---|---|
| core (always) | postgres, pgadmin, redis, mailpit, rustfs, litellm | ~1.5 GB (+ the loaded model in host Ollama) |
| `observability` | prometheus, grafana, tempo, loki, alloy, otel-collector | ~1.5 GB |
| `kafka` | kafka, kafka-ui, schema-registry, debezium | ~2.5 GB |
| `workflow` | camunda, elasticsearch | ~3–4 GB |
| `search` | elasticsearch only | ~1.5 GB |

One-off: `docker compose --profile kafka up -d`. Stop a group: `docker compose --profile kafka stop`.

## 3. Endpoints

From any tailnet device use `geforce-1` (or the full `geforce-1.<tailnet>.ts.net`); on this machine use `localhost`.
Containers of other projects on the `platform` network use the service name or its alias.

| Service | Tailnet / host | Docker network name (aliases) |
|---|---|---|
| PostgreSQL + pgvector | `geforce-1:5432` | `postgres` (`db`) |
| pgAdmin | http://geforce-1:5050 | `pgadmin` |
| Redis (password) | `geforce-1:6379` | `redis` (`cache`) |
| Mailpit SMTP / UI | `geforce-1:1025` / http://geforce-1:8025 | `mailpit` (`mail`, `smtp`) |
| RustFS S3 API / console | http://geforce-1:9000 / http://geforce-1:9001 | `rustfs` (`storage`, `s3`, `minio`) |
| LiteLLM gateway (key) | http://geforce-1:4000 | `http://100.68.46.35:4000` |
| Ollama (host, raw API) | http://geforce-1:11434 | via LiteLLM |
| Kafka | `geforce-1:9094` (host: `localhost:9092`) | `kafka:29092` (`broker`) |
| Kafka UI | http://geforce-1:8085 | `kafka-ui` |
| Schema registry (Apicurio) | http://geforce-1:8086 | `schema-registry` (`schemas`) |
| Debezium Connect | http://geforce-1:8083 | `debezium` (`cdc`) |
| Elasticsearch | http://geforce-1:9200 | `elasticsearch` (`search`) |
| Camunda web / Zeebe gRPC | http://geforce-1:8081 / `geforce-1:26500` | `camunda` (`workflow`, `zeebe`) |
| Grafana | http://geforce-1:3000 | `grafana` (`dashboards`) |
| Prometheus | http://geforce-1:9090 | `prometheus` (`metrics`) |
| OTLP gRPC / HTTP | `geforce-1:4317` / `geforce-1:4318` | `otel-collector` (`otel`) |
| Loki / Tempo / Alloy | `:3100` / `:3200` / `:12345` | `loki` (`logs`) / `tempo` (`traces`) / `alloy` |

Credentials are in `.env` (`grep -E 'USER|PASSWORD|KEY|EMAIL' .env`).

## 4. Using the platform from a project

Give each project its own database, login and bucket (prints the connection settings):

```bash
./scripts/new-project.sh school-ml            # db + role + bucket
./scripts/new-project.sh ensemble trades pnl  # ...plus Kafka topics (kafka profile running)
```

**Project running in Docker on this machine** – join the shared network and use the short names:

```yaml
services:
  app:
    build: .
    environment:
      DATABASE_URL: postgresql://school_ml:<password>@db:5432/school_ml
      OPENAI_BASE_URL: http://100.68.46.35:4000/v1   # LiteLLM
      OPENAI_API_KEY: ${LITELLM_MASTER_KEY}
      S3_ENDPOINT: http://storage:9000
    networks: [platform]

networks:
  platform:
    external: true
```

**Project running on another computer (laptop at school, etc.)** – just be logged into Tailscale and use
`geforce-1:<port>` from the table, e.g. `postgresql://school_ml:<password>@geforce-1:5432/school_ml`,
`http://geforce-1:4000/v1` (+ key) for LLMs, `geforce-1:9094` for Kafka.

## Testing and CI

`tests/smoke.sh` does real work against each service (write and read back a row, an S3 object, an email, a
Kafka message, an OTLP trace/metric/log through to Tempo/Prometheus/Loki, ...). By default it tests whatever is
running and skips the rest, so it is safe to run on your live stack:

```bash
tests/smoke.sh                                   # everything that is running
tests/smoke.sh t_postgres t_redis                # only these tests
SMOKE_LLM=1 tests/smoke.sh t_litellm             # also send a chat request through LiteLLM (needs host Ollama)
tests/coverage.sh                                # which compose services have a test (fails below 100%)
```

Each test carries a `# covers: <services>` comment; `tests/coverage.sh` compares those with the services in
`docker-compose.yml`, so adding a service without a test fails CI. This repo is infrastructure, so "coverage"
means services tested, not lines of code.

GitHub Actions (`.github/workflows/ci.yml`) runs on every push and pull request: shellcheck, yamllint, the compose
file for every profile, a secret scan (gitleaks), service coverage, and the smoke tests against freshly started
containers (core + observability, kafka, and workflow). Dependabot opens weekly PRs for newer image versions.

## Running this as a public repo

- `.env` (generated secrets), `minio.license` and backups are git-ignored; only `.env.example` is committed.
  Never put real values in `.env.example`. The CI secret scan fails the build if something that looks like a key is committed.
- Services bind to `127.0.0.1` and are reachable only through your tailnet, but several of them ship with
  authentication off for convenience (Camunda API, Elasticsearch, Mailpit, Prometheus, Loki, Tempo, Kafka without TLS).
  Treat access to the tailnet as access to all of them, and use Tailscale ACLs if others share it.
- `geforce-1` and `100.68.46.35` in this README and `index.html` are examples from one machine;
  replace them with your own (`index.html` has the host fields at the top).

## Notes

- `initdb/` only runs when the Postgres volume is first created; later use `new-project.sh`.
  If a `platform_postgres_data` volume already existed, it keeps its original password.
- The previous Ensemble-specific variables (Spring, identity, topics) are in `.env.backup.*` –
  move them into that project's own `.env`.
- Alloy ships logs of **all** containers on this host to Loki, labelled `project` and `service`.
- Remove tailnet exposure: `./scripts/tailscale-expose.sh off`. Restrict who can reach which port with
  [Tailscale ACLs/grants](https://tailscale.com/kb/1018/acls) if you share the tailnet.




## Running LiteLLM without Docker (not needed normally)

The `litellm` container is the supported way. To run the proxy by hand instead (stop the container first,
both use port 4000), from `litellm/`:

```bash
export LITELLM_MASTER_KEY="sk-<your-key>"
export GEMINI_API_KEY="<your-gemini-key>"
litellm --config config.yaml --host 100.68.46.35 --port 4000
```
