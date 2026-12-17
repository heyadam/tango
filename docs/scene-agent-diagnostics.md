# Read-only 3D tools for agents

The built-in assistant and Tango's MCP server share these tools for the inspection workflows in product spec §7.8 and §8. Each call uses a snapshot of the document and the Viewer’s patch registry, including installed extensions. The live Viewer, selections, history and stored values remain unchanged. The optional `scene` selects the single top-level 3D view by name, id or ref. Replays reject additional nested scenes and stop if the targeted view is replaced. For MCP, pass `document` or `variation` to disambiguate open targets.

| Operation | Example arguments | Evidence |
| --- | --- | --- |
| `inspect_material` | `{"object":"Case"}` | Exact name or id, shape, shared material, effective inputs at the initial pose, package texture sizes and warnings |
| `profile_scene` | `{"replay":"RayRoom","frames":32}` | One run with frame, submission, update, GPU and available stage timings, rejected counts, effective quality and tracked targets |
| `capture_debug_view` | `{"replay":"RayRoom","view":"rayDensity","frames":32,"frame":24}` | Normal PNG and diagnostic PNG for index 24, legend and fallback reasons. An unavailable diagnostic returns only the normal image and its explanation |
| `compare_render_quality` | `{"replay":"RayRoom","quality":"Reflections","frames":32}` | Two alternating pairs. The baseline uses the replay's settings and the variant requests the selected ray quality |

Agent replays use the [same renderer and JSON schema as papertool](scene-profile.md). They run locally at 1× with four warmup frames and 1–90 measured frames (default 32). The screen and scene are limited to 2048 points per side. The zero-based capture index defaults to 24 or the last available frame. A capture renders only through its requested index and emits no timing series. The results contain the report and up to two PNGs in memory. To keep files on disk use the CLI. The engine checks cancellation between frames. Stopping chat work or closing the MCP connection cancels outstanding replay work. An already submitted GPU command can finish.

The default `pan` moves the camera, reverses at frame 12 and cuts at frame 24. Choose `RayRoom`, `Midnight` or `Cloudline` only with the corresponding document. Ray Room switches to Interactive before panning. The other two scripts replay weather transitions. Use the same script, length and index across revisions. Check measured quality, fallback reasons and completion counts before interpreting a difference. A requested quality may use a different pipeline on the current machine.

## Worked diagnosis

The integration test `SceneAgentToolsTests.liveToolsDiagnoseAndVerifyTheSameReplayOnTwoSnapshots` calls the live MCP handler against two isolated documents. For object `case`, `inspect_material` finds the shared material `Finish` and roughness `1.5`, outside 0…1. The corrected fixture reports `0.25` with the warning cleared. Replaying `roughness` at frame 1 of 3 returns a changed diagnostic image. Both documents remain equal to their starting snapshots. This tests tool behavior without a remote model or editing permission.
