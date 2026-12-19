# Engine, patches and examples

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

Contents:

- [Views are patches, continued](#views-are-patches-continued)
- [How the engine works, continued](#how-the-engine-works-continued)
- [Network Request](#network-request)
- [WebSocket](#websocket)
- [AI patches](#ai-patches)
- [Components and loops](#components-and-loops)
- [Input, touches and gestures](#input-touches-and-gestures)
- [Text fields, scroll views and layout](#text-fields-scroll-views-and-layout)
- [Copying patches](#copying-patches)
- [Randomized tests](#randomized-tests)
- [Gallery examples](#gallery-examples)
- [Gotchas](#gotchas)

## Views are patches, continued

### Ports

- `PatchRegistry.ports(for:)` gives a view node an input for every property any view can have, so it needs no layer.
- Which of them a view *shows* is the editor's business: `store.visiblePorts(for:)` = the chosen ones (`PatchNode.shownPorts`, nil = `ViewType.preset`) plus every cabled one. The Inspector's dot beside each input shows or hides its port (`store.setPort`).
- **x, y, width, height** are `ViewInput`s with a `part`: four number inputs over the stored `position` and `size`. `position` and `size` are ports too, shown only when cabled (old documents cable points into them). When both arrive, the number wins its half. `Runtime.apply(_:to:in:)` puts them together once per frame.

### View types that are settings

**Stack, Grid and Scroll View are types, stored as a View with settings.**

- `Layer.type` (`ViewType`) is derived: a `view` whose `layout` is Stack is a stack, Grid a grid, a stack with `scrolls` a scroll view.
- `Layer.applicable` and `ViewType.preset` say what each shows; `Layer.new(_:)` makes one; `store.convert(_:to:)` ("Change To") is one property write, so cables and children survive.
- They are not stored kinds because a component's root is shown as the screen while it is edited (`Document.inside(of:)`), and must stay arrangeable.

### Instances and scroll views

- **A component instance's patch is its view patch** with `componentID` set (`PatchNode.isInstance`): its own view inputs, then the component's ports. `ComponentExpansion` keeps cables on view inputs on the expanded group and reroutes the component's ports inside. When the instance's patch and the root's patch inside drive the same input, the instance wins.
- **A scroll view's patch runs the scrolling** (`Role.view(…, scrolls: true)`): it has the outputs offset, velocity and dragging. Layout records each stack's `contentLength`; the runtime takes the range from it and hands the offset back as the internal property `contentOffset`, where layout starts its cursor. The old `scroll` patch still runs in documents that have one and is offered nowhere.

### Frame outputs

Every view's patch has frame outputs: x, y, width and height as layout left them (`ViewOutput`, ids `frameX`, `frameY`, `frameWidth`, `frameHeight`, so one `shownPorts` list holds inputs and outputs).

- x and y are the position in the parent, what the x and y inputs set, so a stack's child reports where it was placed.
- They come after the scroll outputs (`PatchRegistry.frameOutputs`); on an instance they come before the component's outputs.
- Like inputs they show only when chosen or cabled (`store.shownOutputs`, `store.setOutputPort`; the Inspector's Frame Outputs section and the patch's Frame Outputs menu).
- The runtime fills them only for a view patch that cables or shows one (`CompiledNode.frameSlot`), from the last layout (`Runtime.laidOut`, one walk of the resolved tree after layout for every layer read). The View Size patch now reads there too.
- They are one frame late, so a view can feed its own inputs without a cycle, and a frame that did not change asks for no frame.
- A repeated view gives one row per copy. `settlePublished` keeps cables on them.
- Agents connect from them by id or name (`AssistantToolbox.outputs(of:)` offers them though hidden) and choose them in `set_ports` by id.

### Levels: the graph one view at a time

The graph is shown one view at a time, like an app built one view controller at a time.

- A level (`Document.levelGraph(of:)`) is the patches of the views directly in a container, whatever is attached to those, and the patches kept there (`PatchNode.home`, nil = the screen; comments have a `home` too).
- A double-click on a view that can hold others steps into it (`store.open`); Command-Up or the back button above the outline steps out (`store.closeView`).
- The outline (`LayerSidebar`) shows the same level, one at a time: the views directly in the open view, with a header naming it and a back button when one is inside a view. Nothing expands in place.
  - A view with views in it has a folder icon and a chevron that steps into it (`LayerRow.holdsViews`).
  - Rows reorder by dragging, but a view cannot be dragged into another container from the outline.
  - `store.openView` is where new views (`store.addView`) and patches (`addPatch`) go.
- A container's own patch is not in its level: it is one level out, among its siblings (only the screen's shows at the top, having nowhere else to be).
- Selecting a view in the outline opens the level its patch is in (`store.show` does the same for any patch).
- A cable may leave a level: the Patch Editor draws the end that is here as a dashed tail naming the other end.
- Levels are for the person only: the runtime and `ComponentExpansion` ignore `home`.
- `Document.settleHomes` puts patches in the level of the views they are cabled to. It runs for documents older than version 4, for the example builder, and for the patches an agent adds without `inside`.
- Deleting a view deletes what was kept in it; ungrouping moves it out.

### Published ports

A view publishes ports from inside it (`PublishedPort`, kept in `PatchNode.published` on the containing view's patch): the port shows on that patch by name, one level out, and stands for `inner`, a port of a nested view's patch or of a patch kept in the view.

- It holds no value: `store.setLiteral` and `literal` follow it to the port inside (`Graph.resolved`).
- `ComponentExpansion` moves every cable on a published port to the real port before anything runs, so the runtime never sees one; a cable from outside wins over one the inner input has.
- `PatchRegistry.settlePublished` runs beside `normalize` after every edit: it drops a port whose inner port is gone or has left the view's level, keeps its type current, and removes cables left on ports a view's patch no longer has.
- Publish from the Patch Editor (right-click a port inside a view) or `store.publish`; the Inspector lists a view's published ports.
- The screen and a component's root publish nothing (a component has Input and Output patches).
- Grouping views carries what was published from them through the new group (the group publishes it, the port outside stands for the group's); ungrouping moves cables to the inner ports and points a port published further out at them.
- An input published outside always shows on the patch inside.

### Version 2 documents

Version 2 documents (property patches, component patches, `artboard`/`rectangle`/`group`/`oval`, `layout` Horizontal/Vertical, one `padding`) are upgraded on decode: `Document.upgradeToViews` and `Layer.init(from:)`.

- `Tests/Fixtures/v2` holds every example as it was saved then and how it played; `MigrationTests` checks both.
- The playbacks of List and StickyHeader were recorded again when scroll views began to follow a finger from the slop: the same drag scrolls ten points less. A playback is recorded again only for a change to behavior that was meant, and the test says which.

## How the engine works, continued

- **Loops are lifted by the runtime.** Outputs are stored as one row per loop index (`outputs[node][row][port]`); an ordinary patch runs once per index with its own state. Only patches made with `.wholeLoop` see whole loops.
- **The Time patch** asks for every frame while its Running input is on; off, it holds its time and the prototype can rest (the Activity Indicator stops it when it is not animating).

### What a busy frame costs

`EnginePerformanceTests` times every gallery example under a finger that keeps dragging, in microseconds a tick.

- It runs only with `ENGINE_PERF` set, as do the slider-step timings in `ControlLatencyTests` and `ControlStoreLatencyTests`.
- `ENGINE_PERF=1 swift test -c release -Xswiftc -enable-testing --filter EnginePerformanceTests` prints them; `ENGINE_PERF_ONLY=kit,flow ENGINE_PERF_FRAMES=30000` runs a few for long enough to point `sample` at.

Three things it found, which took the sum over the gallery from 19.1 ms to 2.7 on an M4 Max:

- Layout asks for every text's size every frame, so `TextMeasurer.measure` remembers what it set (keyed by the text, its font and width, and `FontBook.generation`, at most `mostKept`).
- A `LayerProperty` is hashed and compared by its case number, not by its name as an enum with text for raw values otherwise is.
- A compiled patch (`CompiledNode`) is a class holding its uncabled inputs as ready-made loops, so reading it each frame copies and allocates nothing.

What is left is layout asking a view's wanted size again for each stack it is in, and building the resolved tree anew each frame.

### Ocean Sample

The Math patch `oceanSample` follows a point on an [Ocean](rendering.md#ocean) in its local coordinates. Connect the same time, wave height, wavelength, wind direction, choppiness, seed and vertical scale to both. For Ocean Sample’s Scale Y, use the Ocean’s Scale Y if set, otherwise its uniform Scale. For example, an Ocean with Scale 4 and no Scale Y needs Scale Y 4 on the patch. The input X and Z are the point at rest. All three output coordinates move. Add the Ocean’s position for a translated surface and apply its rotation first if tilted. The patch evaluates `OceanWaves` directly without a GPU or a previous frame. A constant time holds still.

## Network Request

Spec 7.6.

- Methods: GET, POST, PUT, PATCH, DELETE. Headers and Query are text, one field per line (`Name: value`, `name=value`) or a JSON object. `NetworkRequest.forPatch` (pure, tested) builds the request.
- Query fields are appended to the address's own query as written, each strictly encoded.
- **Pictures.** An answer whose `content-type` is `image/…` gives no JSON or text but an Image output, `NetworkRequest.pictureName(for:)` (`fetched:<id>`). The Viewer keeps it (`PictureStore`: the `mostKept` shown most recently, within `mostKeptBytes`) and its `imageProvider` resolves it, like the Camera's `capture:` photos. An answer labelled a picture that does not decode reaches the patch as text.
- **Guarding the app.** `PrototypeNetwork.urlRequest(for:url:)` drops forbidden headers (`forbiddenHeaders`, shared with `ExtensionNetwork`), invalid header names, and header values with control characters. It sends `Origin: null` to loopback (`guarded`), so a document cannot drive the app's own agent port. It allows only `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD` and `OPTIONS`. It falls back to `GET` for any other method, as `NetworkRequest.forPatch` does for methods the patch does not offer. It sends `GET` and `HEAD` without a body.
- Requests go through `PrototypeNetwork.session`, which applies `guarded` again on every redirect, since any server can answer 307 and send the POST on to 127.0.0.1.
- Not yet: multipart upload, video or sound answers.

## WebSocket

Spec 7.6. One patch, WebSocket (`webSocket`, category Data, `WebSocketPatch.swift`), keeps the connection, sends and receives. The spec's "patches" are one here because a socket's connection, sending and receiving share one connection: three patches would need a way to name the socket they share.

- **Inputs:** URL (ws or wss), Message, Send, Connect, Connect on Start (on), Close, Headers (as Network Request's). **Outputs:** Connecting, Connected, Last Message (JSON when it parses, else text), Text, Received, Failed, Error.
- It connects on start once Connect on Start is on and it has a URL (a manual Connect first counts as the start), and again when Connect pulses (closing the socket there was); a changed URL takes effect at the next Connect. Close closes it. A server's normal close (1000, 1001, or none given) turns Connected off with no error; any other code fails with the server's reason, or with the code when it gave none.
- Message is text, as Network Request's Body is: a JSON object cannot be cabled into it (`Value.canConnect` has no JSON to text), so JSON is sent as JSON text. What comes in is parsed, as a Response is.
- Messages are handed over one a frame, so a Received cabled to a counter or a script sees every one. At most `WebSocketQueue.mostWaiting` (256) messages or `mostWaitingBytes` (4 MB) wait per socket, the oldest going first; the newest event, a close or failure included, is kept.
- What the host reported is taken before Send is looked at, so one frame never shows an open socket beside "not open". Send with nothing open fails with "The WebSocket is not open." and asks the host for nothing; an empty Message is never sent.
- At most `WebSocketBook.mostOpen` (16) sockets are open or opening in a document at once; one more fails with a sentence saying so.
- Like Network Request, it is not lifted over loops: it reads the first value of each input and has one row.

### The runtime side

Like Network Request the runtime does no I/O.

- The patch hands a `WebSocketRequest` (`connect`, `send`, `close`, each with the socket's id, new for each connect) to `webSocketHandler`; the host reports with `runtime.update(webSocket:_:)` (`connected`, `message`, `closed`, `failed`). Without a handler it fails at once.
- The host reports after the runtime's call returns, never from inside it.
- A socket the patch no longer has is forgotten: what comes for it is ignored. `restart()`, and deleting or replacing the patch (`compile`), close what is open.

### The host: `PrototypeSockets`

- One per `PrototypeHost` (`sockets`), so the Mac's Viewer and the iPhone player open them alike, with `URLSessionWebSocketTask` on `PrototypeNetwork.session` (ephemeral, no cookies).
- `PrototypeSockets.handshake(for:headers:)` (pure, tested) takes ws and wss addresses with a host only, and builds the handshake as the http or https address it stands for through `PrototypeNetwork.urlRequest(for:url:)`: the forbidden headers dropped and `Origin: null` to loopback, so a document cannot reach the app's agent port. No redirect is followed (the task's own delegate refuses it, ahead of the session's `RedirectGuard`), and one fails with a sentence saying so, as does a handshake answered with another status.
- Use wss for a server on the internet, as a Network Request uses https: plain ws is left to the system's transport policy, as http is.
- A restart, `stop()` and the host going away close every socket (`closeAll`). A host made with `sendsRequests` off opens none, so its WebSocket patches stay connecting.
- Binary messages arrive as their bytes read as UTF-8. A message larger than `PrototypeSockets.largestMessage` (1 MB) fails the socket.
- `PrototypeSockets.ending` (pure, tested) turns how a socket stopped into closed or a failure in words.

## AI patches

Not in the spec. Generate Text (`aiText`: Claude or OpenAI, chosen by the model's name, streamed, with a conversation, and a Stop that keeps what was written, and the question alone when nothing was), Generate Image (`aiImage`), Speak (`aiSpeech`) and Transcribe (`aiTranscribe`), category AI, in `AI.swift`.

### The runtime side

Like Network Request the runtime does no I/O.

- Role `.ai(task)` runs `evaluateAI`, which hands an `AIRequest` (phases send, startRecording, stopRecording, cancel) to `aiHandler`; the host reports with `runtime.update(ai:_:)` (`partial`, `recording`, `audio`, `playing`, `finished`, `failed`).
- Nothing sends without a Send pulse, so opening a document costs nothing.
- A request the patch no longer waits on is forgotten; `restart()`, and deleting or replacing the patch (`compile`), cancel what is in flight.
- A Model input goes through `AIRequest.model(_:default:)`: trimmed, the patch's default when empty, and short names (`sonnet`, `Claude Haiku`, `apple`, `on-device`) read as the ids.
- Generate Text keeps the last exchange in Conversation with Remember off too; the next Send starts over.
- Transcribe stops a recording with the model it started with (`AIState.recordingModel`, and `AIService.recordingModels` again), so a Model changed while Record is held cannot send what was heard on the device to the cloud.
- Transcribe keeps a let-go recording being transcribed (`AIState.transcribing`) while a new one records.

### Live voice and Audio Envelope

[Designing with voice](voice-design.md) walks through the standalone Resonance example. Only Microphone requests the continuous device meter through `Runtime.capabilities`. The Mac Viewer's `VoiceInput` shares one input tap between this meter and Transcribe. Each authorized take owns a temporary mono AAC file. The serial writer trims samples before Record, flushes on release and counts input frames for duration. A missing host timestamp fails the take. Transcribe publishes meter readings only for full buffers captured during the take. A cancelled take is discarded. When the input engine changes configuration, the Viewer discards active takes, reports Failed to each Transcribe patch and restarts continuous metering if needed.

`SpeechPlayback` (PaperHost) plays both OpenAI MP3 responses and system speech. The system synthesizer writes buffers into an audio player node. A tap on each player measures its own output. The last buffer must finish playback before Done. Stop cancels queued playback and clears readings without Done. Generate Object's Stop cancels generation and retains the fields already received. For both patches Stop takes precedence over a simultaneous trigger.

`AudioAnalyzer` measures the first channel off the main actor. A 1,024-point Hann-windowed Fourier transform supplies Low, Mid, High and dominant Frequency. The whole interval supplies Level, Peak and 32 waveform points. `AudioReading` carries only these values. The runtime coalesces successive `AIUpdate.audio` readings to the latest values and largest peak between frames. Readings are scoped to the active request, so an older transcript cannot clear a newer meter.

Audio Envelope (`audioEnvelope` in Media) smooths a number with exponential attack and release in seconds. A time constant covers about 63% of the remaining distance. The patch requests frames until the output settles and any hold ends. It has no hardware dependency. Active and its edge pulses track the smoothed value against Threshold with Hold in seconds.

### AI patches in loops

AI patches are lifted over loops like any patch: one request, `AIState` and row of outputs per index, so each card of a repeated list asks for its own.

- Rows go by place, as for every patch: when the loop shrinks the last row's request is cancelled, and one taken from the middle shifts the answers after it. A loop emptied cancels what its one row asked.
- One press sends at most `AIRequest.mostSentAtOnce` (16) requests to Claude or OpenAI, the rest failing with `tooManyAtOnce`. A recording counts when it starts, since each one let go is sent to be heard. Apple's models are not counted.
- A Send, Stop or Reset that is itself a loop (a repeated button's tap) is its own row's and does not repeat onto the rows past its end, so a tap never sends another card's request.
- A cable from an empty loop reads as the port's default rather than emptying the patch.

### The host: `AIService`

The host is `AIService` (PaperEditor), one per Viewer. It:

- builds each provider's request (`textRequest`, `imageRequest`, `speechRequest`, `transcriptionRequest`, tested as plain functions);
- reads streams (`AIStream`, which reads OpenAI's with the assistant's `ChatStream`; both are sent through `EventStream`, on `PrototypeNetwork.session`);
- fails before sending, and before the key question, when the picture in Image is missing and there are no words (as `AppleIntelligence` does, `missingPicture`) or the one in Reference is missing (an edit is not a new picture);
- plays speech, records the microphone, and keeps made pictures under `ai:<id>` with fetched ones.

Waiting and hiding:

- `AIService.waiting` holds requests waiting on the person (the key question, the microphone prompt), so a cancel or a let-go Record reaches them before anything is sent or recorded, and one key question answers every request that waits on it.
- When the Viewer is hidden, `AIService.quiet` ends speech and recording as if they had finished (not a recording still waiting on a prompt, which can itself hide the Viewer), and speech that arrives while hidden is not played.

Keys and models:

- Keys are `AIKeys`: the keychain (`KeychainVault.aiService`), with the last four characters in the defaults so Settings never opens the keychain to list them; the Settings window's AI section enters them.
- The first use of a provider's key in a Viewer asks the person (`ask`, an alert; Settings can turn it off), so a shared prototype cannot spend someone's credit unasked.
- Pictures and the assistant's hidden runs never call (`sendsRequests` false).
- Model ids live in `AIRequest.textModels` and its neighbors (`claudeOpus`… and `openAITextModels`, which the assistant's menu takes too); update them when providers ship new ones (OpenAI's speech models shut down 6 January 2027, with no `/v1/audio/speech` replacement named yet).

### Apple's models

Not in the spec. `AIProvider.apple`, chosen by a model name starting `apple` (`AIRequest.onDevice`, "apple-on-device"), runs on the device that plays the prototype with no key, no question and no cost.

- **Generate Text** uses Foundation Models, streamed, with a picture as an `Attachment` (pictures of earlier turns are not shown again). Its conversation is a `Transcript` cut from its oldest exchange until it fits the model's small context (`fitting`, by `tokenCount`, searching the places an exchange starts by halving). On `contextSizeExceeded` it tries one exchange fewer before the first word, and half the chat once it was answering, since the answer counts too. So a long chat with Remember on keeps answering.
- **Speak** uses the system's voices (`AVSpeechSynthesizer`); **Transcribe** uses SpeechAnalyzer (the Mac hands over the finished recording).
- Two patches run only on it:
  - **Generate Object** (`aiObject`, task `object`; Send empties Object, as it empties Generate Text's Text): guided generation into the fields listed one a line in Fields (`AIField.parse`, pure and tested: `name: kind - what it is`, kinds text, number, whole, yes/no, list, `list of 3 number`, `a | b` choices), which become a `DynamicGenerationSchema` and stream as JSON (`.partial` carries the JSON so far).
  - **Translate** (`aiTranslate`, task `translation`): the Translation framework between installed languages, `NLLanguageRecognizer` for From Detect, languages by name or code (`AIRequest.languageCode`).
- The host is `AppleIntelligence` (PaperHost), so the Mac (`AIService.apple`, which skips `permitted` for it) and the iPhone player (`PrototypeHost.apple`) run the same code. The player runs only these: a cloud model fails with `PrototypeHost.noAI`, Transcribe with `noRecording`.
- Settings' AI pane says whether the model is ready (`AppleIntelligence.status`).
- Programmatic image making is gone in 27 (`ImageCreator` stops working), so there is no Apple image model. Private Cloud Compute is not offered (it is for App Store apps, and refused this Mac's tools).
- `AppleIntelligenceTests` runs the real model only with `TANGO_LIVE_AI=1` and when this Mac has it on (seconds each, and its answers vary), and skips otherwise.

Two gallery showcases exercise it:

- `chat` (On-Device Chat, `OnDeviceChat.tango`), built the way ChatGPT's is: suggestion cards, typed words, or a held microphone via Transcribe on apple-on-device into Generate Text with Remember on, Stop, actions with Speak on apple-on-device, Thread/Feedback/Message Style scripts, and a glow shader round the composer while loading.
- `recipe` (Recipe from What You Have, `Recipe.tango`): a shelf Text Field, Send button, and three suggestion chips pulse Generate Object (`aiObject`, with `title`, `minutes`, `difficulty`, `ingredients`, `steps`), streaming JSON through `jsonValue` and two `loopOverArray` lists into a scrolling recipe card, with the same glow shader while loading and a readable error state when the model is unavailable (`RecipeExampleTests.swift` and `AppleIntelligenceTests`).

Building `chat` found four gaps in the engine, each now fixed and held by `EngineGapTests` (and `TextMeasurerTests`): see the notes on rows ([Components and loops](#components-and-loops)), pulses (AGENTS.md), [text fields](#text-fields-scroll-views-and-layout) and [text measuring](#what-a-busy-frame-costs).

## Components and loops

**Loop operations** (§7.4) consume a whole loop. Reorder takes an index loop, wrapping negative and overflowing indices, including repeats. Insert clamps the first Index into the sequence. Remove and Replace leave missing indices alone. Reverse, seeded Shuffle and stable Unique preserve value types. Sum reduces an empty loop to zero. Sequence outputs are capped at 2,000 items like Loop Over Array.

[Design systems](design-system-components-plan.md) store library metadata in the source document. Imported definitions can carry a library ID and two fingerprints for update review. The engine only needs the copied graph and its assets. Imported Receive patches carry literal workspace Broadcast values as `libraryDefault`. Component expansion uses that fallback only when no matching Broadcast exists in the instance or an enclosing component.

- **Components are expanded, not interpreted.** `ComponentExpansion` replaces every instance with a private copy of the definition's layers and patches, with ids derived from the instance id, so the runtime only ever sees a flat tree and graph. A component's interface is its `component.input` / `component.output` patches.
- **A view whose input receives a loop is repeated** once per value; everything inside a repeated view repeats with it. Layout then arranges the copies.
  - A copy whose `visible` is off is left out of the tree but keeps its row: the patches attached to a repeated view have one row per copy up to the last one there (`ResolvedLayer.instanceCounts`), so a tap on the copy after a hidden one is that copy's.
  - The loop has to reach the view that should repeat as a whole: one that reaches only some of its children repeats those apart.
  - Loop Select, Loop Count and Loop Builder take every type a loop can hold, JSON included (`StandardPatches.loopValue`).

## Input, touches and gestures

### Input is fed by the runtime, not by patches

The host sends `InputEvent`s (`runtime.send`); `processEvents` hands touches to the gesture arena and keeps focus, keys and hover, once per tick. Patches attached to a view (`interaction`, `scenePick`, `tap`, `longPress`, `pan`, `swipe`, `pinch`, `rotation`, `hover`, `textInput`, `layerSize`, `videoTime`, and the retired `scroll`) only have port definitions and get a `Role` in `compile`.

A new one needs:

- a definition in `StandardPatches.input`;
- a `Role` case, and a branch in `compile` and in `tick`;
- an entry in `PatchGuide`;
- its kind in `DocumentStore.touchPatchKinds` (which is what the editor, the patch library and the assistant go by) and in the outline's two Touch menus (`LayerListView`);
- for a gesture, a `GestureArena.Kind` and a line in `touchTargets()`.

### Scene Pick

Attach `scenePick` to a Scene view using Touch or the Inspector. It shares the Interaction touch recognizer. Each repeated view gets its own output row. The runtime transforms the screen position through the last resolved layout into view coordinates before testing [the camera ray](rendering.md#groups-materials-and-picking). The nearest solid must match Target (an object or ancestor group by ID or name, empty for any). A miss clears the hit data. Down tracks the current match, Tap pulses on a matching tap release, and Object, ID, World X/Y/Z and Distance keep the last reading after release.

World Position, Local Position and World Normal are XYZ arrays. Hover follows a matching pointer without a press, even when only the view, camera or objects move. Regular Hover and Scene Pick find their targets separately. All filters on one view share the same hit at a given pointer position each tick.

### Spatial patches

Spec 6.1–6.5, 7.2 and 8 supply the patch, motion, interaction and view model. The spatial operations extend those sections. `SpatialPatches` passes XYZ as one Array so a loop row can carry an entire vector. Coordinates are in scene units, positive Y up, positive Z toward the default camera. Angles use degrees.

- Edit an uncabled three-number array in the Inspector’s X, Y and Z fields. Pack coordinates with 3D Vector, unpack with Split 3D Vector. Distance 3D gives length and direction. 3D Transform applies scale, rotations Z then X then Y, then translation. Look At returns object rotation and orbit angles. Path 3D evaluates a cubic Bézier and its tangent. 3D Spring retains velocity when a target moves.
- Scene Object reads the world pivot, local rotation, local scale and visibility. Project to Screen converts a world or object-local point to view points measured from the top left. Screen to World intersects the camera ray with a plane. Surface Sample takes X and Z across a plane or ocean in scaled local units and returns a world position and normal. For height maps the host reads the red channel of a local image up to 4096 pixels per side. Missing fields return Valid off. Sampling uses linear interpolation with clamped edges.
- Scene readers see the last resolved pose, like frame outputs. A changed result requests another tick. Use Valid and Inside to hide a disconnected or clipped label. 3D Drag captures a picked object or group and reports parent-local coordinates until release. Cable these back to X, Y and Z. If the pressed model or a model in the target group is still loading, the patch retries the original press point when the geometry arrives and the finger is still down. After release the patch keeps the last drag position. Editing a stored coordinate updates that axis while the drag is idle. Orbit Camera accepts Pan and Pinch readings, coasts and stops. Camera Follow chases a target with an offset. Model Animation plays, seeks, loops or blends two positions on a model’s [timeline](rendering.md#model-files).
- `SpatialDynamics` runs without an external physics world. Chain up to 64 Collider patches to describe planes, spheres, upright capsules and axis-aligned boxes. Collision tests a sphere without moving it. Rigid Body advances a sphere in steps of 1/120 s, carrying fractional time and accepting up to 0.25 s per tick. Gravity, mass, continuous force, impulse, restitution and friction drive motion. Hit pulses on entry, Touching is continuous, and bodies at rest can sleep. A change to a collider or force keeps the body awake until it has taken a step with the new inputs. Angular velocity is author-controlled. High speeds can tunnel through thin shapes. Bodies do not exchange momentum automatically.
- Force / Impulse supplies a continuous vector and a pulsed kick. Constraint provides fixed, hinge, tether and spring operations. Attractor and Noise 3D are deterministic. See the [offline studies](rendering.md#the-examples) and `SpatialDynamicsTests`, `SpatialPatchTests` and `SceneAuthoringTests`.

### Touches have identities

- `touchBegan(id:)`, `touchChanged(id:)`, `touchEnded(id:)` and `touchCancelled(id:)` are fingers as a phone reports them, any number at once: a player forwards its `UITouch`es and nothing else.
- `touchDown`/`touchMoved`/`touchUp` are the same for finger 0, for a host with one.
- `pinchBegan`/`pinchChanged`/`pinchEnded` are an *indirect* pinch: one the host already recognized (the Mac trackpad's magnify and rotate, as iPadOS delivers a trackpad's), which drives the Pinch and Rotation patches of the view under it with no fingers and no thresholds.
- Points are made finite on the way in.

### The gesture arena

`GestureArena` (`Gestures.swift`: plain values, no views or patches, tested alone by `GestureArenaTests`) tells gestures apart as UIKit's recognizers do.

Who is offered a finger:

- For each finger that lands, `Runtime.touchBegan` says which recognizers it is offered to (`Candidate`, the node's index as `owner`).
- The topmost view under it that has any touch patch is its view (views without one do not block). The finger goes to that view's gesture patches, to those of every view that view is in, and to the scroll views it is in, deepest first.
- The raw touch is offered separately, as a view's own touches are from its recognizers in UIKit: to the Interactions of the topmost view under the finger that has an Interaction or a Swipe, whatever gesture patches lie over it. So a picture that only listens for a pinch does not keep a tap from the button behind it or the container it is in.
- Recognizers are named by their patch's place in `nodes`, so `compile` renumbers them (`arena.renumberOwners`) when a document is edited with fingers down.

Readings:

- A recognizer is `possible` until it begins or fails.
- Each patch reads its `Reading` (`arena.reading(owner:hit:)`) in `tick`, one per repetition, and writes values only once its gesture has begun, so they keep their last reading after the fingers lift.

The rules:

- The first to begin takes its touches from the rest, a deeper view being asked first.
- Pan, Pinch and Rotation on one view go together (UIKit wants a delegate for that; a prototype has none).
- A Tap waits for a Tap with more taps on the same view to fail, and only then.
- A Long Press that begins fails the taps and keeps a scroll view from beginning.
- A raw touch (`Kind.touch`, the Interaction patch) is no recognizer, never stops another, and is cancelled only by a scroll view or the host.

**Nothing jumps when a gesture begins**: translation, scale and rotation count from where it left its slop (`GestureMetrics`: 10 points, 8 points of spread, 5 degrees). A pan follows the middle of its fingers and is re-based when one joins or lifts.

- Fingers that move in the same frame are looked at together (`arena.settle`, before any other event and before `advance`), or two fingers spreading would for an instant be one finger dragging.
- `arena.needsFrames` keeps the prototype running only while a tracked finger is down, a gesture is under way or a tap waits for another.

### In the Viewer

- The mouse is finger 0.
- Holding Option shows a second finger mirrored from the pointer through a pivot in the middle, as in the iOS Simulator; pressing puts both down as two touches (finger 1 is the mirror), and dragging spreads and turns them.
- Holding Shift as well moves the pivot with the pointer, before pressing (to put the fingers somewhere else) and while pressing (both travel together: a two-finger pan).
- Both fingers must be on a view for its Pinch to hear them. Trackpad magnify and rotate are the indirect pinch.
- A swipe is a touch that travelled `Runtime.swipeDistance` and was still moving at `swipeSpeed` when lifted.
- Hover comes from pointer movement, sent only when the prototype has a Hover patch (`runtime.usesHover`), so other prototypes stay idle under a moving pointer.

## Text fields, scroll views and layout

**Text Size** (`textSize`) uses `TextMeasurer` just like layout. Set Text, Font Size, Weight, Font Family and Italic. Max Width wraps the text and Max Height caps the reported height. A zero limit leaves that axis unconstrained. Both outputs are in points.

### Text fields

`LayerKind.textField`: a tap on one gives it focus, a tap elsewhere or Return takes it away.

- The runtime keeps what was typed per field (`fieldText`) and shows it by overriding the layer's `text`, unless a cable drives that property.
- Clear empties the field at once, but Text gives what was there for that one frame more, so a Clear cabled from the field's own Return (a cycle, which may be ordered either way) does not empty the words the same Return sends. The empty Text comes on the next frame with its Changed pulse, a frame the runtime asks for itself (`fieldsCleared`).
- `ResolvedLayer.isEditing` marks the focused field so the renderer draws a caret; the blink is a Core Animation animation, so an idle field costs no frames.
- Typing comes from the Mac's keyboard (`ViewerView.type`) or from `.text` events; the Mac's Viewer has no on-screen keyboard. The iPhone player shows the system keyboard while a field has focus (`PlayerView.followFocus`, switching `inputView`).

### Scroll views are recognizers too

`Kind.scroll`, one per scroll view, owned by the first patch that scrolls it (`scrollOwners`).

- One begins once the finger has left `tapSlop`, and follows from there, not from where the finger came down; `evaluateScroll` reads how far its finger has gone since.
- When it begins it **cancels the touch of what is inside it**, as iOS does: an Interaction there goes Down off and neither taps nor long-presses, a Tap or Swipe fails, focus is not moved.
- Which one takes a touch is settled when the finger leaves the slop (`decideScroll`), at the innermost scroll view's turn, so what is inside it was asked first and what is around it was not.
  - It is the innermost along the drag's main direction that can still move that way (`canScroll`), else the innermost along it. So carousels sit in a vertical page, and an inner list at its end hands the drag out.
  - A drag *across* every scroll view under it is left to the content when the content has anything that could mean it (an Interaction, a Swipe, a Pan); with nothing there, the innermost scrolls anyway.
  - A Pan with a Direction fails the other way, which is how a row that slides sideways shares a vertical list.
- A scroll view takes one finger: a second finger on a view that listens for two (Pinch, Rotation, a Pan that allows two) before it began fails it; one already scrolling keeps the touch and they never begin.
- A finger that lands on a scroll view still moving faster than `caughtScrollSpeed` catches it at once, and is not offered to what was passing under it.
- A scroll view keeps one offset, so a carousel cannot be a repeated view: build each as its own view.
- `Fixtures.nestedScroll()`, `NestedScrollViewTests` and `GesturePatchTests` hold this.

### Coordinates and layout

**Convert Position** (§7.1, §13) attaches to the source. To View accepts a unique resolved view name, another Convert Position patch’s View ID or an empty string for the screen. Anchor offsets are fractions of each view’s bounds. Reverse swaps both spaces and their anchors. Like frame outputs, it reads the previous layout and schedules a tick only when results change. Missing views, duplicate names and noninvertible destinations set Valid off. Each source repetition uses its matching row in the destination, wrapping shorter sequences.

**Momentum** (§6.4, §7.2) takes a position while Tracking is on. Release uses the measured velocity unless Velocity supplies a nonzero speed. Launch starts from Value with the given velocity. Friction is exponential. Snap Points selects the stop nearest the predicted resting place, and the spring uses substeps of at most 1/120 s. Stop clamps immediately. Settled fires once, then the patch sleeps.

- Coordinates: points, y down. The `anchor` (0 to 1 across each way, default top-left) is Origami's **position anchor**: it names a point of the view *and* the same point of the view it is in, and `position` is how far the first is from the second. So (0.5, 0.5) with (0, 0) centers a view, and (1, 1) with (-16, -16) keeps it 16 points in from the bottom-right corner whatever size its parent is. Scale and rotation pivot on the center whatever the anchor.
- Layout writes where the anchor counts from into `ResolvedLayer.anchorOffset` (`anchorFreeChildren`) and `origin` adds it, so the renderer, hit testing, morphs and the Canvas all follow from `origin`/`frame`. A stack's or grid's arranged children (and screens) are given a corner and their offset is zero; an `absolute` child of a stack counts on the stack. Before layout (a bare `ResolvedLayer(layer)`) the offset is zero: use `frame(in: parentSize)` there, and `ResolvedLayer.position(placing:size:anchor:in:)` to turn a frame back into a position. Anything that moves a view to another container (group, ungroup, make component, carrying it to another screen) goes through those so the view stays where it appears.
- Version 5 (`Document.countAnchorsOnParents`) turned older files' positions over: a free view with a non-zero anchor has `anchor × parent's stored size` taken off. A parent's size a cable or a stack gave it, or a position a cable drives, is not followed. Inside a component the definition root's size is used, but each instance lays its views out on its own size, so an anchored view in an instance sized differently from its component moves by `anchor × (instance − root)`. Component definitions exported as extensions before version 5 skip the upgrade altogether.
- **Layout** (`Layout.swift`): a stack flows its children along `axis` with `spacing`, `paddingHorizontal`/`paddingVertical`, cross-axis `alignment` and `distribution` of the space they leave; a grid uses equal `columns`.
- A child is Fixed, Grow or Auto in each direction, and `absolute` opts it out.
- Layout overwrites the position of arranged children, so their x and y are shown dimmed (`store.isPlacedByParent`).

## Photo Library

In a running prototype, connect a Tap or Button pulse to the Photo Library patch’s Choose input. The default Mac Presentation is System. The iOS shelf’s Photo Picker sets it to iOS Sheet to preview photos inside the Mac Viewer. The iPhone player presents the system picker in both cases. Connect Photo to an Image view’s Image input. Enable Select Multiple to choose a batch. Photos returns an ordered array of picture names, Photo returns the first, and Selected pulses once for the whole batch. Cancel keeps both outputs. Cable Photos to a second picker’s Preview Photos input to populate the Prototype album in its Mac sheet. The Photos tab browses the Mac Photos library, and Collections shows its accessible albums. The chosen picture belongs to that running prototype; opening the same document on another device uses that device’s library.

## Copying patches

- A copied scene carries the stored local HDRI, models, color, normal, ARM and emission maps, height maps and scatter masks. `DocumentFragment.sceneFiles` lists object file inputs for collection and renaming when the receiving document already uses a name. Applying a chat or MCP variation uses the same renaming rules for scenes in views and components.

- Copying a shader view carries its stored texture assets and remaps their names on paste.
- Copying a Play Sound patch carries the audio file referenced by its Sound input, including inside copied components. Pasting resolves file name collisions and updates the copied references.

- A copied view takes along the patches kept in it (`home`), not only the ones attached to it (`DocumentStore.fragment(ofLayers:)`): they are what a container publishes from, and a copy without them has lost its ports and what it does.
- Anything that copies patches under new ids (paste, duplicate, making a component) must also remap `PublishedPort.inner.node`, as `Clipboard.insert` does, and keep each port's `id` (cables and ports published further out name it); a port left pointing at a patch outside its view is dropped by `settlePublished`.

## Randomized tests

**`RandomizedTests`** builds documents by chance (seeded, so a failure names its seed): random edits through the store's commands and random agent batches through `AssistantToolbox`, with numbers at the edges of a Double.

- After every edit it checks that settling again changes nothing, that there is one view patch per view and no cable to nowhere, that every stored number is finite, that saving and reading gives the same document, and that undo and redo land on each side of the edit.
- Every few edits it runs the prototype with random touches, checks that every output and resolved frame is finite, and draws it.
- It runs 40 seeds by default. After touching the model, the runtime or the store, run more (`TANGO_RANDOM_SEEDS=2000 swift test --filter RandomizedTests`; `TANGO_RANDOM_FIRST_SEED` and `TANGO_RANDOM_TRACE` reproduce one, see the file).
- Pin what it finds with a test of its own (`HardeningTests`).

**`NonFiniteTests`** feeds not-a-number, ±infinity and the largest Doubles straight to the math, drag, impulse and sound patches, `Value.lerp`, layout, the video playhead, SVG paths and touch speeds, which `normalize` keeps out of stored values but arithmetic upstream can make.

- Their outputs are finite (`clampedFinite`, never `min(max(…))`, since `max(.nan, x)` is not a number).
- An Impulse whose duration is not a number of seconds takes the default (0.35 s), and the longest it lasts is an hour.

## Gallery examples

### The list

- Every shipped prototype is a `GalleryItem` in `Gallery.items` (`Gallery.swift`), split into two sections (`.showcase` and `.patterns`). That one list feeds the gallery window (File > New from Gallery, Shift-Command-N), the welcome screen, the iPhone player, `papertool` and several tests.
- **Each example is a `.tango` file in `Sources/PaperGallery/Examples/`**, made and edited in Tango and bundled as it is (`.copy("Examples")`). `GalleryItem.load()` reads it, a fresh copy each time, and throws when it is missing, which the app and the player report; `package()` and `make()` are the same for tests and tools, and stop on a missing file. `docs/authoring-examples.md` is how to change one or add one.
- Tests reach an example through its handle in `Sources/PaperFixtures/Examples/` (`SampleDocuments.card()` and the rest), which finds the views and patches they use by name (`ExampleFile`: `layer("Play/Glyph")`, `node("Energy")`). A name that matches nothing or more than one stops the tests with that name: rename a view a test uses, and update its handle.
- `PatternTests` checks every example's cables, and that every file is bundled, opens and is saved at the current version; `PatchGridTests` checks its grid. After a change to the document format, `swift run papertool examples` opens each file and saves it back, upgraded.
- Documents kept only for tests live in `PaperFixtures` (`Sources/PaperFixtures/`), built in code with `SampleDocuments.Builder` (`Builder.swift`) and the shared look, `ExampleStyle`.

### The look

- Examples share one look, written down in `ExampleStyle` (`ExampleStyle.swift`): the iPhone 18 Pro screen (402 × 874), room for the status bar (`top`) and home indicator, one palette and set of text sizes, a hint pill saying what to try (it listens for nothing, so it takes no touch), and pictures drawn with views.
- Each says in its graph what its patches do, with a comment round each group. Keep a comment's title short enough for its width, and keep comments from overlapping.
- What hugs an edge or the middle is pinned with an anchor, not placed by arithmetic on the device's size. Blocks laid out against a shared column (Now Playing's track, the forecast card, the chat composer) still count from the top-left, and so does what sits beside such a block or on a view of fixed size: a hint given a `y`, Card's close button on the open card. Pinned to the screen, those would part from it when the screen changes size.
- The Settings kit (`kit`) keeps the shelf's own measures.

### The Showcase section

`tahoe` (`TahoeDrive.tango`), `muir` (`MuirWoods.tango`), `flight` (`FlightTracker.tango`), `chat` (`OnDeviceChat.tango`), `recipe` (`Recipe.tango`), `player` (`NowPlaying.tango`), `holo` (`HoloCard.tango`), `forecast` (`WeatherScene.tango`).

- Tahoe Drive (spec 7.6, 7.8, 7.11, 8) uses a Metal shader to trace the road terrain and a separate granite range, project trees and draw the route. Slope and elevation control snow cover. The shader samples cloud density along the view ray and toward the sun. Weather controls the thickness of the clouds and the mist drifting across the lower slopes. Preview drive moves the camera, car and trip readout together over 14 seconds. The Night drive script follows the trip fraction through dusk. Tap the moon or sun to override the light until reset. This lighting is illustrative, independent of the observation hour. Open the Coupe scene to edit the body, glass, wheels and lamps. Chase camera projects the same 64 road segments as West shore, turns the camera along the tangent and dims the key light at dusk. Keep both sets of road coordinates in sync when changing the route. The separate live copy still draws the car in its shader. The flag lifts clear as the car parks. Device Motion feeds two damped springs for lateral and forward camera travel relative to the starting pose. The water reflects secondary rays off a rippled surface into the coast and distant ranges. A second easing patch blends the light and reflections as cloud cover changes. Tap the weather row to compare [NOAA airport observations](https://aviationweather.gov/data/api/) from KTVL on December 11, 2026 at 12:53 and 20:53 UTC. The gallery stays offline. Open `Examples/TahoeLive.tango` separately to request the latest KTVL report by tapping the same row. The timestamp identifies the observation retained if a refresh fails. The route, travel time and directions are simulated.
- Tahoe’s road has a highlighted lane with chevrons ahead and broken white markings behind. The panels and controls use a 48-sample variation of the shelf’s Liquid Glass shader. Both files open with a snow preview. Tap the snowflake to toggle it independently of the dated observation. The live copy sets snowfall from the next successful report. The flakes have their own shader, driven by a Time patch that stops when snow is switched off.
- Muir Woods (spec 6.4–6.5, 7.1–7.2, 7.7, 7.11, 8) adapts [Wildwood](../Examples/Wildwood.tango) to a portrait weather app. Tap anywhere to flip Afternoon. Sample forecast supplies illustrative readings for 8 AM and 2 PM. Clearing eases the camera, fog, light, sun shafts and tree sway together. The clock moves the foliage and pollen. Drag or tilt to look around and pinch to zoom. In Tools, Camera adjusts pan, tilt and zoom for both forecasts. Wildflowers controls the scatter count. The landscape is stylized and the forecast works offline.
- The standalone `Examples/TahoeSnowLive.tango` compares snowfall at Palisades Tahoe, Heavenly and Northstar. It requests all three from [Open-Meteo](https://open-meteo.com/en/docs) on open and on refresh. It sums hourly snowfall on either side of the last whole hour, using UTC seconds to handle changes in daylight saving time. A missing or partial response leaves the last complete set and its timestamp on screen, marked as archived until the first successful refresh.
- Flight Tracker (spec 7.2, 7.7, 7.8, 7.11, 8) is an offline replay of San Francisco → Lisbon → Geneva. Drag to orbit, pinch to zoom, tilt the phone or tap Follow. Tap the scene in either mode to hide the instruments, then tap again to restore them. The Reframe spring shifts the optical center and fades the panels while replay and gestures continue. The Replay clock script maps a 20-second first leg, a 3-second connection and a 7-second final leg to the globe, telemetry and scrubber. The times, flight details, lighting and weather are illustrative. On the first Play of a replay, the Replay clock sends a Chase pulse to Following. Choosing Globe overrides it across pauses. The Orbital camera script combines the Dolly spring with climb and descent on each leg. It interpolates magnification logarithmically, reduces the pan offset as the globe grows and computes pitch from the desired horizon height. At each stop it pulls back to the airport map. Device Motion measures tilt from the initial grip. Roll turns the globe or orbits the jet in Follow, pitch changes the viewing elevation and a twist adds a smaller turn. The camera filters hand tremor and scales the globe offset with zoom. The jet stays locked to the route.
- Aircraft pose projects the Airliner scene onto the same great-circle arcs as the Earth shader. The scene camera orbits from overhead to chase position as the group banks. Change Livery once to recolor the engines, fin, wing tips and stripes. The scene fades at the gates and behind the globe. One drifting weather field covers Earth and casts shadows. The orbital view samples its coverage. As the camera approaches, the shader integrates density and self-shadowing along the same ray through the spherical cloud layer, with the detail fixed to Earth. In Follow, the cloud tops stay below the jet even when pinching in. The sun follows the horizon as the light shifts from twilight to sunrise to daylight. Its local texture demonstrates mipmapped shader inputs. `Geography.png` packs a 4096 × 2048 equirectangular land mask, a population-weighted falloff around cities and a coastal fringe into red, green and blue. Made with Natural Earth [1:50m land and lakes](https://www.naturalearthdata.com/downloads/50m-physical-vectors/) and [populated places](https://www.naturalearthdata.com/downloads/50m-cultural-vectors/).
- This is where shaders, glass, 3D, AI and motion work together as in a finished app; each shader there takes its look from a few inputs that one spring or script drives.
- `ShowcaseTests` holds what their hints promise (`OnDeviceChatTests.swift` and `RecipeExampleTests.swift` extend it), plus `WeatherSceneExampleTests`, `TahoeDriveExampleTests`, `FlightTrackerExampleTests` and `MuirWoodsExampleTests`.

## Gotchas

- A plain view's stored default fill is clear, which is right for a stack and a component's root. `Layer.new(.view)` and `store.addLayer(.view…)` write `Layer.viewFill` so a new view can be seen; a `Layer(kind: .view)` made by hand is invisible until it has a fill.
- JavaScript patches run on the main thread, limited to `Script.timeLimit` per run by JavaScriptCore's own watchdog (`JSContextGroupSetExecutionTimeLimit`, declared by hand in `Script.swift` because Swift's headers leave it out). A script cut off this way stays off until it is edited.
- Patch positions in `Sources/PaperFixtures/*.swift` and `Sources/PaperGallery/Library/ComponentLibrary.swift` are snapped by the builders. A patch added there without a builder needs `PatchGrid.snap`, or `PatchGridTests` fails. The editor snaps what a person places, so the gallery's files stay on the grid.
- The app autosaves in place: opening a file from `Sources/PaperGallery/Examples/` and touching it rewrites that file, which is how an example is changed. Open the copy from the gallery window to try one without changing it.

An optional PatchProfiler samples input gathering and patch work with a host-supplied monotonic clock. It tracks frame and evaluation counts, peak rows, requests for another frame, and total and peak time. A skipped ordinary evaluation still incurs input checking. Recompilation resets samples. No clock is consulted when profiling is disabled. Layout, host work and rendering are outside these measurements.

Momentum gives Stop precedence over Tracking and Tracking over Launch. A stationary hold expires measured velocity after 60 ms, without keeping the Viewer active indefinitely. An explicit launch with zero velocity can still snap. Convert Position repeats to the longer of the source, destination and input rows. Duplicate names require a View ID. The coordinate lookup is reused across unchanged layouts.

With a Convert Position reader, each tick compares the resolved geometry in tree order, linear in the number of resolved views even on a static frame. A change rebuilds the coordinate maps. Without a reader there is no comparison.

For agent inspection, a view with no compiled frame outputs can report its measured values on demand. The query reads the resolved tree using the same repetition indexing as compiled outputs. It does not mutate the graph or request another frame. Already connected outputs retain their ordinary one-frame latency.
