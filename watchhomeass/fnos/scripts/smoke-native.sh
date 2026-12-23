#!/bin/bash
# CI-only lifecycle smoke with the real binary and synthetic fnOS env, no real HA/WOL.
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
import json, subprocess, urllib.request, urllib.error, sys, uuid, http.client, socket, copy, ipaddress, threading, http.server
bin,sock,ui=sys.argv[1:]
def admin(*args): return json.loads(subprocess.check_output([bin,"admin",args[0],"--socket",sock,*args[1:]],text=True))
def call(path,method="GET",body=None,token=None,base="http://127.0.0.1:8765"):
 data=json.dumps(body).encode() if body is not None else None
 headers={"Content-Type":"application/json"}
 if token: headers["Authorization"]="Bearer "+token
 req=urllib.request.Request(base+path,data=data,headers=headers,method=method)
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
cfg=json.loads(data)
assert cfg["ready"] and cfg["config"]["Server"]["Listen"]==":8765" and isinstance(cfg.get("lanIPs"),list)
assert uicall("/api/pair-codes","POST",{"items":["cpu"]})[0]==403
authenticated=dict(identity,**{"X-Watch-CSRF":cfg["csrf"]})
# Unconfigured HA entity list returns clean empty state.
status,data=uicall("/api/ha-entities")
assert status==200 and json.loads(data)=={"configured":False,"entities":[]}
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
# Privileged port and public IP bind must be rejected.
for bad_listen in (":80","8.8.8.8:8765"):
 bad=copy.deepcopy(fresh["config"]);bad["Server"]["Listen"]=bad_listen
 assert uicall("/api/save","POST",{"Config":bad,"Hash":fresh["hash"]},authenticated)[0]==409
# Port conflict must fail cleanly and roll back to previous working config.
busy=socket.socket(socket.AF_INET,socket.SOCK_STREAM)
busy.bind(("0.0.0.0",0))
busy.listen(1)
busy_port=busy.getsockname()[1]
try:
 bad=copy.deepcopy(fresh["config"]);bad["Server"]["Listen"]=":"+str(busy_port)
 status,data=uicall("/api/save","POST",{"Config":bad,"Hash":fresh["hash"]},authenticated)
 assert status==409,(status,data)
finally:
 busy.close()
assert call("/watch/v1/health")["ok"]
assert json.loads(uicall("/api/config")[1])["hash"]==fresh["hash"]

lanips=[i["local"] for link in json.loads(subprocess.check_output(["ip","-j","-4","addr","show"],text=True)) for i in link.get("addr_info",[]) if i.get("scope")=="global" and any(ipaddress.ip_address(i["local"]) in ipaddress.ip_network(n) for n in ["10.0.0.0/8","172.16.0.0/12","192.168.0.0/16"])]
assert lanips, "CI runner requires a private IPv4 fixture"
lan=lanips[0]
assert lan in fresh["lanIPs"], (lan, fresh["lanIPs"])
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
def lanhealth(url,headers):
 try:
  with opener.open(urllib.request.Request(url,headers=headers),timeout=5) as response:return response.status
 except urllib.error.HTTPError as e:return e.code
# Standard Lucky LAN HTTP forwarding works on default :8765 without Lucky IP or X-Forwarded-Proto.
endpoint="http://"+lan+":8765/watch/v1/health"
assert lanhealth(endpoint,{})==200
assert lanhealth(endpoint,{"X-Forwarded-Proto":"http","X-Forwarded-For":"203.0.113.8"})==403
assert lanhealth(endpoint,{"X-Forwarded-Proto":"https","X-Forwarded-For":"203.0.113.8"})==200

