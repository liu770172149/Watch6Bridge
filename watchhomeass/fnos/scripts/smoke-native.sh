#!/bin/bash
# CI-only lifecycle smoke with the real binary and synthetic fnOS env, no HA/WOL.
set -euo pipefail
project="$(realpath "$1")"
run="$(mktemp -d)"
export TRIM_APPDEST="$project/app" TRIM_PKGETC="$run/etc" TRIM_PKGVAR="$run/var" TRIM_TEMP_LOGFILE="$run/error.log"
mkdir -p "$TRIM_PKGETC" "$TRIM_PKGVAR/watch-gateway"
chmod 700 "$TRIM_PKGVAR/watch-gateway"
# Simulate a previously installed M1 config, not a fresh empty application.
install -m 0600 "$project/app/config.default.yaml" "$TRIM_PKGETC/config.yaml"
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
ui="$TRIM_APPDEST/app.sock"
test "$(stat -c %a "$ui")" = 600
test "$(cat "$TRIM_PKGETC/storage.path")" = "$TRIM_PKGVAR/watch-gateway"
test -f "$TRIM_PKGVAR/watch-gateway/config.yaml"
python3 - "$bin" "$sock" "$ui" <<'PY'
import json, subprocess, urllib.request, urllib.error, sys, uuid, http.client, socket, copy, tempfile, pathlib, ipaddress
bin,sock,ui=sys.argv[1:]
def admin(*args): return json.loads(subprocess.check_output([bin,"admin",args[0],"--socket",sock,*args[1:]],text=True))
def call(path,method="GET",body=None,token=None):
 data=json.dumps(body).encode() if body is not None else None
 headers={"Content-Type":"application/json"}
 if token: headers["Authorization"]="Bearer "+token
 req=urllib.request.Request("http://127.0.0.1:8765"+path,data=data,headers=headers,method=method)
 with urllib.request.urlopen(req,timeout=5) as r:return json.load(r)
health=call("/watch/v1/health")
assert health["ok"]
class UnixHTTP(http.client.HTTPConnection):
 def connect(self):
  self.sock=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
  self.sock.settimeout(75)
  self.sock.connect(ui)
prefix="/app/Watch6Gateway"
identity={"X-Trim-Isadmin":"true","X-Trim-Userid":"1000","X-Trim-Username":"admin"}
def uicall(path,method="GET",body=None,headers=None):
 conn=UnixHTTP("localhost",timeout=75)
 h=dict(identity if headers is None else headers)
 if body is not None:h["Content-Type"]="application/json"
 conn.request(method,prefix+path,json.dumps(body).encode() if body is not None else None,h)
 r=conn.getresponse()
 b=r.read()
 conn.close()
 return r.status,b
assert uicall("",headers={})[0]==403
assert uicall("/api/config",headers={"X-Trim-Isadmin":"false","X-Trim-Userid":"1001"})[0]==403
assert uicall("/api/config",headers={"X-Trim-Isadmin":"true"})[0]==403
assert b"WATCH 6" in uicall("")[1]
assert b"async function api" in uicall("/ui.js")[1]
status,data=uicall("/api/config")
assert status==200
cfg=json.loads(data);assert cfg["ready"] and cfg["config"]["Server"]["Listen"]=="127.0.0.1:8765"
assert uicall("/api/pair-codes","POST",{"items":["cpu"]})[0]==403
authenticated=dict(identity,**{"X-Watch-CSRF":cfg["csrf"]})
# Actual UI endpoints, not an alternate public management API.
try:
 call(prefix+"/api/config")
except urllib.error.HTTPError as e:assert e.code==404
else:raise AssertionError("management mounted on public port")

