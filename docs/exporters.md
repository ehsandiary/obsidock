# Monitoring servers with exporters (pull mode)

In pull mode, obsidock's Prometheus connects to each server and reads its metrics:

| Exporter | Port | What it gives you | Needs Docker on the server? |
|---|---|---|---|
| node-exporter | 9100 | Host metrics: CPU, memory, disks, network, load | no |
| cAdvisor | 9338 | Per-container CPU, memory, network | yes (it watches Docker) |

Windows servers use windows_exporter instead: see [windows.md](windows.md).

Pick the case that matches the server:

- [A. Server without Docker](#a-server-without-docker-node-exporter-as-a-systemd-service): node-exporter as a systemd service
- [B. Docker server that already runs node-exporter](#b-docker-server-that-already-runs-node-exporter-add-cadvisor-only): add cAdvisor only
- [C. Docker server, nothing installed yet](#c-docker-server-nothing-installed-yet-both-exporters-in-docker): both exporters in Docker

Then [allow your obsidock server through the firewall](#firewall) and [add the server to obsidock](#add-the-server-to-obsidock).

> The examples use `OBSIDOCK_IP` for your obsidock server's public IP. Replace it.

---

## A. Server without Docker: node-exporter as a systemd service

### The quick way: the install script

One script installs or upgrades node-exporter (checksum-verified, old binary kept as `.bak`), writes the service, and opens port 9100 to your monitoring server(s) only. It detects your firewall:

- **ufw:** adds `ufw allow` rules.
- **iptables with a `TCP` chain:** adds the ACCEPT rules there.
- **Plain INPUT:** ACCEPT for the monitors, then DROP everyone else, on 9100 only.

It shows the plan and asks before changing anything. Every rule is added only if it's missing, so running it again is safe.

```bash
curl -fsSL https://raw.githubusercontent.com/ehsandiary/obsidock/main/scripts/install-node-exporter.sh -o /tmp/install-node-exporter.sh
less /tmp/install-node-exporter.sh                       # read it first
sudo bash /tmp/install-node-exporter.sh                  # asks for your obsidock server's IP
```

Or pass the IPs directly: `--allow OBSIDOCK_IP --allow OLD_MONITOR_IP` (keep the old monitor's IP while it still scrapes the server). On servers behind a cloud firewall, use `--no-firewall` (see [Cloud firewalls](#cloud-firewalls-gcp-aws-hetzner)). Other options: `--version`, `--port`, `--yes`, `--help`.

### By hand

As root. Check the [latest release](https://github.com/prometheus/node_exporter/releases) and set `NE` to it.

```bash
uname -m                     # x86_64 → linux-amd64; aarch64 → change "amd64" below to "arm64"
NE=1.13.1
cd /tmp
wget -q https://github.com/prometheus/node_exporter/releases/download/v$NE/node_exporter-$NE.linux-amd64.tar.gz
wget -q https://github.com/prometheus/node_exporter/releases/download/v$NE/sha256sums.txt
grep "node_exporter-$NE.linux-amd64.tar.gz" sha256sums.txt | sha256sum -c -    # must print OK
tar xzf node_exporter-$NE.linux-amd64.tar.gz

id node_exporter 2>/dev/null || useradd --no-create-home --shell /bin/false node_exporter
systemctl stop node_exporter 2>/dev/null || true
[ -f /usr/local/bin/node_exporter ] && cp -a /usr/local/bin/node_exporter /usr/local/bin/node_exporter.bak
install -o node_exporter -g node_exporter -m 0755 node_exporter-$NE.linux-amd64/node_exporter /usr/local/bin/node_exporter
rm -rf node_exporter-$NE.linux-amd64* sha256sums.txt
```

The service, with the same filesystem filters obsidock uses (so tmpfs, overlay and container mounts don't trigger disk alerts):

```bash
cat > /etc/systemd/system/node_exporter.service <<'EOF'
[Unit]
Description=Node Exporter
Wants=network-online.target
After=network-online.target

[Service]
User=node_exporter
Group=node_exporter
Type=simple
ExecStart=/usr/local/bin/node_exporter \
  --collector.filesystem.fs-types-exclude=^(autofs|binfmt_misc|bpf|cgroup2?|configfs|debugfs|devpts|devtmpfs|fuse\..*|fusectl|hugetlbfs|iso9660|mqueue|nsfs|overlay|proc|procfs|pstore|ramfs|rpc_pipefs|securityfs|selinuxfs|squashfs|sysfs|tmpfs|tracefs)$$ \
  --collector.filesystem.mount-points-exclude=^/(dev|proc|run|sys|snap|var/lib/docker|var/lib/containerd|var/lib/kubelet)($$|/)
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now node_exporter
/usr/local/bin/node_exporter --version | head -1
systemctl is-active node_exporter
```

`$$` is intentional: systemd needs it for a literal `$`.

Rollback to the previous version, if needed:

```bash
systemctl stop node_exporter && cp -a /usr/local/bin/node_exporter.bak /usr/local/bin/node_exporter && systemctl start node_exporter
```

**Upgrading later:** run the same block with a newer `NE`. The service file doesn't change.

---

## B. Docker server that already runs node-exporter: add cAdvisor only

Typical for servers set up as in case A that also run Docker apps (for example Postal or Mailcow).
Keep the existing node-exporter and start **only** the cAdvisor service from `exporters.compose.yml`.
Starting the compose file's node-exporter too would clash with the existing one on port 9100.

```bash
git clone https://github.com/ehsandiary/obsidock.git /opt/obsidock-exporters
cd /opt/obsidock-exporters
docker compose -f exporters.compose.yml up -d cadvisor
curl -s http://127.0.0.1:9338/metrics | grep -c '^container_'     # a number, not 0
```

Then open **9338** in the firewall as well (below), and list both ports in the targets file.

Upgrading cAdvisor later: `git pull && docker compose -f exporters.compose.yml up -d cadvisor`.

---

## C. Docker server, nothing installed yet: both exporters in Docker

```bash
git clone https://github.com/ehsandiary/obsidock.git /opt/obsidock-exporters
cd /opt/obsidock-exporters
docker compose -f exporters.compose.yml up -d
```

Both use the host network, so the normal INPUT firewall rules below apply to them.

If your servers share a private network (VLAN, WireGuard), bind the exporters to the private address so they never listen on the public one:

```bash
echo "EXPORTERS_LISTEN_IP=10.0.0.11" > .env     # this server's private IP
docker compose -f exporters.compose.yml up -d
```

---

## Firewall

Exporters have no login, so **only your obsidock server may reach them**. Use 9100, plus 9338 if cAdvisor runs.

### Cloud firewalls (GCP, AWS, Hetzner)

If the provider's firewall already protects the server, use it instead of iptables. Run the install script with `--no-firewall`, and allow only your obsidock server's IP in the cloud firewall:

- **GCP:** a VPC firewall rule, ingress, `tcp:9100` (and `tcp:9338` for cAdvisor), **source range** `OBSIDOCK_IP/32`, applied to a **target tag** such as `node-exporter`. Tag each server to monitor.
  ```bash
  gcloud compute firewall-rules list --filter="targetTags:node-exporter" \
    --format="table(name,direction,sourceRanges.list(),allowed[].map().firewall_rule().list())"
  gcloud compute firewall-rules update RULE_NAME --source-ranges=OBSIDOCK_IP/32,OLD_MONITOR_IP/32
  ```
  `--source-ranges` replaces the whole list, so include every IP that should stay.
- **AWS:** a security-group inbound rule, TCP 9100, source `OBSIDOCK_IP/32`.
- **Hetzner Cloud:** a firewall rule, inbound TCP 9100, source `OBSIDOCK_IP/32`.

A cloud firewall is enforced before traffic reaches the server, so Docker can't bypass it and the server's own iptables can stay empty. Never allow `0.0.0.0/0` on these ports.

### iptables, rules in INPUT

```bash
iptables  -I INPUT -p tcp -m multiport --dports 9100,9338 -m comment --comment "exporters: block others" -j DROP
iptables  -I INPUT -p tcp -s OBSIDOCK_IP/32 -m multiport --dports 9100,9338 -m comment --comment "exporters: obsidock" -j ACCEPT
ip6tables -I INPUT -p tcp -m multiport --dports 9100,9338 -m comment --comment "exporters: IPv4 monitors only" -j DROP
iptables -L INPUT -n --line-numbers      # obsidock ACCEPT must be above the DROP
```

`-I` inserts at the top of the chain, so run the DROP first and the ACCEPT second, as above. Run each command **once**: running it again adds duplicate rules. To remove duplicates, delete by line number from the bottom up (`iptables -D INPUT <n>`).

If the server uses a custom chain for incoming TCP (for example `TCP`, jumped to from INPUT), put the ACCEPT there instead:

```bash
iptables -A TCP -p tcp -s OBSIDOCK_IP/32 -m multiport --dports 9100,9338 -m comment --comment "exporters: obsidock" -j ACCEPT
```

### Keep the rules after a reboot

```bash
apt install -y iptables-persistent
netfilter-persistent save
```

On Docker hosts, saving is fine: Docker rebuilds its own chains when it starts. Don't run `netfilter-persistent reload` while Docker is running, though. It wipes Docker's live rules, and containers lose networking until `systemctl restart docker`.

### ufw

```bash
ufw allow from OBSIDOCK_IP to any port 9100,9338 proto tcp
```

### Check from the obsidock server

```bash
curl -s --max-time 5 http://SERVER_IP:9100/metrics | grep -c '^node_'
curl -s --max-time 5 http://SERVER_IP:9338/metrics | grep -c '^container_'    # if cAdvisor runs
```

A number means it works. No output means the firewall is still blocking.

---

## Add the server to obsidock

On the obsidock server, from the obsidock folder:

```bash
./obsidock server add web-1.example.com 203.0.113.21              # node-exporter (case A)
./obsidock server add mail.example.com 203.0.113.22 --cadvisor    # + cAdvisor (cases B and C)
./obsidock server list
./obsidock server check mail.example.com      # re-test the connection
./obsidock server remove web-1.example.com
```

`add` first checks that the exporters answer from the obsidock server. If they don't, it prints the firewall rule to add and changes nothing. Then it writes `config/prometheus/targets/servers.yml` and waits until Prometheus reports the server UP.

### By hand

You can also list servers yourself in any file in `config/prometheus/targets/` (for example `production.yml`). These files are git-ignored, so `git pull` never overwrites them.

```yaml
# node-exporter only (case A)
- targets: ["203.0.113.21:9100"]
  labels:
    host: web-1.example.com

# node-exporter + cAdvisor (cases B and C)
- targets: ["203.0.113.22:9100", "203.0.113.22:9338"]
  labels:
    host: mail.example.com
```

Prometheus re-reads the folder every 30 seconds, so no restart is needed. Check `https://<your obsidock>/prometheus/targets`: the server shows under the `exporters` job, and appears in the **Host** menu of the dashboards.

- `host` is the name shown in dashboards and alerts. Use one name per server, the same for both ports.
- A server that stops answering raises the `TargetDown` alert after 2 minutes.

## Migrating from dockprom

If your servers already run node-exporter for dockprom, you don't need to reinstall anything:

1. Allow the obsidock server's IP to port 9100 next to the old monitor's (see Firewall). Both can scrape at the same time.
2. Add the servers to `production.yml`.
3. Optionally upgrade node-exporter with case A: the metric names stay the same, so the old Grafana keeps working.
4. When you retire dockprom, remove its IP from the firewall rules and save.
