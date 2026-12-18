#!/usr/bin/env python3
"""Local Metal regression suite. See docs/scene-regression.md."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
SCENES = ("RayRoom", "Midnight", "Cloudline", "MountainDrive", "MaterialStudy", "Breakwater", "Bonsai")
ENVIRONMENT = ("device", "os", "configuration", "scale", "warmup", "frames")


def save(path, data):
    path.write_text(json.dumps(data, sort_keys=True, indent=2, allow_nan=False) + "\n")


def fingerprint(path):
    digest = hashlib.sha256()
    for asset in sorted(path.rglob("*")):
        if asset.is_file() and not asset.name.startswith("."):
            digest.update(str(asset.relative_to(path)).encode())
            digest.update(hashlib.sha256(asset.read_bytes()).digest())
    return digest.hexdigest()


def record(args):
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", args.label):
        raise ValueError("Use a short filename for the label")
    if len(set(args.scenes)) != len(args.scenes):
        raise ValueError("Choose each scene only once")
    if args.frames < 25:
        raise ValueError("At least 25 frames are required to reach the camera cut")
    args.root.mkdir(parents=True, exist_ok=True)
    settings = {
        "machine": subprocess.check_output(["sysctl", "-n", "hw.model", "hw.memsize"], text=True).split(),
        "runs": args.runs,
        "validation": os.environ.get("MTL_DEBUG_LAYER", "0"),
    }
    manifest = {"schemaVersion": 1, "settings": settings, "revision": args.revision, "scenes": {}}
    with TemporaryDirectory(dir=args.root) as temp:
        batch = Path(temp) / "batch"
        for scene in args.scenes:
            print("Recording", scene, flush=True)
            doc = f"Examples/{scene}.tango"
            if scene != "Breakwater":
                doc = ".build/scene-studies/" + doc
                if not (ROOT / doc).is_dir():
                    raise ValueError("Run scripts/scene-studies.sh to install optional regression scenes")
            folder = batch / scene
            folder.mkdir(parents=True)
            index = args.frames // 2 if scene in ("Cloudline", "Midnight") else 24
            run = subprocess.run([
                "/usr/bin/time", "-l", args.tool, "profile", doc, "--capture", folder, "--frame", str(index),
                "--scale", str(args.scale), "--warmup", str(args.warmup), "--frames", str(args.frames),
                "--runs", str(args.runs), "--revision", args.revision,
            ], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
            if not (folder / "profile.json").exists():
                raise ValueError(f"{scene} did not produce a profile. {run.stderr}")
            report = json.loads((folder / "profile.json").read_text())
            env = {key: report[key] for key in ENVIRONMENT}
            if any(settings.get(k, v) != v for k, v in env.items()):
                raise ValueError("Device or configuration changed during recording")
            settings.update(env)
            memory = re.search(r"(\d+)\s+maximum resident set size", run.stderr)
            entry = {"fixture": fingerprint(ROOT / doc), "exit": run.returncode, "index": index}
            if memory:
                entry["peakRSSBytes"] = int(memory.group(1))
            if run.returncode:
                (folder / "failure.log").write_text(run.stderr)
            manifest["scenes"][scene] = entry
            subprocess.run([args.tool, "viewer", doc, folder / "still.png"], cwd=ROOT, check=True,
                           stdout=subprocess.DEVNULL)
        key = hashlib.sha256(json.dumps(settings, sort_keys=True).encode()).hexdigest()[:16]
        dest = args.root / f"{settings['configuration']}-{key}" / args.label
        dest.parent.mkdir(exist_ok=True)
        if dest.exists():
            raise ValueError(f"Run already exists at {dest}")
        save(batch / "manifest.json", manifest)
        batch.rename(dest)
        print(dest)
        return int(any(entry["exit"] for entry in manifest["scenes"].values()))


def load_suite(folder):
    suite = json.loads((folder / "manifest.json").read_text())
    settings = suite["settings"]
    if suite["schemaVersion"] != 1 or not suite["scenes"] or suite["scenes"].keys() - set(SCENES):
        raise ValueError(f"Invalid regression manifest in {folder}")
    for scene, entry in suite["scenes"].items():
        profile = json.loads((folder / scene / "profile.json").read_text())
        if (profile["schemaVersion"] != 1 or profile["document"] not in (f"Examples/{scene}.tango", f".build/scene-studies/Examples/{scene}.tango")
                or profile["revision"] != suite["revision"] or profile.get("comparison")
                or any(profile[k] != settings[k] for k in ENVIRONMENT)
                or len(profile["runs"]) != settings["runs"] or settings["runs"] < 1):
            raise ValueError(f"Inconsistent {scene} profile in {folder}")
        capture, = profile["captures"]
        if (capture["index"] != entry["index"] or capture["view"] != "normal" or capture["unavailable"]
                or Path(capture["image"]).name != capture["image"]):
            raise ValueError(f"Missing normal capture for {scene} in {folder}")
        entry["profile"] = profile
    return suite


def summarize(entry):
    report = entry["profile"]
    runs = report["runs"]
    failures = []
    if entry["exit"]:
        failures.append(f"profiler exit {entry['exit']}")
    for key in ("failed", "cached", "skipped", "unchanged"):
        count = sum(r[key] for r in runs)
        if count:
            failures.append(f"{count} {key} frame" + ("" if count == 1 else "s"))
    if any(r["completed"] != report["frames"] or r.get("frameMS", {}).get("count") != report["frames"] for r in runs):
        failures.append("incomplete run")
    if any(r["missingTimestamps"] or r.get("gpuMS", {}).get("count") != report["frames"] for r in runs):
        failures.append("incomplete GPU timing")
    if failures:
        return {}, failures
    values = {"targetBytes": [r["lastScene"]["targetBytes"] for r in runs]}
    if "peakRSSBytes" in entry:
        values["peakRSSBytes"] = [entry["peakRSSBytes"]]
    if all("refinementMS" in r for r in runs):
        values["refinementMS"] = [r["refinementMS"] for r in runs]
    for key in ("frameMS", "gpuMS", "submissionMS", "tickMS"):
        if all(r.get(key, {}).get("count") == report["frames"] for r in runs):
            for p in ("p50", "p95"):
                values[f"{key}.{p}"] = [r[key][p] for r in runs]
    return values, []


def trend(a, b):
    start, end = median(a), median(b)
    return {"baseline": a, "candidate": b, "delta": end - start,
            "percent": 100 * (end - start) / start if start else None}


def compare_scene(args, scene, a, b, tool):
    if (a["fixture"], a["index"], a["profile"]["replay"]) != (b["fixture"], b["index"], b["profile"]["replay"]):
        raise ValueError(f"Fixture or scenario changed for {scene}. Record a matching baseline.")
    baseline, invalid = summarize(a)
    if invalid:
        raise ValueError(f"Unusable {scene} baseline. {', '.join(invalid)}")
    candidate, findings = summarize(b)
    trends = {k: trend(v, candidate[k]) for k, v in baseline.items() if k in candidate}
    if not findings:
        for key in ("frameMS.p50", "gpuMS.p50", "refinementMS", "targetBytes"):
            if key in baseline and key not in trends:
                findings.append(f"lost {key} measurement")
            elif key in trends:
                value = trends[key]
                floor = 1_048_576 if key == "targetBytes" else 0.25
                if value["delta"] > floor and (value["percent"] is None or value["percent"] > args.percent):
                    findings.append(f"{key} increase")
    left, right = a["profile"]["captures"][0], b["profile"]["captures"][0]
    # Capture and timed frames run in different hosts. A valid capture
    # alone cannot establish which quality the measured run actually used.
    pairs = [(left["scene"], right["scene"])]
    if candidate:
        pairs.extend((x["lastScene"], y["lastScene"])
                     for x, y in zip(a["profile"]["runs"], b["profile"]["runs"]))
    for key in ("width", "height", "outputWidth", "outputHeight", "sampleCount",
                "requestedQuality", "effectiveQuality", "requestedTemporal", "effectiveTemporal", "fallbackReason"):
        if any(old.get(key) != new.get(key) for old, new in pairs):
            findings.append(f"changed {key}")
    images = {}
    motion = "motion" if scene in ("Midnight", "Cloudline") else "cut"
    for label, first, second in ((motion, left["image"], right["image"]), ("still", "still.png", "still.png")):
        heatmap = args.out / f"{scene}-{label}.png"
        original, actual = args.baseline / scene / first, args.candidate / scene / second
        diff = json.loads(subprocess.check_output([tool, original, actual, heatmap]))
        if diff.get("sizeMismatch") or diff["changedPercent"] > args.pixels:
            findings.append(f"{label} image changed")
        if heatmap.exists():
            diff["heatmap"] = heatmap.name
        diff["baseline"] = os.path.relpath(original, args.out)
        diff["candidate"] = os.path.relpath(actual, args.out)
        images[label] = diff
    return {"trends": trends, "images": images, "findings": findings}


def markdown(report):
    config = report["settings"]
    lines = ["# Scene regression report", "",
             f"{config['device']} · {config['configuration']} · {config['scale']}× · "
             f"{config['runs']} runs of {config['frames']} frames after {config['warmup']} warmup frames", "",
             f"Comparing `{report['baseline']}` with `{report['candidate']}`", "",
             "| Scene | Frame p50 (ms) | Frame p95 (ms) | GPU p50 (ms) | Target MiB | Peak RSS MiB | Review |",
             "| --- | --- | --- | --- | --- | --- | --- |"]
    for name, item in report["scenes"].items():
        row = [name]
        for key in ("frameMS.p50", "frameMS.p95", "gpuMS.p50", "targetBytes", "peakRSSBytes"):
            value = item["trends"].get(key)
            scale = 1048576 if key.endswith("Bytes") else 1
            row.append(" → ".join(f"{median(value[side])/scale:.2f}" for side in ("baseline", "candidate"))
                       if value else "—")
        row.append(", ".join(item["findings"]) or "OK")
        lines.append("| " + " | ".join(row) + " |")
    lines.extend(["", "## Comparison images", ""])
    for name, item in report["scenes"].items():
        for label, diff in item["images"].items():
            links = " · ".join(f"[{key}](<{diff[key]}>)" for key in ("baseline", "candidate", "heatmap") if key in diff)
            delta = "size changed" if diff.get("sizeMismatch") else f"{diff['changedPercent']:.4f}% changed"
            lines.append(f"- {name} {label} · {delta} · {links}")
    return "\n".join(lines) + "\n"


def compare(args):
    a, b = load_suite(args.baseline), load_suite(args.candidate)
    if a["settings"] != b["settings"] or a["scenes"].keys() != b["scenes"].keys():
        raise ValueError("Hardware, configuration or scene set mismatch")
    if not (0 <= args.percent <= 1000 and 0 <= args.pixels <= 100):
        raise ValueError("Invalid thresholds")
    args.out.mkdir(parents=True, exist_ok=False)
    report = {"schemaVersion": 1, "baseline": a["revision"], "candidate": b["revision"], "settings": a["settings"],
              "thresholdPercent": args.percent, "thresholdChangedPixelsPercent": args.pixels, "scenes": {}}
    with TemporaryDirectory() as temp:
        tool = Path(temp) / "scene-diff"
        subprocess.run(["swiftc", "-O", ROOT / "scripts/scene-diff.swift", "-o", tool], check=True)
        for name, entry in a["scenes"].items():
            report["scenes"][name] = compare_scene(args, name, entry, b["scenes"][name], tool)
    save(args.out / "comparison.json", report)
    (args.out / "report.md").write_text(markdown(report))
    print(args.out / "report.md")
    return int(any(r["findings"] for r in report["scenes"].values()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    capture = commands.add_parser("record")
    capture.add_argument("label")
    capture.add_argument("--tool", type=Path, default=ROOT / ".build/release/papertool")
    capture.add_argument("--root", type=Path, default=ROOT / ".build/scene-regression")
    capture.add_argument("--revision", required=True)
    capture.add_argument("--runs", default=3, type=int)
    capture.add_argument("--frames", default=90, type=int)
    capture.add_argument("--warmup", default=10, type=int)
    capture.add_argument("--scale", default=2, type=int, choices=(1, 2))
    capture.add_argument("--scenes", nargs="+", choices=SCENES, default=SCENES)
    check = commands.add_parser("compare")
    check.add_argument("baseline", type=Path)
    check.add_argument("candidate", type=Path)
    check.add_argument("--out", required=True, type=Path)
    check.add_argument("--percent", type=float, default=15.0)
    check.add_argument("--pixels", type=float, default=0.1)
    args = parser.parse_args()
    if args.command == "record":
        args.root, args.tool = args.root.resolve(), args.tool.resolve()
        return record(args)
    return compare(args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"Regression suite failed. {error}")
