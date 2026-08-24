#!/usr/bin/env bash
# Restart DSH with a larger Node heap — but NEVER interrupt a healthy session
# when hygiene is already stopped.
#
# Default behaviour:
#   - If :3080 returns 200 AND ~/.dsh/HYGIENE_DISABLED exists → leave it alone
#   - If :3080 is not 200 → kill + relaunch with NODE_OPTIONS heap
#   - If DSH_FORCE=1 → always kill + relaunch (explicit)
#
# Mac (only when down or you really want a heap relaunch):
#   export DSH_NODE_HEAP_MB=8192
#   export DSH_FORCE=1   # optional
#   curl -fsSL "https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-restart-heap.sh?$(date +%s)" | bash
set -euo pipefail

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
PORT="${DSH_PORT:-3080}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="/tmp/dsh-heap-$STAMP.out"
HEAP_MB="${DSH_NODE_HEAP_MB:-8192}"
FORCE="${DSH_FORCE:-0}"
KIMI_BIN="${HOME}/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global/bin/dsh"

export DSH_HOME
export PATH="${HOME}/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global/bin:${PATH}"
export NODE_OPTIONS="--max-old-space-size=${HEAP_MB}"

HYGIENE_OFF=0
[[ -f "$DSH_HOME/HYGIENE_DISABLED" ]] && HYGIENE_OFF=1

before=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" 2>/dev/null) || before=000
echo "before: http=$before  NODE_OPTIONS=$NODE_OPTIONS  hygiene_off=$HYGIENE_OFF  force=$FORCE"

# Healthy + hygiene stopped = do not touch. This is the flow-safe path.
if [[ "$before" == "200" && "$HYGIENE_OFF" == "1" && "$FORCE" != "1" ]]; then
  echo "DSH healthy + HYGIENE_DISABLED — leaving it alone."
  echo "Cmd+Shift+R → http://127.0.0.1:${PORT}/"
  echo "Only if you truly need a heap relaunch:"
  echo "  export DSH_FORCE=1 DSH_NODE_HEAP_MB=${HEAP_MB}"
  echo "  curl -fsSL \"https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-restart-heap.sh?\$(date +%s)\" | bash"
  exit 0
fi

# Healthy without hygiene flag: still leave alone unless FORCE (avoid kill loops)
if [[ "$before" == "200" && "$FORCE" != "1" ]]; then
  echo "DSH already HTTP 200 — leaving it alone (set DSH_FORCE=1 to relaunch)."
  echo "Cmd+Shift+R → http://127.0.0.1:${PORT}/"
  exit 0
fi

echo "relaunching (down or DSH_FORCE=1)"

for p in "$PORT" 4190; do
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  [[ -n "${pids:-}" ]] && kill -9 $pids 2>/dev/null || true
done
pkill -f '@deepseek-ai/dsh' 2>/dev/null || true
pkill -f 'dsh web' 2>/dev/null || true
sleep 2

still=$(lsof -tiTCP:"$PORT" -sTCP:LISTEN 2>/dev/null || true)
if [[ -n "${still:-}" ]]; then
  echo "WARN: :$PORT still held by $still — kill -9 again"
  kill -9 $still 2>/dev/null || true
  sleep 1
fi

if [[ -x "$KIMI_BIN" ]]; then
  echo "bin: $KIMI_BIN"
  nohup "$KIMI_BIN" web --no-open >"$LOG" 2>&1 &
elif [[ -x "$DSH_HOME/node_modules/.bin/dsh" ]]; then
  echo "bin: $DSH_HOME/node_modules/.bin/dsh"
  nohup "$DSH_HOME/node_modules/.bin/dsh" web --no-open >"$LOG" 2>&1 &
elif command -v dsh >/dev/null; then
  echo "bin: $(command -v dsh)"
  nohup dsh web --no-open >"$LOG" 2>&1 &
else
  echo "FAIL: no dsh binary"
  exit 1
fi

PID=$!
echo "started pid $PID log $LOG"

for i in $(seq 1 90); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 "http://127.0.0.1:$PORT/" 2>/dev/null) || code=000
  if (( i % 5 == 0 || code == 200 )); then
    echo "t=${i}s http=$code"
  fi
  if [[ "$code" == "200" ]]; then
    echo "OK — Cmd+Shift+R  http://127.0.0.1:${PORT}/"
    exit 0
  fi
  if ! kill -0 "$PID" 2>/dev/null; then
    echo "FAIL: process $PID exited early"
    tail -60 "$LOG" 2>/dev/null || true
    exit 1
  fi
  sleep 1
done

echo "FAIL — not 200 after 90s. Log:"
tail -60 "$LOG" 2>/dev/null || true
exit 1
