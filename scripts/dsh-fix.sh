#!/usr/bin/env bash
# One-shot HEARTH DSH fix — paste on Mac when :3080 is dead or plugins fail.
# History-safe: copies ~/.dsh before edits; never deletes sessions.
#
#   curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-fix.sh | bash
#
set -uo pipefail

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
PORT="${DSH_PORT:-3080}"
SIDECAR="${DSH_SIDECAR_PORT:-4190}"
SETTINGS="$DSH_HOME/settings.yaml"
FLAG="$DSH_HOME/HYGIENE_DISABLED"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="/tmp/dsh-fix-$STAMP.log"
BACKUP_ROOT="$HOME/dsh-history-backup-$STAMP"
KIMI_NPM="$HOME/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global"
KIMI_BIN="$KIMI_NPM/bin/dsh"
HARNESS="$HOME/deepseek-harness"
SIM_WORLD="$HARNESS/packages/client/ui-sim-world"
PIN="${DSH_PIN_VERSION:-0.1.1-rc.2}"
PIN_TOOLS="${DSH_TOOLS_VERSION:-0.1.1-rc.2}"

export PATH="$KIMI_NPM/bin:$PATH"
export DSH_HOME

exec > >(tee -a "$LOG") 2>&1
echo "== DSH FIX $STAMP =="
echo "LOG=$LOG"

mkdir -p "$DSH_HOME" "$BACKUP_ROOT"
if [[ -d "$DSH_HOME" ]]; then
  echo "backup ~/.dsh → $BACKUP_ROOT/dot-dsh"
  if command -v ditto >/dev/null; then ditto "$DSH_HOME" "$BACKUP_ROOT/dot-dsh/"; else cp -R "$DSH_HOME" "$BACKUP_ROOT/dot-dsh/"; fi
fi

