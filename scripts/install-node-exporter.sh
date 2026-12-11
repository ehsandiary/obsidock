#!/usr/bin/env bash
# obsidock: install or upgrade node_exporter on a Linux server (no Docker needed),
# and allow only your monitoring server(s) to reach it on port 9100.
#
#   sudo bash install-node-exporter.sh                       # asks for your obsidock server's IP
#   sudo bash install-node-exporter.sh --allow 203.0.113.10 [--allow 198.51.100.20] [--yes]
#   sudo bash install-node-exporter.sh --no-firewall         # a cloud firewall already protects 9100
#
# What it does (it shows the plan and asks before changing anything):
#   1. node_exporter: downloads the release, verifies its checksum, installs it to
#      /usr/local/bin (keeping a .bak of the old one), writes the systemd service
#      with obsidock's filesystem filters, and restarts it.
#   2. Firewall, port 9100 only, nothing else is touched:
#        ufw active          -> ufw allow from <ip> to any port 9100
#        iptables TCP chain  -> ACCEPT from each --allow IP at the top of that chain
#        otherwise           -> ACCEPT from each --allow IP + DROP others, top of INPUT
#      IPv6: drops 9100 (monitors connect over IPv4). Saves with netfilter-persistent
#      when it is installed. Every rule is added only if missing: safe to run again.
#
# Options:
#   --allow IP        monitoring server allowed on 9100 (repeat for several)
#   --version X.Y.Z   node_exporter version (default below)
#   --port N          listen port (default 9100)
#   --no-firewall     only install/upgrade node_exporter. Use this when a cloud firewall
#                     (GCP VPC firewall, AWS security group, Hetzner firewall...) already
#                     limits port 9100 to your monitoring server.
#   --yes             don't ask for confirmation

set -euo pipefail

NE_VERSION="1.13.1"   # Renovate keeps this current
PORT=9100
ALLOW=()
FIREWALL=1
ASSUME_YES=0

die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*"; }
usage() { sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --allow) [ -n "${2:-}" ] || die "--allow needs an IP"; ALLOW+=("$2"); shift 2 ;;
    --version) [ -n "${2:-}" ] || die "--version needs a value"; NE_VERSION=$2; shift 2 ;;
    --port) [ -n "${2:-}" ] || die "--port needs a value"; PORT=$2; shift 2 ;;
    --no-firewall) FIREWALL=0; shift ;;
    -y|--yes) ASSUME_YES=1; shift ;;
    -h|--help) usage ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "run as root (sudo bash $0 ...)"
command -v systemctl >/dev/null || die "systemd is required"
[[ "$PORT" =~ ^[0-9]+$ ]] || die "--port must be a number"
for ip in "${ALLOW[@]}"; do
  [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ ]] || die "--allow takes an IPv4 address, got '$ip'"
done
if [ "$FIREWALL" -eq 1 ] && [ "${#ALLOW[@]}" -eq 0 ]; then
  [ -t 0 ] || die "give at least one --allow IP (your obsidock server), or use --no-firewall"
  echo "Port $PORT will be opened to your obsidock server only."
  echo "(If a cloud firewall already protects this server, press Ctrl+C and rerun with --no-firewall.)"
  while :; do
    read -r -p "Public IPv4 of your obsidock server: " ip
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] && { ALLOW+=("$ip"); break; }
    echo "  that's not an IPv4 address, try again"
  done
  read -r -p "Another monitoring server to allow (e.g. an old one), or Enter to skip: " ip
  if [ -n "$ip" ]; then
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "not an IPv4 address: $ip"
    ALLOW+=("$ip")
  fi
fi

case "$(uname -m)" in
  x86_64) ARCH=amd64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  armv7l) ARCH=armv7 ;;
  *) die "unsupported CPU: $(uname -m)" ;;
esac

# --- current state ---------------------------------------------------------------
current="none"
[ -x /usr/local/bin/node_exporter ] && current=$(/usr/local/bin/node_exporter --version 2>&1 | awk 'NR==1{print $3}')

fw_mode="none"
deny_default=0
if [ "$FIREWALL" -eq 1 ] && command -v iptables >/dev/null; then
  case "$(iptables -S INPUT 2>/dev/null | awk '$1 == "-P" {print $3}')" in DROP|REJECT) deny_default=1 ;; esac
  # A chain that ends with a bare "-A INPUT -j DROP" (or REJECT) is default-deny too.
  if iptables -S INPUT 2>/dev/null | tail -1 | grep -qE '^-A INPUT -j (DROP|REJECT)'; then deny_default=1; fi
