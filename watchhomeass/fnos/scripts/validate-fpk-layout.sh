#!/bin/bash
set -euo pipefail
[[ $# == 2 ]] || { echo 'usage: validate-fpk-layout.sh <project> <expected-version>' >&2; exit 2; }
p="$1"; version="$2"
for path in manifest ICON.PNG ICON_256.PNG config/privilege config/resource app/config.default.yaml app/bin/watch-gateway app/bin/watch-gateway-admin; do test -f "$p/$path"; done
for name in main install_init install_callback upgrade_init upgrade_callback uninstall_init uninstall_callback config_init config_callback; do
 test -x "$p/cmd/$name"; bash -n "$p/cmd/$name"
done
bash -n "$p/cmd/common" "$p/app/bin/watch-gateway-admin"
python3 - "$p" "$version" <<'PY'
import json, pathlib, re, struct, sys
p=pathlib.Path(sys.argv[1])
m=dict(line.strip().split("=",1) for line in (p/"manifest").read_text().splitlines() if line.strip() and not line.startswith("#"))
assert m["appname"]=="Watch6Gateway" and m["version"]==sys.argv[2] and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+-[0-9]+", m["version"]) and m["platform"]=="x86" and m["service_port"]=="8765" and m["source"]=="thirdparty"
v=json.loads((p/"config/privilege").read_text())
assert v["defaults"]["run-as"]=="package" and "join-groups" not in v
assert json.loads((p/"config/resource").read_text())=={}
assert not (p/"app/docker").exists()
assert m["desktop_applaunchname"]=="Watch6Gateway.main"
entry=json.loads((p/"app/ui/config").read_text())[".url"]["Watch6Gateway.main"]
assert entry["gatewaySocket"]=="app.sock" and entry["gatewayPrefix"]=="/app/Watch6Gateway" and entry["allUsers"] is False
for name in ("install","upgrade"):
 assert json.loads((p/"wizard"/name).read_text())[0]["items"][0]["field"]=="wizard_storage_mode"
for icon in ("icon_64.png","icon_256.png"): assert (p/"app/ui/images"/icon).is_file()
for icon, size in [("ICON.PNG",64),("ICON_256.PNG",256)]:
 b=(p/icon).read_bytes()
 assert b[:8]==b"\x89PNG\r\n\x1a\n" and struct.unpack(">II",b[16:24])==(size,size)
with (p/"app/bin/watch-gateway").open("rb") as f: b=f.read(20)
assert b[:4]==b"\x7fELF" and b[4]==2 and b[5]==1 and struct.unpack("<H",b[18:20])[0]==62
print("FPK native layout and architecture verified")
PY
