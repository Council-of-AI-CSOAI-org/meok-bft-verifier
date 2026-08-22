#!/usr/bin/env bash
# SAFE HEARTH recover — history-safe, and WILL NOT touch a healthy DSH.
# If Kimi/hygiene keeps curling this every ~15 min, a working :3080 stays up.
#
# Emergency stop (writes ~/.dsh/HYGIENE_DISABLED):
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
  echo "DSH already healthy on :$PORT (HTTP 200) — NOT killing ports, NOT quarantining, NOT restarting."
  echo "If hygiene still loops, run: curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-stop-hygiene-loop.sh | bash"
  exit 0
fi

echo "DSH :$PORT is $code — full recover is gated. Run the stop script first, then only if still down:"
echo "  rm -f \"$DSH_HOME/HYGIENE_DISABLED\""
echo "  # then ask for a one-shot recover — do not schedule this URL on a timer"
exit 0
