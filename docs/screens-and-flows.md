# Screens, flows and the Canvas board

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

Not in the product spec. A prototype can have several screens, shown side by side on the Canvas, with flows between them that are patches.

Contents:

- [Screens in the model](#screens-in-the-model)
- [Navigation in the runtime](#navigation-in-the-runtime)
- [Flows](#flows)
- [Screens in the editor](#screens-in-the-editor)
- [The Canvas board](#the-canvas-board)
- [Agents](#agents)
- [Tests, the example and limits](#tests-the-example-and-limits)

## Screens in the model

- **A screen is a view with a setting**, like a stack: `Layer.page` (true, or absent) on a plain view directly in the root makes `Layer.isPage`.
  - There is no second root and no new `ViewType` (a screen can still be a stack or hold a shader); the version is still 4.
  - `Layer.settlePages`, run by `normalize`, drops the setting anywhere else, so it never survives inside a container or a component.
  - A document with no screens has one, the root, exactly as before.
- **Names and icons.** The interface calls a page a Screen, and the root "Device" once it holds some. A screen's icon is `screenSymbol` (a page with something on it), the Device's a phone, a plain view's an empty rectangle. Navigate and Navigate Back have their own icons (`patchSymbol`) rather than the State category's switch.
- **A screen fills the device.** The root's layout (`placePages` in `Layout.swift`) gives each page the root's size and puts it at the corner. A `position` that arrives as an override counts as an offset from there, which is how the runtime moves one. `store.isPlacedByParent` is true for a page, so its x and y are dimmed and the Canvas does not drag it; `Layer.preset` shows only Fill on its patch.

## Navigation in the runtime

### Which screen shows

The runtime owns it (`Navigation`, `Navigation.swift`: plain values, tested alone by `NavigationTests`, like `GestureArena`). With no pages none of this runs.

- It keeps a stack of screens, the first page to start with, and at most one `Move`: the screen that travels, the one under it, a style, how much of it is in place, stepped with `Spring.step`.
- Each tick, after the patches and before what cables bring (`apply`), `Runtime.tick` writes `visible` off for every screen that is not there, and `position` or `opacity` for the two in a move, into `overrides`. So a cable on a screen still wins, as with `contentOffset`.
- The screen that travels is drawn over the others (`ResolvedLayer.bringPageToFront`), under whatever is in the root after the screens, which floats over all of them.
- A hidden screen takes no touches; its patches still run.
- `restart()` goes back to the first screen; a screen that is deleted leaves the stack (`settle(pages:)` in `compile`).

### Navigate and Navigate Back

- **Navigate** (`PatchKind.navigate`, category State) is attached by `layerID` to the screen it shows, so it sits at the top level beside that screen's patch; `DocumentStore.fits` lets it attach only to a screen.
  - In: Go (pulse), Style (Push, Modal, Fade, Instant, Morph; `Style.named` also reads "Switch", Instant's first name) and Response. Out: Progress, Arrived and Showing.
- **Navigate Back** (`navigateBack`) pops: the screen on top leaves the way it came, and one still arriving turns round where it is. In: Go, Response. Out: Can Go Back, Arrived.
- **Instant** changes at once and starts over on that screen, leaving nothing to go back to (tabs: choosing a tab from a pushed screen does not leave that screen to swipe back to).
- Roles `.navigate` and `.navigateBack`. An event (`Navigation.Event`) lasts through the frame after the one it happened in, which is when the patches pulse.

### What floats over every screen, and what covers it

- Views directly in the device (a tab bar) are drawn over the screens, and stay over a pushed screen.
- A screen presented with Modal is drawn over them too, as a sheet covers a tab bar on iPhone (`Navigation.coversEverything`, `ResolvedLayer.liftToTop`).
- A screen is opaque to touches: a finger on it never reaches what is behind it, though the screen itself listens for nothing (`touchBegan` cuts the hits at the first screen).
- On the Canvas an arrow from a view over every screen leaves from its copy on the screen beside the one it shows, and a view moved to another level has its patch put in free room there.

These three rules were found by `DesignerWorkflowTests` (see [Tests](#tests-the-example-and-limits)).

### Swipe back

A finger that comes down within `Navigation.edgeWidth` (20 points) of the left edge of a screen that was pushed drags it back as on iPhone.

- `Runtime.edgeSwipeTakes` runs before the gesture arena: the edge is the system's, and nothing under the finger hears it.
- `Navigation.dragBack` follows the finger without touching the stack (`Move.dragging`).
- `endDragBack` goes back past half way or on a flick to the right, and otherwise slides home with no event (`Move.quiet`).

### Morph

`Style.morph`: both screens stay where they rest and the runtime blends them after layout (`ResolvedLayer.morph`, `Morph.swift`).

- A view with the same name on both screens (a name used once on each, not repeated) moves and resizes from its frame on the one to its frame on the other, and blends `morphedProperties`.
- The arriving screen's fill and the views it does not share fade in; the leaving screen's fade out, and its matched views are hidden so each is drawn once.
- Limits: the frame is in the parent's coordinates (a scaled or turned container is not followed), and what is inside a matched view is laid out for its final size.

## Flows

- **A flow is not stored.** `store.flows` reads them from the graph: every Navigate or Navigate Back, with the view its Go can be followed back to (the first patch upstream that is attached to a view).
- `store.addFlow(from:to:style:)` makes the usual one in one undo step: the view's Tap patch (the one it has, if any), a Navigate on the screen, and a cable. `to: nil` makes a Navigate Back kept in the view's level.

## Screens in the editor

### Adding and arranging screens

- **`store.addScreen()`**: the first time, everything the root held goes into a new first screen with the root's fill and arrangement, and the patches and comments kept at the top go with it (`home`), so nothing built is left outside a screen. Also `moveScreen`, `setScreen` (Make Screen / Make Plain View in the outline's context menu), and Insert > Screen.
- Adding a screen shows the Canvas, and a document with screens opens with it shown.
- **New views go into a screen, not over all of them.** At the top level of a document with screens `store.containerForNewViews` is the selected screen (or the one holding the selection), else the first; `addView`, `insertComponent` and a paste from elsewhere all go by it. What is directly in the root beside the screens floats over every screen (a tab bar). A copied screen is pasted as a screen.

### How screens read in the interface

- The first screen added renames the root "Device", and new screens are numbered by their place ("Screen 3"). `Layer.typeName` says Screen, Device or the view's type wherever a person reads it.
- A screen's Inspector has only Fill and Arrange Children (`Layer.applicable`: its frame is the device's), with a footer saying what a screen is. The Device's has the size of every screen and its fill.
- The outline lists the Device and what floats over the screens under Views, and the screens in their own Screens section in board order, dragged to reorder (`moveScreen`).
- Selecting the Device on the Canvas outlines every screen. The Canvas says what a press does in a tooltip (`help(for:)`).

### Where the Viewer starts, and where it is

- **Preview from Here** (a screen's right-click menu on the Canvas or in the outline) starts the Viewer on that screen with nothing to go back to. `store.preview(from:)` sets `store.previewScreen`, which the Viewer hands to `Runtime.startPage` on every restart. It is not saved, and an assistant's replay always starts on the first screen, as its hidden run did.
- **Where the Viewer starts is marked**: the play mark before a screen's title on the Canvas (in the accent color when it is not the first), and "Start" after its name in the outline (`store.startScreen`). On that screen, Preview from Here becomes Preview from the Start.
- **The Canvas marks the screen the Viewer is on** with a green "Viewer" pill on its title (`store.viewerScreen`, set in `frameDidTick` only when it changes, so it costs nothing per frame).

### Move To

**Move To** puts a view on another screen or over Every Screen, for a tab bar or a status bar (`screenMoves(for:)`, `move(_:toScreen:)`, only for a view directly on a screen or in the device, keeping its place).

## The Canvas board

### The board

The Canvas is a board (`Board`, pure and tested by `BoardTests`): one frame per screen in a row, in document order, the first marked as the start. Nothing of it is stored.

- `CanvasView.resolve` resolves the document once with every screen there (`Runtime.showsEveryScreen` when components make it run a runtime).
- `CanvasView.trees` gives each frame the root with only its screen, and each frame has its own `LayerRenderer`.
- The picture is made again only when the document or the registry changed, not for a selection.

### Editing on the Canvas

Editing goes through the store's commands and follows the graph's levels.

- A click selects a view of the open view (or of the screen clicked on). A double-click or Return steps into a container and retypes a text in place; Escape steps out.
- A view its stack or grid places is dragged among its siblings and never given a position: it goes after every sibling whose middle the pointer has passed (`Snapping.place`). This stays put for rows of different sizes, where "the sibling under the pointer" swapped them back and forth.
- A free view snaps to its siblings and its container (`Snapping.snap`; Command suspends it) with guide lines.
- A drag from empty room is a marquee. A view let go over another screen moves to it.
- A new view goes into the open view where it was drawn (`addLayer(_:frame:into:)`).
- A screen's title selects it and drags it among the others; "+ Screen" adds one. A double-click on a screen's title renames it in place (`beginNameEditing`).

### What a press would do

`CanvasView.spot(board:cursor:)` is the one place that says what is at a point (`Spot`: the add-screen slot, a title, the flow handle, a resize handle, an arrow, the view a click selects, empty room on a screen, outside). These all go by it:

- `mouseDown`;
- the hover highlight;
- the cursor (`cursor(for:)`: a pointing hand on what is clicked, the system's resize cursors on handles, a crosshair with a drawing tool, an open hand with the space bar);
- the right-click menu (`menu(for:)`).

Add a new thing to press as a `Spot` case, not as a branch in `mouseDown`.

### The right-click menu

It fits what is under it:

- **On a view**: Step Into, Edit Text, "On Tap, Go To" (every other screen, and Back), Move To, Bring Forward and Send Backward, Duplicate, Delete.
- **On an arrow**: its styles with the current one checked, and Delete Flow.
- **On a screen's title**: Preview from Here (or from the Start), Rename, Make First Screen (not on the first), Duplicate, Add Screen, Delete Screen.
- **Elsewhere**: Add Screen.

### How it looks

- Each screen lies on the board as a sheet with a soft shadow (`paperLayer`, under the renderers) and a hairline edge.
- A dashed slot the height of a screen after the last one adds a screen.
- Inside a view everything else is dimmed (`scrimLayer`, an even-odd hole round the open view).
- A view being dragged has a badge with its size while it is resized and its position while it moves (none at rest, so it never covers what is below; the Inspector says both).
- The screen a dragged view or a drawn arrow would land on is outlined.
- Colors are the system's (`updateLayer`), so it follows light and dark.

### Whole pixels

Everything the Canvas draws over the screens is on whole pixels. A new overlay goes through these; do not hand a fractional point to a layer.

- `redraw` puts the board's corner on a pixel (`pixel(_:)`), so every screen starts on one.
- `sheetRect`, `outline(of:lineWidth:into:)` and `crisp(_:lineWidth:)` put boxes on pixel edges and move a line an odd number of pixels wide by half a pixel, so a hairline is one sharp pixel (`1 / pixelScale`) and a selection outline is not a blur. A turned view keeps its true corners.
- Labels are `CanvasPill`: as wide as their text measured in their font, an even number of points, the text centered from the font's own height, and placed on pixels.
- Marks that are shapes are drawn as paths, not as glyphs in a text layer (the plus in the slot, the play mark before the first screen's name, the arrow in the flow point), because a glyph's box is not where the glyph is.

### Handles and the flow point

- Only the four corners are drawn (`drawnHandles`); a side is taken hold of anywhere along it (`resizeHandle(at:)`).
- That leaves the middle of the right side for the point flows start from (`flowHandleCenter`, a filled disc with an arrow, `nodeRadius`). Dragged to another screen it offers the styles, to its own screen Go Back, to empty room a new screen to go to.
- A view too small on screen for handles has none (zoom in, or use the Inspector), and its flow point stands just outside it.

### Arrows

Arrows are drawn for `store.flows`: from the view to its screen's frame, round underneath when a screen is between, with the style in a pill that picks the arrow too.

- **Built to meet things exactly** (`Arrow`): the line starts on the view's edge and stops at the back of the head (`headLength`), so its round end never shows past the tip, and the tip is on the screen's edge.
- **Labels**: a side arrow's label sits on the line in the middle of the room between the two screens (`Board.gap` is 200 so there is room for it zoomed out); one that goes round underneath has it at its lowest stretch.
- **Ways back** (`FlowArrow`) go wherever the person came from, so they are dashed and say Back:
  - to each screen beside it that has a flow to its screen, an arrow;
  - when that screen is further away (an arrow would go round underneath and tangle with the forward one), a short mark out of the screen labelled "Back to <screen>";
  - with nothing known to lead there, the same mark labelled Back.
- An arrow that starts at the selected view or ends at the selected screen is drawn in the accent color.
- An arrow is selected as its patch (`store.show`), so the Inspector shows Style and Response and Delete removes it.

### Getting around

Scrolling pans, and a pinch or Command-scroll zooms. The space bar held makes a drag move the board. Command-0 shows every screen, Command-1 the true size, Command-2 the selection (or its screen when the selection is small: `zoomToSelection`), Command-= and Command-- step.

## Agents

- `add_view` kind `screen`; `add_flow {from, to, style?, source?}` or `{from, back: true, source?}`.
- `get_document` marks screens (`"screen": true`) and lists `flows`.
- A view an agent adds with no `parent` goes on the screen the same batch last added or placed something on, else the selected screen or the first (`AssistantToolbox.defaultParent(_:)`, which takes the batch; also for `insert_component`). `parent: "device"` (or `"screen"`) is the root, over every screen.
- `view_prototype` and `interact_prototype` take `screen` to start their run there (`ViewerSnapshot.bitmaps(startScreen:)`), and the Viewer's replay of it starts there too (`replayInViewer(_:from:)`).
- `AgentServerTests.anAgentBuildsScreensAndFlowsOverMCP` does all of it over MCP. `AssistantPrompt.flowExample` is run by a test as written.
- The sketch guide maps `NavigationStack`, sheets and navigators to screens and flows.

## Tests, the example and limits

- **`DesignerWorkflowTests`** builds a tab bar app from an empty document the way a person does on the Canvas (draw, add screens from the slot, step in, Move To Every Screen, draw flows) and plays it: tabs, a push, a sheet over the tab bar, Back. It found the three rules under [What floats over every screen](#what-floats-over-every-screen-and-what-covers-it); add a walk-through there for a workflow a change affects. `TANGO_WORKFLOW_OUT=<folder>` keeps the document it builds, to look at with papertool.
- **`CanvasInteractionTests`** sends presses, drags and keys to a real `CanvasView` in a window that is never shown (`windowPoint(forBoard:)` says where a board point is) and reads the document back: selecting through levels, moving and snapping, moving between screens, reordering in a stack, resizing, drawing into the open view, retyping a text, the flow handle (`flowChoices` is what its menu offers; the menu itself is not opened in tests) and deleting an arrow. A change to the Canvas's mouse handling gets a test there.
- `RandomizedTests` adds, moves and unmakes screens and draws flows.
- **The example** is `Gallery` item `flow` (`ScreenFlow.tango`, Screens and Flows): four screens with Push, Morph, Modal, shelf Navigation Bars, back, and swiping back.
- **Limits**: every screen has the device's size; frames cannot be placed freely on the board; swipe back is from the left edge of a pushed screen only (no edge gestures of a person's own); the Canvas does not play the prototype.

With one view selected, hold Option over another view on the same screen to measure the gaps or differences between corresponding edges. Hover the selection for its parent, or empty room for the screen. Labels use the axis-aligned bounds after transforms, in document points independent of Canvas zoom. Dragging hides measurements.
