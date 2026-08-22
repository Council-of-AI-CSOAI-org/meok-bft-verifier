#!/usr/bin/env bash
# STOP the Kimi/HEARTH hygiene loop that restarts DSH every ~15 min and kills the browser.
#
# Safe by design:
#   - NEVER deletes ~/.dsh chat/history/sessions/memory
#   - Does NOT quarantine packages
#   - Does NOT rewrite settings.yaml
#   - Does NOT kill :3080 if it is already healthy (200)
#
# Paste on Mac:
#   bash scripts/dsh-stop-hygiene-loop.sh
#   # or:
#   curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-stop-hygiene-loop.sh | bash
#
set -euo pipefail

STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="/tmp/dsh-stop-hygiene-$STAMP.log"
exec > >(tee -a "$LOG") 2>&1

DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
PORT="${DSH_PORT:-3080}"
FLAG="$DSH_HOME/HYGIENE_DISABLED"
LAUNCH_DIR="$HOME/Library/LaunchAgents"

echo "== STOP Kimi/DSH hygiene loop ($STAMP) =="
echo "DSH_HOME=$DSH_HOME PORT=$PORT"
echo "This script does NOT delete history. It only disables restart/hygiene agents."

mkdir -p "$DSH_HOME"
mkdir -p "$DSH_HOME/history-safety-backups"
# Copy-only safety snapshot of sessions if present (never move/delete)
if [[ -d "$DSH_HOME/sessions" ]]; then
  DEST="$DSH_HOME/history-safety-backups/sessions-$STAMP"
  mkdir -p "$DEST"
  cp -R "$DSH_HOME/sessions/." "$DEST/" 2>/dev/null || true
  echo "sessions copy → $DEST"
fi

# 1) Hard flag so every recover/hygiene script in this family no-ops
cat >"$FLAG" <<EOF
# Written $STAMP by dsh-stop-hygiene-loop.sh
# Presence of this file means: DO NOT run sim-world quarantine, DO NOT
# pkill dsh, DO NOT kickstart KeepAlive hygiene agents, DO NOT curl|bash
# recover scripts on a timer.
# Remove this file only when you intentionally want recovery tooling again:
#   rm -f "$FLAG"
EOF
echo "wrote kill-switch → $FLAG"

# 2) Boot out matching LaunchAgents (hygiene / KeepAlive crash loops)
# Patterns cover historical meok/csoai/hearth/dsh/hygiene labels.
shopt -s nullglob
MATCHED=()
for plist in "$LAUNCH_DIR"/*.plist; do
  base="$(basename "$plist")"
  lower="$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    *dsh*|*hygiene*|*hearth*|*sim-world*|*simworld*|*kimi*dsh*|*meok.dsh*|*com.meok.dsh*|*csoai.dsh*)
      MATCHED+=("$plist")
      ;;
  esac
  # Also match by plist contents (StartInterval ~900, KeepAlive + dsh)
  if rg -qi 'dsh|hygiene|sim-world|3080|4190' "$plist" 2>/dev/null; then
    if rg -qi 'KeepAlive|StartInterval|ThrottleInterval' "$plist" 2>/dev/null; then
      MATCHED+=("$plist")
    fi
  fi
done

# uniq
if ((${#MATCHED[@]})); then
  mapfile -t MATCHED < <(printf '%s\n' "${MATCHED[@]}" | awk '!seen[$0]++')
fi

UID_NUM="$(id -u)"
for plist in "${MATCHED[@]:-}"; do
  [[ -z "${plist:-}" ]] && continue
  label="$(basename "$plist" .plist)"
  echo "-- bootout $label"
  launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null \
    || launchctl unload -w "$plist" 2>/dev/null \
    || true
  bak="$plist.DISABLED-HYGIENE-$STAMP"
  cp "$plist" "$bak"
  # Disable KeepAlive / periodic restart without deleting the plist
  python3 - "$plist" <<'PY' || true
import plistlib, sys
from pathlib import Path
p = Path(sys.argv[1])
try:
    data = plistlib.loads(p.read_bytes())
except Exception as e:
    print(f"  skip rewrite {p}: {e}")
    raise SystemExit(0)
data["KeepAlive"] = False
data["RunAtLoad"] = False
if "StartInterval" in data:
    print(f"  clearing StartInterval={data.get('StartInterval')}")
    del data["StartInterval"]
if "StartCalendarInterval" in data:
    print("  clearing StartCalendarInterval")
    del data["StartCalendarInterval"]
# ThrottleInterval alone is fine; leave it
p.write_bytes(plistlib.dumps(data))
print(f"  KeepAlive/RunAtLoad off → {p}")
PY
  echo "  backup → $bak"
done

if ((${#MATCHED[@]} == 0)); then
  echo "No matching LaunchAgents found under $LAUNCH_DIR (ok — flag still set)."
fi

# 3) Cron / at jobs that re-run recover scripts
if command -v crontab >/dev/null; then
  if crontab -l 2>/dev/null | rg -qi 'dsh-(recover|fix|disable|safe)|hygiene|sim-world'; then
    echo "-- scrubbing crontab lines that call dsh recover/hygiene --"
    crontab -l 2>/dev/null | rg -v 'dsh-(recover|fix|disable|safe)|hygiene|sim-world' | crontab - || true
  else
    echo "crontab clean of dsh hygiene lines"
  fi
fi

# 4) Leave a healthy DSH alone. Only free :4190 zombie sidecar (common crash fuel).
code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:$PORT/" 2>/dev/null || echo 000)
echo "DSH :$PORT → HTTP $code"
if [[ "$code" == "200" ]]; then
  echo "DSH is healthy — NOT restarting it. Hard-refresh browser: Cmd+Shift+R"
else
  echo "DSH not 200 right now. Start it yourself once (do NOT re-enable KeepAlive):"
  echo "  export PATH=\"\$HOME/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global/bin:\$PATH\""
  echo "  dsh web"
fi

if command -v lsof >/dev/null; then
  side=$(lsof -tiTCP:4190 -sTCP:LISTEN 2>/dev/null || true)
  if [[ -n "${side:-}" ]]; then
    echo "killing zombie sidecar :4190 → $side (KeepAlive food)"
    # shellcheck disable=SC2086
    kill $side 2>/dev/null || true
    sleep 1
    # shellcheck disable=SC2086
    kill -9 $side 2>/dev/null || true
  fi
fi

echo ""
echo "DONE. Hygiene/KeepAlive agents disabled. Flag: $FLAG"
echo "Kimi: turn OFF any scheduled 'hygiene' / 'recover DSH' / 'sim-world' skill or cron in the Kimi UI."
echo "Do NOT paste curl|bash recover scripts until you: rm -f \"$FLAG\""
echo "Log: $LOG"
