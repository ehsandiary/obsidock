#!/usr/bin/env bash
# obsidock setup: checks requirements and writes .env with generated credentials.
#
#   ./setup.sh                          interactive
#   ./setup.sh --domain mon.example.com HTTPS with Let's Encrypt, no questions
#   ./setup.sh --port 8080 --yes        plain HTTP on port 8080, no questions
#   ./setup.sh --force                  overwrite an existing .env
#   ./setup.sh --add-agent              add agent credentials to an existing .env
#
# Environment overrides: ADMIN_USER, ADMIN_PASSWORD, OBSIDOCK_HOST.

set -euo pipefail
cd "$(dirname "$0")"

CADDY_IMAGE="caddy:2.11.9-alpine"   # keep in sync with compose.yml (Renovate updates both)

DOMAIN=""
PORT="8080"
ASSUME_YES=0
FORCE=0
ADD_AGENT=0

c_bold=$'\e[1m'; c_green=$'\e[32m'; c_yellow=$'\e[33m'; c_red=$'\e[31m'; c_off=$'\e[0m'
[ -t 1 ] || { c_bold=""; c_green=""; c_yellow=""; c_red=""; c_off=""; }

info() { printf '%s\n' "${c_green}==>${c_off} $*"; }
warn() { printf '%s\n' "${c_yellow}warning:${c_off} $*" >&2; }
die()  { printf '%s\n' "${c_red}error:${c_off} $*" >&2; exit 1; }

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --domain) DOMAIN="${2:-}"; ASSUME_YES=1; shift 2 ;;
    --port)   PORT="${2:-}"; shift 2 ;;
    -y|--yes) ASSUME_YES=1; shift ;;
    -f|--force) FORCE=1; shift ;;
    --add-agent) ADD_AGENT=1; shift ;;
    -h|--help) usage ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

# --- requirements ------------------------------------------------------------
command -v docker >/dev/null 2>&1 || die "Docker is not installed: https://docs.docker.com/engine/install/"
docker info >/dev/null 2>&1 || die "cannot talk to the Docker daemon (is it running? is your user in the docker group?)"
docker compose version >/dev/null 2>&1 || die "Docker Compose v2 plugin is missing: https://docs.docker.com/compose/install/linux/"

compose_version="$(docker compose version --short 2>/dev/null | sed 's/^v//')"
compose_major="${compose_version%%.*}"
compose_minor="$(echo "$compose_version" | cut -d. -f2)"
if [ "${compose_major:-0}" -lt 2 ] || { [ "$compose_major" -eq 2 ] && [ "${compose_minor:-0}" -lt 20 ]; }; then
  die "Docker Compose $compose_version is too old; obsidock needs 2.20 or newer"
fi

gen_password() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "${1:-24}" || true; }

hash_password() {
  local h
  h="$(docker run --rm "$CADDY_IMAGE" caddy hash-password --plaintext "$1" | tr -d '\r\n')"
  [[ "$h" == \$2* ]] || die "could not hash the password (got: $h)"
  printf '%s' "$h"
}

print_agent_help() {
  echo
  echo "  ${c_bold}Agent login (write-only, for other servers):${c_off}"
  echo "    OBSIDOCK_AGENT_USER=$AGENT_USER"
  echo "    OBSIDOCK_AGENT_PASSWORD=$AGENT_PASSWORD"
  echo "  Put these in agent.env on each server you want to monitor (see README)."
}

# --- add agent credentials to an existing install ------------------------------
if [ "$ADD_AGENT" -eq 1 ]; then
  [ -f .env ] || die "no .env yet: run ./setup.sh first (it creates agent credentials too)"
  if grep -q '^AGENT_PASSWORD_HASH=' .env; then
    die ".env already has agent credentials (AGENT_USER / AGENT_PASSWORD in .env)"
  fi
  AGENT_USER="${AGENT_USER:-agent}"
  AGENT_PASSWORD="$(gen_password 32)"
  info "Hashing the agent password with $CADDY_IMAGE"
  AGENT_PASSWORD_HASH="$(hash_password "$AGENT_PASSWORD")"
  cat >> .env <<EOF

# --- agent login: write-only, used by agents on other servers (added $(date -u +%Y-%m-%d)) ---
AGENT_USER=$AGENT_USER
AGENT_PASSWORD='$AGENT_PASSWORD'
AGENT_PASSWORD_HASH='$AGENT_PASSWORD_HASH'
EOF
  info "Added agent credentials to .env. Apply them with: docker compose up -d caddy"
  print_agent_help
  exit 0
fi

if [ -f .env ] && [ "$FORCE" -ne 1 ]; then
  die ".env already exists. Use --force to regenerate it (this changes the admin password)."
