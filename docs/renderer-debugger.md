# 3D Renderer Debugger

The debugger extends the Viewer inspection workflow in product spec §7.8 and §8 and the device player in §7.9. It is local developer tooling. Selections, counters and captures stay outside the document.

## Additional tools

- [Compare renderer revisions](scene-regression.md) across seven scenes with timing, memory, image differences and local reports.
- [Run read-only agent diagnostics](scene-agent-diagnostics.md) from the assistant or MCP.
- [Pick a frozen object](frame-inspector.md), inspect material inputs and intermediate images, and review fallback and frame-budget warnings.
- [Visualize mesh overdraw and ray queries](scene-density.md) with the two experimental displays.

## Inspect a frame

1. [Install the optional studies](scene-profile.md#optional-studies) and open `.build/scene-studies/Examples/RayRoom.tango` on the Mac. Choose **Prototype > Show GPU Timing** for the compact readout or **Prototype > 3D Renderer Debugger…** (⌥⌘G) for the panel. The panel follows the Viewer that opened it.
2. Select Interactive in Ray Room. Choose **Shadow visibility** in the panel. Use ⌘[ and ⌘] to cycle displays while the panel has focus. ⌘0 returns to the normal picture.
3. Choose **Freeze Frame** (⇧⌘F). Drag the divider across the image. The left side shows the normal render. The right side shows the diagnostic. Both use the same resolved pose. The normal reference may use different resolution, history or shading. Freeze stops the Viewer clock and waits for outstanding GPU work. A skipped pose or partial set of scene measurements may require a fresh sample. Capture checks the presented surfaces after the GPU finishes, so a failed submission cannot pair retained scene pixels with new metadata. Use the scripted replay for repeatable temporal comparisons.
4. **Save Images and Metadata…** writes a new folder with `normal.png`, `diagnostic.png` and `frame.json`. Set `TANGO_REVISION` at app launch for an explicit revision, otherwise the panel uses the bundle build number or a development label. Resume or change display to release the pair. Closing the panel restores normal rendering. A separately enabled HUD remains active.
5. On iPhone, hold three fingers to open the menu. In the simulator use Device > Shake. Choose **3D Debug Views…** or **Show GPU Timing**. Return to **Normal Rendering** and hide timing to detach. The player shows a compact legend and a reason if a view is unavailable. Detailed capture and comparison live on the Mac.

## Read the evidence

- **Live samples** count display callbacks, render requests, submissions and successful completions separately. A request can contain multiple command buffers. The rate measures completed renders over a rolling interval, never screen presentation. The chart keeps up to 120 valid timings with 60 and 30 Hz reference lines. Live percentiles can span multiple modes. The HUD displays the latest report when idle.
- **Tick** measures runtime updates. **Submit** is wall time inside layer rendering and may include waits on synchronous paths. GPU time merges overlapping command buffers. Cached, skipped and failed work is counted separately. A dash means unavailable. The [rendering notes](rendering.md#gpu-timing) describe scope and memory exclusions.
- **Depth** reads opaque scene depth. **World normals**, **Roughness** and **Metalness** inspect mesh shading inputs before grading. **Reflections** shows environment and traced contributions before clearcoat. **Shadow visibility** shows directional visibility. It does not measure the cost of area shadows.
- **Motion vectors** encode camera reprojection. **History rejection** shows the reactive mask supplied to MetalFX. Both require a moving temporal preview with Backdrop. White in the mask favors new shading. MetalFX's internal reuse decisions are private. Amber stripes mark an unavailable visualization.
- **Paired cost estimates** use [papertool profile](scene-profile.md). The CLI replays both sides separately, writes schema version 1 JSON and can capture a chosen index without adding readback to the benchmark. Keep the original and changed times together. Feature differences interact.

### Counter capability matrix

| Work | Apple M4 | Unsupported device or encoder |
| --- | --- | --- |
| Scene and shader command buffers | Completion timestamps, overlaps merged | Missing timestamps counted and total withheld |
| Directional shadow map | Render boundary when regenerated | Reuse or skip reported separately |
| Main color, transparency and clouds | Existing encoder boundaries when separate | Shared work remains combined |
| Reprojection | Compute boundary when present | No duration without a sample |
| Bloom, focus, averaging and tone map | Existing render boundaries, consecutive bloom passes grouped | Command-buffer total only |
| MetalFX internals, rays inside shading, local shadows | Included in enclosing work | No independent timing |

The renderer probes stage-boundary support and the timestamp counter set, then calibrates clock ticks using CPU/GPU timestamp pairs. Stage times may overlap and can include dependency gaps. Never sum the rows. Unsupported counters degrade to command-buffer timing. Diagnostics introduce no new production render pass. Inspection pipelines are created on demand.

## Gate B review

**14 December 2026 · Apple M4 · macOS 27.2.1 · Debug · 2× · working tree based on 42eb40d**

Three alternating pairs per comparison, each with 10 warmup and 90 measured frames. Each table cell gives the median of the three run medians or p95s in milliseconds. The changes are paired median frame-time differences. All 3,240 measured requests in these six comparisons completed. The benchmark waits for each frame. Live frame pacing and window composition are outside its scope.

| Replay and change | Baseline p50 / p95 | Changed p50 / p95 | Three paired changes |
| --- | ---: | ---: | --- |
| Ray Room, disable local shadows | 38.90 / 39.91 | 28.45 / 29.63 | −26.8%, −26.9%, −26.8% |
| Midnight, disable rays | 13.22 / 14.06 | 7.00 / 7.42 | −47.8%, −46.8%, −47.3% |
| Cloudline, remove cloud volumes | 8.07 / 8.67 | 5.16 / 5.38 | −36.4%, −35.5%, −37.4% |
| Ray Room, enable HUD | 38.71 / 39.97 | 38.67 / 39.72 | −0.5%, +0.6%, −0.3% |
| Midnight, enable HUD | 13.24 / 14.05 | 13.27 / 14.11 | +0.2%, +0.5%, −1.3% |
| Cloudline, enable HUD | 8.05 / 8.52 | 8.12 / 8.60 | −0.6%, +2.0%, +0.6% |

Ray Room's five-pass still refinement took a median 683 ms with shadows and 399 ms without. It is excluded from motion timings. The HUD comparisons include collection, sampled stage counters and compact text generation. They exclude drawing the overlay and the expanded chart. The measured portion met the proposed 5% threshold. These numbers describe this development snapshot before final HUD formatting and capture refinements.

With diagnostics disabled, three alternating before/after runs of `spatialPreviewCost` covered 12 cases across ten studies. The median of the paired changes across cases was +0.34%. Individual case medians ranged from −0.7% to +1.1%, within the proposed 2% threshold. Single pairs varied from −1.5% to +3.6%. Midnight moved from 12.64 / 12.86 to 12.69 / 12.90 ms. Cloudline at 19 seconds moved from 5.69 / 5.84 to 5.72 / 5.85 ms. This suite samples the last frame for draw counts on both builds. A separate run matched all 12 baseline PNGs byte for byte.

### Findings and limits

- Ray Room frame 12 shows directional visibility. The scripted pan reverses and cuts repeatedly. Midnight frame 26 exposes the reactive mask. A controlled removal test checks disocclusion with unchanged black shading. A material test checks roughness 0.25 and metalness 0.8 before and after correcting the metalness input.
- Cloudline frame 44 reports unavailable depth. The mountain is drawn by a separate shader. There is no opaque scene depth for its silhouette, so these captures cannot establish mountain occlusion. A separate opaque peak fixture verifies that a cloud behind the peak stays hidden through repeated mode switches and resizes. Changing Cloudline's composition is a separate decision.
- Metal validation covered material views, temporal history, shadow reuse, timing, freeze/export and recovery. Tests check bounded history and release of transient depth and temporal resources. A long-running memory soak and physical device measurements remain unverified.
- Both apps built. The iPhone 18 Pro simulator on iOS 27.2 ran Ray Room normals, Midnight's history fallback and Cloudline's normal and unavailable depth displays with Metal validation. A UI test selected World normals through the menu. The simulator uses single-sample raster rendering. Hardware tracing, device power and frame pacing require a physical phone.

**Decision** Milestones 1 and 2 remain available for local use. [Milestones 3–5](3d-renderer-debugger-plan.md) were subsequently approved. No automatic quality changes or shared performance gates are enabled.