# Changing the forwarding port via UI switches listener cleanly without TrustedProxies.
probe_sock=socket.socket(socket.AF_INET,socket.SOCK_STREAM)
probe_sock.bind(("0.0.0.0",0))
custom_port=probe_sock.getsockname()[1]
probe_sock.close()
assert custom_port>=1024 and custom_port!=8765
new=copy.deepcopy(fresh["config"])
new["Server"]["Listen"]=":"+str(custom_port)
new["Server"]["TrustedProxies"]=[]
status,data=uicall("/api/save","POST",{"Config":new,"Hash":fresh["hash"]},authenticated)
assert status==200,(status,data)
custom_ep="http://"+lan+":"+str(custom_port)+"/watch/v1/health"
assert lanhealth(custom_ep,{})==200
assert call("/watch/v1/health",base="http://"+lan+":"+str(custom_port))["gatewayId"]==health["gatewayId"]

# Synthetic local HTTP Home Assistant fixture for /api/ha-probe and /api/ha-entities.
class HAHandler(http.server.BaseHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_GET(self):
  if self.headers.get("Authorization")!="Bearer ci-ha-token":
   self.send_response(401);self.end_headers();return
  if self.path=="/api/":
   payload=b'{"message":"API running."}'
  elif self.path=="/api/states":
   payload=json.dumps([
    {"entity_id":"lock.front","state":"locked","attributes":{"friendly_name":"前门锁"}},
    {"entity_id":"light.dead","state":"unavailable","attributes":{"friendly_name":"离线灯"}},
    {"entity_id":"light.study","state":"off","attributes":{"friendly_name":"书房灯"}},
    {"entity_id":"switch.plug","state":"on","attributes":{"friendly_name":"书桌插座","device_class":"outlet"}},
    {"entity_id":"scene.sleep","state":"unknown","attributes":{"friendly_name":"睡眠模式"}},
    {"entity_id":"sensor.temp","state":"24.5","attributes":{"friendly_name":"客厅温度","device_class":"temperature","unit_of_measurement":"°C"}}
   ],ensure_ascii=False).encode()
  else:
   self.send_response(404);self.end_headers();return
  self.send_response(200);self.send_header("Content-Type","application/json");self.end_headers();self.wfile.write(payload)
ha_srv=http.server.ThreadingHTTPServer(("127.0.0.1",0),HAHandler)
ha_port=ha_srv.server_address[1]
threading.Thread(target=ha_srv.serve_forever,daemon=True).start()
try:
 cur=json.loads(uicall("/api/config")[1])
 with_ha=copy.deepcopy(cur["config"])
 with_ha["Server"]["Listen"]=":8765"
 with_ha["HA"]["BaseURL"]="http://127.0.0.1:"+str(ha_port)
 status,data=uicall("/api/save","POST",{"Config":with_ha,"Hash":cur["hash"],"Token":"ci-ha-token"},authenticated)
 assert status==200,(status,data)
 status,data=uicall("/api/ha-probe","POST",{},authenticated)
 assert status==200,(status,data)
 status,data=uicall("/api/ha-entities")
 assert status==200,(status,data)
 res=json.loads(data)
 assert res["configured"] is True and len(res["entities"])==5, res
 ids=[x["entityId"] for x in res["entities"]]
 assert "lock.front" not in ids and ids[-1]=="light.dead" and res["entities"][-1]["stateLabel"]=="不可用"
 temp=[x for x in res["entities"] if x["entityId"]=="sensor.temp"][0]
 assert temp["classLabel"]=="温度" and "24.5 °C" in temp["description"] and temp["suggestedIcon"]=="temp"
 # Restore clean config without synthetic localhost HA URL before upgrade check.
 cur2=json.loads(uicall("/api/config")[1])
 status,data=uicall("/api/save","POST",{"Config":fresh["config"],"Hash":cur2["hash"]},authenticated)
 assert status==200,(status,data)
finally:
 ha_srv.shutdown();ha_srv.server_close()

assert call("/watch/v1/health")["gatewayId"]==health["gatewayId"]
print("Custom LAN forwarding port and HA Chinese entity listing verified")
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
