# Design tools: assistant-made control panels built on patches

## Context

Tuning a design today means editing numbers in the Inspector or scrubbing a value on a patch. There is no slider, no curve editor, and no port carries a range. The goal is a new concept, **design tools**: small panels of sliders, toggles, pickers, curve editors and graphs that the assistant (or an outside agent, or a person) creates to tweak a design live. The spec does not cover this; it lands under "Built outside the spec", like the assistant.

Decisions made with the user:

1. **Controls are patches.** Each control is a real patch whose output is cabled to the inputs it drives. Its range and options are its own inputs. So tools save with the document, undo, run on the iPhone player and are open to extensions with no second system.
2. **The panel sits beside the Viewer** and travels with it.
3. **The assistant composes from a fixed kit**; no custom-drawn controls in this version.

One refinement to (2), found in the code: the Viewer deliberately has no child or follower windows, because they stutter when dragged (`ViewerWindow.swift:6-11`). So the panel is a **fixed-width column inside the Viewer's own window**, to the right of the prototype. It is beside the prototype, moves with it without lag, and inherits the Viewer's hide/sheet/occlusion logic. (If a truly separate window is wanted, it is a `ToolsPanelController` re-placed on the Viewer's move/resize, accepting that lag.)

Naming: "tool" already means the canvas tool and the assistant's function tools, so the type is `DesignTool` and the operations are `*_design_tool`. The interface says "Tools".

## Stage 1: control patches (PaperModel, PaperEngine)

- `PatchCategory.control = "Controls"` (`PatchDefinition.swift:4`). Build to find the exhaustive switches: symbol in `PatchLibraryView.swift:126`, color in `EditorColors.swift:193`, the "brings values in" tone in `PatchStyle.swift:29`.
- `PatchKind.controls: Set<String>` in `PaperModel/Graph.swift`.
- New `Sources/PaperEngine/ControlPatches.swift`: `StandardPatches.controls`, added to `all`. Patches pass values through; **no clamping in the engine** (the panel clamps and snaps what it writes, so baking is exact and editing `min` never changes a value).

| kind | inputs (default) | outputs |
|---|---|---|
| `control.slider` | value .5, min 0, max 1, step 0 | value |
| `control.stepper` | value 0, min 0, max 10, step 1 | value |
| `control.toggle` | value (bool) | value |
| `control.color` | value (color) | value |
| `control.picker` | value (text), options "A, B" | value, index |
| `control.text` | value (text) | value |
| `control.pad` | value (point), min (0,0), max (1,1) | value, x, y |
| `control.spring` | response .4, damping .8 | response, damping |
| `control.curve` | x1 .42, y1 0, x2 .58, y2 1 | curve (text) |
| `control.graph` | value, min 0, max 0 (both 0 = fit) | value (passed through) |

- Picker choices: in `PatchRegistry.ports(for:)` (line 69) give `control.picker`'s `value` port options parsed from `inputs["options"]`, reusing the parsing at `Component.swift:78`.
- The curve control feeds motion as text: it outputs `"cubic-bezier(x1, y1, x2, y2)"` into Easing's existing `curve` input. Add `CubicBezier` and `EasingCurve.function(for:)` in `Spring.swift`; use it in the Easing patch (`StandardPatches.swift:779`) and in `SketchChanges.motion` (`SketchChanges.swift:355`), which also follows a cable from a control to its values.
- A `PatchGuide` entry per kind (`PatchLibraryTests` requires it).
- Tests: new `ControlPatchTests` (pass-through, picker index, bezier end points and shape, non-finite inputs); add the kinds to `NonFiniteTests`. Use `Double.whole` for the index.

## Stage 2: the model

```swift
public struct DesignTool: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var controls: [NodeID]   // panel order
}
// Graph: public var tools: [DesignTool] = []
```

- On `Graph`, not `Document`, like `Graph.comments`: inside a component the store's document is the component's graph, and `inside(of:)`/`merging` (`Component.swift:141-163`) carry it for free.
- `Graph.swift:329-343`: `decodeIfPresent`, written only when not empty. Document version stays 4.
- `Graph.settleTools()` called from `Document.settleStoredValues(of:)` (`Document.swift:126`): drops ids that are gone, not controls, or duplicated. Idempotent.
- `DocumentStore.sameShape` (line 962) must also compare `tools`.
- A control patch in no tool still shows in the panel, last, under "Controls", so the Patch Library and paste just work.
- Tests in `ModelTests`: old file decodes, round trip, normalize prunes, twice is the same.

## Stage 3: store commands

New `Sources/PaperEditor/ToolCommands.swift` (extension of `DocumentStore`), each one `transaction`:

- `addTool(named:)`, `renameTool`, `moveControl`, `setToolOrder`.
- `addControl(_ kind:, to:, label:, drives: [PortRef], inputs:)`: `addPatch` + `renamePatch`, seed the value from `literal(for:of:)` of the first driven input, pick a range with a pure `ControlRange.suggest(port:value:)` in PaperEngine (opacity 0–1, scale 0–2, rotation ±180, response 0.05–2, damping 0.1–1.5, duration 0–2, else 0…2×|v| with a 1-2-5 step), then `connect`.
- `removeControl(_:keepValue:)`: **bakes** — writes the control's current output into each driven input with `setLiteral` (already follows published ports and view properties), then deletes the patch. `control.graph` is spliced out instead.
- `removeTool(_:keepValues:)`.
- Tests in new `ToolStoreTests` (`groupsByEvent = false`, explicit groups): takes over value and range; bake keeps the output with no cable, one undo step; inside a component; on a view property; a drag is one undo step.

## Stage 4: the assistant

New `edit_document` operations in `AssistantToolbox.perform` (near `add_comment`, line 1275). Operations are loose objects, so no schema, whitelist or pinned-tool-list test changes, and the built-in assistant, its agents and MCP agents all get them:

- `add_design_tool` `{name, ref?, controls: [ControlSpec]}`
- `update_design_tool` `{tool, name?, add?, remove?, keep_values?, order?}`
- `remove_design_tool` `{tool, keep_values?}`
- `ControlSpec` = `{kind, label?, ref?, drives?: [{to, input}], from?: {from, output}, inputs?: {min, max, step, value, options}}`

Also:

- `describe()` (line 99) lists tools with each control's value, range and what it drives, so the model reads what the person tuned.
- Reference text (`AssistantPrompt.swift:222-264`): the three operations, a short "Design tools" section (when to make one, 3–6 controls, labels in the person's words, read values back before changing what they drive), and a worked example that a test runs.
- Adding a tool sets `store.showsTools` and `showsViewer`, as `AssistantAgents.swift:234` does for variations.
- Add the operations to `RandomizedTests.operations` (line 398); toolbox tests for bad kinds, missing inputs, NaN ranges, baking.

## Stage 5: measure the drag, fast path only if needed

Each slider step runs `Runtime.update(document:)` (`Runtime.swift:516`): deep compare, `ComponentExpansion.expand`, full `compile(keepingState:)`. Updates are already coalesced to one per run-loop turn.

- New `ControlLatencyTests` behind the `ENGINE_PERF` switch: time 120 literal changes per gallery document, plus `setLiteral(interactive: true)` on the store.
- Only if the largest document exceeds about 2 ms in release: in `Runtime.update`, when the only differences are literals of top-level non-view patches, rebuild just those `CompiledNode`s and skip expand and compile.

## Stage 6: the Tools column

- `ViewerPanelController` (`ViewerWindow.swift`): content becomes the deck plus an `NSHostingView(ToolsPanelView(store:))`, 280 wide, right of the variation slots, while `store.showsTools` is on and there is something to show. Route all size math (`applyLimits`, `fit`, `keepOnScreen`, `place`, `windowWillResize`) through one `rowSize(h) = deck.contentSize(h) + (toolsWidth, 0)`.
- New `Sources/PaperEditor/ToolsPanel.swift`: a grouped `Form`, one `Section` per tool (menu: Rename, Remove and Keep Values, Show in Graph), standard controls per row:
  - `Slider(onEditingChanged:)`: `setLiteral(interactive: true)` while dragging, `endInteractive("Change <label>")` on release (the scrub pattern at `PatchEditorView.swift:1503-1556`).
  - `Stepper`, `Toggle`, segmented `Picker`, `TextField` apply directly; `ColorPicker` uses `endInteractiveSoon`.
  - New custom views: `XYPad`, `SpringCurveView` (plots `Spring.step`), `BezierEditor`, `LiveGraphView` (ring buffer fed by `store.addFrameObserver`).
  - A control whose own input is cabled shows read-only `LiveValueText`.
- Tools toggle next to Viewer in the toolbar (`EditorView.swift:237`) and a Show Tools menu item. Variation slots ignore tools in this version.

## Stage 7: papertool, example, docs

- `papertool editor <doc> out.png --tools tools.png` renders `ToolsPanelView` off screen; `RehearsedTransport` (`main.swift:546`) gains an `add_design_tool` call.
- One gallery example gets a tool through a `b.tool(…)` builder helper; regenerate with `papertool examples`.
- New `docs/tools.md`; a row in the AGENTS.md table; `docs/spec-status.md` under "Built outside the spec"; the operations in `docs/editor-and-assistant.md`; the new `papertool` flag in AGENTS.md.

## Risks

- An older player or app build sees an unknown kind and falls back to the driven input's default. Document it.
- Each slider step redraws the graph and Inspector (as the graph's scrub does today); check in the app.
- Check that Play on iPhone defers sends during a drag.
- Picker option edits change ports, so they go through `apply`, never `interactive`.

## Verification

Each stage is its own commit and passes `swift test`.

1. `swift test`, then `RandomizedTests` with more seeds.
2. `ENGINE_PERF=1 swift test -c release --filter ControlLatency`.
3. `swift run papertool editor card out.png --tools tools.png --viewer row.png`; look at both pictures.
4. Over MCP: `edit_document` with `add_design_tool`, then `get_document` lists the tool and its values.
5. In the built app: drag a slider (Viewer follows, one Undo), Remove and Keep Values, save and reopen, Play on iPhone; then `papertool assistant card "let me tweak the card's spring"`.
6. `TangoPlayer` simulator build, since the engine changed.

## Progress

- [x] Stage 1: control patches
- [x] Stage 2: the model
- [x] Stage 3: store commands
- [x] Stage 4: the assistant
- [x] Stage 5: measure the drag (kit 6.1 ms → 0.81 ms a step in release; store ≤ 0.1 ms)
- [x] Stage 6: the Tools column
- [x] Stage 7: papertool, example, docs
