# obsidock helpers. Run `make` to list targets.

PROMETHEUS_IMAGE   := prom/prometheus:v3.16.0
ALERTMANAGER_IMAGE := prom/alertmanager:v0.35.1
ALLOY_IMAGE        := grafana/alloy:v1.22.0
CADDY_IMAGE        := caddy:2.11.9-alpine

.DEFAULT_GOAL := help
.PHONY: help setup up down restart ps logs reload grafana-password lint lint-prometheus lint-alertmanager lint-alloy lint-caddy lint-json lint-compose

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

lint: lint-compose lint-prometheus lint-alertmanager lint-alloy lint-caddy lint-json ## Validate every config file

lint-compose:
	ADMIN_PASSWORD=lint-only ADMIN_PASSWORD_HASH=lint-only docker compose -f compose.yml -f compose.https.yml config --quiet

lint-prometheus:
	docker run --rm -v "$(CURDIR)/config/prometheus:/etc/prometheus:ro" --entrypoint promtool $(PROMETHEUS_IMAGE) check config /etc/prometheus/prometheus.yml

lint-alertmanager:
	docker run --rm -v "$(CURDIR)/config/alertmanager:/etc/alertmanager:ro" --entrypoint amtool $(ALERTMANAGER_IMAGE) check-config /etc/alertmanager/alertmanager.yml

lint-alloy:
	docker run --rm -v "$(CURDIR)/config/alloy:/etc/alloy:ro" $(ALLOY_IMAGE) fmt /etc/alloy/config.alloy > /dev/null

lint-caddy:
	docker run --rm -e OBSIDOCK_SITE_ADDRESS=:8080 -e ADMIN_USER=admin \
		-v "$(CURDIR)/config/caddy:/etc/caddy:ro" $(CADDY_IMAGE) \
		sh -c 'ADMIN_PASSWORD_HASH="$$(caddy hash-password --plaintext lint-only)" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile'

lint-json:
	@for f in dashboards/*.json; do python3 -m json.tool "$$f" > /dev/null && echo "ok  $$f"; done
