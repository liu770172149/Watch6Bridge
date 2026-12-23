"""Run portable protocol and state-machine tests against actual watch .ets sources."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo_root = Path(__file__).resolve().parents[2]
proto_dir = repo_root / "watchhomeass/watch/entry/src/main/ets/protocol"
test_file = repo_root / "watchhomeass/tests/watch_protocol.test.ts"

sources = [
    "ServerUrl.ets",
    "Uuid.ets",
    "Models.ets",
    "Parser.ets",
    "StateMachine.ets",
]

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    dst_proto = work / "protocol"
    dst_proto.mkdir(parents=True, exist_ok=True)
    for name in sources:
        src = proto_dir / name
        if not src.is_file():
            raise FileNotFoundError(f"Missing protocol source: {src}")
        shutil.copyfile(src, (dst_proto / name).with_suffix(".ts"))
    shutil.copyfile(test_file, work / "watch_protocol.test.ts")

    tsc_cmd = [
        "tsc",
        "--strict",
        "--target", "ES2020",
        "--module", "commonjs",
        "--moduleResolution", "node",
        "--outDir", "out",
        "watch_protocol.test.ts",
    ]
    subprocess.run(tsc_cmd, cwd=work, check=True)
    subprocess.run(["node", "out/watch_protocol.test.js"], cwd=work, check=True)

print("All watchhomeass portable protocol tests passed.")
