<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/logo-horizontal-dark.svg">
    <img alt="obsidock" src="branding/logo-horizontal.svg" width="420">
  </picture>
</p>

<p align="center"><b>Full-stack, open-source monitoring that runs as one Docker stack.</b></p>

<p align="center">
  <a href="https://github.com/ehsandiary/obsidock/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/ehsandiary/obsidock/actions/workflows/ci.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="License: Apache-2.0" src="https://img.shields.io/badge/license-Apache--2.0-blue"></a>
</p>

---

Metrics, dashboards and alerts for your servers and containers, set up in one command. Everything runs in Docker Compose, and every component is open source.

```bash
git clone https://github.com/ehsandiary/obsidock.git && cd obsidock
./setup.sh
docker compose up -d
```

`setup.sh` asks one question (plain HTTP on a port, or HTTPS on a domain), generates the admin password and its hash, and prints the URL and login.

## What's inside

| Service | Role | Image |
|---|---|---|
| **Grafana Alloy** | One agent for host metrics (node-exporter compatible) and container metrics (cAdvisor compatible) | `grafana/alloy` |
| **Prometheus 3** | Metrics database, with remote-write and OTLP receivers on | `prom/prometheus` |
| **Alertmanager** | Groups alerts and sends notifications | `prom/alertmanager` |
| **Grafana** | Dashboards: *Host overview* and *Containers* | `grafana/grafana` |
| **Caddy** | The only exposed service: HTTPS, routing, basic auth | `caddy` |

```
                    ┌──────────── obsidock network ─────────────┐
 browser ──► Caddy ─┼─►  /               Grafana                 │
   :8080 or         ├─►  /prometheus/    Prometheus ◄── Alloy ◄──┼── host + containers
   :443 (HTTPS)     └─►  /alertmanager/  Alertmanager ◄─┘        │
                    └────────────────────────────────────────────┘
```

## Requirements

- Linux host with Docker Engine 24+ and the Compose plugin 2.20+
- `git`, and `make` for the helper commands (`sudo apt install -y git make`)
- About 1 GB RAM free for the stack
- For HTTPS: a domain whose DNS points to the server, and ports 80/443 open

Docker Desktop (macOS/Windows) works for trying it out, but host metrics will describe Docker Desktop's VM, not your computer.

## Access

| URL | What | Login |
|---|---|---|
| `/` | Grafana | `ADMIN_USER` / `ADMIN_PASSWORD` from `.env` |
| `/prometheus/` | Prometheus UI and API | same, as basic auth |
| `/alertmanager/` | Alertmanager UI and API | same, as basic auth |

Nothing else is published: Prometheus, Alertmanager, Grafana and Alloy are only reachable on the internal Docker network.

## Monitoring other servers

Every server you add shows up in the same dashboards (pick it in the **Host** menu) and gets the same alerts. Choose one option per server:

| | **Agent** (push, recommended) | **Exporters** (pull, classic) |
|---|---|---|
| Runs on the server | 1 container: Grafana Alloy | 2 containers: node-exporter + cAdvisor |
| Network | Server → obsidock over **HTTPS** (443) | obsidock → server on **9100 + 9338** |
| Ports opened on the server | none | 2, firewalled to obsidock's IP |
| Works behind NAT / no public IP | yes | no (needs VPN or private network) |
| Buffers data if obsidock is down | yes | no (gap in graphs) |
| Credentials | write-only agent login | none (firewall only) |

Both produce the same metric names, so dashboards and alerts work the same way.

### Option A: agent (push)

On the **obsidock server**, make sure the agent login exists (new installs have it already):

```bash
grep ^AGENT_ .env || make add-agent
grep -E '^AGENT_(USER|PASSWORD)=' .env     # you'll need these two values
```

On **each server to monitor** (needs Docker and git):

```bash
sudo git clone https://github.com/ehsandiary/obsidock.git /opt/obsidock-agent
cd /opt/obsidock-agent
sudo cp agent.env.example agent.env && sudo chmod 600 agent.env
sudo nano agent.env        # OBSIDOCK_HOST, OBSIDOCK_URL, agent user + password
sudo docker compose -f agent.compose.yml --env-file agent.env up -d
```

The server appears in Grafana within a minute. No ports are opened on it.

### Option B: exporters (pull)

> **Windows servers:** see **[docs/windows.md](docs/windows.md)** (windows_exporter on port 9182, with its own dashboard and alerts).
>
> Full guide: **[docs/exporters.md](docs/exporters.md)**. It covers servers without Docker (node-exporter as a systemd service), Docker servers that already run node-exporter (add only cAdvisor), firewall rules (iptables, netfilter-persistent, ufw) and migrating from dockprom.

Quick version for a Docker server:

On **each server to monitor**:

```bash
sudo git clone https://github.com/ehsandiary/obsidock.git /opt/obsidock-exporters
cd /opt/obsidock-exporters
sudo docker compose -f exporters.compose.yml up -d
```

Then **firewall the exporters to your obsidock server only**. They use the host network, so normal INPUT rules apply. With iptables (replace `OBSIDOCK_IP`):

```bash
sudo iptables -A INPUT -p tcp -s OBSIDOCK_IP -m multiport --dports 9100,9338 -j ACCEPT
sudo iptables -A INPUT -p tcp -m multiport --dports 9100,9338 -j DROP
```

With ufw: `sudo ufw allow from OBSIDOCK_IP to any port 9100,9338 proto tcp`.

