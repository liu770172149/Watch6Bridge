"""Run portable protocol checks on the actual .ets sources, not an ArkTS build."""
from pathlib import Path
import shutil
import subprocess
import tempfile

watch = Path(__file__).resolve().parents[1]
paths = [
    "MusicSourceProvider.ets",
    "jellyfin/JellyfinStreamProvider.ets",
    "synology/SynologyApiDiscovery.ets",
    "synology/SynologyProtocol.ets",
    "../common/PlaybackIntent.ets",
    "../common/QueueState.ets",
    "../common/QueuePage.ets",
    "../common/SavedLoginPolicy.ets",
    "../common/PlaybackTimeline.ets",
]
with tempfile.TemporaryDirectory() as d:
    root = Path(d)
    for name in paths:
        dst = (root / "sources" / name).with_suffix(".ts")
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(watch / "entry/src/main/ets/sources" / name, dst)
    shutil.copyfile(watch / "tests/protocol.test.ts", root / "protocol.test.ts")
    subprocess.run(["tsc", "--strict", "--target", "ES2020", "--module", "commonjs",
                    "--outDir", "out", "protocol.test.ts"], cwd=root, check=True)
    subprocess.run(["node", "out/protocol.test.js"], cwd=root, check=True)
