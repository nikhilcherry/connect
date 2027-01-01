#!/usr/bin/env bash
# The internet half of car to car: keeps the relay running on this laptop, reachable
# through the Cloudflare tunnel, and says out loud when it isn't. Leave it open
# during a drive or a demo; Ctrl-C stops the relay.
#   scripts/v2v-up.sh
# The laptop has to stay awake and online. Phones near each other carry on over
# Bluetooth without any of this.
set -uo pipefail
cd "$(dirname "$0")/.."
PORT=54321
URL="${V2V_HEALTH_URL:-https://connect-api.premortem.tech/health}"
ok() { curl -fs -m 6 "$1" 2>/dev/null | grep -q '"ok": *true'; }
if ss -ltnH "sport = :$PORT" | grep -q . && ! ok "http://127.0.0.1:$PORT/health"; then
  echo "port $PORT is taken by something else (the local Supabase stack? stop it with: supabase stop)"; exit 1
fi
online() { curl -s -m 4 -o /dev/null https://1.1.1.1/; }
PID=
downs=0
trap '[ -n "$PID" ] && kill "$PID" 2>/dev/null; echo; echo "relay stopped"; exit 0' INT TERM
was=
while :; do
  if ! ok "http://127.0.0.1:$PORT/health"; then
    [ -n "$PID" ] && kill "$PID" 2>/dev/null
    systemd-inhibit --what=sleep:idle:handle-lid-switch --who=Connect --why="car to car relay" python3 relay/relay.py "$PORT" &
    PID=$!; sleep 2
  fi
  # Battery Mode stops the tunnel each time the charger is unplugged. Bring back only that.
  if ! systemctl is-active -q cloudflared; then
    echo "$(date +%T) the tunnel was off (Battery Mode does that); starting it"
    sudo -n /usr/bin/systemctl restart cloudflared 2>/dev/null || echo "         couldn't: run  sudo systemctl restart cloudflared"
    sleep 4
  fi
  if ok "$URL"; then now=up downs=0; else now=down downs=$((downs + 1)); fi
  if [ "$now" != "$was" ]; then
    if [ "$now" = up ]; then echo "$(date +%T) READY: phones can reach this laptop over the internet"
    else
      echo "$(date +%T) NOT REACHABLE from the internet, repairing. Phones close together still work over Bluetooth."
      online || echo "         this laptop has no internet"
    fi
    was=$now
  elif [ "$now" = down ] && [ $((downs % 4)) = 0 ] && online; then
    # Online again on another network, but the tunnel hasn't noticed.
    sudo -n /usr/bin/systemctl restart cloudflared 2>/dev/null; sleep 4
  fi
  sleep 3
done