fi
if [ "$FIREWALL" -eq 1 ]; then
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    fw_mode="ufw"
  elif command -v iptables >/dev/null && iptables -nL TCP >/dev/null 2>&1; then
    fw_mode="tcp-chain"
  elif command -v iptables >/dev/null; then
    fw_mode="input"
  else
    die "no ufw or iptables found; rerun with --no-firewall and protect port $PORT yourself"
  fi
fi

echo
echo "Plan for $(hostname):"
echo "  node_exporter: $current -> $NE_VERSION ($ARCH), listening on :$PORT"
case "$fw_mode" in
  ufw)       echo "  firewall (ufw): allow ${ALLOW[*]} to port $PORT/tcp" ;;
  tcp-chain) echo "  firewall (iptables, chain TCP): ACCEPT ${ALLOW[*]} on $PORT/tcp" ;;
  input)
    if [ "$deny_default" -eq 1 ]; then
      echo "  firewall (iptables, INPUT, default-deny): ACCEPT ${ALLOW[*]} on $PORT/tcp (everyone else is already dropped)"
    else
      echo "  firewall (iptables, INPUT): ACCEPT ${ALLOW[*]} on $PORT/tcp, DROP everyone else on $PORT/tcp"
    fi ;;
  none)      echo "  firewall: not touched (--no-firewall)" ;;
esac
if [ "$fw_mode" = tcp-chain ] || [ "$fw_mode" = input ]; then
  existing=$(iptables -S "$([ "$fw_mode" = tcp-chain ] && echo TCP || echo INPUT)" 2>/dev/null \
    | grep -E -- "--dport $PORT( |$).*-j ACCEPT" | grep -oE -- "-s [0-9./]+" | cut -d' ' -f2 | tr '\n' ' ')
  [ -n "$existing" ] && echo "  already allowed on $PORT (kept as is): $existing"
  echo "  IPv6: DROP $PORT/tcp"
fi
if [ "$fw_mode" = tcp-chain ] && iptables -S INPUT | head -1 | grep -q -- "-P INPUT ACCEPT"; then
  echo "  note: INPUT policy is ACCEPT. Make sure the TCP chain or INPUT ends with a DROP/REJECT,"
  echo "        otherwise port $PORT stays open to everyone."
fi
echo
if [ "$ASSUME_YES" -ne 1 ]; then
  [ -t 0 ] || die "not interactive: add --yes to proceed"
  read -r -p "Proceed? [y/N] " ok
  [[ "$ok" =~ ^[Yy] ]] || { echo "Nothing changed."; exit 0; }
fi

# --- 1. node_exporter ---------------------------------------------------------------
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
name="node_exporter-$NE_VERSION.linux-$ARCH"
base="https://github.com/prometheus/node_exporter/releases/download/v$NE_VERSION"
info "Downloading $name"
if command -v curl >/dev/null; then
  curl -fsSL -o "$tmp/$name.tar.gz" "$base/$name.tar.gz"
  curl -fsSL -o "$tmp/sha256sums.txt" "$base/sha256sums.txt"
else
  wget -q -O "$tmp/$name.tar.gz" "$base/$name.tar.gz"
  wget -q -O "$tmp/sha256sums.txt" "$base/sha256sums.txt"
fi
( cd "$tmp" && grep " $name.tar.gz\$" sha256sums.txt | sha256sum -c - >/dev/null ) || die "checksum mismatch, aborting"
tar xzf "$tmp/$name.tar.gz" -C "$tmp"

id node_exporter >/dev/null 2>&1 || useradd --system --no-create-home --shell /bin/false node_exporter
systemctl stop node_exporter 2>/dev/null || true
[ -f /usr/local/bin/node_exporter ] && cp -a /usr/local/bin/node_exporter /usr/local/bin/node_exporter.bak
install -o node_exporter -g node_exporter -m 0755 "$tmp/$name/node_exporter" /usr/local/bin/node_exporter

cat > /etc/systemd/system/node_exporter.service <<EOF
# Managed by obsidock scripts/install-node-exporter.sh
[Unit]
Description=Node Exporter
Wants=network-online.target
After=network-online.target

