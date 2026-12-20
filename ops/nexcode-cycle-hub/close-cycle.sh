#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail

REPO="$HOME/nexcode-mater-template"
HUB="$REPO/ops/nexcode-cycle-hub"
STATUS_PATH="$HUB/block-status.json"
GLOBAL_INBOX="$HOME/nexcode-inbox"
PYBIN="$(command -v python3 || command -v python)"
SECRET_RE='(^|/)\.env($|\.)|\.(key|sig|pem|pfx|p12|crt|cer|der|jks|keystore|db|sqlite|sqlite3|wal|shm|log)$|(^|/)id_(rsa|ed25519|ecdsa)$'

ACTION="${1:-status}"
shift || true

assert_safe_dir() {
  local d="$1"
  [ -d "$d" ] || return 0
  local hit
  hit="$(find "$d" -type f ! -name '.gitkeep' | { grep -iE "$SECRET_RE" || true; })"
  if [ -n "$hit" ]; then
    echo "BLOQUEADO POR CERO-SECRETOS (nombre): $hit" >&2
    exit 3
  fi
  "$PYBIN" - "$d" << 'PYEOF'
import os, re, sys
root = sys.argv[1]
pat = re.compile(rb'-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----')
for dp, _, fns in os.walk(root):
    for fn in fns:
        if fn == ".gitkeep": continue
        p = os.path.join(dp, fn)
        if os.path.getsize(p) < 2097152:
            if pat.search(open(p, "rb").read()):
                print(f"BLOQUEADO POR CERO-SECRETOS (clave privada): {p}", file=sys.stderr)
                sys.exit(3)
PYEOF
}

normalize_lf_dir() {
  local d="$1"
  "$PYBIN" - "$d" << 'PYEOF'
import os, sys
exts = {'.py','.sql','.rsc','.rules','.local','.json','.md','.txt','.sh','.yml','.yaml','.csv','.xml','.conf','.ini','.toml','.js','.ts','.html','.css'}
for dp, _, fns in os.walk(sys.argv[1]):
    for fn in fns:
        if fn == ".gitkeep": continue
        if os.path.splitext(fn)[1].lower() not in exts: continue
        p = os.path.join(dp, fn)
        raw = open(p, "rb").read()
        if b"\x00" in raw: continue
        try:
            txt = raw.decode("utf-8").lstrip("\ufeff").replace("\r\n", "\n").replace("\r", "\n")
        except UnicodeDecodeError:
            continue
        if txt and not txt.endswith("\n"):
            txt += "\n"
        open(p, "wb").write(txt.encode("utf-8"))
PYEOF
}

verify_all() {
  local bad=0 checked=0
  while IFS= read -r sf; do
    [ -n "$sf" ] || continue
    checked=$((checked+1))
    if ! (cd "$(dirname "$sf")" && sha256sum -c --quiet "$(basename "$sf")" >/dev/null 2>&1); then
      echo "FAIL_MANIFEST $sf"
      bad=$((bad+1))
    fi
  done < <({ find "$REPO/ops/nexcode-os-v7" -type f -name '*.sha256' 2>/dev/null; find "$REPO/control/bloques" -type f -path '*/receipts/*.sha256' 2>/dev/null; } | sort)
  local sec
  sec="$(git -C "$REPO" ls-files | { grep -iE "$SECRET_RE" || true; } | wc -l | tr -d ' ')"
  echo "VERIFY_MANIFESTS=$checked BAD_MANIFESTS=$bad SECRETS_TRACKED=$sec"
  if [ "$bad" -gt 0 ] || [ "$sec" -gt 0 ]; then
    exit 2
  fi
}

