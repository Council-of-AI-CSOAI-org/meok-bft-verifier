#!/usr/bin/env bash
# READ-ONLY RunPod inventory — paste output back. Does not stop/start pods.
# curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/runpod-inventory.sh | bash
set -euo pipefail
echo "== RunPod inventory (read-only) =="
if [[ -f "$HOME/.runpod/api_key" ]]; then
  export RUNPOD_API_KEY="$(cat "$HOME/.runpod/api_key")"
  echo "api_key: present ($(wc -c <"$HOME/.runpod/api_key") bytes)"
else
  echo "api_key: MISSING at ~/.runpod/api_key"
fi
if command -v runpodctl >/dev/null; then
  echo "-- runpodctl get pod --"
  runpodctl get pod || true
else
  echo "runpodctl: not installed"
fi
python3 - <<'PY'
import json, os, urllib.request
key=os.environ.get("RUNPOD_API_KEY","").strip()
if not key:
    print("no key for GraphQL list"); raise SystemExit(0)
q={"query":"{ myself { id currentBalance pods { id name desiredStatus machineType machine { gpuDisplayName diskInGb } runtime { uptimeInSeconds ports { ip isIpPublic privatePort publicPort type } } } networkVolumes { id name size dataCenterId } } }"}
req=urllib.request.Request(
  "https://api.runpod.io/graphql",
  data=json.dumps(q).encode(),
  headers={"Content-Type":"application/json","Authorization":f"Bearer {key}"},
)
try:
  raw=urllib.request.urlopen(req, timeout=30).read().decode()
  print(raw[:12000])
except Exception as e:
  print("graphql failed:", e)
PY
echo "-- local mesh-ish ports --"
for p in 3080 3081 3082 3083 11434 11435 11436 11437 11439 8765; do
  if command -v lsof >/dev/null; then
    hit=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
    echo ":$p ${hit:-free}"
  fi
done
