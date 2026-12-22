#!/bin/bash
# CI-only lifecycle smoke with the real binary and synthetic fnOS env, no HA/WOL.
set -euo pipefail
project="$(realpath "$1")"
run="$(mktemp -d)"
export TRIM_APPDEST="$project/app" TRIM_PKGETC="$run/etc" TRIM_PKGVAR="$run/var" TRIM_TEMP_LOGFILE="$run/error.log"
mkdir -p "$TRIM_PKGETC" "$TRIM_PKGVAR"
cleanup() {
  "$project/cmd/main" stop >/dev/null 2>&1 || true
  rm -rf "$run"
}
trap cleanup EXIT
[[ "$(id -u)" != 0 ]] || { echo 'run smoke as non-root'; exit 1; }
"$project/cmd/install_callback"
"$project/cmd/main" start
"$project/cmd/main" start
"$project/cmd/main" status
sock="$TRIM_PKGVAR/watch-gateway/admin.sock"
bin="$TRIM_APPDEST/bin/watch-gateway"
test "$(stat -c %a "$sock")" = 600
python3 - "$bin" "$sock" <<'PY'
import json, subprocess, urllib.request, urllib.error, sys, uuid
bin,sock=sys.argv[1:]
def admin(*args): return json.loads(subprocess.check_output([bin,"admin",args[0],"--socket",sock,*args[1:]],text=True))
def call(path,method="GET",body=None,token=None):
 data=json.dumps(body).encode() if body is not None else None
 headers={"Content-Type":"application/json"}
 if token: headers["Authorization"]="Bearer "+token
 req=urllib.request.Request("http://127.0.0.1:8765"+path,data=data,headers=headers,method=method)
 with urllib.request.urlopen(req,timeout=5) as r:return json.load(r)
assert call("/watch/v1/health")["ok"]
pair=admin("pair-create","--items","cpu,mem,gateway")
credential=call("/watch/v1/pair","POST",{"pairCode":pair["pairCode"],"deviceId":str(uuid.uuid4()),"deviceName":"CI fixture"})
d=call("/watch/v1/dashboard",token=credential["deviceToken"])
items={x["id"]:x for g in d["groups"] for x in g["items"]}
assert all(items[i]["available"] for i in ["cpu","mem","gateway"])
assert not any(x["risk"]!="readonly" for x in items.values())
admin("revoke","--device",credential["deviceId"])
try:
 call("/watch/v1/dashboard",token=credential["deviceToken"])
 raise AssertionError("revoked token accepted")
except urllib.error.HTTPError as e:assert e.code==401
print("Native binary, socket, pairing, read-only metrics and revocation smoke passed")
PY
"$project/cmd/main" stop
rc=0; "$project/cmd/main" status || rc=$?
test "$rc" = 3
"$project/cmd/upgrade_callback"
"$project/cmd/main" start
"$project/cmd/main" status
"$project/cmd/main" stop
test -f "$TRIM_PKGVAR/watch-gateway/watch-gateway.db"
echo 'Native install/start/stop/restart/upgrade lifecycle smoke passed'
