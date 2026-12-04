# The editor, the assistant and outside agents

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

## Contents

- [How the editor works](#how-the-editor-works)
- [The Viewer](#the-viewer)
- [How the assistant works](#how-the-assistant-works)
- [Agents inside the assistant (Multi-Agent)](#agents-inside-the-assistant-multi-agent)
- [How outside agents drive the app](#how-outside-agents-drive-the-app)
- [A scratch pad for code](#a-scratch-pad-for-code)
- [Gotchas](#gotchas)

## How the editor works

### The window

- **Two view modes (`store.viewMode`: `EditorViewMode.design` and `.agent`).** Both layouts share the same `DocumentStore`, `AssistantChats`, selection, open level, undo stack, and single live `ViewerPanelController` (`ViewerSession` + `ViewerPane` sit outside the mode switch so switching modes — or attaching and detaching the Viewer — never interrupts a running prototype or an in-flight agent). Mode and Viewer placement are per-window UI state, never saved in the document.
  - The interface calls Design mode **IDE** and Agent mode **Agents**. Switched by a segmented control (`IDE | Agents`) at the toolbar's trailing edge, just before the right sidebar's button, View > IDE (`Option-Command-1`), and View > Agents (`Option-Command-2`), with a pure opacity fade (`ModeFadeIn`) respecting Reduce Motion. While in Design mode, an accent dot on the `Agents` segment signals working chats or unseen answers.
  - **Design mode** (the default; Viewer docked by default, detachable into a floating panel) is the outline of views / assistant sidebar, the patch graph (`store.showsPatches`, Option-Command-P) with optional Canvas above it (`store.showsCanvas`, Option-Command-C); hiding one while the other is hidden shows the other, and `bringGraphIntoView` shows a hidden graph, then the Inspector (`store.showsInspector`) and, while the Viewer is attached, the docked Viewer (`store.showsDockedViewerPane`, `DockedViewerPane`) at the window's edge: graph | Inspector | Viewer, side by side in one `WorkspaceSplitView`. The toolbar's Viewer toggle is its last item, right of the Inspector toggle, in both modes.
  - **Agent mode** (`AgentModeView.swift`, hosted in the same root `NavigationSplitView` as Design mode so sidebar safe-area insets and toolbar tracking stay native) is chat-first: a collapsible native chat-history sidebar (`store.showsAgentSidebar`, collapsed by default when there is one chat), the centered conversation and prominent composer (`AgentChatSurface`) with an optional middle summoned Canvas / Patch Editor split pane (`store.agentPane`, `AgentWorkspacePane`) expanded from an inline edit card, tool chip, reference chip, the toolbar's Canvas and Patches toggles, or `Option-Command-C` / `Option-Command-P`, and a right sidebar at the window's edge (`store.showsAgentInspector`, `AgentRightSidebar`), chat | pane | sidebar in one `WorkspaceSplitView`, with a segmented switcher for **Viewer** (docked by default in Agent mode, with generated Design Tools below it), **Inspector**, and **Views**.
  - **The workspace split (`WorkspaceSplitView.swift`).** Each mode's panes sit in one `NSSplitViewController` (`WorkspaceSplitController`) whose items host SwiftUI (`NSHostingController`, `sizingOptions = []`, with the scene's focused values published again inside, since the menus read them, and the scene's Settings action as `sceneOpenSettings`, which the composer's "Add a Key in Settings…" uses). Neither mode uses the window's `.inspector` column: that is a second split that knows nothing of this one, and a hidden one could be dragged back open from the window's edge. The set and order of panes never change; a pane that can close (`setShown`) collapses, so its neighbours never jump. Each pane after the first keeps its width by a constraint of its own at priority 490 (above the split view's holding priorities, below a window resize), so the first pane (the graph, the chat) takes a window resize. A divider drag is run by a local mouse monitor, not by `NSSplitView`, which resized the panes with the lowest holding priority rather than the two beside it and never started a drag beside the graph: it changes only the kept widths of the two open panes either side of the divider, within both panes' limits (a pane the window is too narrow to give its kept width is held at the width it has while the drag lasts, so it does not move, and gets its kept width back after, so a wider window gives it room again), and on release, if the divider moved, merges those two widths into what `UserDefaults` keeps (`WorkspaceSplit.IDE`, `WorkspaceSplit.Agents`), so another window's are not written over and they come back at the next launch. A pane that can close and is dragged under half its minimum closes, through its `setShown`, as a native split's does. The monitor takes a press only where the window's own hit test lands in the split, so a HUD or the toolbar drawn over a divider keeps its clicks, and not while a sheet is up; a divider is its line and 3 points either side, so the panes' own edges (a scroller, the prototype) keep theirs; a drag the workspace leaves mid-way (another tab brought forward) ends when it goes; it uses up the rest of a double-click on a divider too, which would otherwise reach the pane under it (the graph opens the Patch Library on one). The controller's arithmetic is tested in `WorkspaceSplitTests`.
- **The window toolbar** keeps the mode switcher and playback controls anchored across both modes:
  - over the sidebar (Design mode): the Views | Agent switch and the sidebar's one button;
  - beside the title: Done while a component is being edited, plus Insert (`+` menu) in Design mode or New Chat in Agent mode;
  - in the middle: in Design mode the Canvas tools (only while the canvas is shown), then the Canvas and Patches toggles and Fit (in Agent mode the Canvas and Patches toggles for the summoned pane); followed in both modes by Device (not inside a component), Tools (only when the document has design tools), Restart and Play on iPhone (`DeviceLinkButton`);
  - on the right: the `IDE | Agents` segmented control, the Inspector toggle in Design mode or the Right Sidebar (Viewer / Inspector / Views) toggle in Agent mode, and last the Viewer toggle.
- **The leading sidebar (Design mode)** shows either the outline of views or the assistant, switched by a segmented control in the sidebar's part of the toolbar as Xcode switches navigators (`store.sidebarMode`, `store.showsSidebar`, bound to the split view's column visibility). The interface calls the assistant "Agent".
  - The sidebar's toolbar keeps one button after the switch in either mode (Group, or New Chat), so the switch does not move.
  - The trailing column is the Inspector only (`store.showsInspector`).
- **The app opens with a welcome window** (`WelcomeView`, a `Window` with `.defaultLaunchBehavior(.presented)`, which keeps `DocumentGroup` from showing its Open panel at launch). It has:
  - a top bar with the Tango mark, a centered Liquid Glass switcher (`All`, `Showcase`, `Patterns` and `Recents`), and New / Open / Full Gallery actions;
  - a hero infinite 3D carousel (`WelcomeGalleryCarousel` in `WelcomeCarousel.swift`) of the gallery examples, with ambient color bleed sampled from each rendered thumbnail (`WelcomeThumbnails` / `WelcomeColorSampling`), trackpad, drag and keyboard navigation, and gentle auto-advance that pauses on hover;
  - a visual `Recents` grid (`WelcomeRecent.list`: Tango files still there, not the gallery's temporary copies);
  - when at least one AI provider is ready (`WelcomeAIStatus` in `WelcomeAI.swift`), a separate Liquid Glass prompt footer (`WelcomePromptDock`) that creates a new prototype, or remixes a carousel example, straight into a new document's agent session (`WelcomePromptLaunch`).

  It closes itself once a document window comes forward; Window > Welcome to tango (Shift-Command-1) brings it back.
- **Settings is three toolbar panes** (`AgentSettingsView`, a `TabView` in the `Settings` scene, as a Mac app's settings are): General (what recordings and the Viewer show), AI (providers and keys) and Agents (the MCP server, the commands to connect, the sketch requests).
  - A pane is one grouped `Form`, as tall as what is in it; AI is the long one and scrolls.
  - Wording follows the Mac's: section titles and buttons in title case, switches and row labels as sentences, a footer under a section for what it means, a status beside a provider's name with a checkmark as well as a color.
  - A new setting goes in the pane it belongs to, not in a new window.

### Selection, the Inspector and adding views

- **One selection.** `store.selectedNodes` is it; `selectedLayers` is computed from it (the views whose patch is selected), and setting it selects those patches and scrolls a single one into view. Do not add a second stored set.
- **The Inspector follows the selection.**
  - One view: its properties (`inspectorSections`).
  - One patch that is not a view (`store.selectedPatch`): `PatchInspector`, with its name (`renamePatch`), its type for a generic patch, its input count, and its inputs as the same `ValueEditor` controls (`setLiteral`, so each edit is an undo step).
  - A cabled input names where it comes from (`store.cableSource`) with what arrived. Outputs show live values (`store.liveValues`, `Value.liveSummary` for loops) and where each goes (`store.cableTargets`). Both are followed through the ports that publish them, where a cable from outside wins; the names are links that `store.show` the other patch.
- **Moving round the graph.** Scrolling pans and Command-scroll or a pinch zooms. Holding the space bar, a drag anywhere moves the graph (`Drag.pan`), as on the Canvas: the open hand while it is held, the closed one while it drags. It is let go of when the graph loses the keyboard or the window stops being key, since its release then never arrives.
- **The Patch Library** (`PatchLibraryView`, Option-Space, Patch > Library…, Return in the graph) is a popover: search, a sidebar of categories, the list, and a pane explaining the selected item.
  - What that pane says beyond the summary is `PatchGuide` (PaperEditor): details, a tip, a note per port and search tags for every built-in patch and view type. A new patch needs an entry there, or `PatchLibraryTests` fails.
  - Search ranks the name, then the tags, then the text (`LibraryItem.search`).
- **Adding views.** Views are added from the Patch Library (its first section), the toolbar's Insert menu (its Add View submenu) or the menu bar's Insert menu (`store.addView`); the new view goes inside the selected container. Deleting a view's patch deletes the view; renaming it renames the view; editing a value on it is `store.setInput`, the same as the Inspector.

### The store

- `DocumentStore` owns the document. Every change goes through `apply(name) { }` (one undo step) or `interactive { }` … `endInteractive(name)` (a drag). `transaction(name) { }` wraps several `apply` calls into one undo step.
- **Editing inside a component:** `store.document` is then a view of the component as if it were a document (root layer as the screen, its graph as the graph), so editing code needs no special cases. Use `store.fullDocument` only for what must see the whole file (saving, component lists).
- The Canvas shows stored view values (the document's graph is not run) but does run component internals, so instances show their configured state. Every screen is there at once, each in its own frame.

### The patch graph

- **The patch graph sits on a 12-point grid** (`PatchGrid` in `PaperModel`, which also holds the patch metrics so `normalize` can find room for a new view's patch).
  - Every `PatchLayout` measure that places a patch, a row or a port (width, title, subtitle, row height, padding) is a whole number of units, so a patch on the grid has its ports on the grid and aligned ports give straight cables.
  - Inputs run down the left edge and outputs down the right, sharing rows, so a patch is as tall as its longer side. Measures inside a row (value columns, corner and port radii) are free.
  - Anything that places a patch snaps it (`PatchGrid.snap`); dragging snaps unless Command is held. Keep new constants that place rows or ports multiples of 12.
- **Cables are one plain curve** (`PatchEditorView.Cable`): from the output to the input, its control points pulled out sideways by half the horizontal distance between them (36 points at least). Nothing routes a cable around the patches between its ends, so place an example's patches in rows and columns that keep its cables clear of them.
- **Cables show live data.** `PatchEditorView.frameDidTick` notes when each connected output last changed; for a moment after, the cable glows and shows a capsule naming its value.
  - Each value sent also launches a streak of light (`PatchEditorView.Streak`) from the output that crosses the whole cable and flares into the input; a value that keeps changing sends one every `Streak.interval`, so it reads as a steady train.
  - A streak is stacked strokes ending at its front (a smooth comet, no seams) with one blurred bloom layer per cable, clipped to the cable.
  - A selected patch keeps the labels on everything upstream of it.
  - The view redraws only while something is moving, and streaks are skipped under Reduce Motion.

## The Viewer

- **Attachable and detachable (`ViewerPlacement`: `.floating` or `.docked`).** A single `ViewerPanelController` (owned lazily by `ViewerSession` in `EditorView`) reparents its live `ViewerRowView` between an independent floating `NSPanel` and a `DockedViewerStageView` inside the editor window — preserving runtime state, animations, hardware services, AI calls, and video playback (`ViewerView.isReparenting`).
  - Defaults are per-mode (per-window UI state, never saved in the document; the window keeps its mode and both placements in `@SceneStorage`, so a window restored at launch comes back as it was: `DocumentStore.restoreWindowState`). The floating panel can join a full-screen editor window's Space (`.fullScreenAuxiliary`). Defaults: `.docked` in both modes. Prototype > Attach Viewer to Sidebar / Detach Viewer to Window (`Shift-Option-Command-V`) and the Viewer's own Attach/Detach button toggle placement freely in either mode (locked while a recording is in progress so movie frame dimensions stay fixed). For the same reason the view mode cannot change while recording when either mode attaches the Viewer (`DocumentStore.canSwitchViewMode`), since switching would move it. The docked stage is made before it is in a window, so when the stage joins or leaves one it settles the row and its activity again (`dockWindowChanged`); a stage the row has already moved on from changes nothing, so a pane going away does not take the Viewer from the one that replaced it. Leaving a window always stops the display link and lets go of held keys, even in a move. A move between containers decides what is out of sight a moment later, once the new window is shown, so speech and the microphone go on (`ViewerView.viewDidMoveToWindow`). Picking a view in the Viewer ends when the Viewer goes out of sight, and a press that picks sends no touch at all, its drag and release included (`ViewerView.isPressPicking`). SwiftUI may take the docked stage out of the window before dismantling it, so the stage marks its Viewers as moving for that moment (`DockedViewerStageView.viewWillMove(toWindow:)`): the controller quiets what is out of sight, but nothing in flight is torn down.
  - When **floating**, it is an independent floating `NSPanel`, deliberately not a child window (child windows stutter when dragged), with solo Design Tools in a right-side column.
  - When **docked**, it sits in the right sidebar's `Viewer` tab in Agent mode (`AgentRightSidebar`) or alongside Canvas/Patches and Inspector in Design mode (`DockedViewerPane`), centers the aspect-ratio-fitted prototype on an adaptive stage so recordings and touch cursors stay strictly within the prototype bounds, places solo Design Tools in a full-width resizable tray **below** the Viewer (`ViewerRowView.ToolsPlacement.bottom`), and scales cleanly instead of mutating screen dimensions in Resizable mode. Variations take whichever grid draws them largest in the pane (`ViewerDeckView.bestGrid`, `columns`): two by two in a tall, narrow sidebar, one row in a wide one, a short last row centred; the floating window always keeps one row, since it is sized by it. While recording, the attached prototype keeps the size the movie began with and only re-centres as the window, pane or tools tray changes (`ViewerRowView.place`); put out of sight by the person (another sidebar tab, the sidebar closed), the recording ends and is offered to be saved, as hiding the floating Viewer does.
  - Over the prototype the pointer is a round touch cursor (`ViewerView.touchCursor`), because prototypes are for phones. It is a system cursor, so a recording cannot capture it.
  - While an agent changes a prototype (the open document, `AssistantChats.isBuildingDocument`; an outside agent through the MCP server, `DocumentStore.isExternallyActive`, which holds for 6 s after each call; or a variation, `ViewerSlot.isWorking`), `ViewerView` shows `ViewerWorkingOverlay` over its screen: a Metal shader drawing a glowing rim that follows the screen's corners, a soft bloom and a band of light sweeping over a fine dot grid. The sweep takes 3.0 s while the agent thinks and speeds up to 1.5 s while its edits land (`noteEdit`); when the agent stops, one last sweep plays and it fades. Frames come from the Viewer's display link and stop when it is hidden or covered; under Reduce Motion one still frame shows. Movies and `ViewerDeckPicture` rows leave it out. Its shader is compiled the first time it shows.

### Viewer modes

The Device picker in the toolbar (`DevicePicker` and `ViewerMode` in `EditorView.swift`) offers iPhone 18 Pro, MacBook Pro and Resizable.

- **Devices.** The first two are device templates (`DeviceTemplate` in `PaperModel`: iPhone 18 Pro 402 × 874, MacBook Pro 1440 × 900, 16:10) that size the screen through `store.setDevice`; the Viewer window then keeps the screen's proportions.
- **Resizable** sets `Document.resizable` (`store.setResizable`, saved only when on): the Viewer window shows the screen at its size in points and takes any shape.
  - Resizing it (a drag of its edges, zoom, tiling) gives the screen the window's size (`store.resizeScreen`). A drag is one undo step, ended by `endScreenResize` in `windowDidEndLiveResize`; zoom and tiling are one through `endInteractiveSoon`.
  - The window's own size changes (`fit`, `place`, `keepOnScreen`) go through `arrange` and never edit the document.
  - The window is not resizable (`isResizable`) while a component is open, beside variations, or while recording.
- **Defaults.** New documents start at iPhone 18 Pro (`Document.blank()`), while a stored document without a size keeps the old 390 × 844 default; a size matching no template shows as Custom.
- **Adding a device:** add it to `DeviceTemplate.all`. The assistant's prompt lists them, and agents name one through `DeviceTemplate.named` (its `aliases` keep "Desktop" working), or "Resizable".

### A row of prototypes (`ViewerDeck`)

The Viewer's window is a row that grows (`ViewerDeck`, `ViewerDeckView`).

- **Slots.** A store has a `viewerDeck`: a list of `ViewerSlot`s (an id, a title, a `DocumentStore` to run, an owner, and optionally a status, a working flag and one `Action` for its caption). It holds no views and names nothing it is for, so anything may add one.
- **Cells.** `ViewerPane` hands `store.viewerDeck.slots` to `ViewerPanelController.update`, whose `ViewerDeckView` keeps the document's `ViewerView` first and a cell per slot after it (`setSlots`, matched by id and store, so a Viewer that stays keeps running). Each cell is a `ViewerView` of its own that follows its store with `withObservationTracking`, under a caption (`ViewerSlotCaption`: title, status, the action, Close) once there is more than one.
- **Sizing.** Every prototype is drawn at one height (`prototypeHeight`), so the row's size follows from it (`contentSize(prototypeHeight:)`).
  - The window has no fixed aspect ratio: `windowWillResize` derives one side from whichever the person dragged more.
  - Adding slots keeps the height and the top left corner and stays on screen (`keepOnScreen`, drawing smaller if the row is wider than the display).
  - With the last slot gone the prototype goes back to the height it had alone (`soloHeight`), where the row is now.
  - Only a frame the window has alone is kept for next time (`keepFrame`, by hand: `setFrameAutosaveName` would keep a row's).
- **No hardware in slots.** A slot's Viewer never uses the Mac's hardware: `usesDevice` is off (one camera, the document's prototype's) and so is `usesMicrophone`, which is what stops an AI patch recording there (`noMicrophoneBeside`), since those go through `AIService`, not `DeviceServices`.
- **Recording.** While the document's Viewer is being recorded the row holds still (`waitingSlots`), because a movie keeps the size it began with. Recording, live values in the patch graph and the store's `runtime` stay with the document's Viewer, since a slot's attaches to its own store.
- **Restart** restarts every slot (`DocumentStore.restartPrototype`), each on the screen the document is previewed from, where it still has that screen.
- **Closing.** A slot the person closes is kept (`ViewerDeck.close`) for `show(id:)` until its owner takes it away.
- **Pictures.** `ViewerDeckPicture.bitmap` draws the row without a window, for `papertool editor … --viewer`, on a controller that is not `live`: its prototypes send no requests and mirror among themselves only, so a picture reaches neither the network nor an open Viewer.

### Mirrored touches

Touches are mirrored across the row (`TouchMirror`, the deck's).

- **Broadcast.** Everything the person does to a prototype goes through `ViewerView.sendInput`, which tells the runtime and then `mirror.broadcast`. Each other Viewer of the deck gets `receiveMirrored`, which sends its own runtime the same event and draws the fingers as hollow rings (`ghostFingers`, fading for `touchLinger` on lift; `ghostFingerPositions` for tests). Points are screen points, mapped by fraction of the screen when two prototypes differ in size.
- **The pointer.** A pointer that is not touching is mirrored too, as a dotted ring (`ghostPointerRing`, a `CAShapeLayer`, hidden while a mirrored finger is down). It is broadcast whatever the source uses and drawn in every receiver, which costs no frames; each receiver sends it on to its runtime only if it has a Hover patch and is not playing a replay, which a pointer drifting past does not end.
- **Replays.** The assistant's replays do not go through `sendInput`, so they stay in their own Viewer. A mirrored touch ends a replay as the person's own touch does, and none starts over a mirrored finger.
- **Busy receivers.** A receiver busy with the person's own touch takes nothing new but still takes what ends (a lift, a cancel, a key up), so nothing stays held.
- **Leaving.** A Viewer that leaves the row while it was the last to broadcast or still holds something (`holdsInput`; `mirror.leave`, also from `stop()`), or the setting switched off, cancels what it held in the others (`dropMirrored`): touches cancelled, not lifted, so no tap happens there, and keys released (`ghostKeys`).
- A movie made without touches leaves the mirrored fingers out of each picture, as it does the person's own.
- **The setting** is `mirrorsTouches` in the defaults, on unless switched off: the hand button in the Viewer's title bar (shown while there are slots), Prototype > Mirror Touches Across Prototypes, and Settings.
- A Viewer holds its mirror weakly; the deck owns it. Each Viewer runs on its own display link, so the prototypes are in step by what they are told, not frame for frame.

### The host and recordings

- **The Viewer runs on `PrototypeHost`**, as the phone's player does: the runtime, renderer, pictures, videos, fetched fonts and icons, network requests (cancelled when it starts over) and Apple's models are the host's.
  - `ViewerView` adds only what the Mac has: the mouse, keys and trackpad, the display link, recording, the assistant's replays, `DeviceServices`, and the person's keys, through the host's hooks (`handlesAI` for `AIService`, which shares the host's `AppleIntelligence`; `forwardsRequest` for extensions' scripts and Unsplash; `assetSource` and `usesWebAsset` for the store's assets).
  - It makes its host with `startsAtOnce: false` and calls `start()` once those are set, so the first frame's requests reach them.
  - A new restart token stops what AI patches were doing (`ai.stopAll()`), and each frame fits the screen again if its size changed (`PrototypeHost.step`).
- **Recordings show touches by default.** For each recorded picture `ViewerView.recordedTouches` says which fingers are down (or just lifted and fading for `touchLinger` seconds, so a quick tap is visible), and they are drawn as layers for that one picture only; a resting pointer and an Option finger that is not pressing are left out.
  - The switch is Prototype > Show Touches in Recordings and Settings (`recordsTouches` in the defaults); `startRecording(touches:)` and `papertool record --no-touches` override it.
  - A tap that does not come from the mouse should go through `ViewerView.tap(at:)` so it shows too; its finger is down for one frame and lifts on the next, as a `ViewerSnapshot` tap is.

## How the assistant works

The chat in the leading sidebar (Views | Agent) builds views and patches on request. It is not in the product spec.

```
AssistantView  <->  AssistantSession  <-- JSON lines on stdin/stdout -->  Assistant/sidecar.mjs (Claude Agent SDK)
                         |
                    AssistantToolbox  -->  DocumentStore
```

### Providers and lines

- **Who answers is a provider** (`AssistantProvider`: Claude, OpenAI, Gemini, Local), and a model is a provider and an id (`AssistantSession.Model`, a struct; the lists per provider are in `AssistantProvider.swift`, OpenAI's being the Generate Text patch's).
- **`AssistantProvider.transport(for:)` picks the line:**
  - `ChatTransport` for Claude with a saved API key (`assistantClaudeUsesKey` on: native Swift on Anthropic's Messages API, with no Node to start), OpenAI, Gemini and Local;
  - `ProcessTransport` (the Node program and the Agent SDK, with cached `findNode` and `prewarmSetup()`) only for Claude signed in with this Mac's Claude account.

  A session or `AssistantChats` given a `makeTransport` uses that instead, which is what tests do.

### `ChatTransport`

`ChatTransport` is the native Swift loop for API-key and local providers: no Node, streaming and with tools. It sends the chat the same messages the sidecar does, so `AssistantSession` does not know which line it has.

- **Three dialects** (`ChatTransport.Dialect`, from `AssistantProvider.dialect`):
  - `anthropic`: Claude's `/v1/messages`, with `cache_control: ["type": "ephemeral"]` breakpoints on the system prompt, the tools and the latest user turn; `output_config.effort`; native `tool_result` inline images; thinking signatures kept.
  - `completions`: OpenAI's Chat Completions, which Gemini at `generativelanguage.googleapis.com/v1beta/openai`, OpenRouter at `openrouter.ai/api/v1` and local servers such as oMLX, Ollama and LM Studio speak.
  - `responses`: OpenAI itself, since its newer models refuse function tools on Chat Completions. Sent with `store: false` and `include: reasoning.encrypted_content`, every output item sent back as it came, tools not `strict`.
- **One loop.** Everything that differs between the three is in `ChatRequest` and `ChatStream`. `ChatStream` reads the stream, and `ItemScanner` (the sidecar's, in Swift) finds each operation of a call while it is written, so these models build live too.
- **Requests.** `ChatRequest` builds what is sent as plain functions. The six built-in tools come from `AgentServer.tools`, without `document`/`variation` and without a list of choices on a number, which Gemini refuses. `lines` is replaceable, and `ChatTransportTests` plays a server through it.
- **Retries.** Transient HTTP 429/500/502/503/529 and network errors retry with bounded exponential backoff (`sendWithRetry`).
- **Old pictures.** Tool-result screenshots older than the latest two picture-carrying turns are replaced by a short placeholder (`prunedMessages`), so a long chat's prompt does not keep growing.
- **Pictures on OpenAI and Gemini.** A tool's pictures follow its answer as a user message, since a tool message carries none; a model that is not shown pictures is told there was one.
- **Calls.** A call's extra fields are sent back as they came (Gemini's thought signature). A call whose arguments are not JSON is answered as an error and what streamed from it is taken back (`tool_abandoned`).
- **Safety.** Requests go through `PrototypeNetwork.session` and `guarded`, so a local address typed in Settings cannot drive the app's own agent port.
- **Turns.** Eighty requests an answer at most, as the sidecar (`mostTurns`; 200 for a leading chat, `mostTurnsLeading`).

### Keys and the AI pane

- **Keys are the AI patches' keys** (`AIKeys`, by account name: `anthropic`, `openAI`, `gemini`, `openrouter`, `local`, plus `unsplash` for the photo patches; the `AIProvider` calls forward).
- **Settings' AI pane** (`AISettingsPane`) has a section per provider, each with its status beside its name, its key (`APIKeyRow`) and a footer saying what it answers in.
- **Claude, OpenAI and Gemini** each say whether the agent signs in with the account an agent program is signed in to on this Mac or with the saved key (`Picker("Agent signs in with")`; `AssistantSettings.usesAccount`): Claude Code for Claude (the default, `assistantClaudeUsesKey` off), Codex for OpenAI (`assistantOpenAIUsesAccount`) and Antigravity for Gemini (`assistantGeminiUsesAccount`), the last two off unless chosen. The AI patches use the keys either way, so each key row stays.
  - **Each of them on an account says whether it can answer** (`AccountCheck.check`, which Welcome's probe reads too): it asks the program itself (`claude auth status`, `codex login status`, a session `agy` opens; `AccountProbes` stands in for them in tests). Signed in, the header says "Signed in" with a green check; for Antigravity found ready in the last hour and not asked again, "Ready" (`readyRecently`). Otherwise a row under the picker says what is wrong and the one step that fixes it (`AccountFix`): **Sign In…** when the program says it is signed out or, for Codex, signed in other than with ChatGPT (it runs what the chat's sign-in runs, `AssistantSession.signInLaunch`, so it works when the program is not on Terminal's PATH, as the copy the agent's SDK installed is not); a command to copy when Claude Code, Codex or `agy` is missing; a link when Node.js is; and "Couldn't check" when the program timed out (check again in a moment) or failed or answered in words not known here (with the status command to run in Terminal, `AssistantSession.statusCommand`), since that says nothing about the sign-in. Claude Code is found where Codex and `agy` are (`WelcomeAIStatus.findClaude`: the SDK's copy and the usual paths, then `ProcessTransport.findProgram`) and run with Node's folder on its PATH, as an npm install needs. If Sign In cannot open Terminal, the row shows what to run by hand. Every row has Check Again. The pane asks every time it appears (Settings' tabs keep its state, and leaving the tab cancels a check), when the pickers change and when Tango comes back to the front; a new run cancels the last and drops its answers, so an older "signed out" never lands on a newer "signed in", and each provider shows its answer as it comes (`WelcomeAIStatus.eachAnswer`), so a slow agy holds back only Gemini.
  - **Account sign-in for Claude is for development on one's own Mac.** While Claude is on an account the pane opens with an orange warning naming Claude Code (`AISettingsPane.accountWarning(for:)`), and its account footer says "For local development only." A build that is distributed must answer on an API key for it: Anthropic does not allow its consumer login in someone else's product. OpenAI and Google are exceptions. OpenAI's Codex app-server docs let a local or open-source app use app-server's own ChatGPT sign-in (never a commercial or hosted service), and Google's Antigravity terms allow a person's own Google account through the unmodified `agy` over ACP, so Codex and Antigravity are left out of the warning and their footers say what the terms allow. The app still treats account sign-in as the person's own set-up: it runs the program they installed and signed in to on their Mac. See "Account sign-in" below.
  - `ProcessTransport(apiKey:needsKey:)` adds `apiKey` to `start`, and the sidecar uses a key only when sent one, never one from the environment.
  - A program keeps what it started with, so the session notes how the provider signed in when the line opened (`AssistantProvider.credentials`: "account" or "key"). If Settings changed it since, the line is replaced at the next message, saying the conversation starts over. A key replaced by another is read afresh on each request (`ChatTransport.currentKey`). A problem the line reports is read by what it was opened with (`transportCredentials`, kept past the line's close), not by the setting when the problem arrives, so a program signed out still offers signing in after Settings moved to a key, and a key refused is not taken for a sign-out after it moved to an account.
  - `AssistantSession.isSignInProblem` is what counts as a provider refusing who asked: signed out ("not signed in on this Mac", which the Codex and Antigravity lines say), `authentication_error`, `invalid x-api-key`, unauthorized or a 401. On an account that is a `.signIn` entry naming the program, with a button that opens Terminal on its sign-in (`AssistantSession.signIn`: `claude auth login`, `codex login`, `agy`); a program that is not installed is a plain problem saying what to install. The Terminal script is written to the app's `Assistant` folder, made first if need be (`AssistantSession.writeSignInScript`): only Claude's sidecar install makes it, so a Mac that has used only Codex or Antigravity has none.
- **OpenRouter** (`OpenRouterSection`): a key, and the models the menu offers, chosen in the model picker and listed under it with their price and a remove button.
  - Its hundreds of models are opt-in: the chosen ones are kept as JSON in `assistantOpenRouterModels` (`[CatalogModel]`), with what OpenRouter said of each, and brought up to date whenever the picker loads the catalog.
  - The transport reads that (`ChatTransport.Config.follow`): a model OpenRouter says cannot take pictures (`input_modalities`) is not sent them, one without `reasoning` in `supported_parameters` is not given a thinking level (and the composer hides its Thinking menu, `AssistantSettings.thinks`), and one without `tools` is not sent the tools, since OpenRouter refuses such a request; that model can only talk. A model that names its levels (`reasoning.supported_efforts`) gets the one asked for or the nearest below (`ChatRequest.reasoning(_:supported:)`), so Extra High and Max reach it; others stop at high. A model never described (typed as `openrouter:<id>` to `papertool`, key in `OPENROUTER_API_KEY`) is assumed able. No fast mode.
  - OpenRouter streams a thinking model's reasoning as `reasoning_details` too (text with its signature, or sealed data). `ChatStream` pieces it together by index (`ChatStream.merge`) and keeps it on the assistant message, because Claude and Gemini through OpenRouter refuse the request after a tool call without it.
  - A new chat starts on the last model chosen only while it is still offered (`AssistantSettings.model`, `AssistantSettings.offered`): an OpenRouter model removed, or a local one hidden, gives way to the first its provider still offers, or Opus. Likewise an OpenAI or Gemini id only Codex or Antigravity listed, once that provider is back on a key, and a built-in id the program did not list while on an account (until it has listed any, every id stands).
  - Nothing identifying the app or the person is sent beyond the key; OpenRouter's optional attribution headers (`HTTP-Referer`, `X-Title`) are left out.
- **The model picker** (`ModelPickerView`, a sheet over Settings; `ModelCatalog` and `CatalogModel` hold what it does): a search field (every word must match the name, id or maker), filter chips for Tools, Pictures, Free and Chosen, a maker menu, and an order (Newest, Name, Price, Context). Each row is a checkbox with the model's name and maker, its context and price per million tokens read / written, and icons for tools, pictures and thinking; its description is its tooltip.
  - `ModelCatalog.parse` reads OpenAI's `models` shape, Ollama's, and the details OpenRouter, vLLM and LM Studio add. A detail a server does not give is nil, and a filter hides only a model that says "no", so a local server's id-only list is never emptied by the Tools chip. An answer that is not a list of models at all is nil, an error, so it never replaces the list kept from before. OpenRouter's routers' price of -1 is shown as none.
  - OpenRouter's catalog needs no key and is fetched at most once an hour (`OpenRouterCatalog`), afresh on Try Again; an empty answer is not kept. Its `:batch` variants are left out (only there: a local model may be called that). Its list opens on Tools, since a model that cannot call tools cannot build.
  - The picker is given the chosen ids as a set, and the chosen models themselves, so one OpenRouter no longer lists still shows, to be taken out. When the chips hide everything it says so and offers Clear Filters; with Chosen on, a model unticked stays in the list until the filter changes.
- **Local Models** (`LocalModelsSection`): which server (a preset or Other), its address, an optional key, and Connect, which lists the server's models into the defaults for the menu (a changed address forgets them). Also whether pictures are sent (off by default) and whether local models get the full instructions (`assistantLocalFullPrompt`, off by default).
  - The oMLX preset reads where oMLX listens from its own `~/.omlx/settings.json` (`OMLXSettings`: its menu bar app moves the port, so 8000 is only where it starts). When oMLX asks for a key and none is saved, it offers "Use oMLX's Key", read from the same file.
  - A key taken that way is tied to oMLX's address (`assistantLocalKeyServer`): `AssistantSettings.localKey(for:)` gives it to that server only, so changing the address to another server does not send it there. A key typed or removed in the key row clears the tie and goes to whichever server is set.
  - Choose… opens the model picker on the server's own list. Models taken out are kept in `assistantLocalHiddenModels`, so a model the server lists later is in the menu until taken out (`AssistantSettings.shownLocalModels`).
  - A preset matches an address on the same Mac whether it says localhost or 127.0.0.1 (`AssistantSettings.preset(for:)`).
- **The composer's menu** has a section per provider; one on a key with none saved (`AssistantComposer.needsKey`), with no local models or no OpenRouter models chosen offers Settings. OpenAI and Gemini on an account list what their program said the account may use (`assistantCodexModels`, `assistantAntigravityModels`, written when a line opens), and the built-in ids until it has. The last model chosen starts the next document's chat (`assistantModel`). An open chat whose model its menu stops offering because the provider's sign-in changed is put on the first it does offer (`AssistantSession.followSettings`, run when the settings change and before a message goes out), keeping what was said; its line, opened with the old sign-in, is replaced at the next message, as it is whenever the model shown is not the one the line started on, so switching the sign-in back first still sends the next message to the model shown. A line still open on the sign-in it was made with, or an answer under way, keeps its model.
- **Limits:**
  - Gemini through its OpenAI-compatible endpoint, not `generateContent`.
  - No request has been made to a real OpenAI, Gemini or local server from here, so the Responses events and Gemini's signatures are as their docs and others' bug reports describe them.
  - OpenRouter's catalog shape was read from its live `models` answer in December 2026; no chat has been sent to OpenRouter from here.
  - The Gemini ids and oMLX's port were read from their docs in November 2026 and not tried against a live account here.
  - A small local model may not manage the reference or the tools.

### The model menu, auth and setup

- **The model menu** is `AssistantSession.Model`: full model ids, Claude's shown by name and version ("Opus 5.5"), others as their ids.
  - Claude's and OpenAI's ids are `AIRequest`'s (Fable, which the assistant alone offers, and Gemini's are in `AssistantProvider.swift`); update them there when a new generation ships.
  - "Default" sends no model and shows the one Claude reports back (on the saved key, it asks for Opus).
  - The same menu has Thinking (`AssistantSession.Effort`, the Agent SDK's effort levels): it goes out in `start`, and a change mid-conversation is an `effort` message the sidecar applies with `applyFlagSettings`, so it needs no new chat.
  - The app's session starts on the last model chosen, or Opus (`AssistantSettings.model`).
- **Auth for Claude:** by default the SDK uses the Claude login on this Mac (`claude auth login`). That is for personal testing; Anthropic does not allow shipping claude.ai login in a third-party product, so a distributed build should answer on the saved key (the Settings choice above). `papertool assistant` reads other providers' keys from `OPENAI_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY` and, for a local server that wants one, `LOCAL_API_KEY`; with `--account` an `openai:` model goes through Codex and a `gemini:` model through Antigravity, with no key.
- **The sidecar's install.** `sidecar.mjs`, `package.json` and `package-lock.json` are SwiftPM resources. On first use `ProcessTransport` copies them to `~/Library/Application Support/Tango/Assistant/` and runs `npm ci` there (about 370 MB, it includes a Claude Code binary; the lockfile pins what was tested). Never run `npm install` inside `Sources/`: the whole folder is copied into the app.

### Account sign-in: Codex and Antigravity

OpenAI and Gemini on an account answer through a program the person installed and signed in to themselves, found as Node is (`ProcessTransport.findProgram`: the PATH, a login shell, then where installers put it). Both lines speak the sidecar's messages, so the session, the toolbox and the chat do not know the difference. Both run on `JSONLineProcess` (the pipes `ProcessTransport` also uses) and `JSONRPCPeer`, in an empty folder of the chat's own (`ProcessTransport.chatFolder`, removed when the line closes).

- **Codex** (`CodexTransport`): `codex app-server --listen stdio://`, JSON-RPC with no `jsonrpc` field.
  - The assistant's tools are Codex's *dynamic tools*: given in `thread/start` (each `{type: "function", name, description, inputSchema}`), each call arrives as an `item/tool/call` request and is answered with `contentItems` (text, pictures as data URLs). They cannot change after `thread/start`, so switching Multi-Agent starts a new chat, as with Claude Code. Not MCP: `codex exec` cancels MCP calls made without a terminal.
  - `thread/start` also carries the instructions (`baseInstructions`), `approvalPolicy: never`, `sandbox: read-only` and `ephemeral`. `account/read` with no account is "Codex is not signed in on this Mac."; an account of another kind than `chatgpt` (an API key, Bedrock, another provider) is refused in words that do not read as signed out (`CodexTransport.accountProblem`), since signing in again would not change it, and Welcome's probe takes only "Logged in using ChatGPT" from `codex login status` (0.172 prints "API key configured - sk-…" on a key). `model/list` fills the menu. The handshake and `thread/start` each have 90 seconds, ending in an error (and, for messages already waiting on the thread, done); a `thread/start` that times out or fails also ends the line (Codex stopped, `onClose(nil)`, a late answer ignored), so the next message starts a fresh Codex; a turn and a tool call have none, since they may wait for the person.
  - Fast is the model's own tier (`priority`), sent on every turn. Thinking is `effort` on the turn, with `summary: auto` so what it thought is shown. A turn's effort stays for the turns after it (the schema: "this turn and subsequent turns"), so Default sends the thread's own effort from `thread/start` (else the model's `defaultReasoningEffort`), never nothing. A message during a turn steers it (`turn/steer`). The person's pictures go as files in the chat folder.
  - **Confinement.** Codex's own tools are turned off as far as it allows (`CodexTransport.featuresOff`, web search), every approval it asks for is declined, and the MCP servers in the person's `~/.codex/config.toml` and plugins are each disabled for the chat: `codex mcp list --json` first, then one `-c mcp_servers={"<name>"={enabled=false,…},…}`, which Codex merges into them (`mcp_servers={}` alone clears nothing) and whose quoted keys spell any name. It fails closed: a listing that fails, times out (15 s) or cannot be read stops the chat with a setup error and Codex is never started (`CodexTransport.serverSettings`). A `CODEX_HOME` of the chat's own would drop the person's servers, skills and `AGENTS.md` at once, but was not taken: the sign-in (`auth.json`) would have to be copied or linked into it, and a token refreshed in one home, with its lock file (`auth.json.lock`) kept per home, could leave the person's own Codex holding a spent refresh token. That could not be tried without risking their sign-in. What cannot be turned off in 0.172: an `exec` with no files or network, its sub-agent tools (their calls of ours are refused), `apply_patch` (the sandbox refuses the write), and the person's skills list and global `AGENTS.md` in the prompt.
  - Tried against Codex 0.172 with a ChatGPT login: a chat, a tool call and its answer, and an edit through `papertool assistant … --account`; the MCP setting read back with `config/read` (every listed server off, its other settings kept); `account/read` and `codex login status` on an API key, in a throwaway `CODEX_HOME`. Reasoning, interrupting, steering, pictures, a failed turn and a `thread/start` that never answers are covered by a fake line only.
  - **OpenAI allows this for a local or open-source app** (the Codex app-server docs, "Auth endpoints", https://learn.chatgpt.com/docs/app-server, formerly developers.openai.com/codex/app-server, read December 2026; the page carries no date): a local or open-source application built on app-server authentication "can continue using it", while that authentication "has never been permitted for commercial or hosted services". Tango is both (an MIT-licensed app that runs on the person's Mac), and its line is the one those docs describe: the `codex` the person installed, as it ships, in Codex's own `chatgpt` mode, where Codex "owns the ChatGPT OAuth flow", and Tango never reads its tokens (`~/.codex/auth.json`); the agent loop is Codex's own, with our tools given as its dynamic tools. "Codex as a platform" (https://developers.openai.com/blog/codex-as-a-platform) names app-server as the way in "when the agent is part of the product itself", but says nothing about sign-in. What is not allowed or not said: the same note recommends moving to Sign in with ChatGPT, a separate mechanism (https://developers.openai.com/siwc) in which the app registers its own OAuth client, holds the token itself and passes it to app-server; its plan-usage docs cover open-source and locally hosted apps, and a paid or hosted app joins through an interest form (https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites: "launched with a limited set of partners"). Tango has not registered for it. A commercial or hosted Tango would need it or API keys. OpenAI's Terms of Use forbid sharing account credentials or making an account available to anyone else. Nothing addresses a signed build distributed free of charge beyond "local or open-source".
- **Antigravity** (`AntigravityTransport`): `agy acp --process-per-session --disable-telemetry --sandbox --agent tango-chat`, the Agent Client Protocol.
  - The tools reach it over MCP: `ChatToolServer` is an endpoint of the chat's own on 127.0.0.1, an ephemeral port and a bearer token, given in `session/new`. It listens with `AgentListener`'s async handler, which answers a connection's requests in order and holds the idle timer while an answer is owed (a tool may wait minutes for the person). A connection may have only so much waiting for answers, the one worked out among them (`mostWaiting`, 8 requests, and `mostWaitingBytes`, 8 MB of bodies, the one worked out's and a request half read's counted too): past that it is not read until answers make room, so what it sends waits in the socket rather than in memory; a request that would pass the bytes stays unread until it fits, and one larger than the budget runs alone, so a connection with nothing waiting is always read. A request half read when reading stopped gets its deadline again when reading resumes. The shared server, which answers at once, has no such cap.
  - **The chat runs as a custom agent of its own** (`AntigravityTransport.agentFile`), written to `.agents/agents/tango-chat.md` in the chat folder before `session/new`: `excludeDefaultComponents: true` drops agy's own prompt, the person's rules (`AGENTS.md`, `GEMINI.md`) and its built-in tools, `tools: []` adds none back, and the system prompt is the file's body. What remains (1.5.23): the chat's MCP tools, MCP `list_resources`/`read_resource`, and `manage_task`. agy runs its default agent, with every built-in tool, if it cannot find the file, without saying so; the prompt is also in `AGENTS.md` for that case, and then only the sandbox, the empty folder and the permission answers stand around its tools (reading files is not asked about).
  - Model and thinking level are the session's config options (`model` and `thought_level` by category; `session/set_config_option`). The models are kept for the menu from every session, and before any chat by `AntigravityTransport.refreshModels(defaults:)`, which opens a session with no tools in a folder of its own, sends no prompt and ends; the Welcome probe (`WelcomeAIStatus.probeAntigravity`, over `checkAntigravity`, which also says whether agy refused for want of a sign-in, was missing or failed: `AntigravityTransport.SessionCheck`) is ready only when that opened, and counts one from the last hour while `agy` can still be found, since agy saves even an empty session as a conversation; a line or listing that finds agy signed out or gone forgets that hour (`AntigravityTransport.forgetReady`), and Settings and Welcome asking at once share one probe. Welcome probes each provider's program at once and shows each as it answers, then moves the dock's model to one its menu offers (`WelcomeAIStatus.validated`, as `AssistantSettings.offered`). An id is matched exactly, else by prefix either way (`gemini-4-neon-high`, as `agy models` lists it, is `gemini-4-neon`). The `model` message is the one that answers; a model asked for that agy does not offer is said once, as an error, and agy's own answers. Default thinking sets back the level the session started at.
  - `session/request_permission` is allowed once only for a call whose `name` (agy's field beside ACP's) is exactly `mcp_tango_<tool>` with kind `other`; a title is never read. Everything else is rejected; `fs/*` and `terminal/*` are refused. `session/cancel` interrupts (`stopReason: cancelled`); a turn stopped before its `session/prompt` went is not sent. `initialize`, `session/new` and option changes have a deadline (45 s) and the line is given up past it; prompts and tool calls have none.
  - A session that cannot be made (signed out, silent, no tool server) says so to the turn waiting and ends the line with no second problem, so the next message starts again.
  - **Tried against agy 1.5.23 signed in with a Google AI Pro account**: `initialize` (images taken, `mcpCapabilities.http`), `session/new` and its options, signed out (`session/new` answers -32000 "Authentication required"; `initialize` succeeds; only that message reads as signed out), text, thoughts, an MCP tool call and its permission prompt (options `allow`/`allow_once`, `deny`/`reject_once`; agy's request ids are strings), a picture in a prompt, an MCP call answered after 150 s, cancelling, the custom agent's tools and prompt, `refreshModels`, and an edit through `papertool assistant … --model gemini:<id> --account`. A tool call's `rawInput` is agy's own summary (`toolSummary`), not the arguments, so a call is matched to its `tool_start` by name. Not tried: pictures in a tool's answer, a person's own MCP servers or rules beside the agent (none were configured), and permission settings of the person's that skip prompts.
  - **Google's terms allow this** (the Antigravity Additional Terms, section 6, https://antigravity.google/terms, read December 2026; the page carries no date): running the unmodified harness through its supported interfaces is permitted, and wrapping it in another product's interface over the Agent Client Protocol is their first example, as is calling it as a tool or using it headless. Its FAQ adds that a personal Google account may use Antigravity on any plan, the free one included. What they still do not allow: using Antigravity's credentials or entitlements (its OAuth tokens) inside other software outside its own runtime, modifying or bypassing the runtime, using the harness as a raw model proxy for another agent loop or inference backend, and sharing, pooling or reselling one person's entitlement among several. So the line runs the `agy` the person installed, as it ships, on their own sign-in, and never reads its tokens; its agent loop is Antigravity's own, with our tools given over MCP. A breach suspends Antigravity only, not the Google account. The terms say nothing either way about distributing a product that does this.

### Tools

- **The model has no file or shell tools.** Its built-in tools are `get_document`, `edit_document`, `view_prototype`, `interact_prototype`, `undo` and `redo`, whose schemas are `AgentServer.tools`.
  - `ChatRequest.tools` takes those six and leaves out `document`/`variation`; `ProcessTransport.outgoing` sends them in `start`, and the sidecar turns each JSON Schema into a Zod shape with `shapeOf`.
  - The app answers them through `AssistantToolbox`, which calls the same `DocumentStore` commands the interface uses.
- **`ask_user` asks the person in the middle of an answer** (`QuestionTool`, `AssistantQuestion`): one to four questions, each with two to four options (`label`, `description`), `multiSelect`, and always room for an answer of the person's own.
  - Like the agent tools it is the built-in assistant's alone: it is not in `AgentServer.tools`, and `ChatRequest.tools(agents:questions:)` adds it when the session's `asksQuestions` is on (`start` carries `questions`). It is off for an agent on its copy (`child(store:)`) and for `papertool assistant`, where nobody could answer; a stray call there is answered at once with "decide for yourself". The prompt's line about asking follows: with the tool it says when to call it (`QuestionTool.prompt`), without it the plain "ask one short question" (`AssistantPrompt.plainAsking`), which is also what outside agents read.
  - The call waits as `run_agents` does. `AssistantSession.ask` appends an entry of kind `.question`, sets `waitingQuestion` and the status "Waiting for your answer…", and returns without a `tool_result`. `answer(_:_:attached:)` sends it (`"<question>" = "<answer>"` for each; the choices of a multi-select one joined with "; ", since a label may hold a comma) and the answer goes on. A variation applied while the question waited is told in the same result (`takeAppliedNote`), not with the next message.
  - Refused as errors: a question that cannot be shown (no words, fewer than two options once a label that repeats an earlier one, trimmed and in any case, is left out), a second call while one waits (which leaves the status and the timing on the waiting question), and a call that arrives after Stop or Steer while the turn winds down ("Stopped by the user.", with no card and the status still "Stopping…" or "Redirecting…", so a second Stop still closes the line).
  - The card (`AssistantQuestionCard`, drawn by both chat views) shows options as buttons: one question with one choice answers on the click, otherwise an Answer button. While a question waits, what is sent from the composer is the answer to it (`send` checks `openQuestion`), not a queued message, and the composer's button says Answer (Steer stays, and sets the question aside to redirect). To one question it is the answer; to several it goes once, as a reply in the person's own words (`reply`, state `.replied`, shown once below the questions), not copied as the answer to each. What was attached or pointed at goes back with it (its note in the result's text, then each picture's label, which carries a video still's time, then its pictures as `images`) and is used up.
  - Stop, Steer, and the answer ending any other way (`isWorking`'s `didSet`) dismiss the question; the line answers the waiting call itself when interrupted. The list of chats says "Needs your answer". The sidecar raises its tool timeouts for a chat that may ask, as for one that leads agents.
- **`AssistantPrompt` generates the system prompt from the code:** every view type and its properties, every patch in the registry, every library component. A new patch needs no prompt change. A new `edit_document` operation needs a line in the prompt and a case in `AssistantToolbox.perform`. The design tool operations (`add_design_tool`, `update_design_tool`, `remove_design_tool`) are described in [tools](tools.md).

#### `edit_document`

- **One batch, one undo step.** `edit_document` takes a batch of operations and runs it in `store.transaction`.
  - A failed operation is reported back, anything it had already changed is put back, and the rest still run.
  - A script that does not compile, or runs too long, is an error.
  - New patches are laid out left to right afterwards, level by level, below what each level already had.
  - Afterwards only what is in the open level is selected, so Delete never reaches a level that is out of sight.
- **Preview and warnings.** Passing `preview: true` (or `{seconds, tap, view, screen, scale}`) returns a JPEG of the result in the same round trip. `staticWarnings` flags icon and font names that do not exist (with close suggestions), fixed views that are off screen or have no size, and new patches with no cables.
- **Finding things.** A view or patch is looked up by ref (this batch's, then one an earlier batch gave while what it named is still there: `store.agentRefs`, not saved), then exact name, then id (the full 8-character short id, so a view called "A" is never mistaken for the start of an id).
- **The operations speak of views:** `add_view` (kinds are `ViewType` names), `set_properties` with `x`/`y`/`width`/`height`, `change_view`, `set_ports`, and among others `duplicate_view`, `create_component`, `enter_component`, `exit_component`, `set_device` and `set_preview_screen`.
  - A view can be named wherever a patch is expected, so `connect` has one form, `{from, output, to, input}`; an agent never sees a view patch's own id (`describe` writes cables with the view's id).
  - `publish_port`, `unpublish_port` and `rename_port` work on published ports; once published, a port is reached by its name on the containing view in `connect`, like a component's.
- **Containers and published ports.** Agents are told to build with them: the reference has the sections "Views inside views" and "Reading get_document". `get_document` gives `open_view` (the level the person is in) and the operation `open_view` shows them one.
- **Examples.** The example batches in the reference are `AssistantPrompt.tapExample`, `publishExample` and `shaderExample`, and a test runs them as written; keep it that way when changing an operation.

#### Looking at and using the prototype

- **Pictures are offline by default.** `ViewerSnapshot` runs a `PrototypeHost` of its own (`ViewerSnapshot.host`, no view, no `DeviceServices` or `AIService`) with `sendsRequests: false`, so a Network Request patch stays loading and nothing leaves the Mac (the gallery's thumbnails included).
  - Intermediate frames tick the runtime only (`host.tick`) and render the `CALayer` tree (`host.renderCurrent`) only at `.look` points.
  - Tool screenshots are JPEG (`ViewerSnapshot.jpeg`) for fast transfer; `compare_prototype` and PNG export stay PNG.
  - `view_prototype` also accepts `live: true` to capture the live `ViewerView` (when open) without restarting it.
  - Its first two frames are one of no time and one of a sixtieth, from the start or from `startScreen` alike, as a replay's are. A `.look` after a touch first runs the two frames the prototype needs to see it.
  - Its pictures are `PrototypeHost.picture`, in sRGB; read their pixels in tests with `sRGBColorAt` (`Tests/PaperEditorTests/Pixels.swift`), since AppKit's `colorAt` reports an sRGB picture's values as Generic RGB.
- **Steps.** `ViewerSnapshot.bitmaps(of:steps:)` and `ViewerSnapshot.runDynamic(of:steps:)` run steps on a fresh prototype and draw it at each `.look`; `view_prototype` and `interact_prototype` both use them. Steps are taps, drags, held fingers (`down`, `move`, `up`, each for finger 1 unless `finger: 2` names a second one beside it), typing, key presses (`return`, `delete`), pinches (two real fingers 88 points apart that spread, turn and travel by `pan`), hovers and waits.
  - Steps also accept view targets (`view`, `from_view`, `to_view`, `by`), resolved against live layout frames before firing.
  - `frames: true` returns the resolved views' bounding boxes alongside the screenshot.

#### The Viewer shows the assistant using the prototype

- **A showing, not the run.** `view_prototype` (with a tap) and `interact_prototype` still get their pictures from a hidden, instant run. The toolbox then hands the same steps to `store.replayInViewer`, and the live `ViewerView.replay` plays them from a restart at a speed a person can follow, with the assistant's fingers as accent-colored layers and an "Agent" badge.
  - The live Viewer sends network requests and the hidden one does not.
  - AI patches are the exception: during a replay their Send and Record fail with `ViewerView.notSentDuringReplay`, so an agent checking its work never spends the person's credit, speaks or opens the microphone.
- **One meaning for a step.** `ViewerSnapshot.beats(for:paced:)` is the one place that says what a step means, frame by frame, for both runs.
  - `paced` never moves the prototype's own time: the finger travels during frames in which nothing else happens (a wait), the prototype stands still for it where there are none (`Frame.ticks` 0), and a wait longer than two seconds is hurried through (`ticks` above 1) rather than cut.
  - During a replay the Viewer ticks the runtime a sixtieth at a time from those frames, not from the display, so a double tap, a delay or a spring caught mid-way is the same for the person as it was for the assistant (`theReplayIsInStepWithTheHiddenRunEvenMidAnimation`).
- **When it plays.**
  - A touch, a key or a Restart from the person cancels the replay; one asked for during another waits, and only the newest waits.
  - A replay does not start while the person is touching the prototype or the Viewer is out of sight, runs the document as it is at that moment, and lasts a minute at most (`ViewerSnapshot.longestPacedRun`).
  - It ends by lifting whatever finger or hover the steps left on the prototype (`letGo`).
- Outside agents get it too, since it is in the toolbox. Prototype > Show Agent Using the Prototype (`showsAssistantTouches`) turns it off. `papertool record <doc> out.mov --replay '<steps json>'` records one.

### What the model reads

- **References** (`AssistantReference`: a view, a patch, or `AssistantMedia`) are what the person points the assistant at.
  - They wait in `store.assistantReferences` and the composer shows them as chips; `session.send` takes them and empties the list.
  - They get there by `store.addToAssistant` (Command-L, "Add to Agent" in the graph's and the outline's context menus, a click on the dashed selection chip), by typing "@" and part of a name (`AssistantMention`), and for pictures and videos by the paperclip, a drop on the panel or Command-V (`session.attach`).
  - What is selected still travels with every message without being held.
- **`AssistantMessage.make` writes what the model reads,** in this order:
  - an optional document context note (`AssistantMessage.documentContext`). On the first turn: a short line for a blank screen, the compact document JSON when it is 10 KB or less, or else an outline of the top-level views (24 at most). On later turns, when the person edited the document by hand since the last answer: a compact `SketchChanges.diff` (up to 4 KB, or else a note to call `get_document`);
  - a note in square brackets naming the selection and each reference (id, kind, cables by name);
  - then the pictures, each after a label.
- **Pictures** are JPEG, 1568 pixels at most. A video is not sent as video: `AssistantMediaLoader` takes 4 to 12 stills spread over its length (`frameTimes`), 768 pixels at most, labelled with their times. The sidecar's `user` message carries them as `images`.

### Building while the model writes

- **The prototype is built while the model writes.** A big `edit_document` batch takes a minute to write, and the call only arrives whole.
  - The sidecar follows each call's JSON as it streams (`ItemScanner`) and sends `thinking`, `tool_start` and one `tool_item` per operation or step the moment it is complete, each with the call's `useId`.
  - `AssistantProgress` words them for the status line, naming what a ref or id points at (`AssistantToolbox.name(for:in:)`) ("12 changes planned · Adding text “Temperature”…").
- **Applying as it streams.** For `edit_document` the session applies each operation as it arrives (`AssistantToolbox.beginEdit`, `apply(_:to:)`, `finishEdit`, the same steps `edit` takes at once), inside one store transaction held open across the event loop (`store.beginTransaction`/`endTransaction`), so the whole batch is still one undo step.
  - When the call arrives it is matched by `useId`: operations the stream missed are applied then, and a call that differs from what streamed is rebuilt from the call.
  - A call the SDK refused on the way (`tool_abandoned`) is taken back; Stop, `done` or a dead process keep what was built, laid out.
  - New patches are laid out once, at the end.
  - Edits the person makes while a batch is being written fold into the assistant's undo step.
  - `session.buildsLive` turns it off; `AssistantLiveEditTests` holds it.

### Local models

**Local models get compact instructions** (`AssistantPrompt.system(compact:)`, `AssistantSettings.localCompact`): the reference without shaders, scenes, design tools, the component shelf and templates, about 36% shorter, with a `# Left out` note telling the model to offer a version made of views.

- **Why.** A model on this Mac reads the whole prompt before its first word (a minute or more for 20k tokens on a 27B model), so this is most of its wait; a server with a prompt cache (oMLX) reads it once per chat.
- **Warming up.** That reading starts while the person types the first message. The composer calls `AssistantSession.warmUp()` on every change of the draft. For a local model, with no message yet and instructions not yet warmed in this chat (`WarmKey`, compared before the prompt is written out, so a keystroke costs nothing), it sends `ChatTransport.warm`:
  - the same instructions (`systemPrompt(agents:)`, shared with `connect`) and tools with a placeholder message, `stream: false`, `max_tokens: 1`, not waited for;
  - only to a server on this Mac (`AssistantSettings.isOnThisMac`), since the instructions name the document's components and the message may never be sent.
  - `warm` returns its task: the session gives it up with its chat (`newChat`, which a change of model calls), on `close` and when it goes away, so a server that answers one request at a time is not kept reading for nobody.
- The full-instructions switch applies to new chats: a chat's instructions are fixed when its line opens.
- **Measured** against oMLX with Inkling 2 Mini (December 2026): about 58 s cold to read the compact instructions; a message sent after the warm-up answered its first token in 5 s, and one sent while the warm-up was still reading finished about 5 s after the warm-up did, so the message is never held back for it. Until the first word the status says "Reading the request…".

### Thoughts and timing

- **What the model thinks is shown as it thinks** (`Entry.Kind.thought`, `AssistantThought`).
  - `ChatStream` passes reasoning on as `{type:"thought", delta}` after `thinking`: `reasoning_content` (oMLX, LM Studio), `reasoning` (Ollama), Responses' reasoning summary deltas, and words that open with `<think>` from a server with no reasoning parser (`ThinkTags`, which holds back a tag cut in two). The sidecar sends Claude's `thinking_delta`s the same way, when the model shows them.
  - The session gathers a thought's deltas into one entry and closes it, with how long it took (`Entry.seconds`), when words, a tool call (its start, or the call itself from a line that sends calls whole), `done`, Stop, a problem or `close` arrive.
  - Thoughts that arrive after Stop are dropped and leave "Stopping…" in place, so a second Stop still closes the line.
  - `ThinkTags` drops the blank line after `</think>` even when it comes in pieces of its own, and `ChatStream.finish()` says what it held back once the stream ends (an answer of just "<", or the start of a closing tag in a thought cut short).
  - The row is open and follows the words while live (it stands in for the working row), then folds to "Thought for 12 s".
- **An answer says where its time went** (`AssistantTiming`, on the answer's last entry as `Entry.timing`, only for answers of `AssistantTiming.worthSaying` seconds or more): waiting for Claude, thinking, writing, writing changes, using the prototype. The session moves it between phases as events arrive, reading `session.now`, which tests replace.

### Chats, the queue and undo

- **Several chats per document**, as in Cursor or Claude Code (`AssistantChats`, held by `EditorView`): each is an `AssistantSession` with its own line, draft and queue, and the ones not shown go on answering.
  - New Chat (the sidebar toolbar's one button, View > New Chat, Option-Command-N) starts one beside the others unless the one shown has not begun.
  - Once a chat has begun, a header above the transcript has a glass menu naming the chat shown, whose icon moves while any chat is answering and fills when another has an answer not yet seen (`finishedAnswers`, `hasUnseenAnswer`); its menu lists every chat with the same icons and deletes. Beside it is a glass Delete Chat button.
  - View also has Show Next/Previous Chat (Option-Command-] and [) and Delete Chat; the menu bar has no list of chats, since commands are not drawn again when chats come and go.
  - Choosing another model in a chat that has begun starts a new chat with it (`setModel`), carrying a short summary of the conversation (`carriedContext`), rather than wiping it.
  - Deleting a chat stops its line; the document keeps every change. Chats are not saved with the document.
- **Chats build the document at the same time,** so:
  - every batch a chat applies holds the store's shared transaction (`holdTransaction`/`releaseTransaction`: the first hold opens it, the last release closes it), so overlapping batches are one undo step whichever finishes first;
  - a chat never goes back to where its batch began (an abandoned call, a call unlike what streamed) when another chat built meanwhile (`holdsBegun`);
  - each chat keeps its own refs (`withOwnRefs`), as outside agents keep the store's.

  `AssistantChatsTests` holds all of it.
- **The queue.** A message sent while an answer is in progress waits in `session.queued` and goes out at `done`. Stop holds the queue until the person sends it (`sendNext`) or removes it.
- **Undo.** An answer that changed the document ends with a `.changes` entry holding the document before and after. Its Undo is offered only while the document still equals `after` (Redo while it equals `before`), and steps the undo manager until it gets there.

### Fast and Multi-Agent

- **Two switches behind the composer's bolt** (`AssistantComposer.controls`), each remembered in the defaults (`AssistantSettings.fastKey`, `agentsKey`) and each costing more, which an alert says once, the first time either is switched on. A new chat is set as the one shown is (`AssistantChats`).
- **Fast is the same model, quicker, at a premium** (`AssistantSession.fast`), and travels as the thinking level does: `fast` on `start`, a `{type:"fast", on}` message when it changes mid-conversation.
  - Claude through the sidecar: it sets the Agent SDK's `fastMode` (`options.settings`, then `applyFlagSettings`); only some models have one (Opus and Fable today).
  - Claude on the saved key (`Config.sendsFast`): `ChatRequest.build` sends `service_tier: "auto"` while the switch is on.
  - OpenAI (`Config.sendsFast`): `ChatRequest.build` sends `service_tier` on every Responses request, `"fast"`, or `"default"` when the switch is off, since leaving it out would bill a project whose own default tier is Fast.
  - Gemini and local servers are never sent the field, which they might refuse.
  - Asking is not getting, so both lines say what they are served with `{type:"fast", state, reason}`: the SDK's `fast_mode_state` and `fast_mode_disabled_reason` (a model without one, an account with extra usage off, a rest after a rate limit), or the tier an OpenAI answer says it came at. `AssistantSession.fastNotice` turns that into the line the composer shows; it says nothing while fast is on or was not asked for.
- **Multi-Agent** lets the chat's model hand work to agents (see [below](#agents-inside-the-assistant-multi-agent)). The model is told its tools when a conversation starts, so switching it in a chat that has begun on `ProcessTransport` starts a new chat with a carried summary (`AssistantChats.setAgents`), as choosing a model does; on `ChatTransport`, which sends the tools with every request (`supportsDynamicTools`), it switches in place.

### Flow-state UI

- **Quick Prompt.** `QuickPromptHUD` (Command-K, View > Quick Prompt…) floats a Liquid Glass prompt bar over the workspace in Design mode with live status, one-click Undo for the last change, a Fast toggle, and Open in Sidebar; in Agent mode, Command-K focuses the main composer.
- **Picking from the Viewer.** `store.pickLayerFromViewer(_:)` pins the rendered view under the pointer as an assistant reference and selects it: in Design mode (`Option-Command-click`) it opens the Quick Prompt; in Agent mode (`Command-click`, `Option-Command-click`, or clicking while the composer's Pick-from-Viewer `scope` toggle `store.isPickingViewerView` is active, which live-highlights the hovered view) it references the view straight in the Agent composer and focuses it without disturbing normal prototype touches.
- **Agent mode inline edit cards & summoned pane.** `AssistantSession.EditSummary` (`AssistantEditSummary.swift`) diffs `before` and `after` documents on every editing step and turn checkpoint (`.changes`), both through `AssistantSession.editSummary(from:)`: whole documents in, views and patches itemized inside the component the person has open (`scopePath`, kept on the summary), and every other component's definition counted by name (`addedComponents`, `modifiedComponents`), so an edit to a component alone is not an empty "Updated prototype". Summoning a pane for a summary goes into (or out of) that component first (`AgentPane.scopePath`, `DocumentStore.showScope`). A change to the document itself while a component is open is noted (`documentChanged`); a component made or deleted in the change is itemized from the deepest level of `scopePath` both documents have. Views that only changed places among their siblings count as edited, and a cable taken away frames the patches it joined; a cable that went with a patch or view taken away is part of that removal, not counted as wiring. A pane keeps the component it was summoned in (`AgentPane.scopePath`): its ids are pruned only while that component is being edited, and switching its surface goes back in. The Agent pane is made afresh each time, so it carries out only the latest of a focus and a fit (`patchFocusIsLatest`, `canvasFocusIsLatest`). While an agent's batch is open (`DocumentStore.inTransaction`), summoning a pane moves neither the open component nor the open level, since the agent places what it adds there. On the Canvas it selects and frames only what is already in sight, since selecting a view opens its level. When a pane asks to frame what changed in the same step as opening its level asks for a fit, the framing wins (`PatchEditorRepresentable.Coordinator.take`, `CanvasView.update`); Command-2 keeps its own framing. A selection spread over several screens is framed whole as the window resizes, not zoomed into one. What needs the graph or the Canvas on screen goes through `DocumentStore.bringGraphIntoView` or `showOnCanvas` rather than checking `viewMode`: in Design mode they are already there; in Agent mode the pane opens on that surface. Show in Graph, a cable's other end, what drives a value and the chat's patch chips use `revealInGraph` (`show` plus `bringGraphIntoView`), as do Edit Shader and the Patch Library; the Library is asked for once the graph is in its window. In Agent mode (`AgentModeView.swift`), consecutive tool steps render as interactive capsule chips (`AgentToolChipRow`), and each editing turn ends with an `AgentEditSummaryCard` showing what changed, clickable view/patch pills, Undo/Redo, and **Canvas** / **Patches** buttons that summon `AgentWorkspacePane` (beside the chat in the workspace split) scoped to the touched views, patches, and container level (`CanvasView.zoomToSelection` / `PatchEditorView.frameNodes`). A floating bar of standard controls in their Liquid Glass styles (a segmented picker and `.glass` buttons, which answer Reduce Transparency themselves; no hand-rolled header) switches between Canvas and Patches, steps out, fits, jumps to the IDE, or dismisses (`Escape`). A card for patches at the root, opened from inside a container, goes back out to the root (`summonAgentPane` keeps a root home when resolving the level).
- **Steer & Stop.** While an answer is in progress, the composer and the Quick Prompt offer Steer (`session.steer`, Option-Return), which interrupts and redirects the turn, beside Queue (Return); Command-Period stops the active turn.
- `AssistantEmptyState` (sidebar) and `AgentEmptyState` (Agent mode's 2-column starter grid) adapt their starter prompts when the document already has views.
- Finished `AgentCard`s have a Refine popover that calls `team.message(run, …)` in one hop.
- When the sidebar is on Views (Design mode), a dot on the Views | Agent switch (and on the toolbar's `Agent` mode segment) signals working chats or unseen answers.
- Pictures in the transcript and variation cards are cached in `AssistantImageCache`.

### How the chat looks

- **Everything the chat is drawn with is in `AssistantStyle`** (backed by `EditorColors.Assistant`): semantic dynamic macOS colors for light and dark (elevated user bubbles, a composer surface that reacts to focus, recessed code wells, card fills, soft semantic tints), continuous corner radii, type scale, spacing, and shared controls (`AssistantShimmerText`, `AssistantCopyButton`, `AssistantIconButtonStyle`, `AssistantMenuPill`, `AssistantStarterButtonStyle`, `AssistantRow`). A new piece of the chat takes its tokens from there; do not write a radius, a font or an opacity into a view.
- **The pieces:**
  - `AssistantView`: empty state, Liquid Glass header in a `GlassEffectContainer`, transcript with a floating scroll-to-bottom control, collapsible timeline `AssistantSteps`, checkpoint undo card, shimmer working status, queued tray, drop overlay and paste.
  - `AssistantComposer`: focus-reactive surface, dashed selection chip, pinned chips, an elevated "@" suggestion card with keyboard hints, interactive menu pills, `FlowLayout`.
  - `AssistantMarkdown`: headings by level, lists, blockquotes, rules, inline code pills, and language-labelled code blocks with one-click Copy; `blocks(of:)` is tested.
  - An action entry carries its symbol and, after a look at the prototype, a framed thumbnail of the picture the model saw.
- New Chat sits after the Views | Agent switch in the sidebar's toolbar (`EditorView`).

### Trying it

- `papertool editor <doc> out.png --assistant "<request>" [--agent-mode] [--agent-pane canvas|patches|inspector]` draws the window with a conversation played by `RehearsedTransport`, for looking at the chat in Design or Agent mode without Claude. `--appearance light|dark` picks the appearance (dark by default), and `--assistant ""` shows the empty chat.
- Tests use `FakeTransport`, never the real process. To try a real turn without the app: `swift run papertool assistant empty "Make a card that grows when tapped"`. A shell started by Claude Code carries its own `CLAUDE_CODE_*` login variables, so run that from a normal terminal.

## Agents inside the assistant (Multi-Agent)

Multi-Agent lets the chat's model hand work to agents (`AssistantSession.agents`, `AssistantAgents.swift`).

### The team

- An `AgentTeam` is up to `AgentTeam.most` (6) `AgentRun`s, each an `AssistantSession` of its own, set as the lead is (`child(store:)`: model, thinking, fast, the same kind of line), on a private copy of the store (`DocumentStore.privateCopy()`: no window, no undo, the same patches and extensions).
- **Fast Workers** (`session.fastWorkers`, in the bolt menu) runs the agents on Sonnet when the lead is Opus or Fable, and caps their thinking at medium.
- Nothing an agent builds reaches the open document until its work is taken.
- An agent's messages carry no selection note, and it has the six built-in tools only, so agents never start agents.

### The lead's three tools

The lead gets `AgentTools` only when `agents` is on, and only in the built-in assistant: they are not in `AgentServer.tools`.

- `run_agents {agents: [{name, brief}], mode?}` starts a team.
- `message_agent {id, message}` sends one a follow-up, which goes on from its own copy.
- `adopt_agent {id}` puts one's document in place of the open one inside the answer's undo step, which with variations settles on it as the person's Apply does (below). It is refused when the open document has changed since the agents took their copies (`AgentTeam.documentMoved`): only the person discards their own later edits, from the card.

How the calls are answered:

- **Waiting.** The first two are the only calls that do not answer at once: `AssistantSession.delegate` sends the `tool_result` when every agent has stopped (`AgentTeam.onIdle`, attached before any of them starts, since they can all stop before the last has begun), with each agent's id, state and own last words, and its picture.
- **Stop.** The team is made the moment the call arrives and started in a task after, so a Stop in between finds it and its agents never start. Stop on the lead stops its agents first, which answers the call, and after a Stop nothing more is handed over to the document.
- **Other endings.** When the lead's answer ends for any other reason with agents still working (its line lost, an error, its turn limit, a key refused: `isWorking`'s `didSet`), they are stopped too, and a call still waiting on them is neither answered nor handed over (`answersEnded`), since its report could otherwise answer a call of the next conversation.
- **Follow-ups.** An agent is marked busy as soon as a follow-up is accepted (`AgentRun.reserve`), so two follow-ups to one agent sent together do not cross: the second is refused.
- **Timeouts.** The sidecar raises the SDK's tool timeouts for a leading chat (`CLAUDE_CODE_STREAM_CLOSE_TIMEOUT`, `MCP_TOOL_TIMEOUT`) and its turn limit from 80 to 200, as `ChatTransport.mostTurnsLeading` does.

### Variations

In the default mode each agent makes its own version of the whole prototype. The chat shows a card for each (`AgentTeamView`, an entry of kind `.agents`) with its prototype as it stands.

- **Apply** (`AgentTeam.apply`) puts the copy's document in place of the open one, as one undo step, from outside any component the person had stepped into, since an edit made inside one goes to that component alone.
  - The open document keeps its own files and gains the agent's; one whose name is taken by a different file gets a name of its own, with what names it pointed there, because Undo puts back the document only and what it brings back must still find its files.
- **Applying settles on that variation** (`AgentTeam.commit`): it is the document now, and what the person asks next is about it alone.
  - Every agent of the team is stopped and its line closed, the chosen one's too; the variations leave the Viewer; the team's card folds to the chosen one, with a line saying how many were discarded (`chosen`, `discardedCount`, `isSettled`). No Apply, Refine or Open is left on it.
  - The card says Applied, with the checkmark, the accent border and "Now the document", only while the document is exactly what applying made (`AgentTeam.applied`, `isApplied`, from the revision and document taken). Undone or edited since, it stays settled but reads "Applied X earlier" and "No longer the document".
  - The chat forgets the team (`AssistantSession.variationApplied`): it leaves `teams`, every other team of variations of the chat is discarded with it (`AgentTeam.discard(for:said:)`), older or newer, and `message_agent` or `adopt_agent` naming one of those agents is refused with which variation was applied.
  - The lead is told once. If a `run_agents` or `message_agent` call was still waiting on the team, or on another team it discarded, that call is answered with what was applied (`appliedMeanwhile`, `discardedMeanwhile`, which set `toldOfApply`). Otherwise a note is kept (`takeAppliedNote`): while the lead is in the middle of an answer it goes with the next result it is sent (any ordinary tool call's, or a delayed agent call's); otherwise before the next message. Adopting needs no note: the lead did it.
  - The note is written as the document stands when it goes. Still exactly what applying made: it names the variation, with the document when it is small, in place of the "designer edited" delta, which an applied variation is not. Back to the document from before (Undo): it says so, and the edits the designer made before applying are told as usual, from what the model last saw before the apply. Anything else (undone and edited, or edited on top): the undo history does not say which, so it says only that the document has changed since and to read it with `get_document`, with no delta.
  - Undo still brings back the document as it was before, as one step. The variations do not come back.
  - **Outside agents' variations and the chat's settle each other.** The document's `variationHolders` are told when a variation is applied (`DocumentStore.variationApplied(_:by:)`, an `AppliedVariation`): a chat with teams of variations, which registers when it makes one, and `AgentVariationStore`, when it creates one. Applying a chat's variation clears the outside agents' variations of that document; applying an outside agent's (from the Viewer or `apply_variation`) discards the chats' teams of variations as above, and their lead is told "a variation an outside agent made" was applied in place of theirs. Another chat of the same document is told the same way.
  - Parts are not settled this way: there is nothing to choose between.
- **Open** makes a new untitled document, as the gallery opens an example.
- **Live in the Viewer.** Each variation runs live in the Viewer's row from the moment its agent starts (`AgentTeam.showInViewer`: a `ViewerSlot` on the run's own store, owned by the team, with Apply as its action, in place of an earlier team's; the Viewer is shown if it was put away). The person plays them side by side with their own prototype, touches mirrored.
  - Since the slot's Viewer is the newest of the agent's store, the agent's own tries of its prototype (`replayInViewer`) play there.
  - A card's picture brings its slot back if it was closed (`showInViewer(_:)`); `AgentTeam.close` takes the slots away with the chat.
- **A forced count.** The bolt menu's Variations count is used up by the next message: the app writes a note before it telling the lead to call `run_agents` with that many (`AgentTools.directive`), so a forced fan-out and one the model chose are the same path.

### Parts

With `mode: "parts"` each agent builds one named piece. Parts get no slots in the Viewer.

- When all have finished, `AgentTeam.merge` lifts what each added (its new views on the screen; only when it added none there, the new views under whichever older view gained the most) out as a component with `createComponentFromSelection` on the copy.
- It then adds that definition to the open document with the components and files it is made of, renamed on a clash. The open document's views are not touched: the lead places each part with `insert_component`.
- A part that was handed over takes no follow-up (its component may be placed and cabled by then, and the agent's copy no longer feeds it); one that was not is handed over when a follow-up finishes it.

### Cost

Agents cost the main thread. Every tool call, every card's picture (`ViewerSnapshot`) and every slot's live Viewer runs on the main actor, so six agents looking at their prototypes at once can make the window hitch. Not yet measured in the app; moving the hidden runs of headless stores off the main thread is the fix if it shows.

## How outside agents drive the app

Claude Code, Codex or any MCP client can do what the built-in assistant does, on the documents open in the running app. Not in the product spec.

```
Claude Code / Codex  -- POST http://127.0.0.1:47821/mcp -->  AgentListener  ->  AgentServer  ->  OpenDocuments  ->  AssistantToolbox  ->  DocumentStore
```

```bash
claude mcp add --transport http tango http://127.0.0.1:47821/mcp
codex mcp add tango --url http://127.0.0.1:47821/mcp
```

To try it by hand: `curl -s http://127.0.0.1:47821/mcp -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'`.

### The server

- **`AgentServer` is the protocol with no sockets:** JSON-RPC data in, data out (`initialize`, `ping`, `tools/list`, `tools/call`, `resources/list`, `resources/read`, `prompts/list`, `prompts/get`). Tests drive it directly.
- **`AgentListener` is a small HTTP/1.1 server** on `Network.framework`, bound to 127.0.0.1. No dependency and no Node.
  - It answers `POST /mcp` with plain JSON, `DELETE /mcp` with `204 No Content`, and refuses other methods, `GET` included, with 405 (there is no server-to-client stream).
  - A body comes with `Content-Length` or `Transfer-Encoding: chunked` (put back together by `HTTPRequest.decodeChunks`, held to the same 32 MB), never both and no other encoding.
- **Starting.** `AgentService.shared` starts the listener from `EditorScene.init`, so `papertool` and tests never open a port.
  - It is on by default; Settings (Command-comma), the Agents pane, has the switch ("Let coding agents control tango"), stored as `agentServerEnabled`.
  - While running it writes `~/Library/Application Support/Tango/mcp.json` with its live `port`, `url` and `pid`, and removes it on stop.
  - It publishes the tool being run (`activeTool`), shown as a Liquid Glass `AgentActivityBadge` pill in the workspace and as activity in Settings > Agents, which also offers the commands to connect and a JSON config for Cursor or Claude Desktop.
- **Ports.** If port 47821 is taken it tries the next nine, and Settings shows the commands with the real port. The port is never shared (no `allowLocalEndpointReuse`), so a second copy of the app moves to the next one; a listener that could not take its port is stopped, and once all ten are tried the service holds none and shows the failure.
- **Who may call.** Any program on this Mac can reach the port; there is no token. `HTTPRequest.comesFromThisMac` refuses (403) a `Host` that is not a loopback name (which stops DNS rebinding) and any request that carries an `Origin` at all: browsers send one for everything a page can post here and coding agents never do, so this keeps out web pages, including ones served by another program on this Mac. Keep that check if the listener changes.

### Tools, resources and prompts

- **Tools:** `get_reference`, `list_documents`, `new_document` (opens a blank or gallery document), `get_document`, `edit_document`, `view_prototype`, `interact_prototype`, `create_variation`, `apply_variation`, `clear_variations`, `set_window`, `undo`, `redo`, and for sketches of code `mark_baseline`, `get_changes`, `compare_prototype`. All document edits go through `AssistantToolbox` as the undo step "Agent Edit".
- **`get_reference`** takes `topics` (`core`, `patches`, `components`, `tools`, `shaders`, `scenes`, `assets`, `sketch`, `all`). By default it returns `pacingGuide` + core + a topic index, to save tokens; `["all"]` returns everything.
- **Resources:** `tango://documents`, `tango://document/front`, `tango://reference/core` and `tango://reference/{topic}`.
- **Prompts:** `sketch_from_code`, `apply_changes`, `ideate_variations` and `add_design_tools`.
- **`set_window`** arranges a document's window, never the document, so it is no undo step: `mode` (`ide` or `agents`), `pane` (Agents mode's Canvas or Patches beside the chat, or `closed`), `canvas` (IDE mode's Canvas above the graph), `patches` (IDE mode's patch graph), `viewer`, `viewer_placement` (`docked` or `floating`, for the current mode) and `tools`. Each argument left out stays as it is (moving a hidden Viewer leaves it hidden), and with none it only reports the state it returns; `viewer` there is whether the Viewer is on screen, as the toolbar's button shows (docked behind another Agents sidebar tab, it is not). It calls the same store methods as the toolbar and menus (`AgentServer.setWindow`), so what they refuse while a movie records it refuses too, and says so as an error, as it does an argument that does not apply to the mode, one it does not know, a value of the wrong kind (a quoted `"false"`), and a `variation`, which has no window. Its `canvas` and `patches` are this window's only (`setShowsCanvasForThisWindow`, `setShowsPatchesForThisWindow`), not what new windows open with; hiding one while the other is hidden shows the other, also for this window only. It cannot post into the built-in Agents chat: an outside agent works beside that chat, not through it. The built-in assistant does not offer it.
- **Choosing a document.** Every document tool takes an optional `document` (id or name from `list_documents`) or `variation` (id from `create_variation`) and otherwise uses the front window. `EditorView` registers its store with `OpenDocuments.shared` while it is on screen; a document that leaves the screen and returns keeps its id.
- **Live variations.** `AgentVariationStore` pushes variations into the document's `ViewerDeck`, side by side, up to 6 (`AgentTeam.most`), each reached by passing `variation` to the document tools. Applying one, from the Viewer or with `apply_variation`, settles on it as in the built-in assistant: the document's other variations are cleared with it, their ids stop working, and the chats' variations of the document are discarded too (and applying a chat's variation clears these). `apply_variation` answers with the document's id and name as `list_documents` gives them, and asks the caller to pass that as `document` from then on, so a later call does not reach whichever window is in front.
- **Checks.** What an agent sends is checked in `AssistantToolbox`: numbers must be finite and within `limit` (`number`, `whole`), because a view with NaN or infinity cannot be drawn or saved and JSON cannot write one. An edit that arrives while the person is mid-drag first closes their change as its own undo step (`store.finishInteractive`).

### Outside agents build in steps

Their calls reach the app whole, so the live building the built-in assistant gets cannot happen for them. `AgentServer.pacingGuide` (first in `get_reference`, since Claude Code saves an answer that long to a file and its agent may read only the start; and a clause in `instructions`) asks for one `edit_document` per screen or section of a big build, so the person sees it grow. It overrides the reference's "as few calls as you can" for them only.

### The built-in assistant's share

The built-in assistant's `sidecar.mjs` offers the same tools except `get_reference`, `list_documents`, `new_document`, the three variation tools and the three sketch tools: it offers `get_document`, `edit_document`, `view_prototype`, `interact_prototype`, `undo` and `redo`. Beside those it has `ask_user` and, leading agents, the three agent tools, which outside agents do not. It has no schemas of its own: a new tool for it needs its name in `ChatRequest.tools` (and a JSON Schema `shapeOf` reads: objects, lists, text, numbers, yes or no, text choices); pictures go back as `images` with `imageMediaTypes`.

## A scratch pad for code

A screen that lives in code (SwiftUI, React Native) can be sketched here, played with, and the changes carried back. The app never reads code: the person's coding agent does both directions over MCP, and the code stays the truth. Not in the product spec.

- **Pull:** the agent reads the code and builds the screen with `edit_document`, writing `source` on every view and patch (`Layer.source`, `PatchNode.source`: free text such as `ProfileScreen.swift:57 statsCard`). It checks it with `compare_prototype {path, tap?, seconds?}` (a picture of the real screen beside the prototype, and the share of pixels that differ), then calls `mark_baseline`.
- **The starting point** is `Document.sketch` (`Sketch`: a source and a `Baseline` of screen, graph and components). `store.markBaseline` writes it on the whole document, also while a component is open, as one undo step. Both it and `source` are optional fields, so older files open and the version is still 4.
- **Push:** `get_changes {pictures?}` is `SketchChanges.report()`: the baseline against now, matched by id.
  - Views changed (each property `from`/`to`, x/y/width/height apart), renamed, moved, reordered, added (with `parent` and `after`) and removed; patches and cables by title; components once, inside.
  - `motion` lists every Spring and Easing that is new, changed, or whose range changed, with what it drives (followed through Transition patches), what starts it, and its numbers as SwiftUI and Reanimated write them (`springCode`, `easingCode`; a test steps a real mass and spring against `Spring.step`).
  - The agent edits the code and marks the baseline again.
- **`AgentServer.sketchGuide`** teaches all of this to outside agents only, through `get_reference` with `topics: ["sketch"]` (or `["all"]`) and `tango://reference/sketch`: how the code's structure, tokens (one `value` patch per token), state (a `switch` named after the `@State`) and motion map onto views and patches, with a SwiftUI and a React Native table. Keep it in step with what views can do.
- The three tools are in `AssistantToolbox` (`SketchChanges.swift`), listed in `AgentServer.tools` and not in `sidecar.mjs`.
- **For the person:** the Inspector shows a view's Source; File > Mark as Starting Point and File > Copy Changes for an Agent (the report as text, for an agent without MCP); Settings > Agents shows the two requests to make.
- **`Integrations/claude-code`** is a Claude Code plugin with `/tango:sketch` and `/tango:apply` (`claude --plugin-dir Integrations/claude-code`). The commands point at `get_reference`; the knowledge is in the app, not in the plugin.
- **Three things exist because code needed them:**
  - a side of a stack can have its own padding (`paddingTop`/`Bottom`/`Left`/`Right`, each following `paddingVertical` or `paddingHorizontal` until stored: `LayerProperty.follows`, honored by `Layer.value` and `ResolvedLayer.value`);
  - `visible`: a view whose `visible` is off is left out of the resolved tree, so it is not drawn, takes no room and gets no touches (what `if` does in code);
  - the Button component's Corner Radius and Weight inputs.

## Gotchas

- `LayerSidebar` rebuilds its list (`.id(…)`) whenever more than one view is added or removed in a single change, and whenever the open view changes. It began as a fix for a SwiftUI `List` with nested `DisclosureGroup`s drawing wrong after several rows arrived at once; the outline is flat now, and the rebuild is kept so a new level always starts clean.
- `ProcessTransport.findNode` (`NodeDiscovery.swift`) takes the first Node at least `NodeVersion.minimum` (18.14.0, the Agent SDK's `engines`), asking each `node --version` and passing older ones over; if only older ones are found it says which and to update.
  - It looks on the process's PATH, then asks the login shell (`$SHELL`, then zsh, then bash, with `-lic`), then Homebrew, Volta, mise, asdf, nodenv and fnm's shims or default, then every nvm and fnm version, newest first by number.
  - The shell is asked only when there is no controlling terminal: under a terminal (`papertool assistant`) an interactive shell is stopped for trying to take the terminal, and the run hangs with no output; there the process's own PATH is used.
- AppKit can re-deliver a `mouseDown` after its `mouseUp`; the canvas and patch editor guard with `event.timestamp > lastMouseUp`.
- Camera, microphone and location start only when the open prototype needs them, and macOS prompts for access then. `ViewerView.usesDevice` is off for snapshots and tests so they never prompt.
- Creating a `ViewerView` makes it the store's `runtime` (`DocumentStore.attach`). With two Viewers of one document the newest feeds the patch graph and plays replays, every one hears of new patch definitions, and closing one (`stop()`, `detach`) hands that back to the one before. For a picture of the prototype use `ViewerSnapshot`, which runs on a host of its own, so the open Viewer keeps feeding live values to the patch graph.
