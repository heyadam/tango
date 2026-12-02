# Extensions

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

People add their own patches, views and components as extensions: local folders of sandboxed JavaScript, Metal and JSON. Not in the product spec. `Extensions/README.md` is the reference for writing one; `Extensions/` holds three (Sampler, Charts, Ask Claude) that `ExampleExtensionTests` uses as a person would.

Contents:

- [How extensions work](#how-extensions-work)
- [Scripts](#scripts)
- [Network requests and keys](#network-requests-and-keys)
- [Views an extension draws](#views-an-extension-draws)
- [Components and shaders](#components-and-shaders)
- [Documents carry copies](#documents-carry-copies)
- [Installing and managing](#installing-and-managing)
- [Agents, tests and limits](#agents-tests-and-limits)
- [Gotchas](#gotchas)

## How extensions work

```
Name.tangoextension/extension.json  ->  PaperExtension  ->  ExtensionSet  ->  PatchRegistry.adding(_:)  ->  Runtime / DocumentStore
ExtensionStore (what is installed)  ->  EditorView  ->  store.setRegistry  ->  Viewer, Patch Editor
script: tango.fetch  ->  EvalContext.requests  ->  Runtime.requestHandler  ->  PrototypeHost.forwardsRequest  ->  ViewerView  ->  ExtensionNetwork  ->  KeyVault
```

- **The manifest is the interface.** `ExtensionManifest` (`extension.json`) declares every port, host and key; reading it runs nothing. So the install sheet can say exactly what is added, and a document whose extension is missing still shows its patches with their ports and cables.
- **Running scripts to check them.** `PaperExtension.problems()` is what does run scripts (to see that they load). It is called only for extensions that are installed and switched on. It is never called for one switched off (`problems(runningScripts: false)` checks only that its files are there and are text, until `setEnabled` turns it on), a copy a document carries, or one being reviewed.
- **Kinds have a slash.** A patch or view of an extension is `<extension id>/<item id>` (`ExtensionKind`); no built-in kind contains one. A manifest `category` is an existing `PatchCategory` name, so no switch grows.
- **An `ExtensionSet` has available and unavailable members.** Installed and switched on is available. Switched off, broken, or only carried by the document is unavailable:
  - `PatchRegistry.adding` registers its patches with their ports and no script (`PatchDefinition.isAvailable`, `origin`, `script`);
  - `registry.library` leaves them out;
  - the Patch Editor draws them dashed with "Needs <name>" (`store.missingExtension`).
- **Nothing is pruned against a kind that is not known.** `settlePublished` drops cables and published ports whose port it cannot find, which would empty a document opened without its extension. `PatchRegistry.knows(_:)` guards it. `ExtensionTests.settlingNeverPrunesAgainstAPatchItDoesNotKnow` and `ExtensionStoreTests.aDocumentEditedWithoutItsExtensionLosesNothing` hold this; keep them passing when touching `settlePublished` or `normalize`.
- **The registry is passed, never assumed.** Every `Runtime` and `ViewerSnapshot` takes `store.runtimeRegistry`; a new call site that leaves it out runs without extensions.
  - `DocumentStore` gets its registry in `init` (settling runs there) and `setRegistry` afterwards, which bumps `registryRevision` and tells every Viewer of the document.
  - The chain is `ViewerView.registryChanged` -> `PrototypeHost.update(registry:)` -> `Runtime.update(registry:)`, which keeps the state of every patch whose own script did not change.

## Scripts

- **A script is a JavaScript patch with declared ports** (`Script.Instance(source:ports:report:)`), plus `tango` (also reachable as `paper`, its name before 1.0, so older extensions keep working). A JavaScript patch in a document has neither: a document is not trusted to reach the network.
- **Each entry into a script has `Script.timeLimit` to itself** (0.25 s), continuations after an `await` included (JavaScriptCore's watchdog covers the microtask drain). A cut-off is told by elapsed time, not by an exception, and retires the instance: it is never entered again.
- **Requests from a script.** `tango.fetch` only writes a request down.
  - `Instance.step` hands it to the runtime through `EvalContext.requests`.
  - `Runtime` gives it an id, remembers whose it is (`scriptRequests`: patch, loop row, the script's own token) and calls `requestHandler` with a `NetworkRequest` that has `headers` and `origin` (the extension id). `complete` is unchanged.
  - On the next tick the answer goes to that patch's row (`EvalContext.replies`), where `step` resets pulses, settles the promise, calls `evaluate`, then reads outputs: what awaited the answer runs inside that one call. Waiting costs no frames.
  - Requests are forgotten when a loop row goes, on `restart()`, and when a patch does not keep its state over an edit.

## Network requests and keys

### `ExtensionNetwork`

It is the only code that sends an extension's request, and the only code that handles a key's value. `prepare` is pure and is where every rule lives:

- The host must be in the manifest's `network`; https only (http to loopback).
- A key's placeholder (`Script.secretOpen` … `Script.secretClose`, what `tango.secret` returns) is filled in a header or the query, only over https and only for the hosts declared for that key. It is refused in a body, in the path, and for any other host.
- The request is built from the very URL that was checked.
- Forbidden headers are dropped.
- A request to loopback carries `Origin: null`, which `AgentListener` refuses, so an extension allowed `localhost` cannot drive the app's own agent port.

`send` uses an ephemeral session, follows no redirect, keeps no cookie and caches nothing. `scrub` removes the key, in the forms a service would echo it, from what comes back. `ExtensionNetworkTests` plays a hostile script against each rule; add a case there with any change.

**A key is never put in a body** because a service can be asked to hand content back in any shape, which no scrub catches. Headers and the query are echoed rarely and verbatim.

### Keys (`KeyVault.swift`)

- `KeychainVault` holds values (generic passwords, service `com.tango.extension-keys`, this Mac only). `ExtensionKeys` holds everything else in `keys.json` beside the installed extensions, so listing keys never opens the keychain.
- A key belongs to one key of one extension and is bound to the hosts that were declared for it when it was entered. An extension's id is only a name, so a version that declares more hosts does not inherit the key (`settle(for:)` on install, `status` `.outgrown` otherwise).
- `lookup` is called off the main actor, from whatever sends the request.
- Only `ExtensionStore.shared` uses the keychain; every other store, and every test, uses `MemoryVault`.
- `ViewerView.keyLookup` is nil unless the app's Viewer panel sets it, so a snapshot or a test refuses a request that names a key.

## Views an extension draws

- **They are views with a setting**, like shader views: `Layer.custom` (`CustomViewUse`: kind and stored input values) makes `Layer.type` `.custom`.
  - `normalize` mirrors the kind to `PatchNode.custom`, so `PatchRegistry.ports(for:)` adds the inputs (ids prefixed `ext.`, `CustomViewUse.portID`) without the layer.
  - Values are on the layer (`store.setCustomInput`; `setLiteral`/`literal` route there).
  - As with a shader's inputs, a loop into one does not by itself repeat the view.
- **Drawing.** The runtime collects cabled `ext.` inputs (`ResolvedLayer.setCustomInputs`).
  - After `laidOut()` a `ViewPainter` runs `draw(canvas, inputs, size, time)` for each such view whose inputs, size or script changed (or that set `everyFrame`), and stores a `Drawing` on `ResolvedLayer.drawing`: `[DrawCommand]`, plain values, compared by a stamp.
  - One JavaScript context per view kind, a cache per resolved view.
  - `LayerRenderer` shows it in a layer under the view's children, made by `DrawingRasterizer` only when the stamp, size or scale changes.
  - `CanvasView` keeps a painter of its own so a drag does not load scripts again.
- **Bounds.** A script is stopped when it runs too long, and so is what it asked to have drawn:
  - `DrawingRasterizer.timeLimit` (0.25 s) cuts a picture short;
  - a drawing holds at most `Drawing.limit` steps (20,000) and `Drawing.mostText` characters (100,000);
  - a view's size is checked as a number before it becomes a pixel count.
  - Tests: `aDrawingMeantToTakeForeverIsCutShort`, `aViewOfAnySizeIsDrawnOrLeftOutButNeverStopsTheApp`.
- **The canvas API** is the HTML canvas's drawing subset (`DrawScript.canvasPrelude`). Adding a call means a line there, a `DrawCommand` case, a case in `DrawCommand.read` and one in the rasterizer.

## Components and shaders

- **A packaged shader is copied in.** `store.addExtensionView` makes an ordinary shader view with the extension's source for a view that names `shader`, as `insertComponent` copies a library component: it works without the extension, and updating the extension does not change it.
- **Components** an extension ships are `ComponentDefinition` JSON (`PaperExtension.components()`), a `ComponentShelf` in `registry.shelves` beside the iOS controls (`store.componentShelves`).
  - `insertComponent` adopts the library components one is made of and copies its pictures from the extension into the document's assets.
  - `ExtensionStore.export` writes one from a document.

## Documents carry copies

Documents carry copies of their extensions, and never run them.

- `DocumentPackage.extensions` holds the files of each extension the document uses, under `extensions/<id>/`.
- `DocumentStore` keeps the best copy it knows (`copies`: the installed one, unless the document came with a newer) and writes those for `usedExtensionIDs`.
- There is no list in `document.json`: what a document needs is the kinds in it.
- On open, `ExtensionStore.offers` says what stands between the document and each extension (install the carried copy, update, switch on, broken, enter keys, missing) and `ExtensionOfferBar` shows it above the graph.

## Installing and managing

### `ExtensionStore`

`ExtensionStore` (`@Observable`, `.shared` for the app) is what is installed.

- **Where**: `~/Library/Application Support/Tango/Extensions/<id>.tangoextension`, plus `state.json` (on or off, where it came from, a linked folder) and `keys.json`. A folder installed as `<id>.paperextension` by an earlier version is renamed on load; packages named `.paperextension` are still read.
- **Settings files**: both go through `SettingsFile`. One that is there but cannot be read is moved aside as `state.unreadable-<date>.json` (listed under Could Not Be Read, where Remove deletes it) rather than saved over with an empty list; if it cannot be moved, nothing is saved over it. A failed read or save is `store.problem`, shown in the Extensions window until a save succeeds.
- **Updates** are found by looking where an extension was installed from (`checkForUpdates`), everything being a local file.
- **Linked folders** (Link Folder for Development…) are used where they are. While one is linked, a timer calls `refreshLinked` once a second, which reads it again when a file changed.
- **Broken**: what cannot be read is listed as `broken` and cleared with `remove(_:)`. For a link that removes the link and never the folder.

### The Extensions window

- The Extensions window (`ExtensionManagerView`, Option-Command-E) and the sheet that asks before installing (`ExtensionReviewSheet`) show the same sections (`ExtensionContents`), so what was agreed to reads the same afterwards.
- An update lists what changes (`PaperExtension.changes(from:)`) and marks what widens.
- Opening a `.tangoextension` from the Finder opens the Extensions window and asks to install it (`TangoAppDelegate`, `ExtensionStore.pendingOpens`, one review at a time).
- A README is shown with `AssistantMarkdown`, which follows only `http` and `https` links.

## Agents, tests and limits

- **Agents** are told of extensions by `AssistantPrompt.extensions`. `add_patch` and `add_view` take an extension's kind, `set_inputs` with the view as `patch` sets a drawn view's inputs, and `get_document` marks what cannot run with `needs_extension`.
- **`ExtensionQATests`** is where a way an extension went wrong, or a thing a hostile one might try, is written down as a test: scripts that misuse their ports, drawings meant to take forever, addresses and manifests written to confuse, kinds in a document that are not what they seem. Add to it with any fix.
- **Limits**:
  - an extension is not signed, so its id proves nothing (hence keys bound to hosts, and copies from documents offered rather than trusted);
  - JavaScriptCore bounds time but not memory;
  - a drawn view has inputs only, and gets its touches from Interaction patches or a component around it.

## Gotchas

- `papertool extension install` and `uninstall` act on the person's real Extensions folder unless given `--extensions <folder>`. In a script, run them only after the build succeeded: an older binary ignores the option.
