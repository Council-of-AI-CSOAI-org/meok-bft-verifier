#!/usr/bin/env bash
# HEARTH DSH recover — refuses KeepAlive kickstart when healthy / hygiene disabled.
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
  echo "DSH already healthy on :$PORT — NOT killing ports / NOT kickstarting launchd."
  exit 0
fi

echo "DSH :$PORT is $code. Run dsh-stop-hygiene-loop.sh, then recover once manually — never on a timer."
exit 0
