#!/usr/bin/env bash
# Keep a UPnP port mapping on the home router pointed at this box. Run from a
# systemd timer (finfa-upnp-renew.timer). Each run (re)requests a short lease,
# so if this box dies the router port closes by itself within LEASE seconds.
# Discovery needs the router's SSDP replies: allow UDP from the router in ufw.
#
# Env: RELAY_PORT=8443 (external == internal; some routers only allow >=1024 via UPnP)
#      LEASE=3600  DESC=relay
set -euo pipefail
RELAY_PORT="${RELAY_PORT:-8443}"
LEASE="${LEASE:-3600}"
DESC="${DESC:-relay}"

CACHE=/var/lib/finfa/igd-desc-url
# SSDP discovery can miss the router (e.g. a local DLNA server answers first),
# so fall back to the last description URL that worked.
igd_ok() { upnpc -u "$1" -s 2>&1 | grep -q '^Found valid IGD'; }
out="$(upnpc -s 2>&1)" || true
desc_url="$(grep -q '^Found valid IGD' <<<"$out" && sed -n 's/^ *desc: //p' <<<"$out" | head -1 || true)"
if [[ -z $desc_url && -s $CACHE ]] && igd_ok "$(cat "$CACHE")"; then desc_url="$(cat "$CACHE")"; fi
[[ -n $desc_url ]] || { echo "No IGD found (router UPnP off, or SSDP replies blocked; no usable cached URL)" >&2; exit 1; }
mkdir -p "$(dirname "$CACHE")" && echo "$desc_url" > "$CACHE"
lan_ip="$(upnpc -u "$desc_url" -s 2>&1 | sed -n 's/^Local LAN ip address : //p' | head -1)"
[[ -n $lan_ip ]] || { echo "Could not determine LAN IP" >&2; exit 1; }

res="$(upnpc -u "$desc_url" -e "$DESC" -a "$lan_ip" "$RELAY_PORT" "$RELAY_PORT" TCP "$LEASE" 2>&1)"
if grep -q 'is redirected' <<<"$res"; then
    echo "mapped :${RELAY_PORT} -> ${lan_ip}:${RELAY_PORT} for ${LEASE}s"
else
    grep -iE 'failed|error' <<<"$res" >&2 || echo "$res" >&2
    exit 1
fi
