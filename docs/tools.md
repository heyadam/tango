# Design tools

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

Built outside the spec, like the assistant. A **design tool** is a small panel of controls (sliders, switches, a picker, a spring or curve to drag, a live graph) beside the prototype in the Viewer, for tuning a design while it runs. The assistant, an outside agent or a person makes one. In code the type is `DesignTool` and the operations are `*_design_tool`, since "tool" already means the canvas tool and the assistant's function tools; the interface says "Tools".

Contents:

- [Controls are patches](#controls-are-patches)
- [The model](#the-model)
- [Store commands](#store-commands)
- [The assistant and outside agents](#the-assistant-and-outside-agents)
- [The Tools panel](#the-tools-panel)
- [Cost of a drag](#cost-of-a-drag)
- [Trying it](#trying-it)

## Controls are patches

Each control is a real patch in the Controls category (`PatchCategory.control`, kinds in `PatchKind.controls`, definitions in `Sources/PaperEngine/ControlPatches.swift`), drawn in orange, a card color no other patch has (`EditorColors.Patch.control`), and cabled into the inputs it drives. Its range and choices are its own inputs. So tools save with the document, undo, run on the iPhone player, and any patch or extension works with them with no second system.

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

### How values pass

- **The engine never clamps.** A control passes its value on (finite: not-a-number is 0); the panel clamps and snaps what it writes (`ControlRange.fit`). So removing a control keeps exactly what it gave, and editing a range never changes a value.
- **A picker's `value` port** offers the choices its own `options` lists (`PatchRegistry.ports(for:)`, parsed by `PatchKind.choices`). Options change ports, so an options edit is never a values-only change (`DocumentStore.changesOnlyValues`, `Runtime.literalChanges`).
- **The Curve Editor feeds motion as text**: an Easing Animation's Curve takes `cubic-bezier(…)` as well as its own curve names (`CubicBezier`, `EasingCurve.function(for:)` in `Spring.swift`). `SketchChanges.motion` follows a cable from a control to its numbers, so code carried back has the tuned spring or curve.
- **Older apps**: an older app or player that does not know a control kind has nothing on that cable, so the driven input falls back to its default. Removing the tool with its values kept before sharing avoids that.

### For designs with AI in them

People tuning a design that calls a model change its system prompt, its model, and what is asked of it, and want to see what comes back.

- A **Prompt Editor** goes on an AI patch's instructions (counted in tokens, with a larger editor).
- A **Picker** on its model already offers the patch's models.
- **Sample Inputs** feed its prompt one test input after another (‹ ›, going round at the ends).
- A **Button** on its Send asks again. Its pulse is fired by `Runtime.press(control:)` from the panel, not by an edit, so a press is never an undo step; on the player, with no panel, it never fires.
- A **Value Monitor** in the cable from its text or object shows the answer as it streams, JSON laid out, with a way to copy it.
- When removed, a Button bakes to nothing; a Monitor, like a Value Graph, is spliced out of its cable.

Values an agent gives a control when making it are where the tool starts (`rememberStart`), so Reset comes back to them.

## The model

- `Graph.tools: [DesignTool]` (an id, a name, and its control patches in panel order), beside `Graph.comments`, so inside a component the tools are the component's and travel with `inside(of:)` / `merging`. Written only when there are any; document version stays 4.
- `Graph.settleTools()` runs last in `Document.normalize`: a tool names only control patches that are there, each in one tool once.
- A control in no tool (`Graph.looseControls`, say one added from the Patch Library or pasted) shows last in the panel under "Controls".

## Store commands

`Sources/PaperEditor/ToolCommands.swift`, each one undo step:

- `addTool`, `renameTool`, `moveControl`, `setToolOrder`.
- `addControl(kind, to:label:drives:inputs:)` seeds the control from the first input it drives, cables it in, and puts it in that input's level. The seed is that input's value and a range from `ControlRange.suggest`: opacity 0–1, scale 0–2, rotation ±180, response 0.05–2, damping 0.1–1.5, duration 0–2; otherwise 0 to twice the value (twice the value to 0 when it is negative, 0–100 when it is 0) in 1-2-5 steps.
- `removeControl(_:keepValue:)` and `removeTool(_:keepValues:)` **bake**: what the control gives (`PatchRegistry.outputsAlone`) is written into each input it drove with `setLiteral`, which follows published ports and view properties. A control that is itself fed gives what it shows in the running prototype. With the value not kept (Remove and Restore Values) nothing is written, so each driven input goes back to its own stored value. A Value Graph or Value Monitor is spliced out of its cable instead, either way.

## The assistant and outside agents

These are `edit_document` operations (`AssistantToolbox.perform`), so the built-in assistant, its agents and MCP agents all have them:

- `add_design_tool {name, ref?, controls: [control]}`; a control is `{kind, label?, ref?, drives?: [{to, input}], from?: {from, output}, inputs?}`. Kind may be written with or without `control.`. A control may not drive an input that already has a cable, but a `graph` goes into that cable and plots what passes.
- `update_design_tool {tool, name?, add?, remove?, keep_values?, order?}` and `remove_design_tool {tool, keep_values?}` (keep defaults to true). A tool is named by ref, name or id.
- `get_document` lists `design_tools`, each control with its inputs, what it drives and what feeds it, so the model reads what the person tuned.
- The reference has a "Design tools" section and `AssistantPrompt.toolExample`, which a test runs.
- Adding a tool turns on `store.showsTools` and `showsViewer`.

## The Tools panel

### Where it shows

The Viewer has no child windows (they stutter when dragged), so design tools live inside the Viewer's own window while `store.showsTools` is on and any visible prototype has controls (`ToolsPanelView.hasAnyControls`).

- **Single prototype**: a drag-resizable column (default 280 pt, range 240–420 pt via `ToolsResizeDivider`) right of the prototype (`ViewerRowView`). Every size the window works out goes through `ViewerRowView.contentSize` and `prototypeHeight(for…)`, so the prototype keeps its size as the column opens, closes, or resizes.
- **Multiple prototypes (variation deck)**: the right-side column hides and each prototype cell (`ViewerDeckCell`) shows its own compact bottom tools tray (`DeckCellToolsTray`), synced to that cell's own `DocumentStore` and view highlights. The tray hangs from the bottom of its prototype as a card: square where they meet, rounded below, a hairline edge, filling the height the cell gives it (`sizingOptions = []`) and scrolling its controls inside, fading at the edges (`ToolsPanelView`'s compact `tray`, disclosure sections over rounded wells rather than the grouped form). The trays start closed, each only its "Design Tools" bar with its count of controls (`ViewerDeckView.collapsedToolsHeight`); one open state is shared by the row (`ViewerDeckView.toolsState`, `DeckToolsState`), so a click on any bar opens or closes them all, they stay level, and the window refits (`onShapeChange`), each prototype keeping its height. Open, they are 220 pt tall by default, drag-resizable 150–380 pt across the row; the handle shows only while they are open.
- **Showing and hiding**: from the Viewer's own title bar (`ViewerTitleControls`), the editor toolbar beside Viewer, and Prototype > Show Tools, whenever the document or any variation slot has controls.

### The panel

`ToolsPanelView` (`ToolsPanel.swift`) is a grouped `Form` on a translucent material surface, with a collapsible section per tool.

- **Tool header**: a disclosure chevron, a 1-click Reset pill (showing how many controls changed from design values), and a menu (Rename, Show in Graph, Reset All, Remove and Keep / Restore Values).
- **How controls write**: sliders write `setLiteral(interactive: true)` and end the step when the drag ends; steppers, switches, pickers and text fields write directly; the color well ends its step a moment after the last change and supports inline hex editing.
- **Drawn controls**:
  - `XYPad`, with inline editable X/Y fields and double-click reset;
  - `SpringCurveView`, directly draggable for Response and Damping, with a `SpringPreset` menu and nested sub-sliders;
  - `BezierEditor`, with `-0.5...1.65` vertical headroom for Overshoot/Anticipate and live drag coordinates;
  - `LiveGraphView`, an oscilloscope-style right-aligned scrolling trace with area fill and a leading dot, fed by `store.addFrameObserver`.
- A control whose own input has a cable shows what arrives, read-only.

### Look and feel

- `PanelStyle`: one 12-point size for every name and value, as an inspector has, and one drawn style (`Canvas2`: a well, faint guides, translucent badges, white handles ringed in the accent) for the pad, the curves and the graph.
- Numeric values (`ControlNumberField`) show a hover/focus pill, read in the unit of what their control ends up changing (`ControlUnit`: 28 pt, 45°, 40%, 0.5 s), and widen the range if typed outside it. Slider and stepper ranges can also be edited inline with "Edit Range…" (`store.setRange`).
- Pickers use segments only when options are short (`ControlPickerLayout.usesSegmented`), falling back to a menu for longer labels such as model IDs.
- AI controls include an expandable `MonitorView` with copy confirmation and a clickable sample-jump menu in `SamplesRow`.

### Originals and reach

- A tool remembers the design's values its controls took over (`DesignTool.originals`). A moved control shows an accent dot that turns into a 1-click Reset button on hover, and sliders mark the original value on their track.
- Hovering a control lights up what it reaches (`DocumentStore.reach(ofControl:)`): its patches and cables in the graph, and the views it changes in the Viewer. The overlay clears during an active drag so visual changes can be judged cleanly.

## Cost of a drag

Each slider step hands the runtime a new document. When only stored values of the screen's patches changed (not views, component ports, broadcasts or a picker's options), `Runtime.update(document:)` remakes just those compiled patches instead of expanding and compiling everything (`literalChanges`, `updateLiterals`; `LiteralUpdateTests` checks it against a whole compile for every example).

In release, the slowest example (`kit`) went from 6.1 ms a step to 0.8 ms, most of it the frame itself; the store's half is under 0.1 ms. `ENGINE_PERF=1 swift test -c release --filter "ControlLatency|ControlStoreLatency"` prints both.

## Trying it

```bash
swift run papertool editor card out.png --tools tools.png --viewer row.png
```

Two gallery examples ship with design tools: `card` (opening spring, corners and dimming) and `product` (Lighting: key brightness, direction, height, fill, color and room rotation).
