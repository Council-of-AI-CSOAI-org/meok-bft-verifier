#!/usr/bin/env bash
# FIX DSH NOW — history-safe.
# Mac:
#   curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-fix-now.sh | bash
set -euo pipefail

STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="/tmp/dsh-fix-now-$STAMP.log"
BACKUP_ROOT="$HOME/dsh-history-backup-$STAMP"
DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
KIMI_NPM="$HOME/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global"
KIMI_BIN="$KIMI_NPM/bin/dsh"
SIM_WORLD="$HOME/deepseek-harness/packages/client/ui-sim-world"
PIN_TOOLS="${DSH_TOOLS_VERSION:-0.1.1-rc.2}"

exec > >(tee -a "$LOG") 2>&1
echo "== DSH FIX NOW $STAMP =="
echo "History will be COPIED to $BACKUP_ROOT — nothing deleted."

mkdir -p "$BACKUP_ROOT"
copy() {
  local src="$1" name="$2"
  [[ -e "$src" ]] || { echo "  skip $src"; return 0; }
  echo "  backup $src"
  mkdir -p "$BACKUP_ROOT/$name"
  if command -v ditto >/dev/null; then ditto "$src" "$BACKUP_ROOT/$name/"; else cp -R "$src" "$BACKUP_ROOT/$name/"; fi
}
copy "$DSH_HOME" "dot-dsh"
copy "$HOME/.daimon" "dot-daimon"
copy "$HOME/Library/Application Support/kimi-desktop/daimon-share/daimon" "kimi-daimon"
du -sh "$BACKUP_ROOT" 2>/dev/null || true

for p in 3080 4190; do
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  if [[ -n "${pids:-}" ]]; then
    echo "kill :$p → $pids"
    kill $pids 2>/dev/null || true
    sleep 1
    kill -9 $pids 2>/dev/null || true
  fi
done

if [[ -d "$SIM_WORLD" ]]; then
  echo "-- install @deepseek-ai/dsh-tools@$PIN_TOOLS into sim-world --"
  (
    cd "$SIM_WORLD"
    if [[ -f pnpm-lock.yaml ]] && command -v pnpm >/dev/null; then
      pnpm add "@deepseek-ai/dsh-tools@$PIN_TOOLS" 2>&1 | tail -25
    else
      npm install "@deepseek-ai/dsh-tools@$PIN_TOOLS" --no-fund --no-audit 2>&1 | tail -25
    fi
  ) || echo "WARN: sim-world install failed (will quarantine next if needed)"
fi

if [[ -d "$KIMI_NPM" ]]; then
  echo "-- plant dsh-tools in kimi npm-global --"
  ( cd "$KIMI_NPM" && npm install "@deepseek-ai/dsh-tools@$PIN_TOOLS" --no-fund --no-audit 2>&1 | tail -15 ) || true
fi

if [[ -d "$HOME/deepseek-harness" ]]; then
  echo "-- plant dsh-tools in deepseek-harness root --"
  (
    cd "$HOME/deepseek-harness"
    if command -v pnpm >/dev/null; then
      pnpm add -w "@deepseek-ai/dsh-tools@$PIN_TOOLS" 2>&1 | tail -20 || true
    else
      npm install "@deepseek-ai/dsh-tools@$PIN_TOOLS" --no-fund --no-audit 2>&1 | tail -20 || true
    fi
  ) || true
fi

start_dsh() {
  export DSH_HOME
  if [[ -x "$KIMI_BIN" ]]; then
    nohup "$KIMI_BIN" web >"/tmp/dsh-web-$STAMP.out" 2>&1 &
    echo "started kimi dsh pid $!"
  elif command -v dsh >/dev/null; then
    nohup dsh web >"/tmp/dsh-web-$STAMP.out" 2>&1 &
    echo "started PATH dsh pid $!"
  else
    echo "FAIL: no dsh binary"
    return 1
  fi
}

echo "-- first boot attempt --"
start_dsh || true

