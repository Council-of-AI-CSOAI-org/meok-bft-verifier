#!/usr/bin/env bash
# FIX DSH NOW — refuses to kill a healthy session (anti 15-min hygiene crash).
# Emergency stop:
#   curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-stop-hygiene-loop.sh | bash
set -euo pipefail

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
PORT="${DSH_PORT:-3080}"

if [[ -f "$DSH_HOME/HYGIENE_DISABLED" ]]; then
  echo "REFUSING: $DSH_HOME/HYGIENE_DISABLED is set. Leaving DSH alone."
  exit 0
fi

code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" 2>/dev/null || echo 000)
if [[ "$code" == "200" ]]; then
  echo "DSH already healthy on :$PORT — NOT restarting."
  exit 0
fi

echo "DSH :$PORT is $code. Do NOT schedule this script. Run stop-hygiene first; only recover once manually if still down."
exit 0
