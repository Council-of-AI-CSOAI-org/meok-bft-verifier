#!/usr/bin/env bash
# Restart DSH with larger Node heap (fixes ~3min OOM crash).
# Mac:
#   curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-restart-heap.sh | bash
set -euo pipefail

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
PORT="${DSH_PORT:-3080}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="/tmp/dsh-heap-$STAMP.out"
HEAP_MB="${DSH_NODE_HEAP_MB:-8192}"
KIMI_BIN="${HOME}/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global/bin/dsh"

export DSH_HOME
export PATH="${HOME}/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global/bin:${PATH}"
export NODE_OPTIONS="--max-old-space-size=${HEAP_MB}"

code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" 2>/dev/null) || code=000
if [[ "$code" == "200" ]]; then
  echo "DSH already up — Cmd+Shift+R http://127.0.0.1:$PORT/"
  exit 0
fi

echo "NODE_OPTIONS=$NODE_OPTIONS"
for p in "$PORT" 4190; do
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  [[ -n "${pids:-}" ]] && kill -9 $pids 2>/dev/null || true
done
pkill -f '@deepseek-ai/dsh' 2>/dev/null || true
sleep 1

if [[ -x "$KIMI_BIN" ]]; then
  nohup "$KIMI_BIN" web --no-open >"$LOG" 2>&1 &
elif [[ -x "$DSH_HOME/node_modules/.bin/dsh" ]]; then
  nohup "$DSH_HOME/node_modules/.bin/dsh" web --no-open >"$LOG" 2>&1 &
elif command -v dsh >/dev/null; then
  nohup dsh web --no-open >"$LOG" 2>&1 &
else
  echo "FAIL: no dsh binary"
  exit 1
fi

echo "started pid $! log $LOG"
for i in $(seq 1 60); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 "http://127.0.0.1:$PORT/" 2>/dev/null) || code=000
  echo "t=${i}s http=$code"
  [[ "$code" == "200" ]] && { echo "OK"; exit 0; }
  sleep 1
done
echo "FAIL — tail $LOG"
tail -40 "$LOG" 2>/dev/null || true
exit 1
