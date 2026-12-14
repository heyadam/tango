#!/usr/bin/env python3
"""Exercise the built papertool on a Mac with Metal. No timing thresholds."""
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
TOOL = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / ".build/debug/papertool"


def profile(*arguments, valid=True):
    result = subprocess.run([TOOL, "profile", *arguments], cwd=ROOT, text=True, capture_output=True)
    assert (result.returncode == 0) == valid, (arguments, result.stderr, result.stdout)
    if valid:
        assert "failed assertion" not in result.stderr.lower() and "validation error" not in result.stderr.lower(), result.stderr
        return json.loads(result.stdout)


def check(scene, feature, view, size):
    with TemporaryDirectory() as folder:
        report = profile(scene, "--compare", feature, "--view", view, "--capture", folder,
                         "--scale", "1", "--runs", "1", "--warmup", "2", "--frames", "4", "--frame", "2")
        assert report["schemaVersion"] == 1
        assert report == json.loads((Path(folder) / "profile.json").read_text())
        assert report["comparison"] == feature
        a, b = report["runs"]
        assert [a["variant"], b["variant"]] == ["baseline", "changed"]
        for run in (a, b):
            assert run["completed"] == run["frameMS"]["count"] == 4
            assert run["frameMS"]["p95"] >= run["frameMS"]["p50"] > 0
            assert sum(run["counters"].values()) == 4
            assert run["failed"] == run["cached"] == run["unchanged"] == run["skipped"] == 0
            assert run["refinementPasses"] == (5 if scene == "RayRoom" else 0)
        assert report["pairedFrameDeltaMS"] == [b["frameMS"]["p50"] - a["frameMS"]["p50"]]
        if feature == "rays":
            assert b["lastScene"]["effectiveQuality"] == "Off"
        normal, debug = report["captures"]
        assert normal["index"] == debug["index"] == 2
        assert (normal["scene"]["outputWidth"], normal["scene"]["outputHeight"]) == size
        assert normal["view"] == "normal" and not normal["unavailable"]
        assert debug["view"] == view
        original = (Path(folder) / normal["image"]).read_bytes()
        assert original.startswith(b"\x89PNG")
        if scene == "Cloudline":
            assert any("opaque" in reason for reason in debug["unavailable"])
            assert "image" not in debug
        elif debug["unavailable"]:
            assert view == "history", debug["unavailable"]  # Temporal fallback on unsupported Macs.
            assert "image" not in debug
        else:
            assert (Path(folder) / debug["image"]).read_bytes() != original
        print(scene, feature, debug["unavailable"] or "OK")


check("RayRoom", "shadows", "shadows", (960, 640))
check("Midnight", "rays", "history", (900, 600))
check("Cloudline", "clouds", "depth", (402, 874))
for feature in ("hud", "counters"):
    data = profile("Midnight", "--compare", feature, "--scale", "1", "--runs", "2", "--warmup", "2", "--frames", "4")
    assert [r["variant"] for r in data["runs"]] == ["baseline", "changed", "changed", "baseline"]
    assert len(data["pairedFrameDeltaPercent"]) == 2
    baseline, enabled = data["runs"][:2]
    if feature == "hud":
        assert baseline["hudUpdates"] == 0 and enabled["hudUpdates"] > 0
    else:
        assert baseline["counters"] == {"off": 4} and "off" not in enabled["counters"]
    print(feature, "OK")

profile("Cloudline", "--compare", "rays", "--runs", "1", "--warmup", "1", "--frames", "2", valid=False)
profile("Midnight", "--frames", "0", valid=False)
profile("Midnight", "--view", "depth", valid=False)
with TemporaryDirectory() as folder:
    profile("Midnight", "--capture", folder, "--frames", "1", "--frame", "1", valid=False)