If your servers share a private network (VLAN, WireGuard), set `EXPORTERS_LISTEN_IP` to the private address so the exporters don't listen on the public one at all.

Finally, on the **obsidock server**, list the server in `config/prometheus/targets/` (copy `example.yml.sample` to e.g. `production.yml`):

```yaml
- targets: ["203.0.113.21:9100", "203.0.113.21:9338"]
  labels:
    host: web-1
```

Prometheus picks up changes within 30 seconds. Targets files are git-ignored, so `git pull` never overwrites them.

Already running node-exporter and cAdvisor from dockprom? Point a targets file at them and skip the install step. Make sure each target has a `host` label.

## Alerts

Rules live in `config/prometheus/rules/`:

- **host.yml:** host stopped sending metrics, high CPU, low memory, OOM kills, disk 85% full (warning) / 95% full (critical), disk filling within 24h, low inodes, saturated disk, reboot
- **windows.yml:** the same for Windows servers: high CPU, low memory, drive 85% / 95% full, saturated disk, reboot
- **containers.yml:** container disappeared, OOM-killed, near its memory limit, heavily CPU-throttled
- **stack.yml:** a scrape target (stack service or exporter) is down, rule evaluation failing, notifications failing

Thresholds are plain numbers in each rule's `expr`. Edit them, then run `make reload`.

### Getting notified

By default, alerts show in Alertmanager and Grafana but aren't sent anywhere. Turn on Telegram, Slack or both:

```bash
./obsidock notify telegram --chat-id 123456789      # asks for the bot token (from @BotFather)
./obsidock notify slack --channel '#alerts'          # asks for the incoming-webhook URL
./obsidock notify test                               # sends a test alert to every channel
./obsidock notify status
./obsidock notify remove telegram
```

- **Telegram chat ID:** your user ID (message @userinfobot), or a group ID like `-1001234567890` with the bot added to the group.
- Secrets go to `config/alertmanager/secrets/` and settings to `config/alertmanager/alertmanager.local.yml`, both git-ignored, so `git pull` never conflicts with them.
- Firing and resolved messages are both sent. `info` alerts stay in the UI only.
- **Different groups for different servers:** route alerts by host. Matching hosts go only to that destination (add `--also-default` to copy the default ones too):
  ```bash
  ./obsidock notify route add shop --hosts shop-1.example.com,shop-db --telegram-chat -1001234567890
  ./obsidock notify route add web --hosts web-1 --slack-webhook https://hooks.slack.com/services/...
  ./obsidock notify test --host shop-1.example.com      # check it lands in the right group
  ./obsidock notify route list
  ```
  The same bot can post in several groups (add it to each group). Use `--telegram-token` for a different bot.
- Other receivers (email, webhooks): copy `alertmanager.yml` to `alertmanager.local.yml`, edit that copy, then `docker compose restart alertmanager`.

## Everyday commands

```bash
./obsidock server add web-1 203.0.113.21     # start monitoring a server running node-exporter
./obsidock server list                       # every server, UP/DOWN
./obsidock notify status                     # where alerts are sent
make ps                 # status and health
make logs s=prometheus  # follow one service's logs
make reload             # apply rule / Alertmanager changes
make grafana-password   # apply a new ADMIN_PASSWORD to an existing Grafana
make lint               # validate all configs (uses Docker)
docker compose down     # stop (data is kept)
docker compose down -v  # stop and DELETE all data
```

## Configuration

Everything is in `.env` (written by `setup.sh`; see `.env.example` for every setting):

| Variable | Default | Meaning |
|---|---|---|
| `OBSIDOCK_SITE_ADDRESS` | `:8080` | `:8080` for plain HTTP, or a domain for automatic HTTPS |
| `OBSIDOCK_HTTP_PORT` | `8080` | Host port in plain HTTP mode |
| `OBSIDOCK_BIND` | `0.0.0.0` | Set to `127.0.0.1` to allow local access only |
| `OBSIDOCK_HOST` | machine hostname | Name of this host in dashboards and alerts |
| `PROMETHEUS_RETENTION_TIME` | `15d` | How long metrics are kept |

## Migrating from dockprom

If you run [dockprom](https://github.com/stefanprodan/dockprom) today, this is what changes:

| dockprom | obsidock |
|---|---|
| node-exporter + cAdvisor containers | one Alloy container (same metric names) |
| Hand-made Caddy password hash | generated by `setup.sh` |
| Dashboards/alerts tied to `aufs` | filesystem filters that work everywhere |
| Ports 3000, 9090, 9093… exposed | one port (or 80/443) through Caddy |
| Single host | many servers: push agent or classic exporters |

## Roadmap

- [x] Core stack: Alloy, Prometheus 3, Alertmanager, Grafana, Caddy
- [x] Other servers: push agent (`agent.compose.yml`) or exporters (`exporters.compose.yml`)
- [ ] Logs with Loki (`--profile logs`)
- [ ] Prebuilt images on Docker Hub (`diary/obsidock-*`), multi-arch and signed
- [ ] Traces with Tempo, uptime checks with blackbox-exporter

## Acknowledgements

The idea of a ready-made monitoring stack in Docker Compose owes a lot to [dockprom](https://github.com/stefanprodan/dockprom) by Stefan Prodan. obsidock is a separate project written from scratch and shares no code with it.

## License

[Apache-2.0](LICENSE). obsidock bundles configuration for upstream projects that keep their own licenses.
