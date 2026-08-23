#!/usr/bin/env bash
# Quick HEARTH DSH health report — read-only, does not kill or restart.
set -euo pipefail

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
PORT="${DSH_PORT:-3080}"
FLAG="$DSH_HOME/HYGIENE_DISABLED"

echo "== DSH diagnose $(date -u +%Y-%m-%dT%H:%MZ) =="
echo "DSH_HOME=$DSH_HOME  PORT=$PORT"

if [[ -f "$FLAG" ]]; then
  echo "FLAG: HYGIENE_DISABLED present (recover scripts will REFUSE — use dsh-start-only.sh if down)"
else
  echo "FLAG: no HYGIENE_DISABLED (recover scripts may run)"
fi

code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" 2>/dev/null || echo 000)
echo ":$PORT HTTP → $code"

if command -v lsof >/dev/null; then
  echo "--- listeners ---"
  lsof -nP -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null || echo "none on :$PORT"
  lsof -nP -iTCP:4190 -sTCP:LISTEN 2>/dev/null || echo "none on :4190"
fi

if [[ -f "$DSH_HOME/node_modules/@deepseek-ai/dsh/package.json" ]]; then
  ver=$(node -p "require('$DSH_HOME/node_modules/@deepseek-ai/dsh/package.json').version")
  echo "dsh version: $ver (want 0.1.1-rc.2 — NOT 0.1.0-rc.7)"
else
  echo "dsh package: MISSING in $DSH_HOME"
fi

if [[ -f "$DSH_HOME/settings.yaml" ]]; then
  if python3 -c 'import yaml,sys; yaml.safe_load(open(sys.argv[1]))' "$DSH_HOME/settings.yaml" 2>/dev/null; then
    echo "settings.yaml: YAML ok"
  else
    echo "settings.yaml: INVALID — run dsh-recover after rm HYGIENE_DISABLED or fix manually"
  fi
else
  echo "settings.yaml: missing"
fi

echo "--- recent LaunchAgents (dsh/hygiene) ---"
ls -1 "$HOME/Library/LaunchAgents" 2>/dev/null | rg -i 'dsh|hygiene|hearth|meok' || echo "none matched"

if crontab -l 2>/dev/null | rg -qi 'dsh|hygiene|sim-world'; then
  echo "WARN: crontab still has dsh/hygiene lines"
  crontab -l 2>/dev/null | rg 'dsh|hygiene|sim-world' || true
fi

echo "--- tail dsh logs (if any) ---"
tail -5 /tmp/dsh-web-*.out 2>/dev/null | tail -20 || echo "no /tmp/dsh-web-*.out"
tail -5 /tmp/dsh-hearth-*.out 2>/dev/null | tail -20 || echo "no /tmp/dsh-hearth-*.out"
