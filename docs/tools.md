# Design tools

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

Built outside the spec, like the assistant. A **design tool** is a small panel of controls (sliders, switches, a picker, a spring or curve to drag, a live graph) beside the prototype in the Viewer, for tuning a design while it runs. The assistant, an outside agent or a person makes one. In code the type is `DesignTool` and the operations are `*_design_tool`, since "tool" already means the canvas tool and the assistant's function tools; the interface says "Tools".

## Controls are patches

- Each control is a real patch in the Controls category (`PatchCategory.control`, kinds in `PatchKind.controls`, definitions in `Sources/PaperEngine/ControlPatches.swift`), drawn in orange, a card color no other patch has (`EditorColors.Patch.control`), and cabled into the inputs it drives. Its range and choices are its own inputs. So tools save with the document, undo, run on the iPhone player, and any patch or extension works with them with no second system.

| kind | inputs (default) | outputs |
|---|---|---|
| `control.slider` | value .5, min 0, max 1, step 0 | value |
| `control.stepper` | value 0, min 0, max 10, step 1 | value |
| `control.toggle` | value | value |
| `control.color` | value | value |
| `control.picker` | value, options "A, B" | value, index (-1 when not an option) |
| `control.text` | value | value |
| `control.pad` | value (point), min, max (points) | value, x, y |
| `control.spring` | response .4, damping .8 | response, damping |
| `control.curve` | x1 .42, y1 0, x2 .58, y2 1 | curve, as `cubic-bezier(x1, y1, x2, y2)` |
| `control.graph` | value, min 0, max 0 (both 0 fit what it has seen) | value, passed on |
| `control.prompt` | value (text, over several lines) | value |
| `control.button` | none | pressed (pulse) |
| `control.samples` | samples (one a line, or separated by lines of `---`), index | value, index, count |
| `control.monitor` | value (any type; it takes the type of what it watches) | value, passed on |

**For designs with AI in them.** People tuning a design that calls a model change its system prompt, its model, and what is asked of it, and want to see what comes back. A Prompt Editor goes on an AI patch's instructions (counted in tokens, with a larger editor); a Picker on its model already offers the patch's models; Sample Inputs feed its prompt one test input after another (‹ ›, going round at the ends); a Button on its Send asks again; a Value Monitor in the cable from its text or object shows the answer as it streams, JSON laid out, with a way to copy it. A Button's pulse is fired by `Runtime.press(control:)` from the panel, not by an edit, so a press is never an undo step; on the player, with no panel, it never fires. A Button bakes to nothing; a Monitor, like a Value Graph, is spliced out of its cable. Values an agent gives a control when making it are where the tool starts (`rememberStart`), so Reset comes back to them.

- **The engine never clamps.** A control passes its value on (finite: not-a-number is 0); the panel clamps and snaps what it writes (`ControlRange.fit`). So removing a control keeps exactly what it gave, and editing a range never changes a value.
- A picker's `value` port offers the choices its own `options` lists (`PatchRegistry.ports(for:)`, parsed by `PatchKind.choices`). Options change ports, so an options edit is never a values-only change (`DocumentStore.changesOnlyValues`, `Runtime.literalChanges`).
- The Curve Editor feeds motion as text: an Easing Animation's Curve takes `cubic-bezier(…)` as well as its own curve names (`CubicBezier`, `EasingCurve.function(for:)` in `Spring.swift`). `SketchChanges.motion` follows a cable from a control to its numbers, so code carried back has the tuned spring or curve.
- An older app or player that does not know a control kind has nothing on that cable, so the driven input falls back to its default. Removing the tool with its values kept before sharing avoids that.

## The model

- `Graph.tools: [DesignTool]` (an id, a name, and its control patches in panel order), beside `Graph.comments`, so inside a component the tools are the component's and travel with `inside(of:)` / `merging`. Written only when there are any; document version stays 4.
- `Graph.settleTools()` runs last in `Document.normalize`: a tool names only control patches that are there, each in one tool once. A control in no tool (`Graph.looseControls`, say one added from the Patch Library or pasted) shows last in the panel under "Controls".

## Store commands

