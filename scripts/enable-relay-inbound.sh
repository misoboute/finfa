#!/usr/bin/env bash
# Server side of an entry relay (entry-relay/): publish the PROXY-protocol
# Reality inbound (VLESS-Reality-Tower, :8443) and firewall it to the relay's IP,
# so relayed clients keep their real IPs in the logs and the concurrency
# watcher. Run this BEFORE pointing the relay at :8443 with send-proxy-v2.
# Re-run it whenever the relay's public IP changes. --off unpublishes :8443.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
source scripts/lib.sh
DC="docker compose"; docker info >/dev/null 2>&1 || DC="sudo docker compose"
OVERLAY="COMPOSE_FILE=docker-compose.yml:docker-compose.relay.yml"

[[ -f .env ]] || { err "run ./setup.sh first (.env missing)"; exit 1; }
grep -q '"VLESS-Reality-Tower"' xray/xray_config.json || { err "xray/xray_config.json has no VLESS-Reality-Tower inbound (update the repo)"; exit 1; }

# Set or remove KEY in .env without touching anything else.
setenv() {
  KEY="$1" VAL="${2-}" python3 - <<'PY'
import os
key, val = os.environ["KEY"], os.environ.get("VAL")
lines = [l for l in open(".env").read().splitlines() if not l.startswith(key + "=")]
if val:
    lines.append(f"{key}={val}")
open(".env", "w").write("\n".join(lines) + "\n")
PY
}

apply_fw() {
  local ssh_port
  ssh_port="$(ask 'Your SSH port (kept open by the firewall)' "$(ss -ltnp 2>/dev/null | awk '/sshd/{sub(/.*:/,"",$4); print $4; exit}')")"
  sudo SSH_PORT="$ssh_port" ./firewall/apply-firewall.sh 300
  warn "Open a FRESH SSH session now and check you can log in."
  if confirm "Did a fresh SSH session log in successfully?" n; then
    sudo touch /run/finfa-fw-confirmed
    sudo ./firewall/persist-firewall.sh
  else
    warn "Not confirmed: the firewall auto-reverts shortly. Fix it, then re-run this script."
    exit 1
  fi
}

if [[ "${1:-}" == "--off" ]]; then
  step "Disable the relay inbound"
  setenv RELAY_IP; setenv RELAY_HOST; setenv COMPOSE_FILE
  apply_fw                      # re-render: :8443 dropped for everyone
  $DC up -d marzban             # without the overlay: :8443 unpublished
  say "Done. Point the relay back at :443 without send-proxy-v2."
  exit 0
fi

step "Enable the entry-relay inbound (PROXY protocol on :8443)"
RELAY_IP="$(ask "Relay's public IPv4 (the address it connects FROM)" "$(sed -n 's/^RELAY_IP=//p' .env | tail -1)")"
[[ "$RELAY_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { err "not an IPv4 address: $RELAY_IP"; exit 1; }
RELAY_HOST="$(ask 'Address clients dial (relay IP, or a DDNS name for it)' "$(sed -n 's/^RELAY_HOST=//p' .env | tail -1)")"
setenv RELAY_IP "$RELAY_IP"
setenv RELAY_HOST "${RELAY_HOST:-$RELAY_IP}"
setenv COMPOSE_FILE "${OVERLAY#COMPOSE_FILE=}"

# Firewall first, so :8443 is never published unguarded.
step "Firewall: allow :8443 only from $RELAY_IP"
apply_fw

step "Publish :8443 (recreates Marzban: connected users blip for ~20 s)"
gate "Recreate the Marzban container now?" || { note "Do it later with: $DC up -d marzban"; exit 0; }
$DC up -d marzban

cat <<EOF

$(say "Server side ready.")
On the relay, switch the backend to this server's :8443 WITH the PROXY header,
both in one reload (the :8443 inbound rejects connections without it):
  sudo UPSTREAM_HOST=<this server's IP> UPSTREAM_PORT=8443 \\
       SEND_PROXY="send-proxy-v2 check-send-proxy" LISTEN_PORTS=443 \\
       ./entry-relay/apply-relay.sh 600
Then check the access log shows real client IPs on [VLESS-Reality-Tower]:
  $DC exec marzban tail -f /var/lib/marzban/access.log
Client links via the relay:  python3 scripts/marzban.py relay-link NAME --save
EOF
