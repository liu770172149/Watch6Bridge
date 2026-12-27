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

    # Copy real app orchestration, HTTP and persistence adapters. Only HarmonyOS boundaries are replaced.
    common_src = proto_dir.parent / "common"
    common_dst = work / "common"
    common_dst.mkdir()
    shutil.copyfile(test_file.parent / "controller_mocks/PlatformMocks.ts", common_dst / "PlatformMocks.ts")
    for name in ("AppController", "GatewayClient", "PrefsStore"):
        src = (common_src / (name + ".ets")).read_text(encoding="utf-8")
        for module in ("@kit.PerformanceAnalysisKit", "@kit.BasicServicesKit", "@kit.NetworkKit", "@kit.ArkData", "@kit.AbilityKit",
                       "./CtxHolder", "./CryptoRandom", "./CredentialStore", "./Haptics", "./NetworkMonitor"):
            src = src.replace("from '" + module + "'", "from './PlatformMocks'")
        (common_dst / (name + ".ts")).write_text(src, encoding="utf-8")
    shutil.copyfile(test_file.parent / "watch_controller.test.ts", work / "watch_controller.test.ts")

    # Exercise the real route queue with only the system boundary injected.
    monitor = (common_src / "NetworkMonitor.ets").read_text(encoding="utf-8")
    monitor = "\n".join(line for line in monitor.splitlines() if not line.startswith("import "))
    (work / "monitor.ts").write_text(monitor, encoding="utf-8")
    subprocess.run(["tsc", "--noCheck", "--target", "ES2020", "--module", "commonjs", "monitor.ts"],
                   cwd=work, check=True)
    subprocess.run(["node", str(test_file.parent / "network_monitor.test.cjs")], cwd=work, check=True)

    tsc_cmd = [
        "tsc",
        "--strict",
        "--target", "ES2020",
        "--module", "commonjs",
        "--moduleResolution", "node",
        "--outDir", "out",
        "watch_protocol.test.ts", "watch_controller.test.ts",
    ]
    subprocess.run(tsc_cmd, cwd=work, check=True)
    subprocess.run(["node", "out/watch_protocol.test.js"], cwd=work, check=True)
    subprocess.run(["node", "out/watch_controller.test.js"], cwd=work, check=True)

print("All watchhomeass portable protocol tests passed.")
