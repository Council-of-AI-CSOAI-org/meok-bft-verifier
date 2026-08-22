#!/usr/bin/env bash
# HEARTH DSH one-shot recover — no local repo required.
# On the Mac:
#   curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-recover-hearth.sh | bash
set -euo pipefail

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
SETTINGS="$DSH_HOME/settings.yaml"
PORT="${DSH_PORT:-3080}"
SIDECAR_PORT="${DSH_SIDECAR_PORT:-4190}"
LAUNCHD_LABEL="${DSH_LAUNCHD_LABEL:-com.meok.dsh-local}"
PIN_VERSION="${DSH_PIN_VERSION:-0.1.1-rc.2}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="/tmp/dsh-recover-$STAMP.log"

exec > >(tee -a "$LOG") 2>&1

echo "== DSH recover $STAMP =="
echo "DSH_HOME=$DSH_HOME PORT=$PORT SIDECAR=$SIDECAR_PORT PIN=$PIN_VERSION"

mkdir -p "$DSH_HOME"

kill_port() {
  local p="$1"
  if ! command -v lsof >/dev/null; then
    echo "lsof missing; skip kill :$p"
    return 0
  fi
  local pids
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  if [[ -z "${pids:-}" ]]; then
    echo ":$p free"
    return 0
  fi
  echo "killing listeners on :$p → $pids"
  # shellcheck disable=SC2086
  kill $pids 2>/dev/null || true
  sleep 1
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  if [[ -n "${pids:-}" ]]; then
    # shellcheck disable=SC2086
    kill -9 $pids 2>/dev/null || true
  fi
}

if [[ -f "$SETTINGS" ]]; then
  cp "$SETTINGS" "$SETTINGS.bak-recover-$STAMP"
  echo "backup → $SETTINGS.bak-recover-$STAMP"

  python3 - "$SETTINGS" <<'PY'
import re, sys
from pathlib import Path

path = Path(sys.argv[1])
raw = path.read_text(encoding="utf-8")
lines = raw.splitlines(keepends=True)
out = []
seen_at_indent = {}
removed = []
dead_host_re = re.compile(r"(8765|11436|11437|11439|meok-bridge|oracle-micro)", re.I)

i = 0
while i < len(lines):
    line = lines[i]
    stripped = line.lstrip(" ")
    if not stripped.strip() or stripped.lstrip().startswith("#"):
        out.append(line)
        i += 1
        continue
    indent = len(line) - len(line.lstrip(" "))
    for k in list(seen_at_indent):
        if k > indent:
            del seen_at_indent[k]

    if ":" in stripped and not stripped.startswith("-"):
        key = stripped.split(":", 1)[0].strip()
        if key:
            bucket = seen_at_indent.setdefault(indent, {})
            if key in bucket:
                removed.append((bucket[key], i + 1, key))
                i += 1
                while i < len(lines):
                    nxt = lines[i]
                    if not nxt.strip():
                        i += 1
                        continue
                    nindent = len(nxt) - len(nxt.lstrip(" "))
                    if nindent > indent and not nxt.lstrip().startswith("#"):
                        i += 1
                        continue
                    break
                continue
            bucket[key] = i + 1

    if dead_host_re.search(line) and not stripped.startswith("#"):
        out.append((" " * indent) + "# DISABLED-BY-DSH-RECOVER " + stripped)
        if ":" in stripped and stripped.rstrip().endswith(":"):
            i += 1
            while i < len(lines):
                nxt = lines[i]
                if not nxt.strip():
                    out.append(nxt)
                    i += 1
                    continue
                nindent = len(nxt) - len(nxt.lstrip(" "))
                if nindent > indent:
                    ns = nxt.lstrip(" ")
                    out.append((" " * nindent) + "# DISABLED-BY-DSH-RECOVER " + ns)
                    i += 1
                    continue
                break
            continue
        i += 1
        continue

    out.append(line)
    i += 1

new = "".join(out)
if new != raw:
    path.write_text(new, encoding="utf-8")
    print(f"repaired settings.yaml (removed {len(removed)} duplicate key(s); commented dead hosts)")
    for a, b, k in removed:
        print(f"  dropped duplicate '{k}' (kept line {a}, removed ~{b})")
