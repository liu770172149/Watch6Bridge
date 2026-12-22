#!/bin/bash
set -euo pipefail
p="$1"
for path in manifest ICON.PNG ICON_256.PNG config/privilege config/resource app/config.default.yaml app/bin/watch-gateway app/bin/watch-gateway-admin; do test -f "$p/$path"; done
for name in main install_init install_callback upgrade_init upgrade_callback uninstall_init uninstall_callback config_init config_callback; do
 test -x "$p/cmd/$name"; bash -n "$p/cmd/$name"
done
bash -n "$p/cmd/common" "$p/app/bin/watch-gateway-admin"
python3 - "$p" <<'PY'
import json, pathlib, struct, sys
p=pathlib.Path(sys.argv[1])
m=dict(line.strip().split("=",1) for line in (p/"manifest").read_text().splitlines() if line.strip() and not line.startswith("#"))
assert m["appname"]=="Watch6Gateway" and m["version"]=="0.1.0-1" and m["platform"]=="x86" and m["service_port"]=="8765" and m["source"]=="thirdparty"
v=json.loads((p/"config/privilege").read_text())
assert v["defaults"]["run-as"]=="package" and "join-groups" not in v
assert json.loads((p/"config/resource").read_text())=={}
assert not (p/"app/docker").exists() and not (p/"app/ui").exists()
for icon, size in [("ICON.PNG",64),("ICON_256.PNG",256)]:
 b=(p/icon).read_bytes()
 assert b[:8]==b"\x89PNG\r\n\x1a\n" and struct.unpack(">II",b[16:24])==(size,size)
with (p/"app/bin/watch-gateway").open("rb") as f: b=f.read(20)
assert b[:4]==b"\x7fELF" and b[4]==2 and b[5]==1 and struct.unpack("<H",b[18:20])[0]==62
print("FPK native layout and architecture verified")
PY

