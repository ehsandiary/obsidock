# obsidock helpers. Run `make` to list targets.

PROMETHEUS_IMAGE   := prom/prometheus:v3.16.0
ALERTMANAGER_IMAGE := prom/alertmanager:v0.35.1
ALLOY_IMAGE        := grafana/alloy:v1.22.0
CADDY_IMAGE        := caddy:2.11.9-alpine

.DEFAULT_GOAL := help
.PHONY: help setup up down restart ps logs reload grafana-password add-agent agent-up agent-down agent-logs exporters-up exporters-down lint lint-prometheus lint-alertmanager lint-alloy lint-caddy lint-json lint-compose

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

setup: ## Generate .env (first run)
	./setup.sh

up: ## Start the stack
	docker compose up -d

down: ## Stop the stack (data volumes are kept)
	docker compose down

restart: ## Restart all services
	docker compose restart

ps: ## Show service status and health
	docker compose ps

logs: ## Follow logs (make logs s=prometheus for one service)
	docker compose logs -f --tail=100 $(s)

reload: ## Reload Prometheus and Alertmanager config without restarting
	docker compose exec prometheus wget -qO- --post-data='' http://localhost:9090/prometheus/-/reload && echo "prometheus reloaded"
	docker compose exec alertmanager wget -qO- --post-data='' http://localhost:9093/alertmanager/-/reload && echo "alertmanager reloaded"

grafana-password: ## Apply ADMIN_PASSWORD from .env to an existing Grafana
	@. ./.env && docker compose exec grafana grafana cli admin reset-admin-password "$$ADMIN_PASSWORD"

# --- other servers -------------------------------------------------------------
add-agent: ## Central: create the write-only agent login (existing installs)
	./setup.sh --add-agent && docker compose up -d caddy

agent-up: ## Other server: start the push agent (needs agent.env)
	docker compose -f agent.compose.yml --env-file agent.env up -d

agent-down: ## Other server: stop the push agent
	docker compose -f agent.compose.yml --env-file agent.env down

agent-logs: ## Other server: follow the push agent's logs
	docker compose -f agent.compose.yml --env-file agent.env logs -f --tail=100

exporters-up: ## Other server: start node-exporter + cAdvisor (pull mode)
	docker compose -f exporters.compose.yml up -d

exporters-down: ## Other server: stop node-exporter + cAdvisor
	docker compose -f exporters.compose.yml down

# --- checks ---------------------------------------------------------------------
lint: lint-compose lint-prometheus lint-alertmanager lint-alloy lint-caddy lint-json ## Validate every config file

lint-compose:
	ADMIN_PASSWORD=lint-only ADMIN_PASSWORD_HASH=lint-only AGENT_PASSWORD_HASH=lint-only docker compose -f compose.yml -f compose.https.yml config --quiet
	OBSIDOCK_HOST=lint OBSIDOCK_URL=https://lint.invalid OBSIDOCK_AGENT_PASSWORD=lint docker compose -f agent.compose.yml --env-file /dev/null config --quiet
	docker compose -f exporters.compose.yml --env-file /dev/null config --quiet

lint-prometheus:
	docker run --rm -v "$(CURDIR)/config/prometheus:/etc/prometheus:ro" --entrypoint promtool $(PROMETHEUS_IMAGE) check config /etc/prometheus/prometheus.yml

lint-alertmanager:
	docker run --rm -v "$(CURDIR)/config/alertmanager:/etc/alertmanager:ro" --entrypoint amtool $(ALERTMANAGER_IMAGE) check-config /etc/alertmanager/alertmanager.yml

lint-alloy:
	docker run --rm -v "$(CURDIR)/config/alloy:/etc/alloy:ro" $(ALLOY_IMAGE) fmt /etc/alloy/config.alloy > /dev/null
	docker run --rm -v "$(CURDIR)/config/alloy:/etc/alloy:ro" $(ALLOY_IMAGE) fmt /etc/alloy/agent.alloy > /dev/null

lint-caddy:
	docker run --rm -e OBSIDOCK_SITE_ADDRESS=:8080 -e ADMIN_USER=admin -e AGENT_USER=agent \
		-v "$(CURDIR)/config/caddy:/etc/caddy:ro" $(CADDY_IMAGE) \
		sh -c 'h="$$(caddy hash-password --plaintext lint-only)"; ADMIN_PASSWORD_HASH="$$h" AGENT_PASSWORD_HASH="$$h" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile'

lint-json:
	@for f in dashboards/*.json; do python3 -m json.tool "$$f" > /dev/null && echo "ok  $$f"; done