status,data=uicall("/api/pair-codes","POST",{"items":["cpu","mem","gateway"]},authenticated)
assert status==200
pair=json.loads(data)
credential=call("/watch/v1/pair","POST",{"pairCode":pair["pairCode"],"deviceId":str(uuid.uuid4()),"deviceName":"CI fixture"})
d=call("/watch/v1/dashboard",token=credential["deviceToken"])
items={x["id"]:x for g in d["groups"] for x in g["items"]}
assert all(items[i]["available"] for i in ["cpu","mem","gateway"])
assert not any(x["risk"]!="readonly" for x in items.values())
status,data=uicall("/api/devices")
assert status==200 and credential["deviceId"] in data.decode()
new=copy.deepcopy(cfg["config"])
new["Groups"][0]["Title"]="更新后的飞牛状态"
new["Server"]["PairTTL"]=90
# No private certificate/token is returned by configuration read.
assert "PrivateKey" not in cfg and "Token" not in cfg
request={"Config":new,"Hash":cfg["hash"]}
status,data=uicall("/api/save","POST",request,authenticated)
assert status==200,(status,data)
status,data=uicall("/api/config")
fresh=json.loads(data);assert fresh["config"]["Groups"][0]["Title"]=="更新后的飞牛状态"
assert call("/watch/v1/health")["gatewayId"]==health["gatewayId"]
assert call("/watch/v1/dashboard",token=credential["deviceToken"])
assert uicall("/api/save","POST",request,authenticated)[0]==409 # stale browser
bad=copy.deepcopy(fresh["config"]);bad["Server"]["Listen"]="0.0.0.0:8765"
assert uicall("/api/save","POST",{"Config":bad,"Hash":fresh["hash"]},authenticated)[0]==409
# A structurally valid TLS config with an unassigned bind address must not
# strand the web UI or replace the working configuration.
with tempfile.TemporaryDirectory() as td:
 cert=pathlib.Path(td)/"cert.pem";key=pathlib.Path(td)/"key.pem"
 subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1","-subj","/CN=unused","-keyout",str(key),"-out",str(cert)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 bad=copy.deepcopy(fresh["config"]);bad["Server"]["Listen"]="192.168.255.253:8765";bad["Server"]["TrustedProxies"]=["192.168.255.254/32"]
 status,data=uicall("/api/save","POST",{"Config":bad,"Hash":fresh["hash"],"Certificate":cert.read_text(),"PrivateKey":key.read_text()},authenticated)
 assert status==409,(status,data)
assert call("/watch/v1/health")["ok"]
assert json.loads(uicall("/api/config")[1])["hash"]==fresh["hash"]
lanips=[i["local"] for link in json.loads(subprocess.check_output(["ip","-j","-4","addr","show"],text=True)) for i in link.get("addr_info",[]) if i.get("scope")=="global" and any(ipaddress.ip_address(i["local"]) in ipaddress.ip_network(n) for n in ["10.0.0.0/8","172.16.0.0/12","192.168.0.0/16"])]
assert lanips, "CI runner requires a private IPv4 fixture"
lan=lanips[0]
new=copy.deepcopy(fresh["config"])
new["Server"]["Listen"]=lan+":8765"
new["Server"]["TrustedProxies"]=[lan+"/32"]
status,data=uicall("/api/save","POST",{"Config":new,"Hash":fresh["hash"]},authenticated)
assert status==200,(status,data)
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
endpoint="http://"+lan+":8765/watch/v1/health"
def lanhealth(headers):
 try:
  with opener.open(urllib.request.Request(endpoint,headers=headers),timeout=5) as response:return response.status
 except urllib.error.HTTPError as e:return e.code
assert lanhealth({})==403
assert lanhealth({"X-Forwarded-Proto":"http","X-Forwarded-For":"203.0.113.8"})==403
assert lanhealth({"X-Forwarded-Proto":"https","X-Forwarded-For":"203.0.113.8"})==200
lanconfig=json.loads(uicall("/api/config")[1])
assert not lanconfig["config"]["Server"]["TLSCert"]
status,data=uicall("/api/save","POST",{"Config":fresh["config"],"Hash":lanconfig["hash"]},authenticated)
assert status==200,(status,data)
assert call("/watch/v1/health")["gatewayId"]==health["gatewayId"]
print("Private HTTP reverse-proxy listener with HTTPS attestation verified")
assert uicall("/api/devices/"+credential["deviceId"]+"/grant","POST",{"items":["cpu"]},authenticated)[0]==200
assert uicall("/api/devices/"+credential["deviceId"]+"/revoke","POST",{},authenticated)[0]==200
try:
 call("/watch/v1/dashboard",token=credential["deviceToken"])
 raise AssertionError("revoked token accepted")
except urllib.error.HTTPError as e:assert e.code==401
print("Native UI auth, CSRF, pairing, settings, rollback, device grant and revocation smoke passed")
PY
"$project/cmd/main" stop
rc=0; "$project/cmd/main" status || rc=$?
test "$rc" = 3
"$project/cmd/upgrade_callback"
"$project/cmd/main" start
"$project/cmd/main" status
"$project/cmd/main" stop
test -f "$TRIM_PKGVAR/watch-gateway/watch-gateway.db"
grep -q "更新后的飞牛状态" "$TRIM_PKGVAR/watch-gateway/config.yaml"
test -f "$TRIM_PKGETC/config.yaml" # legacy config preserved
echo 'Native install/start/stop/restart/upgrade lifecycle smoke passed'
