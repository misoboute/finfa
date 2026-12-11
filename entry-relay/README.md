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
  Only for a high port forwarded by UPnP; not needed when the router's DMZ
  points at the relay (the current setup), so it is installed but disabled.

## Deploy (with the owner watching)
```
# Some ISP routers refuse ports <1024 (web UI and UPnP); then use e.g. 8443.
# Let the router's SSDP replies in, or UPnP discovery fails:
sudo ufw allow in on <lan-if> from <router-ip> proto udp comment 'Router UPnP/SSDP replies'

sudo UPSTREAM_HOST=<server ip> UPSTREAM_PORT=8443 SEND_PROXY="send-proxy-v2 check-send-proxy" \
     LISTEN_PORTS=443 ./entry-relay/apply-relay.sh 600   # Phase 2 server side must be live first
sudo install -m 0755 entry-relay/upnp-renew.sh /usr/local/sbin/finfa-upnp-renew
sudo install -m 0644 entry-relay/finfa-upnp-renew.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now finfa-upnp-renew.timer
sudo systemctl start finfa-upnp-renew.service
# test a client through <home-ip>:8443, then: sudo touch /run/finfa-relay-confirmed
```
Never commit the server IP or the home IP.

## Getting 443 when the router refuses low ports
Some Iranian networks drop traffic to foreign IPs on non-standard ports: an
8443 config never even reached the relay (zero SYNs from Iran in a supervised
capture), while the same users connected fine on 443 (Hamrah-e Aval, Irancell).
Use 443. If the router won't forward ports
below 1024, use its DMZ pointed at the relay box. Before switching DMZ on:
- ufw must be default-deny incoming; everything unforwarded lands on the box.
- Restrict SSH to LAN/VPN (`ufw allow from <lan>/24 to any port 22 proto tcp`,
  then `ufw delete allow OpenSSH`), and make it keys only: a drop-in
  `/etc/ssh/sshd_config.d/00-hardening.conf` with `PasswordAuthentication no`,
  `KbdInteractiveAuthentication no` (00- sorts before 50-cloud-init.conf, whose
  `PasswordAuthentication yes` would otherwise win). Test a key login from a new
  session before confirming.
- Apply each change behind a timed auto-revert; the revert cannot switch the
  router's DMZ off, so do that by hand if abandoning.
- Inbound IPv6 is no help: home routers usually filter it, and most Iranian
  connections have no IPv6 anyway.

## Client links
Identical to the user's normal Reality link with address = home IP (or a DDNS
name) and port = 443. Generated on the server, not here:
`python3 scripts/marzban.py relay-link NAME --save`.

## Caveats
- Without PROXY protocol the server sees every relay user as the home IP and
  the concurrency watcher (per-/24) goes blind for them. Phase 2 (in use) fixes
  that: the server runs a second Reality inbound on 8443 with
  `acceptProxyProtocol`, identical otherwise, firewalled to the relay's IP on
  the Docker forward path (server side: `scripts/enable-relay-inbound.sh`); the relay then uses
  `UPSTREAM_PORT=8443 SEND_PROXY="send-proxy-v2 check-send-proxy"`.
  The PROXY port rejects anything without the header, so switch the port and
  add send-proxy-v2 in the same reload, and never send PROXY to plain :443.
- Dynamic home IP: links break when the ISP changes it, until DDNS/subscription
  updates are in place.

## Undo
```
sudo systemctl disable --now finfa-upnp-renew.timer haproxy
sudo ufw delete allow 8443/tcp; sudo ufw delete allow 443/tcp
sudo ufw delete allow in on <lan-if> from <router-ip> proto udp
sudo rm /etc/systemd/system/finfa-upnp-renew.{service,timer} /usr/local/sbin/finfa-upnp-renew
sudo systemctl daemon-reload
upnpc -d 8443 TCP   # or wait for the lease to lapse
```