wait_200() {
  local max="${1:-45}"
  local i code
  for i in $(seq 1 "$max"); do
    code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 http://127.0.0.1:3080/ || echo 000)
    echo "t=${i}s http=$code"
    if [[ "$code" == "200" ]]; then return 0; fi
    if [[ -f "/tmp/dsh-web-$STAMP.out" ]] && grep -E -q 'plugin tree failed to load|ERR_MODULE_NOT_FOUND|sim-world' "/tmp/dsh-web-$STAMP.out" 2>/dev/null; then
      echo "boot log shows plugin failure"
      return 2
    fi
    sleep 1
  done
  return 1
}

if wait_200 40; then
  echo ""
  echo "OK http://127.0.0.1:3080/ → 200 (fixed by installing dsh-tools)"
  echo "BACKUP: $BACKUP_ROOT"
  echo "Hard-refresh: Cmd+Shift+R"
  exit 0
fi

echo "-- still broken; quarantine sim-world only (MOVE, not delete) --"
for p in 3080 4190; do
  pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
  [[ -n "${pids:-}" ]] && kill -9 $pids 2>/dev/null || true
done
pkill -f 'dsh-app-boot|@deepseek-ai/dsh' 2>/dev/null || true
sleep 1

if [[ -d "$SIM_WORLD" ]]; then
  DEST="${SIM_WORLD}.DISABLED-$STAMP"
  mv "$SIM_WORLD" "$DEST"
  echo "quarantined → $DEST"
  echo "restore later: mv \"$DEST\" \"$SIM_WORLD\""
fi

python3 - <<'PY'
import json, re, shutil
from pathlib import Path
home = Path.home()
pat = re.compile(r"sim-world|dsh-client-ui-sim-world", re.I)
deny = {"sessions","session","messages","chats","chat","trajectory","history","memory","transcripts","attachments","blobs"}
roots = [home/".dsh", home/"Library/Application Support/kimi-desktop/daimon-share/daimon"]
for root in roots:
  if not root.exists(): continue
  for p in root.rglob("*"):
    if not p.is_file(): continue
    if any(x.lower() in deny for x in p.parts): continue
    if "node_modules" in p.parts and p.name != "package.json": continue
    if p.name not in {"installed.json","plugins.json","package.json"} and p.suffix not in {".json",".yml",".yaml"}: continue
    try: t = p.read_text(encoding="utf-8")
    except Exception: continue
    if not pat.search(t): continue
    bak = Path(str(p)+".bak-simworld")
    if not bak.exists(): shutil.copy2(p, bak)
    if p.suffix in {".yml",".yaml"}:
      out=[]
      for line in t.splitlines(True):
        if pat.search(line) and not line.lstrip().startswith("#"):
          out.append("# DISABLED-SIM-WORLD "+line)
        else: out.append(line)
      p.write_text("".join(out), encoding="utf-8"); print("yaml", p); continue
    try: data=json.loads(t)
    except Exception: continue
    def scrub(o):
      if isinstance(o, dict):
        for k in list(o):
          v=o[k]
          if pat.search(str(k)) or (isinstance(v,dict) and pat.search(str(v.get("name",""))+str(v.get("package",""))+str(v.get("id","")))):
            print("drop", k, "from", p); del o[k]; continue
          scrub(v)
      elif isinstance(o, list):
        keep=[]
        for it in o:
          blob=it if isinstance(it,str) else json.dumps(it)
          if pat.search(blob): print("drop list from", p); continue
          scrub(it); keep.append(it)
        o[:]=keep
    scrub(data)
    if p.name=="package.json" and isinstance(data,dict):
      for sec in ("dependencies","devDependencies","optionalDependencies"):
        deps=data.get(sec) or {}
        if isinstance(deps,dict):
          for k in list(deps):
            if pat.search(k): del deps[k]; print("drop dep", k)
    p.write_text(json.dumps(data, indent=2, ensure_ascii=False)+"\n", encoding="utf-8")
    print("json", p)
PY

echo "-- second boot attempt --"
start_dsh || true
if wait_200 60; then
  echo ""
  echo "OK http://127.0.0.1:3080/ → 200 (sim-world quarantined)"
  echo "BACKUP: $BACKUP_ROOT"
  echo "Hard-refresh: Cmd+Shift+R"
  exit 0
fi

echo "FAIL — history backup is safe at $BACKUP_ROOT"
echo "---- boot log ----"
tail -80 "/tmp/dsh-web-$STAMP.out" 2>/dev/null || true
exit 1
