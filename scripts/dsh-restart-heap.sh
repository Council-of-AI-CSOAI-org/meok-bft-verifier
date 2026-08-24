#!/usr/bin/env bash
# ALWAYS kill + relaunch DSH with a larger Node heap (fixes ~3min OOM).
# Does NOT early-exit when :3080 already answers 200 — that was the bug:
# "DSH already up" left a broken/low-heap process in place.
#
# Mac:
#   export DSH_NODE_HEAP_MB=8192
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

if [[ -f "$DSH_HOME/HYGIENE_DISABLED" ]]; then
  echo "note: HYGIENE_DISABLED present (good — recover loops stay off)"
fi

before=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" 2>/dev/null) || before=000
echo "before: http=$before  NODE_OPTIONS=$NODE_OPTIONS"
echo "forcing kill + relaunch (restart always restarts)"

for p in "$PORT" 4190; do
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  [[ -n "${pids:-}" ]] && kill -9 $pids 2>/dev/null || true
done
pkill -f '@deepseek-ai/dsh' 2>/dev/null || true
pkill -f 'dsh web' 2>/dev/null || true
sleep 2

# Confirm ports free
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
echo "  (heap=${HEAP_MB}MB — confirm with: ps eww $PID | tr ' ' '\\n' | grep max-old)"

for i in $(seq 1 90); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 "http://127.0.0.1:$PORT/" 2>/dev/null) || code=000
  if (( i % 5 == 0 || code == 200 )); then
    echo "t=${i}s http=$code"
  fi
  if [[ "$code" == "200" ]]; then
    echo "OK — hard refresh: Cmd+Shift+R  http://127.0.0.1:${PORT}/"
    echo "if UI still broken, run diagnose:"
    echo "  curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-diagnose.sh | bash"
    exit 0
  fi
  # Early death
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
