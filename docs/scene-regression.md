# Comparing renderer revisions

This local suite supports the inspection workflow in product spec §§7.8 and 8 and milestone 3 of the [renderer debugger plan](3d-renderer-debugger-plan.md). It runs the [papertool profiler](scene-profile.md) on a Mac with Metal and uses Swift, ImageIO and the Python 3 standard library. GPU timings are sensitive to system load. Keep these runs off mandatory shared CI.

## Record and compare

[Install the optional studies](scene-profile.md#optional-studies). From the repository root, build the baseline revision and record a labeled run. Run each command on a quiet machine. Keep display settings, power mode and other GPU workloads consistent.

```sh
swift build -c release --product papertool
scripts/scene-regression.py record before --revision "$(git describe --always --dirty)"
```

Build the candidate revision and repeat. Each command prints the directory containing the run. Use those directories in the comparison. These globs assume one matching directory per label.

```sh
swift build -c release --product papertool
scripts/scene-regression.py record after --revision "$(git describe --always --dirty)"
scripts/scene-regression.py compare .build/scene-regression/*/before .build/scene-regression/*/after \
  --out .build/scene-regression/review
```

For a quick check of a subset use the same options on both runs.

```sh
scripts/scene-regression.py record smoke --revision "$(git describe --always --dirty)" \
  --tool .build/debug/papertool --scale 1 --runs 2 --warmup 4 --frames 32 --scenes RayRoom Midnight Cloudline
```

The default is three runs per scene at 2×, with 10 warmup frames followed by 90 measured frames per run. Use at least 25 measured frames to include the cut. Each scene has an instrumented motion profile, a separate replayed image and a fresh 2× Viewer snapshot of the authored initial state. The Viewer snapshot has a margin and can differ in quality from the moving preview. Compare each image to its counterpart across revisions.

| Documents in Examples | Replay image |
| --- | --- |
| RayRoom | Interactive quality, pan and reverse, frame 24 at the cut |
| Midnight | Midpoint of easing rain after the tap |
| Cloudline | Midpoint of the forecast animation |
| MountainDrive, MaterialStudy, Breakwater, Bonsai | Authored quality, same camera script and cut as Ray Room |

The Bonsai fixture is the archived `.build/scene-studies/Examples/Bonsai.tango`. Breakwater comes from the tracked `Examples/` directory. The suite does not invoke an agent to regenerate it.

## Baselines and reports

Use `--root` to keep runs outside the default `.build/scene-regression` folder. A configuration hash separates hardware model, physical memory, GPU name, OS build, build configuration, Metal validation flag, scale and replay counts. A label identifies an immutable run inside that directory. Supply the revision of the actual executable with `--revision`. The suite rejects a mismatched configuration, scene list, replay description, capture index or fixture content hash. Record a new matching baseline when the fixture changes.

Open `report.md` for the review table and links to original images and amplified differences. Keep both run directories alongside the report. `comparison.json` contains the per-run values, deltas, review thresholds and reasons for each finding. Both it and the run manifest use schema version 1. Each scene keeps its raw `profile.json`, including stage timings and counter availability.

- Times are medians of each run's reported p50 or p95. The JSON includes CPU tick and submission times and separate refinement time when available. GPU percentiles require a valid timestamp for every measured frame. Missing GPU timestamps invalidate the timing comparison. Quality, resolution, sample count and fallback checks compare both the replayed capture and the final measured scene of each run.
- `targetBytes` measures scene render targets at each run's last accepted frame. Peak resident bytes come from macOS `/usr/bin/time -l` for the whole profiling process, including capture, where available. RSS trends are advisory. Neither measure describes total GPU residency or proves the presence of a leak.
- By default, an increase over 15% (`--percent`) needs review when it also exceeds 0.25 ms for frame p50, GPU p50 or still refinement, or 1 MiB for targets. These are local screening thresholds. Repeat suspect runs and check raw variability before attributing a slowdown to code.
- Images are decoded into premultiplied sRGB RGBA. Each pixel uses the largest absolute byte difference across its channels. Differences over 4 count as changed. More than 0.1% changed pixels (`--pixels`) or different dimensions trigger review. The heatmap amplifies any nonzero delta, including those below the review threshold. Image differences locate a change but cannot distinguish stale history from intentional shading changes.
- A failed, skipped, cached, unchanged or incomplete run cannot serve as a baseline. In a candidate it triggers a finding and suppresses timing comparisons for that scene. A nonzero profiler exit with a written profile preserves the failure log and run. A missing profile stops the suite. Review findings cause a nonzero exit after writing the comparison. Recording and comparison both require unused output names.

## Verification

Run `scripts/test-scene-regression.py .build/debug/papertool` on a Metal Mac. It records three real scenes in a temporary directory and verifies an identical copy. It then substitutes the preceding Ray Room image at the cut, triples Midnight frame times, doubles target bytes and records a failed Breakwater submission in copies of the reports. The checks require all four findings, a cut heatmap and rejection of a mismatched machine. Separate checks remove a GPU timestamp and inject a quality fallback into the measured run while leaving its capture alone. These injected scenarios exercise the comparison logic without introducing faults in the renderer.

On an Apple M4 running macOS 27.2.1, two Debug recordings of revision `dd9f8b7` with the smoke settings above across all seven scenes produced 14 pixel-identical image pairs. Each recording completed all 448 measured frames. Render-target memory was unchanged. This checks reproducibility at 1× only. It does not calibrate the performance thresholds.

### Milestones 3–5 review

Three smoke comparisons against the same `dd9f8b7` baseline showed why timing needs a repeat. The first candidate flagged Cloudline and Mountain Drive frame times and Material Study and Mountain Drive still refinement. The repeat flagged only Ray Room. The final build cleared every threshold across all seven scenes. The first Material Study still differed by at most 2 out of 255 in a channel. Both subsequent recordings matched all 14 decoded image pairs exactly. All 448 measured frames completed in the final recording, and tracked target sizes were unchanged. Peak process RSS varied, including a rise from 60.78 to 66.61 MiB for Bonsai in the final run. These short independent processes do not establish long-term memory behavior.
