#!/usr/bin/env bash
# Start DSH on :3080 when it is DOWN — safe with HYGIENE_DISABLED.
# Does NOT: kill healthy DSH, re-enable KeepAlive, quarantine sim-world, or rewrite settings.
#
# Usage on Mac:
#   bash scripts/dsh-start-only.sh
set -euo pipefail

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
PORT="${DSH_PORT:-3080}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="/tmp/dsh-start-only-$STAMP.out"

export PATH="${HOME}/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global/bin:${PATH}"

code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" 2>/dev/null || echo 000)
if [[ "$code" == "200" ]]; then
  echo "DSH already up on :$PORT — hard-refresh browser Cmd+Shift+R"
  exit 0
fi

echo "DSH down (http=$code) — starting without hygiene/recover…"
mkdir -p "$DSH_HOME"
cd "$DSH_HOME"

if [[ ! -x "$DSH_HOME/node_modules/.bin/dsh" ]]; then
  echo "WARN: no $DSH_HOME/node_modules/.bin/dsh"
  echo "Run once (needs network): cd ~/.dsh && npm install @deepseek-ai/dsh@0.1.1-rc.2"
  if command -v dsh >/dev/null; then
    echo "Using PATH dsh: $(command -v dsh)"
    nohup dsh web --port "$PORT" >"$LOG" 2>&1 &
  else
    exit 1
  fi
else
  nohup "$DSH_HOME/node_modules/.bin/dsh" --port "$PORT" >"$LOG" 2>&1 &
fi

echo "pid $! log $LOG"
for i in $(seq 1 90); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 "http://127.0.0.1:$PORT/" 2>/dev/null || echo 000)
  if [[ "$code" == "200" ]]; then
    echo "OK http://127.0.0.1:$PORT/ → 200 (${i}s)"
    exit 0
  fi
  sleep 1
done

echo "FAIL: still not 200 after 90s"
tail -40 "$LOG" 2>/dev/null || true
echo "Next: bash scripts/dsh-diagnose.sh"
echo "If settings.yaml invalid: rm ~/.dsh/HYGIENE_DISABLED then bash scripts/dsh-recover.sh"
exit 1
