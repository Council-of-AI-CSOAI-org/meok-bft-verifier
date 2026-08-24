#!/usr/bin/env bash
# Restart DSH with a larger Node heap.
#
# Leave healthy sessions alone. Kill + relaunch when:
#   - :3080 is not HTTP 200 within 3s (down / wedged / timed out), OR
#   - DSH_FORCE=1
#
# Mac when the UI says "timed out" / blank / hung (even if curl sometimes works):
#   export DSH_FORCE=1 DSH_NODE_HEAP_MB=8192
#   curl -fsSL "https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-restart-heap.sh?$(date +%s)" | bash
#
# Mac when :3080 is simply down:
#   export DSH_NODE_HEAP_MB=8192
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

# Fast probe: connect+TTFB must finish in 3s or we treat as wedged/timeout.
before=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:$PORT/" 2>/dev/null) || before=000
echo "before: http=$before  NODE_OPTIONS=$NODE_OPTIONS  hygiene_off=$HYGIENE_OFF  force=$FORCE"

need_relaunch=0
if [[ "$FORCE" == "1" ]]; then
  need_relaunch=1
  echo "reason: DSH_FORCE=1"
elif [[ "$before" != "200" ]]; then
  need_relaunch=1
  echo "reason: :$PORT not healthy (http=$before) — includes curl timeout / wedge"
fi

if [[ "$need_relaunch" != "1" ]]; then
  echo "DSH healthy (HTTP 200, <3s) — leaving it alone."
  echo "Cmd+Shift+R → http://127.0.0.1:${PORT}/"
  echo "If the *browser* still says timed out / blank, the Node process is wedged:"
  echo "  export DSH_FORCE=1 DSH_NODE_HEAP_MB=${HEAP_MB}"
  echo "  curl -fsSL \"https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-restart-heap.sh?\$(date +%s)\" | bash"
  exit 0
fi

echo "relaunching"

for p in "$PORT" 4190; do
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  [[ -n "${pids:-}" ]] && kill -9 $pids 2>/dev/null || true
done
pkill -f '@deepseek-ai/dsh' 2>/dev/null || true
pkill -f 'dsh web' 2>/dev/null || true
# also clear stuck node children holding the port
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
if [[ "$HYGIENE_OFF" == "1" ]]; then
  echo "note: HYGIENE_DISABLED still on — good, keep recover loops off"
fi

for i in $(seq 1 90); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 --max-time 3 "http://127.0.0.1:$PORT/" 2>/dev/null) || code=000
  if (( i % 5 == 0 || code == 200 )); then
    echo "t=${i}s http=$code"
  fi
  if [[ "$code" == "200" ]]; then
    echo "OK — Cmd+Shift+R  http://127.0.0.1:${PORT}/"
    echo "Do NOT re-run this script unless it times out again."
    exit 0
  fi
  if ! kill -0 "$PID" 2>/dev/null; then
    echo "FAIL: process $PID exited early"
    tail -80 "$LOG" 2>/dev/null || true
    exit 1
  fi
  sleep 1
done

echo "FAIL — not 200 after 90s. Log:"
tail -80 "$LOG" 2>/dev/null || true
exit 1
