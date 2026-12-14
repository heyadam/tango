# Tango 3D Renderer Debugger

**Milestones 1–5 approved · 14 December 2026 · Revision 3**

## Scope

Milestones 1 and 2 are the first release. After the [Gate B review](renderer-debugger.md#gate-b-review), milestones 3–5 were authorized for local development. Approval covers local implementation and testing. Publication and changes to default rendering quality are separate decisions.

## Outcome

A developer or agent can reproduce a slow or incorrect frame, identify the likely cause, and verify a fix against the same camera motion. Start with three questions.

- **Ray Room** — How much time does Interactive spend on area shadows, and do the glass and chrome hold up during a camera cut?
- **Midnight** — How much do wet reflections cost as the rain eases? Which pixels reject history?
- **Cloudline** — Does the cloud layer stop at the mountain, and what happens to frame time as it burns off?

This is developer tooling for the Viewer and scene renderer. It supports the inspection workflow in product spec §7.8, §8 and the prototype inspection success criteria. It introduces no new document format or persistent scene properties.

## Measurement contract

The original Mac and iOS GPU overlay sampled up to four frames per second, combined overlapping command-buffer intervals and reported selected draw, triangle, shadow and target allocation counts. A scene command buffer can contain multiple passes. Reflections and lighting can execute in the same fragment shader.

| Report | Method and limitations |
| --- | --- |
| Live timing | Record CPU update and submission intervals separately. Distinguish display callbacks, requested frames, submitted frames, completed frames and skipped previews. Only report presentation FPS with a presentation signal. |
| GPU time | Preserve overlap-aware command-buffer timing. Probe supported counter boundaries for shadow maps, main color, temporal reconstruction and postprocessing. Show combined stages when boundaries cannot be measured. |
| Feature cost | Replay identical inputs with one feature changed. Label the paired difference as an estimate and report both runs. Effects interact, so differences cannot be summed. |
| Memory | Start with render-target bytes. Expand to unique meshes, textures, acceleration structures and output surfaces as ownership becomes observable. Report coverage and avoid double counting shared allocations. |
| Reliability | Count GPU failures, missing timings, dropped requests and reused frames separately. A failed, blank or cached frame cannot count as a fast completed render. Preserve the last good image. |
| Diagnostic captures | Tag captures with frame ID, scene, device, OS, revision, build configuration, requested and effective quality, internal and output sizes, sample count and fallback reason. Mark instrumented captures separately. |

Exact ray counts, history reuse percentages and per-pixel timings require dedicated instrumentation. A reactive mask shows where current shading is favored. It does not expose MetalFX's internal reuse rate. Report unavailable values explicitly.

## Milestone 1 — Trustworthy profiling

1. Extend the existing timing model in PaperRender. Keep aggregation and formatting shared in PaperHost. Retain the current Viewer and player menu entry.
2. Prototype Metal counter sampling on the M4. Compare instrumented and ordinary frames. Do not split shaders or add render passes solely to populate a timing chart.
3. Add a compact live readout and expandable timeline with frame-budget lines, sampled GPU time, CPU work, resolution, shadow reuse, draw counts, target memory and failure indicators. Show sample counts and separate live samples from benchmark percentiles.
4. Add a repeatable local papertool profile command and versioned JSON report. Support warmup, fixed input replay, repeated runs and paired feature comparisons. Build on the existing Ray Room and Midnight tests.

**Acceptance** — Reproduce all three reference scenarios from the command line. A developer can distinguish expensive rendering from a skipped frame, see which quality actually ran and compare a paired run. Tests cover interval overlap, missing timestamps, cache hits, skipped frames and GPU failure. Publish the counter capability matrix with the demo.

## Milestone 2 — Visual diagnosis

1. Add a Viewer debug mode selector with keyboard cycling, a legend, a freeze control and one-step return to the normal picture. Preserve scene state and keep diagnostics out of normal captures, recordings and saved documents.
2. Ship depth, world normals, roughness, metalness, motion vectors and history rejection. Add reflection contribution and shadow visibility where the shader can expose them faithfully. Explain unavailable modes.
3. Capture a selected frame and its metadata. Compare the same pose with a draggable divider. Isolate debug history so switching modes never feeds diagnostic colors back into the normal scene.
4. Expose the compact readout and supported visualizations in TangoPlayer. Keep the detailed inspection UI on the Mac.

**Acceptance** — Demonstrate a same-color disocclusion, an incorrect material input and cloud occlusion at a mountain silhouette. Repeat camera cuts and switch debug modes during motion. Normal output recovers without stale overlays or history contamination. Verify device fallbacks with Metal validation enabled.

## First release review

- Show live diagnostics, a debug capture and a paired report for each reference scene.
- Run three paired comparisons on the same M4, alternating order, with 10 warmup frames and at least 90 measured frames per run for performance tests. Measure still refinement separately. Keep motion scripts deterministic and report variability.
- Proposed overhead limits are 2% median frame time with diagnostics disabled and 5% with the compact HUD enabled. Report p95 separately. Repeat noisy comparisons before drawing conclusions. Expensive visualizations and captures are opt-in and benchmarked separately.
- With diagnostics off, require no extra render targets, GPU waits or idle redraws. Check for bounded memory over repeated toggles, resizes, failures and scene changes. Compare deterministic captures on the same device and configuration. Investigate every unexpected difference.
- Run targeted tests, full Swift tests, both builds, and validated simulator smoke tests on iPhone 18 Pro with iOS 27.2. The simulator checks fallback rendering and controls. Physical iPhone testing is required before claiming on-device performance or hardware ray tracing support.
- Review profiling accuracy, overhead, image comparisons and unsupported features. Decide whether to proceed, revise or stop.

## Milestones 3–5

| Milestone | Deliverable | Acceptance |
| --- | --- | --- |
| 3. [Regression reports](scene-regression.md) | Reusable performance and image comparisons across the reference scenes, Mountain Drive, Material Study, Breakwater and a reproducible Bonsai fixture if available. Include motion, cuts, stills, image differences and memory trends. | Detect a deliberately introduced slowdown, stale-history artifact and failed submission. Store baselines by hardware and configuration. Keep noisy GPU benchmarks off mandatory shared CI until calibrated. |
| 4. [Agent diagnostics](scene-agent-diagnostics.md) | Expose the same reporting and capture services through the assistant and MCP. Operations include `profile_scene`, `capture_debug_view`, `inspect_material` and `compare_render_quality`. Start with read-only access, bounded captures, cancellation and local artifacts. | An agent identifies a seeded issue, cites evidence and verifies a fix through the same replay without editing the document during diagnosis. |
| 5. [Frame inspector and warnings](frame-inspector.md) | Freeze and pick an object, inspect material inputs and texture sizes, browse available intermediate images, and show evidence-backed warnings. Prototype overdraw and ray-density views separately. | Trace a visible defect to a specific scene object. Warn on verified fallbacks or repeated budget misses. Release temporary GPU resources when the inspector closes. |

## Boundaries

The project does not automatically lower quality, rewrite scenes, collect remote telemetry or replace Xcode GPU capture. Renderer optimizations discovered during profiling receive separate measurements and review. A dedicated ray cache, automatic quality adaptation and a full GPU instruction debugger are outside this plan.