`Sources/PaperEditor/ToolCommands.swift`, each one undo step: `addTool`, `renameTool`, `moveControl`, `setToolOrder`; `addControl(kind, to:label:drives:inputs:)` seeds the control from the first input it drives (its value, and a range from `ControlRange.suggest`: opacity 0–1, scale 0–2, rotation ±180, response 0.05–2, damping 0.1–1.5, duration 0–2, otherwise 0 to twice the value in 1-2-5 steps), cables it in, and puts it in that input's level; `removeControl(_:keepValue:)` and `removeTool(_:keepValues:)` **bake**: what the control gives (`PatchRegistry.outputsAlone`) is written into each input it drove with `setLiteral`, which follows published ports and view properties. A Value Graph is spliced out of its cable instead.

## The assistant and outside agents

`edit_document` operations (`AssistantToolbox.perform`), so the built-in assistant, its agents and MCP agents all have them:

- `add_design_tool {name, ref?, controls: [control]}`; a control is `{kind, label?, ref?, drives?: [{to, input}], from?: {from, output}, inputs?}`. Kind may be written with or without `control.`. A control may not drive an input that already has a cable, but a `graph` goes into that cable and plots what passes.
- `update_design_tool {tool, name?, add?, remove?, keep_values?, order?}` and `remove_design_tool {tool, keep_values?}` (keep defaults to true). A tool is named by ref, name or id.
- `get_document` lists `design_tools`, each control with its inputs, what it drives and what feeds it, so the model reads what the person tuned. The reference has a "Design tools" section and `AssistantPrompt.toolExample`, which a test runs.
- Adding a tool turns on `store.showsTools` and `showsViewer`.

## The Tools column

- The Viewer has no child windows (they stutter when dragged), so the panel is a 280-point column inside the Viewer's own window, right of the prototypes (`ViewerRowView`), while `store.showsTools` is on and there is a control to show. Every size the window works out goes through `ViewerRowView.contentSize` and `prototypeHeight(for…)`, so the prototype keeps its size and the window grows to the right. Variation slots do not show tools.
- `ToolsPanelView` (`ToolsPanel.swift`): a grouped `Form`, a section per tool with a menu (Rename, Show in Graph, Remove and Keep / Restore Values), a row per control. Sliders write `setLiteral(interactive: true)` and end the step when the drag ends; steppers, switches, pickers and text fields write directly; the color well ends its step a moment after the last change. Drawn ones: `XYPad`, `SpringCurveView` (plots `Spring.step`), `BezierEditor`, `LiveGraphView` (a ring of samples fed by `store.addFrameObserver`). A control whose own input has a cable shows what arrives, read-only.
- A toolbar toggle beside Viewer and Prototype > Show Tools, both only while there are controls.
- Look and feel (`PanelStyle`): one 12-point size for every name and value, as an inspector has, and one drawn style (`Canvas2`: a well, faint guides, white handles ringed in the accent) for the pad, the curves and the graph. A number reads in the unit of what its control ends up changing (`ControlUnit`: 28 pt, 45°, 40%, 0.5 s) and can be typed into; a value outside the range widens it. The spring curve spans the time the spring takes to settle and says it; the curve editor names a preset curve and offers presets (`CurvePreset`); the graph says it plots once the prototype runs. A hairline divides the column from the prototypes.
- A tool remembers the design's values its controls took over (`DesignTool.originals`): a control moved off them has a dot, and Reset (one control, or Reset All) puts them back. The pointer on a control lights up what it reaches (`DocumentStore.reach(ofControl:)`): its patches and cables in the graph, and the views it changes, outlined in the Viewer as they move.

## Cost of a drag

Each slider step hands the runtime a new document. When only stored values of the screen's patches changed (not views, component ports, broadcasts or a picker's options), `Runtime.update(document:)` remakes just those compiled patches instead of expanding and compiling everything (`literalChanges`, `updateLiterals`; `LiteralUpdateTests` checks it against a whole compile for every example). In release, the slowest example (`kit`) went from 6.1 ms a step to 0.8 ms, most of it the frame itself; the store's half is under 0.1 ms. `ENGINE_PERF=1 swift test -c release --filter "ControlLatency|ControlStoreLatency"` prints both.

## Trying it

```bash
swift run papertool editor card out.png --tools tools.png --viewer row.png
```

The Card example (`card`) has a tool: its opening spring, corners and dimming.
