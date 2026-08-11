#!/usr/bin/env bash
# Starts the Xonotic dedicated server and integrates it with Agones via the
# SDK sidecar's local HTTP API:
#   POST /health  - heartbeat; without it Agones marks the server Unhealthy
#   POST /ready   - tells Agones this server can be allocated to players
set -euo pipefail

SDK="http://localhost:${AGONES_SDK_HTTP_PORT:-9358}"
LOG=/tmp/xonotic.log

sdk_post() {
  curl -fs -X POST -H "Content-Type: application/json" -d '{}' "${SDK}${1}" > /dev/null
}

/xonotic/xonotic-linux64-dedicated \
  -basedir /xonotic \
  +port 26000 \
  +serverconfig server.cfg \
  > "$LOG" 2>&1 &
GAME_PID=$!

# Stream the game log to stdout so `kubectl logs` shows it.
tail -f "$LOG" &

# Heartbeat loop. Agones' default health check expects a ping at least every
# periodSeconds; every 2s is comfortably inside that.
(
  while true; do
    sdk_post /health || true
    sleep 2
  done
) &

# Mark Ready only once the engine reports its UDP socket is open.
for _ in $(seq 1 60); do
  if grep -q "Server listening" "$LOG"; then
    sdk_post /ready
    echo "[agones] GameServer marked Ready"
    break
  fi
  sleep 1
done

wait "$GAME_PID"