[Service]
User=node_exporter
Group=node_exporter
Type=simple
ExecStart=/usr/local/bin/node_exporter \\
  --web.listen-address=:$PORT \\
  --collector.filesystem.fs-types-exclude=^(autofs|binfmt_misc|bpf|cgroup2?|configfs|debugfs|devpts|devtmpfs|fuse\\..*|fusectl|hugetlbfs|iso9660|mqueue|nsfs|overlay|proc|procfs|pstore|ramfs|rpc_pipefs|securityfs|selinuxfs|squashfs|sysfs|tmpfs|tracefs)\$\$ \\
  --collector.filesystem.mount-points-exclude=^/(dev|proc|run|sys|snap|var/lib/docker|var/lib/containerd|var/lib/kubelet)(\$\$|/)
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now node_exporter >/dev/null 2>&1
systemctl restart node_exporter
sleep 1
systemctl is-active --quiet node_exporter || die "node_exporter failed to start: journalctl -u node_exporter -n 30"
info "node_exporter $(/usr/local/bin/node_exporter --version 2>&1 | awk 'NR==1{print $3}') is running on :$PORT"

# --- 2. firewall -------------------------------------------------------------------
add4() { local chain=$1; shift; iptables -C "$chain" "$@" 2>/dev/null || iptables -I "$chain" 1 "$@"; }
# true if the chain already ACCEPTs this source on this port (whatever its comment)
has_accept() { # chain ip
  local src=$2; [[ "$src" == */* ]] || src="$src/32"
  iptables -S "$1" | grep -qE -- "-s ${src//./\\.} .*--dport $PORT( |$).*-j ACCEPT"
}
add6() { ip6tables -C INPUT "$@" 2>/dev/null || ip6tables -I INPUT 1 "$@"; }

case "$fw_mode" in
  ufw)
    for ip in "${ALLOW[@]}"; do ufw allow from "$ip" to any port "$PORT" proto tcp comment "node_exporter: monitoring" >/dev/null; done
    info "ufw: allowed ${ALLOW[*]} on $PORT/tcp"
    ;;
  tcp-chain|input)
    chain=INPUT; [ "$fw_mode" = tcp-chain ] && chain=TCP
    if [ "$fw_mode" = input ] && [ "$deny_default" -eq 0 ]; then
      # Not needed on default-deny servers. Otherwise put the DROP just below the last rule
      # that already ACCEPTs this port, so existing allows (e.g. an old monitor) keep working.
      drop_rule=(-p tcp --dport "$PORT" -m comment --comment "node_exporter: block others" -j DROP)
      if ! iptables -C INPUT "${drop_rule[@]}" 2>/dev/null; then
        last_accept=$(iptables -S INPUT | grep -v '^-P' | grep -nE -- "--dport $PORT( |$).*-j ACCEPT" | tail -1 | cut -d: -f1)
        iptables -I INPUT "$(( ${last_accept:-0} + 1 ))" "${drop_rule[@]}"
      fi
    fi
    for ip in "${ALLOW[@]}"; do
      if has_accept "$chain" "$ip"; then
        info "$ip already allowed on $PORT in $chain, leaving it as is"
      else
        add4 "$chain" -p tcp -s "$ip" --dport "$PORT" -m comment --comment "node_exporter: monitoring" -j ACCEPT
      fi
    done
    if command -v ip6tables >/dev/null && ! ip6tables -S INPUT 2>/dev/null | grep -qE -- '^-P INPUT (DROP|REJECT)'; then
      add6 -p tcp --dport "$PORT" -m comment --comment "node_exporter: IPv4 monitors only" -j DROP
    fi
    info "iptables ($chain):"
    iptables -L "$chain" -n --line-numbers | grep -E "^(num|[0-9]+ .*dpt:$PORT)" || true
    if command -v netfilter-persistent >/dev/null; then
      netfilter-persistent save >/dev/null 2>&1 && info "rules saved (netfilter-persistent)"
    else
      echo "warning: rules are live but NOT saved for reboot. To keep them:"
      echo "  apt install -y iptables-persistent && netfilter-persistent save"
    fi
    ;;
esac

echo
info "Done. On your obsidock server run:"
echo "    ./obsidock server add $(hostname -f 2>/dev/null || hostname) <this server's IP>"
