# Entry relay (non-Cloudflare entry point)

A dumb TCP forwarder on a residential box: clients connect to
`<home-ip>:<RELAY_PORT>`, HAProxy pipes the bytes to the server's
VLESS-Reality inbound on :443. No Xray, keys or user data on the relay: the
Reality handshake and auth still terminate on the server, and browsing still
exits from the server, so the home IP never appears on websites.

Why: hosting ranges are graylisted/throttled from inside Iran and Cloudflare is
choked; a residential IP is not on those lists.

## Files
- `haproxy.cfg.template`: TCP-mode frontend/backend, per-connection logging off
  (client IPs must not accumulate on the relay box).
- `apply-relay.sh`: installs HAProxy, renders the config, opens the port in ufw
  behind a timed auto-revert.
- `upnp-renew.sh` + `finfa-upnp-renew.{service,timer}`: keeps a short-lease UPnP
  mapping on the home router; if the relay dies the router port closes itself.

## Deploy (with the owner watching)
```
# Some ISP routers refuse ports <1024 (web UI and UPnP); then use e.g. 8443.
# Let the router's SSDP replies in, or UPnP discovery fails:
sudo ufw allow in on <lan-if> from <router-ip> proto udp comment 'Router UPnP/SSDP replies'

sudo UPSTREAM_HOST=<server ip> LISTEN_PORT=8443 ./entry-relay/apply-relay.sh 600
sudo install -m 0755 entry-relay/upnp-renew.sh /usr/local/sbin/finfa-upnp-renew
sudo install -m 0644 entry-relay/finfa-upnp-renew.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now finfa-upnp-renew.timer
sudo systemctl start finfa-upnp-renew.service
# test a client through <home-ip>:8443, then: sudo touch /run/finfa-relay-confirmed
```
Never commit the server IP or the home IP.

## Client links
Identical to the user's normal Reality link with address = home IP (or a DDNS
name) and port = 8443. Generated on the server, not here.

## Caveats
- The server sees every relay user as the home IP; the concurrency watcher
  (per-/24) goes blind to sharing for relay users. Phase 2 fixes that: a second
  Reality inbound with `acceptProxyProtocol`, firewalled to the relay IP, and
  `SEND_PROXY=send-proxy-v2` here (only for that backend, never for :443).
- Dynamic home IP: links break when the ISP changes it, until DDNS/subscription
  updates are in place.

## Undo
```
sudo systemctl disable --now finfa-upnp-renew.timer haproxy
sudo ufw delete allow 8443/tcp
sudo ufw delete allow in on <lan-if> from <router-ip> proto udp
sudo rm /etc/systemd/system/finfa-upnp-renew.{service,timer} /usr/local/sbin/finfa-upnp-renew
sudo systemctl daemon-reload
upnpc -d 8443 TCP   # or wait for the lease to lapse
```
