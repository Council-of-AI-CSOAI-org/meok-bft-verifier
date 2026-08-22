#!/usr/bin/env bash
# SAFE: backup DSH history, then disable ONLY sim-world. Never deletes chats.
# curl -fsSL https://raw.githubusercontent.com/CSOAI-ORG/meok-bft-verifier/main/scripts/dsh-safe-fix-sim-world.sh | bash
set -euo pipefail
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="/tmp/dsh-safe-fix-$STAMP.log"
BACKUP_ROOT="$HOME/dsh-history-backup-$STAMP"
exec > >(tee -a "$LOG") 2>&1
echo "== SAFE DSH fix ($STAMP) =="
echo "Copies history first. Only disables sim-world. Does not delete chats."
DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
KIMI_SHARE="$HOME/Library/Application Support/kimi-desktop/daimon-share"
SIM_WORLD="$HOME/deepseek-harness/packages/client/ui-sim-world"
mkdir -p "$BACKUP_ROOT"
backup_if_exists() { local src="$1" name="$2"; if [[ -e "$src" ]]; then echo "  copy $src"; mkdir -p "$BACKUP_ROOT/$name"; if command -v ditto >/dev/null; then ditto "$src" "$BACKUP_ROOT/$name/"; else cp -R "$src" "$BACKUP_ROOT/$name/"; fi; else echo "  skip $src"; fi; }
backup_if_exists "$DSH_HOME" "dot-dsh"
backup_if_exists "$HOME/.daimon" "dot-daimon"
backup_if_exists "$KIMI_SHARE/daimon" "kimi-daimon"
du -sh "$BACKUP_ROOT"/* 2>/dev/null | sort -h | tail -20 || true
echo "BACKUP at $BACKUP_ROOT"
for p in 3080 4190; do
  if command -v lsof >/dev/null; then
    pids=$(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null || true)
    if [[ -n "${pids:-}" ]]; then echo "kill :$p → $pids"; kill $pids 2>/dev/null || true; sleep 1; kill -9 $pids 2>/dev/null || true; fi
  fi
done
if [[ -d "$SIM_WORLD" ]]; then
  DEST="${SIM_WORLD}.DISABLED-$STAMP"
  mv "$SIM_WORLD" "$DEST"
  echo "quarantined sim-world → $DEST (restore: mv \"$DEST\" \"$SIM_WORLD\")"
else echo "sim-world already absent"; fi
python3 - <<'PY'
import json, re, shutil
from pathlib import Path
home = Path.home()
patterns = re.compile(r"sim-world|dsh-client-ui-sim-world", re.I)
scan_roots = [home/".dsh", home/"Library/Application Support/kimi-desktop/daimon-share/daimon"]
deny = {"sessions","session","messages","chats","chat","trajectory","history","memory","transcripts","attachments","blobs"}
allow_names = {"installed.json","plugins.json","package.json"}
allow_suffix = {".yml",".yaml",".json"}
changed=[]
def denied(p):
    return any(part.lower() in deny for part in p.parts)
def scrub(obj, path):
    if isinstance(obj, dict):
        for k in list(obj):
            v=obj[k]
            blob=f"{k}" if isinstance(v,(str,int,float)) else json.dumps(v, ensure_ascii=False)
            if patterns.search(str(k)) or (isinstance(v,dict) and patterns.search(str(v.get("name",""))+str(v.get("package",""))+str(v.get("id","")))):
                print(f"  drop {k!r} from {path}"); del obj[k]; changed.append(str(path)); continue
            scrub(v, path)
    elif isinstance(obj, list):
        keep=[]
        for item in obj:
            blob=item if isinstance(item,str) else json.dumps(item, ensure_ascii=False)
            if patterns.search(blob):
                print(f"  drop list entry from {path}"); changed.append(str(path)); continue
            scrub(item, path); keep.append(item)
        obj[:]=keep
for root in scan_roots:
    if not root.exists(): continue
    for p in root.rglob("*"):
        if not p.is_file() or denied(p): continue
        if "node_modules" in p.parts and p.name!="package.json": continue
        if p.name not in allow_names and p.suffix not in allow_suffix: continue
        try: text=p.read_text(encoding="utf-8")
        except Exception: continue
        if not patterns.search(text): continue
        bak=Path(str(p)+".bak-simworld")
        if not bak.exists(): shutil.copy2(p, bak)
        if p.suffix in {".yml",".yaml"}:
            out=[]
            for line in text.splitlines(True):
                if patterns.search(line) and not line.lstrip().startswith("#"):
                    out.append("# DISABLED-SIM-WORLD "+line); changed.append(str(p))
                else: out.append(line)
            p.write_text("".join(out), encoding="utf-8"); print(f"yaml scrub {p}"); continue
        try: data=json.loads(text)
        except Exception: continue
        before=json.dumps(data, sort_keys=True); scrub(data,p)
        if p.name=="package.json" and isinstance(data,dict):
            for section in ("dependencies","devDependencies","optionalDependencies"):
                deps=data.get(section) or {}
                if isinstance(deps,dict):
                    for k in list(deps):
                        if patterns.search(k):
                            del deps[k]; changed.append(str(p)); print(f"  drop dep {k} from {p}")
        after=json.dumps(data, sort_keys=True)
        if before!=after:
            p.write_text(json.dumps(data, indent=2, ensure_ascii=False)+"\n", encoding="utf-8"); print(f"json scrub {p}")
print("plugin scrub changes:", len(set(changed)))
PY
KIMI_BIN="$HOME/Library/Application Support/kimi-desktop/daimon-share/daimon/npm-global/bin/dsh"
export DSH_HOME
if [[ -x "$KIMI_BIN" ]]; then nohup "$KIMI_BIN" web >"/tmp/dsh-web-$STAMP.out" 2>&1 & echo "started kimi dsh $!"; elif command -v dsh >/dev/null; then nohup dsh web >"/tmp/dsh-web-$STAMP.out" 2>&1 & echo "started PATH dsh $!"; else echo "start DSH from Kimi UI"; fi
ok=0
for i in $(seq 1 90); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 1 http://127.0.0.1:3080/ || echo 000)
  echo "t=${i}s http=$code"
  if [[ "$code" == "200" ]]; then ok=1; break; fi
  if [[ "$i" -eq 12 ]]; then tail -30 "/tmp/dsh-web-$STAMP.out" 2>/dev/null || true; fi
  sleep 1
done
echo "BACKUP: $BACKUP_ROOT"
echo "Log: $LOG"
if [[ "$ok" -eq 1 ]]; then echo "OK http://127.0.0.1:3080/ — Cmd+Shift+R"; echo "History copied, not deleted."; else echo "Still down — backup safe. Paste /tmp/dsh-web-$STAMP.out"; tail -40 "/tmp/dsh-web-$STAMP.out" 2>/dev/null || true; exit 1; fi
