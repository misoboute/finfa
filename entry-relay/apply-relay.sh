#!/usr/bin/env bash
# Install/refresh the FINFA entry relay (HAProxy TCP forward) and open its port
# in ufw BEHIND a timed auto-revert. Test from outside within the window, then
# confirm; otherwise the port is closed and HAProxy stopped automatically.
#
# Usage:
#   sudo UPSTREAM_HOST=<server ip> ./entry-relay/apply-relay.sh [revert_seconds]
# Env (defaults):
#   UPSTREAM_PORT=443  LISTEN_ADDR=0.0.0.0  LISTEN_PORTS="443"  (space-separated, e.g. "8443 443")
#   SEND_PROXY=  (or "send-proxy-v2 check-send-proxy" for a PROXY-protocol upstream)
set -euo pipefail

REVERT_SECONDS="${1:-600}"
: "${UPSTREAM_HOST:?set UPSTREAM_HOST to the Reality server address}"
UPSTREAM_PORT="${UPSTREAM_PORT:-443}"
LISTEN_ADDR="${LISTEN_ADDR:-0.0.0.0}"
LISTEN_PORTS="${LISTEN_PORTS:-${LISTEN_PORT:-443}}"
SEND_PROXY="${SEND_PROXY:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
CFG=/etc/haproxy/haproxy.cfg
STAMP="$(date +%Y%m%d-%H%M%S)"
CONFIRM=/run/finfa-relay-confirmed

[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
command -v ufw >/dev/null || { echo "This script expects ufw." >&2; exit 1; }
command -v haproxy >/dev/null || { apt-get update -qq && apt-get install -y haproxy; }

echo "==> Checking upstream :${UPSTREAM_PORT} is reachable"
timeout 5 bash -c "</dev/tcp/${UPSTREAM_HOST}/${UPSTREAM_PORT}" || { echo "Upstream unreachable; aborting." >&2; exit 1; }

echo "==> Rendering and validating config"
TMP="$(mktemp)"
BINDS=""; for p in $LISTEN_PORTS; do BINDS+="    bind ${LISTEN_ADDR}:${p}\\n"; done
sed -e "s|__BINDS__|${BINDS%\\n}|" \
    -e "s|__UPSTREAM_HOST__|${UPSTREAM_HOST}|" -e "s|__UPSTREAM_PORT__|${UPSTREAM_PORT}|" \
    -e "s|__SEND_PROXY__|${SEND_PROXY}|" "$HERE/haproxy.cfg.template" > "$TMP"
haproxy -c -f "$TMP"

[[ -f $CFG ]] && cp -a "$CFG" "$CFG.bak-$STAMP" && echo "    backed up old config to $CFG.bak-$STAMP"
install -m 0644 "$TMP" "$CFG"; rm -f "$TMP"
systemctl enable --now haproxy
systemctl reload-or-restart haproxy

echo "==> Opening ${LISTEN_PORTS} (tcp) in ufw (auto-revert in ${REVERT_SECONDS}s unless confirmed)"
rm -f "$CONFIRM"
for p in $LISTEN_PORTS; do ufw allow "${p}/tcp" comment 'FINFA entry relay'; done
setsid bash -c "
  sleep ${REVERT_SECONDS}
  if [[ ! -f '$CONFIRM' ]]; then
    for p in ${LISTEN_PORTS}; do ufw delete allow \$p/tcp; done
    systemctl disable --now haproxy
    logger -t finfa-relay 'AUTO-REVERTED: closed ${LISTEN_PORTS} and stopped haproxy (no confirmation)'
  fi
" >/dev/null 2>&1 < /dev/null &

cat <<MSG

================================================================
 Relay UP: ${LISTEN_ADDR}:{${LISTEN_PORTS// /,}} -> upstream:${UPSTREAM_PORT} ${SEND_PROXY}
 Auto-revert in ${REVERT_SECONDS}s. Test a client through this box now, then:
     sudo touch ${CONFIRM}
 Undo by hand any time:
     sudo ufw delete allow <port>/tcp (each) && sudo systemctl disable --now haproxy
================================================================
MSG
