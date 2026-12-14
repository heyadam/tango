# Profiling a scene from papertool

The local profiler replays a fixed set of inputs in the same scene renderer used by the Viewer. Run from the repository root on a Mac with Metal. Use a quiet machine and compare the same build configuration, device, scene, scale and options.

## Optional studies

Any standalone document with one top-level scene works by path, for example `swift run papertool profile Examples/Breakwater.tango`. The named aliases and extended regression suite use the archived studies. Run `scripts/scene-studies.sh` once from the repository root. It extracts 14 packages from the pinned development commit into `.build/scene-studies/Examples/` without touching tracked documents. If the commit is missing, run `git fetch origin codex/tango-3d` first.

The standard tests run without the archive. With the archive installed, `swift test --filter SceneVignetteTests` also checks the original interactions and rendered output of the studies. Install it before running the optional authoring or performance benchmarks. Cleaning `.build` removes the local copies.

```sh
swift build -c release --product papertool
tool=.build/release/papertool
revision=$(git describe --always --dirty)
"$tool" profile RayRoom --compare shadows --capture /tmp/room --frame 24 --view shadows --revision "$revision"
"$tool" profile Midnight --compare rays --capture /tmp/street --view history --revision "$revision"
"$tool" profile Cloudline --compare clouds --capture /tmp/clouds --view depth --revision "$revision"
"$tool" profile RayRoom --compare hud --out /tmp/hud.json --revision "$revision"
"$tool" profile Midnight --compare counters --out /tmp/counters.json --revision "$revision"
```

The default report goes to standard output. Use `--out path.json` to write it directly or `--capture folder` to also keep a copy with images. Supply the revision of the executable being tested with `--revision`. Without it the report marks the revision unspecified. `papertool profile --help` lists arguments.

## Replay and comparisons

Each run starts a fresh host with network requests disabled, warms up for 10 frames, then times 90 frames at 2×. Set `--warmup`, `--frames`, `--scale 1|2` and `--runs` to change these defaults. Three rounds run by default. A comparison adds a second run per round and alternates order between rounds.

| Replay | Script | Suggested comparison |
| --- | --- | --- |
| RayRoom | Select Interactive and pan the camera. A 32-frame cycle reverses at frame 12 and cuts at frame 24. | `shadows` disables shadow casting on local lights. The directional light is unchanged. |
| Midnight | Tap the center after warmup and advance five seconds through the easing rain. | `rays` disables tracing. Midnight uses Reflections quality. |
| Cloudline | Advance the forecast 19 seconds after warmup to capture the thinning cloud layer. | `clouds` removes the volume objects. The sky shader and precipitation remain. |

A local document can also be profiled when it has exactly one 3D scene at the top level. A second scene, including a nested one, would mix work from multiple views into a report describing one scene. The profiler rejects that case. Feature comparisons fail if no measured pose has the requested input to disable (local shadow casting, ray tracing or cloud volumes). A matching filename selects the associated replay. Other documents use the repeating camera pan with their own quality setting. Choose a comparison applicable to that scene. Use `hud` to compare diagnostics disabled against live diagnostics and compact text generation. The headless run excludes window composition and HUD drawing. Use `counters` to compare whole-command-buffer timing against additional Metal stage counters. Ordinary feature comparisons enable counters on both sides.

## Reading schema version 1

- `runs` preserves execution order. Each entry records `round`, `variant`, accepted frame count, rejection counts and available timings. Each timing has a sample count, median and nearest-rank p95 in milliseconds. Missing optional fields indicate unavailable measurements.
- `frameMS` includes runtime updates, rendering through GPU completion and callback delivery. The script edits the resolved camera and feature settings outside the timed region. `tickMS` measures runtime updates and `submissionMS` measures the renderer call. The weather scripts compress time when few frames are requested. Keep frame counts identical for comparisons.
- `gpuMS` measures the union of sampled command-buffer intervals. `stageMS` reports available Metal stage intervals, which can overlap. Avoid summing stages. `counters` counts frames per counter status. `lastScene` describes the last accepted sampled scene, including effective quality, target bytes and fallback information. The disabled control uses passive checks only.
- `pairedFrameDeltaMS` subtracts each baseline median from its changed median. A negative value means the changed run was faster. `pairedFrameDeltaPercent` uses that baseline as denominator. `medianDeltaPercent` summarizes the complete pairs. A feature difference estimates the effect of the change, including interactions with other effects. Differences across features are nonadditive.
- The profiler waits after each submitted frame to expose completion cost. Display pacing and overlapping frame throughput require live measurements. Empty or retained scene surfaces are rejected even in the uninstrumented control. Instrumented runs also reject cached or skipped scenes and command-buffer failures. Incomplete measured runs produce a nonzero exit after writing the report. Missing GPU timestamps do not invalidate a verified completed frame’s CPU measurements.
- If Refine Still is enabled, the final pose is held and re-rendered at full quality. `refinementMS` and `refinementPasses` are separate from all motion percentiles.

## Captures and validation

`--capture folder` replays the original scenario separately after timing and writes the normal PNG. Add `--view` for a paired visualization from its own fresh host, reconstructed through the same pose. Select the zero-based measured index with `--frame`. The default is frame 24 for Ray Room, clamped to the last available frame, and the midpoint for the other scenarios. Each capture has a local GPU frame ID, replay index, legend and scene metadata. The capture host uses command-buffer timing without stage counters.

When a visualization cannot be generated the report records `unavailable` reasons and omits its image. Cloudline intentionally demonstrates this for depth. Its scene contains clouds and showers over a separate mountain shader without opaque scene geometry. Use a scene with opaque geometry to inspect solid depth. The history view displays the reactive mask supplied to MetalFX. It cannot measure the scaler’s internal history reuse percentage.

Run the integration checks against a built executable with `MTL_DEBUG_LAYER=1 python3 scripts/test-scene-profile.py .build/debug/papertool`. These exercise all three replays, capture metadata, unsupported visualizations, alternating pairs and argument validation. Disable the Metal validation layer for performance measurements.