# --- stop hygiene loop (flag + disable KeepAlive agents) ---
mkdir -p "$DSH_HOME"
cat >"$FLAG" <<EOF
# $STAMP dsh-fix.sh — blocks timer recover scripts that kill :3080
EOF
LAUNCH_DIR="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"
for plist in "$LAUNCH_DIR"/*.plist; do
  [[ -f "$plist" ]] || continue
  base="$(basename "$plist" | tr '[:upper:]' '[:lower:]')"
  case "$base" in
    *dsh*|*hygiene*|*hearth*|*sim-world*|*simworld*|*meok.dsh*) ;;
    *) continue ;;
  esac
  label="$(basename "$plist" .plist)"
  launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null || launchctl unload -w "$plist" 2>/dev/null || true
  python3 - "$plist" <<'PY' 2>/dev/null || true
import plistlib, sys
from pathlib import Path
p = Path(sys.argv[1])
try: data = plistlib.loads(p.read_bytes())
except Exception: raise SystemExit(0)
data["KeepAlive"] = False
data["RunAtLoad"] = False
data.pop("StartInterval", None)
data.pop("StartCalendarInterval", None)
p.write_bytes(plistlib.dumps(data))
PY
done
if crontab -l 2>/dev/null | rg -qi 'dsh-(recover|fix)|hygiene|sim-world'; then
  crontab -l 2>/dev/null | rg -v 'dsh-(recover|fix)|hygiene|sim-world' | crontab - || true
fi

http_code() {
  curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" 2>/dev/null || echo 000
}

kill_port() {
  local p="$1"
  command -v lsof >/dev/null || return 0
  local pids
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  [[ -z "${pids:-}" ]] && return 0
  echo "free :$p → $pids"
  # shellcheck disable=SC2086
  kill $pids 2>/dev/null || true
  sleep 1
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  [[ -n "${pids:-}" ]] && kill -9 $pids 2>/dev/null || true
}

code=$(http_code)
if [[ "$code" == "200" ]]; then
  echo "DSH already up — Cmd+Shift+R http://127.0.0.1:$PORT/"
  echo "Hygiene loop disabled (flag + agents). Backup: $BACKUP_ROOT"
  exit 0
fi

kill_port "$SIDECAR"

# --- repair settings.yaml ---
if [[ -f "$SETTINGS" ]]; then
  cp "$SETTINGS" "$SETTINGS.bak-fix-$STAMP"
  python3 - "$SETTINGS" <<'PY' || true
import re, sys
from pathlib import Path
path = Path(sys.argv[1])
raw = path.read_text(encoding="utf-8")
lines = raw.splitlines(keepends=True)
out, seen_at_indent, removed = [], {}, []
dead = re.compile(r"(8765|11436|11437|11439|meok-bridge|oracle-micro)", re.I)
i = 0
while i < len(lines):
    line = lines[i]
    stripped = line.lstrip(" ")
    if not stripped.strip() or stripped.lstrip().startswith("#"):
        out.append(line); i += 1; continue
    indent = len(line) - len(line.lstrip(" "))
    for k in list(seen_at_indent):
        if k > indent: del seen_at_indent[k]
    if indent not in seen_at_indent: seen_at_indent[indent] = {}
    if ":" in stripped and not stripped.startswith("-"):
        key = stripped.split(":", 1)[0].strip()
        if key in seen_at_indent[indent]:
            i += 1
            while i < len(lines) and (not lines[i].strip() or len(lines[i]) - len(lines[i].lstrip(" ")) > indent):
                i += 1
            continue
        seen_at_indent[indent][key] = True
    if dead.search(line) and not stripped.startswith("#"):
        out.append((" " * indent) + "# DISABLED-FIX " + stripped)
        i += 1; continue
    out.append(line); i += 1
new = "".join(out)
if new != raw:
    path.write_text(new, encoding="utf-8")
    print("repaired settings.yaml")
else:
    print("settings.yaml unchanged")
PY
fi

# --- pin dsh in DSH_HOME ---
echo "-- pin @deepseek-ai/dsh@$PIN in $DSH_HOME --"
(
  cd "$DSH_HOME"
  [[ -f package.json ]] || npm init -y >/dev/null 2>&1
  npm install "@deepseek-ai/dsh@$PIN" --no-fund --no-audit 2>&1 | tail -15
) || true

# --- plant dsh-tools (common plugin crash) ---
install_dsh_tools_sim_world() {
  [[ -d "$SIM_WORLD" ]] || return 0
  echo "-- install dsh-tools for sim-world --"
  if ! command -v pnpm >/dev/null; then
    echo "WARN: pnpm not found — skip sim-world package install (npm cannot resolve workspace:^)"
    echo "      planting dsh-tools in Kimi npm-global; quarantine sim-world if boot still fails"
    return 0
  fi
  if [[ -d "$HARNESS" ]]; then
    (
      cd "$HARNESS"
      pnpm add "@deepseek-ai/dsh-tools@$PIN_TOOLS" --filter "./packages/client/ui-sim-world" 2>&1 | tail -12 ||
      pnpm add -w "@deepseek-ai/dsh-tools@$PIN_TOOLS" 2>&1 | tail -12
    ) || true
  elif [[ -f "$SIM_WORLD/pnpm-lock.yaml" ]]; then
    ( cd "$SIM_WORLD" && pnpm add "@deepseek-ai/dsh-tools@$PIN_TOOLS" 2>&1 | tail -12 ) || true
  fi
}
install_dsh_tools_sim_world
if [[ -d "$KIMI_NPM" ]]; then
  echo "-- plant dsh-tools in Kimi npm-global --"
  ( cd "$KIMI_NPM" && npm install "@deepseek-ai/dsh-tools@$PIN_TOOLS" --no-fund --no-audit 2>&1 | tail -8 ) || true
fi

kill_port "$PORT"
pkill -f '@deepseek-ai/dsh' 2>/dev/null || true
sleep 1
kill_port "$PORT"

start_dsh() {
  if [[ -x "$KIMI_BIN" ]]; then
    nohup "$KIMI_BIN" web >"/tmp/dsh-web-$STAMP.out" 2>&1 &
    echo "started $KIMI_BIN pid $!"
  elif [[ -x "$DSH_HOME/node_modules/.bin/dsh" ]]; then
    nohup "$DSH_HOME/node_modules/.bin/dsh" web >"/tmp/dsh-web-$STAMP.out" 2>&1 &
    echo "started ~/.dsh dsh pid $!"
  elif command -v dsh >/dev/null; then
    nohup dsh web >"/tmp/dsh-web-$STAMP.out" 2>&1 &
    echo "started PATH dsh pid $!"
  else
    echo "FAIL: no dsh binary"
    return 1
  fi
}

wait_200() {
  local max="${1:-90}"
  local i c
  for i in $(seq 1 "$max"); do
    c=$(http_code)
    echo "t=${i}s http=$c" >&2
    [[ "$c" == "200" ]] && return 0
    if [[ -f "/tmp/dsh-web-$STAMP.out" ]] && rg -q 'plugin tree failed|ERR_MODULE_NOT_FOUND|sim-world' "/tmp/dsh-web-$STAMP.out" 2>/dev/null; then
      return 2
    fi
    sleep 1
  done
  return 1
}

echo "-- boot 1 --"
start_dsh || true
wait_200 75
w=$?

if [[ "$w" -eq 0 ]]; then
  echo "OK http://127.0.0.1:$PORT/ → 200"
  echo "Cmd+Shift+R in browser. Backup: $BACKUP_ROOT"
  exit 0
fi

if [[ "$w" -eq 2 ]] && [[ -d "$SIM_WORLD" ]]; then
  echo "-- quarantine sim-world (move, not delete) --"
  kill_port "$PORT"
  DEST="${SIM_WORLD}.DISABLED-$STAMP"
  mv "$SIM_WORLD" "$DEST"
  echo "moved → $DEST"
  start_dsh || true
  if wait_200 90; then
    echo "OK after sim-world quarantine"
    exit 0
  fi
fi

echo "FAIL — backup safe at $BACKUP_ROOT"
tail -60 "/tmp/dsh-web-$STAMP.out" 2>/dev/null || true
node -p "try{require('$DSH_HOME/node_modules/@deepseek-ai/dsh/package.json').version}catch(e){'missing'}" 2>/dev/null || true
exit 1