else:
    print("settings.yaml: no auto-repair changes")
PY
else
  echo "WARN: no settings.yaml yet at $SETTINGS"
fi

echo "-- pin @deepseek-ai/dsh@$PIN_VERSION --"
cd "$DSH_HOME"
if [[ ! -f package.json ]]; then
  npm init -y >/dev/null 2>&1 || true
fi
npm install "@deepseek-ai/dsh@$PIN_VERSION" --no-fund --no-audit 2>&1 | tail -20
if [[ -f node_modules/@deepseek-ai/dsh/package.json ]]; then
  VER=$(python3 -c "import json;print(json.load(open('node_modules/@deepseek-ai/dsh/package.json'))['version'])")
  echo "installed version: $VER"
  if [[ "$VER" != "$PIN_VERSION" ]]; then
    echo "FAIL: wanted $PIN_VERSION got $VER"
    exit 1
  fi
else
  echo "FAIL: dsh package missing after install"
  exit 1
fi

echo "-- reclaim ports --"
if launchctl print "gui/$(id -u)/$LAUNCHD_LABEL" >/dev/null 2>&1; then
  launchctl bootout "gui/$(id -u)/$LAUNCHD_LABEL" 2>/dev/null || launchctl unload "$HOME/Library/LaunchAgents/${LAUNCHD_LABEL}.plist" 2>/dev/null || true
  echo "stopped launchd $LAUNCHD_LABEL (temporary)"
fi
kill_port "$PORT"
kill_port "$SIDECAR_PORT"
if command -v pkill >/dev/null; then
  pkill -f 'node_modules/@deepseek-ai/dsh' 2>/dev/null || true
  pkill -f 'deepseek-ai/dsh' 2>/dev/null || true
fi
sleep 1
kill_port "$PORT"
kill_port "$SIDECAR_PORT"

echo "-- relaunch --"
PLIST="$HOME/Library/LaunchAgents/${LAUNCHD_LABEL}.plist"

start_dsh() {
  export DSH_HOME
  export PORT
  cd "$DSH_HOME"
  local bin="$DSH_HOME/node_modules/.bin/dsh"
  if [[ ! -e "$bin" ]]; then
    echo "FAIL: missing $bin"
    exit 1
  fi
  nohup "$bin" --port "$PORT" >"/tmp/dsh-hearth-$STAMP.out" 2>&1 &
  echo "started dsh pid $! (log /tmp/dsh-hearth-$STAMP.out)"
}

if [[ -f "$PLIST" ]]; then
  echo "found $PLIST — bootstrap"
  launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null || launchctl load "$PLIST" 2>/dev/null || true
  launchctl kickstart -k "gui/$(id -u)/$LAUNCHD_LABEL" 2>/dev/null || launchctl start "$LAUNCHD_LABEL" 2>/dev/null || true
  echo "kickstarted $LAUNCHD_LABEL"
  sleep 2
else
  echo "No launchd plist at $PLIST — starting pinned dsh directly"
  start_dsh
fi

echo "-- wait for :$PORT (up to 120s) --"
ok=0
for i in $(seq 1 120); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 "http://127.0.0.1:$PORT/" || echo 000)
  echo "t=${i}s http=$code"
  if [[ "$code" == "200" ]]; then
    ok=1
    break
  fi
  if [[ "$i" -eq 15 && "$code" == "000" ]]; then
    echo "still down at 15s — starting pinned binary"
    start_dsh
  fi
  sleep 1
done

if [[ "$ok" -ne 1 ]]; then
  echo "FAIL: :$PORT never answered 200"
  echo "---- last 80 lines of /tmp/dsh-hearth-$STAMP.out (if any) ----"
  tail -80 "/tmp/dsh-hearth-$STAMP.out" 2>/dev/null || true
  echo "---- launchd print (if any) ----"
  launchctl print "gui/$(id -u)/$LAUNCHD_LABEL" 2>/dev/null | head -40 || true
  exit 1
fi

sleep 5
code2=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" || echo 000)
echo "settle http=$code2"

echo ""
echo "OK: http://127.0.0.1:$PORT/ → $code2"
echo "NOW: hard-refresh the browser — Cmd+Shift+R"
echo "Log: $LOG"