close_block() {
  local raw="$1"
  local mk="${2:-}"
  local nt="${3:-Cierre automatizado desde Termux}"
  local num
  num="$(printf "%02d" "$((10#$raw))")"
  if ! printf "%s" "$num" | grep -qE '^(0[1-9]|1[0-9]|20)$'; then
    echo "Bloque invalido: $raw (permitido 01..20)" >&2; exit 1
  fi
  local id="bloque-$num"
  local b_root="$REPO/control/bloques/$id"
  local inbox="$b_root/inbox" verif="$b_root/verified" rcpts="$b_root/receipts" arch="$b_root/archive"
  assert_safe_dir "$inbox"
  assert_safe_dir "$verif"

  (cd "$inbox" && find . -type f ! -name '.gitkeep' | while IFS= read -r rel; do
    mkdir -p "$verif/$(dirname "$rel")"
    mv -f "$inbox/$rel" "$verif/$rel"
  done)
  normalize_lf_dir "$verif"

  local manifest_sha=""
  local vcount
  vcount="$(find "$verif" -type f ! -name '.gitkeep' | wc -l | tr -d ' ')"
  if [ "$vcount" -gt 0 ]; then
    (cd "$rcpts" && : > latest-files.sha256 && find ../verified -type f ! -name '.gitkeep' | sort | while IFS= read -r rel; do
      sha256sum "$rel" >> latest-files.sha256
    done)
    manifest_sha="$(sha256sum "$rcpts/latest-files.sha256" | awk '{print $1}')"
  fi

  local ts_file ts_iso rcpt_name
  ts_file="$(date -u +%Y%m%dT%H%M%SZ)"
  ts_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  rcpt_name="close-$ts_file.json"

  "$PYBIN" - "$STATUS_PATH" "$id" "$((10#$num))" "$mk" "$nt" "$vcount" "$manifest_sha" "$rcpts/$rcpt_name" "$ts_iso" "$rcpt_name" << 'PYEOF'
import json, sys
spath, bid, bnum, mk, nt, vcount, msha, rpath, tsiso, rname = sys.argv[1:11]
board = json.load(open(spath, encoding="utf-8"))
entry = board["blocks"][bid]
final_mk = mk if mk else entry.get("marker")
tier = "SPECIAL" if int(bnum) >= 15 else "STANDARD"
rcpt = {
    "org": "NEXCODE Interactive S.A.S.",
    "block": bid,
    "tier": tier,
    "status": "CYCLE_CLOSED",
    "marker": final_mk,
    "note": nt,
    "file_count": int(vcount),
    "manifest_sha256": msha if msha else None,
    "node": "TERMUX",
    "secrets_included": False,
    "closed_utc": tsiso,
}
open(rpath, "w", encoding="utf-8", newline="\n").write(json.dumps(rcpt, indent=2) + "\n")
entry["status"] = "CYCLE_CLOSED"
entry["marker"] = final_mk
entry["files_verified"] = int(vcount)
entry["last_manifest_sha256"] = msha if msha else None
entry["last_receipt"] = rname
entry["last_closed_utc"] = tsiso
board["updated_utc"] = tsiso
open(spath, "w", encoding="utf-8", newline="\n").write(json.dumps(board, indent=2) + "\n")
PYEOF

  (cd "$rcpts" && sha256sum "$rcpt_name" > "$rcpt_name.sha256")
  cp -f "$rcpts/$rcpt_name" "$arch/$rcpt_name"
  echo "CLOSED $id files=$vcount receipt=$rcpt_name"
}

case "$ACTION" in
  status)
    "$PYBIN" - "$STATUS_PATH" "$REPO" << 'PYEOF'
import json, os, sys
board = json.load(open(sys.argv[1], encoding="utf-8"))
repo = sys.argv[2]
print(f"{'BLOQUE':<10} {'TIPO':<9} {'ESTADO':<14} {'MARCA':<7} {'VERIF':<5} {'INBOX':<5} ULTIMO_CIERRE_UTC")
for i in range(1, 21):
    bid = f"bloque-{i:02d}"
    e = board["blocks"][bid]
    ib = os.path.join(repo, "control", "bloques", bid, "inbox")
    pend = 0
    if os.path.isdir(ib):
        for _, _, fns in os.walk(ib):
            pend += sum(1 for x in fns if x != ".gitkeep")
    print(f"{bid:<10} {e['tier']:<9} {e['status']:<14} {(e.get('marker') or '-'):<7} {e['files_verified']:<5} {pend:<5} {e.get('last_closed_utc') or '-'}")
PYEOF
    ;;
  load)
    bnum="$(printf "%02d" "$((10#${1:?Falta numero 01..20}))")"
    src="${2:-$GLOBAL_INBOX/bloque-$bnum}"
    [ -d "$src" ] || { echo "No existe origen: $src" >&2; exit 1; }
    assert_safe_dir "$src"
    dst="$REPO/control/bloques/bloque-$bnum/inbox"
    mkdir -p "$dst"
    cp -rf "$src"/. "$dst"/
    echo "LOADED -> bloque-$bnum/inbox"
    ;;
  close)
    bnum="${1:?Falta numero 01..20}"; mk="${2:-}"; nt="${3:-}"
    close_block "$bnum" "$mk" "$nt"
    verify_all
    ;;
  close-all)
    for i in $(seq -w 1 20); do
      pend="$(find "$REPO/control/bloques/bloque-$i/inbox" -type f ! -name '.gitkeep' 2>/dev/null | wc -l | tr -d ' ')"
      if [ "$pend" -gt 0 ]; then
        close_block "$i" "" "Cierre masivo automatico desde Termux"
      fi
    done
    verify_all
    ;;
  verify-all)
    verify_all
    ;;
  *)
    echo "Uso: close-cycle.sh {status|load <01..20> [dir]|close <01..20> [marca] [nota]|close-all|verify-all}" >&2
    exit 1
    ;;
esac
