#!/usr/bin/env python3
"""Append yesterday's (UTC) per-user usage to logs/usage-daily.csv.

Columns: date, user, mb (Marzban usage API), conns (Xray access-log lines),
tower_conns (lines that came through the home-tower entry relay: inbound tag
VLESS-Reality-Tower, or source IP == RELAY_IP from .env while the relay still
forwards to the plain Reality inbound). tower_conns/conns approximates each
user's share of the home upload. Run daily from root's cron (reads the access
log via docker compose exec), e.g. /etc/cron.d/finfa-usage:
  15 2 * * * root /usr/bin/python3 -I <repo>/scripts/usage-log.py >> <repo>/logs/usage-log.err 2>&1
Usage: usage-log.py [YYYY-MM-DD]
"""
import csv
import os
import re
import subprocess
import sys
from collections import Counter
from datetime import date, datetime, timedelta

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
os.chdir(ROOT)
import marzban as m  # noqa: E402

day = date.fromisoformat(sys.argv[1]) if len(sys.argv) > 1 else datetime.utcnow().date() - timedelta(days=1)
start, end = datetime(day.year, day.month, day.day), datetime(day.year, day.month, day.day) + timedelta(days=1)
relay_ip = m.envfile(os.path.join(ROOT, ".env")).get("RELAY_IP", "")

conns, tower = Counter(), Counter()
log = subprocess.run(["docker", "compose", "exec", "-T", "marzban", "grep", "^" + day.strftime("%Y/%m/%d"),
                      "/var/lib/marzban/access.log"], capture_output=True, text=True, cwd=ROOT).stdout
for line in log.splitlines():
    mm = re.search(r"email: \d+\.(\S+)", line)
    if not mm:
        continue
    conns[mm[1]] += 1
    if "VLESS-Reality-Tower" in line or (relay_ip and f"from {relay_ip}:" in line):
        tower[mm[1]] += 1

tok = m.token()
q = f"start={start.isoformat()}&end={end.isoformat()}"
os.makedirs(os.path.join(ROOT, "logs"), exist_ok=True)
path = os.path.join(ROOT, "logs", "usage-daily.csv")
new = not os.path.exists(path)
with open(path, "a", newline="") as f:
    w = csv.writer(f)
    if new:
        w.writerow(["date", "user", "mb", "conns", "tower_conns"])
    for u in m.req("GET", "/api/users", token=tok)["users"]:
        name = u["username"]
        used = sum(x.get("used_traffic") or 0 for x in m.req("GET", f"/api/user/{name}/usage?{q}", token=tok).get("usages", []))
        if used or conns[name]:
            w.writerow([day.isoformat(), name, f"{used / 1024**2:.1f}", conns[name], tower[name]])
