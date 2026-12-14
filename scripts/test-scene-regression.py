#!/usr/bin/env python3
"""Exercise real Metal replays with controlled faults in temporary copies of the reports."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
TOOL = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / ".build/debug/papertool"
SUITE = ROOT / "scripts/scene-regression.py"


def update(path, mutate):
    value = json.loads(path.read_text())
    mutate(value)
    path.write_text(json.dumps(value))


def compare(output, expected=0):
    result = subprocess.run([sys.executable, SUITE, "compare", baseline, candidate, "--out", temp / output],
                            cwd=ROOT, capture_output=True, text=True)
    assert result.returncode == expected, result.stderr
    return result


def slow(profile):
    for percentile in ("p50", "p95"):
        profile["runs"][0]["frameMS"][percentile] *= 3
    profile["runs"][0]["lastScene"]["targetBytes"] *= 2


with TemporaryDirectory() as folder:
    temp = Path(folder)
    subprocess.run([sys.executable, SUITE, "record", "baseline", "--root", temp, "--tool", TOOL,
                    "--revision", "test", "--runs", "1", "--scale", "1", "--frames", "25", "--warmup", "2",
                    "--scenes", "RayRoom", "Midnight", "Breakwater"], check=True, cwd=ROOT)
    baseline, = temp.glob("*/baseline")
    candidate = temp / "candidate"
    shutil.copytree(baseline, candidate)
    compare("same")
    same = json.loads((temp / "same/comparison.json").read_text())
    assert all(not scene["findings"] for scene in same["scenes"].values())

    # The separate capture may be valid even if a timed pass fell back.
    update(candidate / "RayRoom/profile.json",
           lambda p: p["runs"][0]["lastScene"].update(effectiveQuality="Off"))
    update(candidate / "Midnight/profile.json", lambda p: p["runs"][0].update(missingTimestamps=1))
    compare("partial", expected=1)
    partial = json.loads((temp / "partial/comparison.json").read_text())["scenes"]
    assert "changed effectiveQuality" in partial["RayRoom"]["findings"]
    assert "incomplete GPU timing" in partial["Midnight"]["findings"]
    assert not partial["Midnight"]["trends"]
    for scene in ["RayRoom", "Midnight"]:
        shutil.copyfile(baseline / scene / "profile.json", candidate / scene / "profile.json")

    # Replace the first frame after the cut with the real preceding frame.
    old = temp / "previous"
    subprocess.run([TOOL, "profile", "RayRoom", "--runs", "1", "--scale", "1", "--frames", "25",
                    "--warmup", "2", "--capture", old, "--frame", "23"], check=True, cwd=ROOT,
                   stdout=subprocess.DEVNULL)
    shutil.copyfile(old / "RayRoom-23-normal.png", candidate / "RayRoom/RayRoom-24-normal.png")
    update(candidate / "Midnight/profile.json", slow)
    update(candidate / "Breakwater/profile.json", lambda p: p["runs"][0].update(failed=1, completed=24))
    compare("faults", expected=1)
    scenes = json.loads((temp / "faults/comparison.json").read_text())["scenes"]
    assert scenes["RayRoom"]["findings"] == ["cut image changed"]
    assert (temp / "faults/RayRoom-cut.png").is_file()
    assert set(scenes["Midnight"]["findings"]) == {"frameMS.p50 increase", "targetBytes increase"}
    assert "1 failed frame" in scenes["Breakwater"]["findings"]
    assert not scenes["Breakwater"]["trends"]
    print("Detected stale cut, slowdown, target growth and failed submission")

    # Never accept data from a different machine as a valid comparison.
    update(candidate / "manifest.json", lambda m: m["settings"].update(machine=["foreign"]))
    assert "mismatch" in compare("incompatible", expected=1).stderr
    print("Rejected mismatched hardware")