fi

[[ "$PORT" =~ ^[0-9]+$ ]] || die "--port must be a number"

# --- questions -----------------------------------------------------------------
if [ "$ASSUME_YES" -ne 1 ] && [ -t 0 ]; then
  echo
  echo "${c_bold}How will you reach obsidock?${c_off}"
  echo "  1) Plain HTTP on a port (LAN, VPN, or behind your own reverse proxy)"
  echo "  2) HTTPS on a domain name, with a free Let's Encrypt certificate"
  read -r -p "Choose [1]: " mode
  if [ "${mode:-1}" = "2" ]; then
    read -r -p "Domain (its DNS must already point to this server): " DOMAIN
    [ -n "$DOMAIN" ] || die "a domain is required for HTTPS"
  else
    read -r -p "Port [$PORT]: " p
    PORT="${p:-$PORT}"
    [[ "$PORT" =~ ^[0-9]+$ ]] || die "port must be a number"
  fi
fi

# --- values --------------------------------------------------------------------
ADMIN_USER="${ADMIN_USER:-admin}"
if [ -z "${ADMIN_PASSWORD:-}" ]; then
  ADMIN_PASSWORD="$(gen_password 24)"
fi
[ "${#ADMIN_PASSWORD}" -ge 12 ] || die "ADMIN_PASSWORD must be at least 12 characters"
case "$ADMIN_PASSWORD" in *"'"*) die "ADMIN_PASSWORD must not contain a single quote" ;; esac

OBSIDOCK_HOST="${OBSIDOCK_HOST:-$(hostname -s 2>/dev/null || hostname)}"

if [ -n "$DOMAIN" ]; then
  SITE_ADDRESS="$DOMAIN"
  URL="https://$DOMAIN"
  # Docker-published ports bypass ufw, so keep the plain-HTTP port local-only in HTTPS mode.
  BIND="127.0.0.1"
  COMPOSE_FILE_LINE="COMPOSE_FILE=compose.yml:compose.https.yml"
else
  SITE_ADDRESS=":8080"
  BIND="0.0.0.0"
  ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  URL="http://${ip:-localhost}:$PORT"
  COMPOSE_FILE_LINE="# COMPOSE_FILE=compose.yml:compose.https.yml"
fi

AGENT_USER="${AGENT_USER:-agent}"
AGENT_PASSWORD="$(gen_password 32)"

info "Hashing passwords with $CADDY_IMAGE"
ADMIN_PASSWORD_HASH="$(hash_password "$ADMIN_PASSWORD")"
AGENT_PASSWORD_HASH="$(hash_password "$AGENT_PASSWORD")"

# --- write .env ----------------------------------------------------------------
umask 077
cat > .env <<EOF
# Generated by setup.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ). Keep this file private.

# --- access ---
OBSIDOCK_URL=$URL
OBSIDOCK_SITE_ADDRESS=$SITE_ADDRESS
OBSIDOCK_HTTP_PORT=$PORT
OBSIDOCK_BIND=$BIND
$COMPOSE_FILE_LINE

# --- credentials (Grafana login, and basic auth for /prometheus and /alertmanager) ---
ADMIN_USER=$ADMIN_USER
ADMIN_PASSWORD='$ADMIN_PASSWORD'
ADMIN_PASSWORD_HASH='$ADMIN_PASSWORD_HASH'

# --- agent login: write-only, used by agents on other servers ---
AGENT_USER=$AGENT_USER
AGENT_PASSWORD='$AGENT_PASSWORD'
AGENT_PASSWORD_HASH='$AGENT_PASSWORD_HASH'

# --- this machine ---
OBSIDOCK_HOST=$OBSIDOCK_HOST

# --- storage ---
PROMETHEUS_RETENTION_TIME=15d
EOF

mkdir -p config/alertmanager/secrets

echo
info "Wrote .env"
echo
echo "  ${c_bold}Start:${c_off}     docker compose up -d"
echo "  ${c_bold}Grafana:${c_off}   $URL/"
echo "  ${c_bold}Prometheus:${c_off} $URL/prometheus/"
echo "  ${c_bold}Alertmanager:${c_off} $URL/alertmanager/"
echo "  ${c_bold}User:${c_off}      $ADMIN_USER"
echo "  ${c_bold}Password:${c_off}  $ADMIN_PASSWORD"
print_agent_help
echo
if [ "$FORCE" -eq 1 ] && docker volume inspect obsidock_grafana_data >/dev/null 2>&1; then
  warn "Grafana already has a stored password. After 'docker compose up -d', run: make grafana-password"
fi
if [ -n "$DOMAIN" ]; then
  warn "ports 80 and 443 must be open to the internet for the certificate to be issued."
fi
