# Tango Codebase Improvement Plan

> Multi-agent execution plan and progress tracker derived from the full-codebase audit (`~82.7k` lines across `PaperModel`, `PaperEngine`, `PaperRender`, `PaperHost`, `PaperLink`, `PaperPlayer`, `PaperEditor`, and `papertool`).

## How Agents Should Use This File

1. **Claim a Work Package** by marking its status `[~]` in the Progress Dashboard and noting your agent/branch in the `Notes` column before editing files.
2. **Respect file ownership** — packages in the same wave are scoped to disjoint files so subagents can run in parallel without merge conflicts. If a package needs to touch a file owned by another active package, coordinate first.
3. **Follow the Guardrails below** so fixes don't regress intentional behavior (synchronous snapshots, zero-config localhost MCP, notarized DMG scripts).
4. **Verify before marking `[x]`**:
   - Run `swift test` after every change.
   - If you touched `PaperModel`, `PaperEngine`, `PaperRender`, `PaperHost`, `PaperLink`, or `PaperPlayer`, also verify the iOS player builds:
     ```bash
     xcodebuild -project Tango.xcodeproj -scheme TangoPlayer -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=27.0' -derivedDataPath build build
     ```
   - If you modified `Package.swift` or `project.yml`, run `xcodegen generate` and verify both `Tango` and `TangoPlayer` schemes build.
   - Add regression tests for every bug or security fix.
5. **Update checkboxes** inside the package and mark the Progress Dashboard `[x]` with a short summary of what changed and what tests ran.

---

## Guardrails & Intentional Non-Goals (Gut-Check Exclusions)

Do **not** "fix" these unless explicitly requested by the user:

- **Do NOT add mandatory bearer-token auth to `AgentListener`**: Zero-config `claude mcp add --transport http tango http://127.0.0.1:47821/mcp` is an intentional UX choice documented in `AGENTS.md` (browsers are blocked via `Host` + `Origin`). Harden the HTTP parser, socket lifecycle, and DoS limits instead; keep token auth as an optional future decision.
- **Do NOT remove `JSContextGroupSetExecutionTimeLimit` from `Script.swift`**: There is no public JavaScriptCore API to terminate infinite JS loops, and Tango ships as a notarized DMG outside the Mac App Store. Fix the bugs *around* it (`ContinuousClock`, array bounds, cycle limits, `JSON.stringify` safety).
- **Do NOT change `PaperLink` TLS 1.2 PSK to `ECDHE_PSK`**: Apple's `Network.framework` (`tls_ciphersuite_t`) does not expose `ECDHE_PSK`, and the threat model is local peer-to-peer prototype previewing.
- **Do NOT blindly make `VideoStills` or `SceneRenderer`/`ShaderRenderer` async-only**: `ViewerSnapshot`, `papertool`, `PrototypeRecorder`, and glass/blur backdrops rely on synchronous frame availability. Keep synchronous behavior opt-in/preserved for snapshots and recordings while eliminating stalls and races on live interactive frames.
- **Do NOT do cosmetic god-file splitting** (`Runtime.swift`, `CanvasView.swift`, `PatchEditorView.swift`): Only split files when it removes real duplication, fixes module rebuild invalidation (`PaperGallery`), or unlocks compile-time validation (`.metal` shader files).

---

## Progress Dashboard

Status legend: `[ ]` Todo · `[~]` In Progress · `[x]` Done · `[-]` Deferred

| ID | Wave | Title | Status | Parallel With | Notes |
|---|---|---|---|---|---|
| **W1.1** | 1 | Network, AI Key & Extension Security Hardening | `[x]` | W1.2–W1.6 | Merged `35618aa` (995 tests + iOS build pass) |
| **W1.2** | 1 | `AgentListener` HTTP Parser & Socket Lifecycle Fixes | `[x]` | W1.1, W1.3–W1.6 | Merged `6919960` (57 Agent tests pass) |
| **W1.3** | 1 | Engine Crash, `NaN`, JSC Bridge & Concurrency Fixes | `[x]` | W1.1–W1.2, W1.4–W1.6 | Merged `beb9e61` (full suite + iOS build + EnginePerf unchanged) |
| **W1.4** | 1 | Render Memory Safety (`SceneModels` UAF), `NaN` & Video Timer Leaks | `[x]` | W1.1–W1.3, W1.5–W1.6 | Merged `62910e7` |
| **W1.5** | 1 | Hardware (`DeviceServices`), `ViewerView`, Keychain & Extension Atomicity | `[x]` | W1.1–W1.4, W1.6 | Merged `42f4504` (full suite + iOS build pass) |
| **W1.6** | 1 | `PaperLink` Deadlocks, Leaks & Buffer Churn | `[x]` | W1.1–W1.5 | Merged `9713833` (47 tests + iOS build pass) |
| **W2.1** | 2 | Assistant Subprocess (`ProcessTransport`/`sidecar.mjs`) & `AppleIntelligence` Lifecycle | `[x]` | W2.2–W2.5 | Merged `cdc4cc6` (full suite + iOS build pass) |
| **W2.2** | 2 | Editor Drag/Inspector/Canvas/PatchEditor Performance & UI Bugs | `[x]` | W2.1, W2.3–W2.5 | Merged `3d94632` (full suite pass) |
| **W2.3** | 2 | Engine `Layout`, `Graph` & `Runtime` Performance & State Leaks | `[x]` | W2.1–W2.2, W2.4–W2.5 | Merged `fb9453d` (1052 tests, 300 random seeds, iOS build pass) |
| **W2.4** | 2 | Host Caches (`VideoFiles`, `WebAssets`, `PictureStore`) & GPU Stalls/Thrashing | `[x]` | W2.1–W2.3, W2.5 | Merged `5cf8cac` (1066 tests + iOS build pass; TLAS refit & persistent buffers deferred) |
| **W2.5** | 2 | `AssistantToolbox` Bugfixes & `DocumentStore` Transaction/Leak Fixes | `[x]` | W2.1–W2.4 | Merged `1b63076` (full suite pass) |
| **W3.1** | 3 | Slim `AGENTS.md` (176 KB → <15 KB + `docs/*.md`) | `[x]` | W3.2–W3.5 | merged `5acc043` (AGENTS.md 17 KB + 7 docs files; coverage script: no line lost) |
| **W3.2** | 3 | Extract `PaperGallery` out of `PaperEngine` + Move `PatchGuide` & `Reference*` | `[x]` | W3.1 | Run alone for `Package.swift` — merged `ea7072b` (1,116 tests, Tango + TangoPlayer builds pass) |
| **W3.3** | 3 | Parameterize `DocumentCommands` & Eliminate Selection-Hijacking in `AssistantToolbox` | `[x]` | W3.1, W3.4–W3.5 | After W2.5 — merged `655f763` (full suite + 300 seeds pass) |
| **W3.4** | 3 | Consolidate AI HTTP/SSE Stacks & Canonicalize `sidecar.mjs` Tool Schemas | `[x]` | W3.1, W3.3, W3.5 | After W1.1 & W2.1 — merged `d82a82a` (1,106 tests pass) |
| **W3.5** | 3 | Build, Test Isolation, Performance Test Hygiene & GitHub CI | `[x]` | W3.1, W3.3–W3.4 | After W3.2 — merged `7cd8c72` (1,122 tests, both schemes build; CI unrun) |
| **W4.1** | 4 | Unify `ViewerSnapshot` & `ViewerView` onto `PrototypeHost` | `[x]` | W4.2 | Merged `45ed38b` (1,137 tests; Tango + TangoPlayer builds; snapshots pixel-identical) |
| **W4.2** | 4 | Extract `.metal` Shaders out of `SceneRenderer.swift` for Compile-Time Checking | `[x]` | W4.1 | Merged `6d987d2` (1,134 tests; Tango + TangoPlayer builds; zero pixel diff) |
| **W4.3** | 4 | iOS `PaperPlayer` Lifecycle, Backgrounding, Main-Thread Jank & Missing Features | `[x]` | W4.2 | Merged `d1155ce` (1,153 tests; TangoPlayer build; ran on the iOS 27.2 simulator) |

---

## Wave 1 — Security, Crashes, Data Races & Hardware Leaks (Highest ROI)

All 6 packages in Wave 1 touch mostly disjoint files and can be executed in parallel by subagents.

### W1.1 — Network, AI Key & Extension Security Hardening
**Files:** `Sources/PaperHost/PrototypeNetwork.swift`, `Sources/PaperHost/WebAssets.swift`, `Sources/PaperModel/Extension.swift`, `Sources/PaperEditor/ExtensionNetwork.swift`, `Sources/PaperEditor/AIService.swift`

- [x] **`PrototypeNetwork.send`** _(cancellation wired into `PrototypeHost`; Mac `ViewerView` use deferred to W4.1)_ (`PrototypeNetwork.swift:51-84`):
  - Restrict URL scheme strictly to `http` and `https` with non-nil `host` (blocks `file://` and `data://` local file exfiltration); re-enforce `http`/`https` inside `RedirectGuard`.
  - Switch `PrototypeNetwork.session` from `.default` to `.ephemeral` (no shared cookies, credential storage, or disk cache across prototypes).
  - Add a streaming response byte cap (matching `ExtensionNetwork`'s 10 MB limit) and return a cancellation handle / `URLSessionDataTask` so restarting/closing a prototype cancels in-flight requests.
- [x] **Incomplete `isLoopback`** (`Extension.swift:148-151, 197, 352-355`):
  - Expand `ExtensionManifest.isLoopback` to cover `127.0.0.0/8`, `0.0.0.0`, `::1`, `[::1]`, `::ffff:127.0.0.0/8`, trailing-dot `localhost.`, and `*.localhost`.
  - Ensure `ExtensionManifest.isHostPattern` rejects loopback/link-local/metadata IP literals for secrets.
- [x] **`WebAssets.fetchFromGoogle`** (`WebAssets.swift:143-154`):
  - Use a custom `URLSession` delegate that re-checks the Google Fonts/Icons host allowlist on redirects and aborts responses exceeding the size limit *while streaming* rather than buffering first.
- [x] **Cross-provider API key leak** (`AIService.swift:240, 280-318`):
  - Enforce `request.provider == .openAI` for `.image`, `.speech`, and cloud `.transcription` before reading keys from `AIKeys` or building requests (prevents sending Anthropic keys to `api.openai.com`).
- [x] **`ExtensionNetwork.scrub` infinite loop & `Transfer` hardening** (`ExtensionNetwork.swift:202-207, 232-300`):
  - Advance `searchStart` past the replaced `"[key]"` range in the binary `scrub` loop so secrets that are substrings of `"[key]"` cannot hang the thread forever.
  - In `Transfer`: check `expectedContentLength > largestAnswer` in `didReceive response`, check `body.count + data.count > largestAnswer` *before* appending, early-return once `tooLarge == true`, replace `@unchecked Sendable` unsynchronized state with `Mutex`, and wrap `send` in `withTaskCancellationHandler` to cancel `URLSessionDataTask`.
- [x] **Tests**: Add unit tests for `file://` rejection, `.ephemeral` isolation, size-cap abort, `127.0.0.2`/`foo.localhost` loopback detection, `aiImage`/`aiSpeech` with `"claude-..."` model, and `ExtensionNetwork.scrub` with secret `"key"`.

---

### W1.2 — `AgentListener` HTTP Parser & Socket Lifecycle Fixes
**Files:** `Sources/PaperEditor/AgentListener.swift`, `Tests/PaperEditorTests/AgentServerTests.swift` (or new `AgentListenerTests.swift`)

- [x] **HTTP parser hardening** (`AgentListener.swift:24-86`):
  - Enforce `headerLimit` *before* slicing headers even when `\r\n\r\n` arrives in the same chunk (e.g., `end.lowerBound - data.startIndex <= headerLimit`).
  - Reject any request containing `Transfer-Encoding` unconditionally (even when `Content-Length` is also present — fixes CL.TE smuggling).
  - Reject duplicate `Content-Length`, `Host`, or `Origin` headers instead of silently overwriting in a dictionary.
  - Harden `HTTPRequest.isLoopback`: do not strip arbitrary text before `://`, do not silently discard trailing characters after `]`, and validate numeric port digits strictly.
- [x] **Fix truncated response on client half-close** (`AgentListener.swift:173-193`):
  - When `finished == true` after enqueueing `connection.send(...)`, defer `connection.cancel()` to `.contentProcessed` (matching line 184–186) instead of cancelling immediately on the next loop iteration.
- [x] **Connection & slowloris limits** (`AgentListener.swift:144-196`):
  - Cap concurrent open connections (e.g. 32) and add an idle/read timeout so stalled sockets can't hold 32 MB buffers indefinitely.
- [x] **Tests**: Add unit tests covering CL.TE smuggling, oversized single-chunk headers, duplicate headers, crafted `Host` strings (`evil.com://127.0.0.1`, `[::1]evil.com`), and half-closed client response delivery.

---

### W1.3 — Engine Crash, `NaN`, JSC Bridge & Concurrency Fixes
**Files:** `Sources/PaperModel/Value.swift`, `Sources/PaperModel/Layer.swift`, `Sources/PaperModel/Document.swift`, `Sources/PaperEngine/Script.swift`, `Sources/PaperEngine/Drawing.swift`, `Sources/PaperEngine/Fonts.swift`, `Sources/PaperEngine/Icons.swift`, `Sources/PaperEngine/Layout.swift`, `Sources/PaperEngine/StandardPatches.swift`, `Sources/PaperEngine/Spring.swift`, `Sources/PaperEngine/Navigation.swift`, `Sources/PaperEngine/Runtime.swift`

- [x] **JavaScriptCore bridge crashes & DoS** (`Script.swift:266-389`, `Drawing.swift:212-380`):
  - Bound JS array conversion in `value(from:)`: read `length` as `Double`, verify finite and `0...maxArrayLength` (e.g. `10_000`), avoiding negative `toInt32()` range trap and sparse-array OOM.
  - Add recursion depth cap (e.g. 32) and cycle tracking in `value(from:)` to prevent stack overflow on cyclic JS objects/arrays.
  - Switch timeout detection from wall-clock `Date()` to `ContinuousClock.now` (or JSC termination state) so OS sleep/preemption doesn't kill healthy scripts.
  - Capture built-in `JSON.stringify` at context creation (before user code runs) and use `Object.prototype.hasOwnProperty` in `for...in` so user scripts cannot hijack host marshalling.
  - Guard `outputs[index]` bounds at `Script.swift:266-269`.
- [x] **`NaN` crashes & infinite busy loops**:
  - Fix `ColorValue.hex` (`Value.swift:66`) to use `clampedFinite(0...1)` instead of `min(max(v, 0), 1)` (eliminates `Int(NaN)` crash).
  - Guard `NaN`/non-finite inputs in `delay` (`StandardPatches.swift:417-426`, plus cap queue length and fix head-of-line blocking when duration decreases), `easing` (`StandardPatches.swift:718-738`), `Spring.step` (`Spring.swift:44-45`, guard `zeta` overflow), `Navigation` (`Navigation.swift:200-211`), and `evaluateScroll` (`Runtime.swift:1884-1885`).
  - Complete `settleStoredValues` (`Layer.swift:634-642`, `Document.swift:114-124`) to strip non-finite numbers from `layer.component?.inputs`, `layer.custom?.inputs`, and `layer.shader?.inputs` so `Document.encoded()` can't fail.
- [x] **Swift 6 data races**:
  - Lock reads of `FontBook.generation` (expose a locked static getter instead of unlocked `nonisolated(unsafe)` read in `Layout.swift:301` and `LayerRenderer.swift:830-832`).
  - Hold `FontBook.lock` (or serialize) around `registerFile` (`Fonts.swift:151-196`), compare content hash instead of `data.count`, and clean up temp font files or deduplicate by hash.
  - Return immutable `.copy()` `CGPath`s in `Icons.swift:205, 245` (`VectorGlyph: @unchecked Sendable`).
  - Replace `NSLock` + `nonisolated(unsafe)` mutable statics in `Icons.swift`, `Fonts.swift`, and `Layout.swift` with `Synchronization.Mutex` where clean.
- [x] **Small model correctness fixes**:
  - Guard `Layer.insert` (`Layer.swift:898-904`) so it doesn't return `true` when insertion was skipped for an already-present ID.
  - Validate `version >= 1` in `Document.init(from:)` (`Document.swift:22-35`).
- [x] **Tests**: Add tests for JS negative/sparse/cyclic arrays, `ColorValue.hex` with `NaN`, `delay`/`Spring`/`easing` with `NaN` settling cleanly, and concurrent `FontBook` registration + `TextMeasurer`.

---

### W1.4 — Render Memory Safety (`SceneModels` UAF), `NaN` & Video Timer Leaks
**Files:** `Sources/PaperRender/SceneModels.swift`, `Sources/PaperRender/LayerRenderer.swift`, `Sources/PaperRender/DrawingRasterizer.swift`, `Sources/PaperRender/VideoRenderer.swift`

- [x] **Fix ModelIO dangling pointer (UAF)** (`SceneModels.swift:82, 101`):
  - Bind `let vertexMap = buffer.map()` and `let indexMap = indices.map()` in local variables (with `withExtendedLifetime` if needed) so the maps stay alive for the full vertex/index loops.
- [x] **Fix `CALayerInvalidGeometry` `NaN`/`Infinity` crashes** (`LayerRenderer.swift:525, 551, 604, 617, 624, 643, 766, 775, 942-954`):
  - Route all `CALayer` numeric writes through `finite(_:or:)` *before* `min`/`max` clamping.
  - In `DrawingRasterizer.swift:115, 166-169`, check all 6 `CGAffineTransform` components (`a, b, c, d, tx, ty`) for finiteness and validate all dash elements are finite and `>= 0` (with at least one `> 0`) and `grown > 0`.
- [x] **Fix implicit Core Animation hide flicker** (`LayerRenderer.swift:237-261`):
  - Wrap `cull` / `isHidden = true` inside `CATransaction.begin(); CATransaction.setDisableActions(true)` before mutating any layer visibility.
- [x] **Fix immortal 60Hz `Timer`, orphaned `AVPlayer`, and `VideoStills` race** (`VideoRenderer.swift:20-246`, `LayerRenderer.swift:20-160, 405-444`):
  - In `VideoPlayer.showSoon()`, capture `timer` in the closure and call `timer.invalidate()` immediately when `self == nil`.
  - Add `isolated deinit` to `VideoPlayer` and `LayerRenderer` to stop all players and invalidate timers.
  - Guard `VideoPlayer.statusChanged()` against post-`stop()` callbacks (`guard !stopped else { return }`).
  - In `LayerRenderer.swift:405-444`, stop & remove `videos[key]` (and `drawings[key]`/`backdrops[key]`) whenever a layer changes kind away from `.video`/custom/backdrop.
  - In `VideoStills`, serialize access to each `AVAssetImageGenerator` (eliminating concurrent access on timeout) and cancel the timed-out task; avoid calling blocking `VideoStills.shared.picture` on `MainActor` when `playsVideo == true`.
  - Cap `iconImage`/`symbolImage` in **pixels** (not points) so zoomed Canvas rendering can't allocate 32k×32k bitmaps (`LayerRenderer.swift:884-900`).
- [x] **Tests**: Add `LayerRenderer` `NaN`/`Infinity` render test (must not trap), kind-change video cleanup test, and `VideoPlayer` deallocation test.

---

### W1.5 — Hardware (`DeviceServices`), `ViewerView`, Keychain & Extension Atomicity
**Files:** `Sources/PaperEditor/DeviceServices.swift`, `Sources/PaperEditor/ViewerWindow.swift`, `Sources/PaperEditor/ViewerView.swift`, `Sources/PaperEditor/KeyVault.swift`, `Sources/PaperEditor/ExtensionStore.swift`, `Sources/PaperEditor/ExtensionManagerView.swift`, `Sources/PaperModel/Extension.swift`, `Sources/PaperModel/DocumentPackage.swift`

- [x] **Fix camera/mic/location/timer leaks when Viewer hides or closes** (`ViewerWindow.swift:37-172`, `ViewerView.swift:192-312`, `DeviceServices.swift`):
  - Add a dedicated `stop()` / `setActive(_:)` teardown path on `ViewerView` that stops `services`, `ai`, `link`, `recorder`, `modifierMonitor`, and `occlusionObserver`.
  - Call it on `ViewerPanelController.hide()` / `close()` (and set `panel.contentView = nil` on close) and in `didChangeOcclusionStateNotification` so hiding the Viewer panel turns off camera/mic/location/clock immediately.
  - Break the `CADisplayLink(target: self, ...)` strong retain cycle using a weak target proxy; complete `ViewerView.isolated deinit` and add `isolated deinit` to `DeviceServices`.
  - Fix `ViewerView.keyUp` (`:1053-1057`) to not emit orphan `.keyUp` when `isEditingText` consumed `keyDown`.
  - Fix `ViewerWindow.swift:84-85` export recording move to use atomic replace / copy-fallback and report errors instead of `try? removeItem` + `try? moveItem`.
- [x] **Fix `DeviceServices` camera queue race & photo cache** (`DeviceServices.swift:219-262`):
  - Replace `SessionBox` + two global concurrent queues with a single dedicated serial `DispatchQueue` for `AVCaptureSession.startRunning()`/`stopRunning()`.
  - Evict oldest photo (FIFO) instead of `photos.removeAll()` at `:250`.
- [x] **Fix Keychain data loss & silent removal errors** (`KeyVault.swift:40-63, 158-227`):
  - Use `SecItemUpdate` first in `KeychainVault.set`, falling back to `SecItemAdd` on `errSecItemNotFound`, and set `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
  - Distinguish `errSecItemNotFound` from auth/locked-keychain errors in `value(for:)`.
  - Propagate errors from `ExtensionKeys.remove` and `ExtensionKeys.save()` instead of silently orphaning Keychain entries.
- [x] **Fix `ExtensionStore` & `PaperExtension` atomicity & TOCTOU** (`ExtensionStore.swift:105-267`, `ExtensionManagerView.swift:258-262, 442-450`, `Extension.swift:437-486`, `DocumentPackage.swift:59-64`):
  - Make `ExtensionStore.save()` throw; in `link(_:)`, only delete an old installed copy *after* state persistence succeeds.
  - Use `FileManager.default.replaceItemAt` in `PaperExtension.write(to:)`.
  - Check root symlink and enforce `PaperExtension.largestSize` against actual read bytes in both `PaperExtension(contentsOf:)` and `DocumentPackage.swift:59-64`.
  - Hold security-scoped access through `ExtensionReviewSheet` approval and verify the linked folder's manifest matches the reviewed package before linking.
  - Clear `stateProblem` on successful `load()` and surface directory read errors instead of silently resetting `installed = []`.
- [x] **Tests**: Add tests for `KeychainVault` update-in-place, `ExtensionStore.link` rollback on save failure, `DocumentPackage` oversized extension rejection, and `ViewerView` teardown.

---

### W1.6 — `PaperLink` Deadlocks, Leaks & Buffer Churn
**Files:** `Sources/PaperLink/LinkTransport.swift`, `Sources/PaperLink/LinkOutbox.swift`, `Sources/PaperLink/LinkMessage.swift`, `Sources/PaperLink/LinkKey.swift`

- [x] **Fix protocol deadlocks** (`LinkOutbox.swift:112, 166`, `LinkTransport.swift:123`):
  - In `LinkInbox.receive(blob:hash:)`, throw a typed mismatch error instead of silently returning (preventing permanent outbox/inbox deadlock).
  - In `LinkConnection.send`, surface encode errors (e.g. `tooLarge`) to the caller/state instead of silently dropping with `try?`.
- [x] **Fix `NWListener` leak, browser stop & Keychain save** (`LinkTransport.swift:74, 174-175, 253-257`, `LinkKey.swift:87-95`):
  - Cancel and nil `listener` when `LinkServer` enters `.failed`; don't kill `LinkConnection` immediately on transient `.waiting` if recoverable, or ensure clean state transitions.
  - Call `onChange?([])` in `LinkBrowser.stop()` and use a unique endpoint identity instead of Bonjour `name`.
  - Update `KeychainLinkKeyStore.save` to use `SecItemUpdate`-then-`SecItemAdd` and check `OSStatus`.
- [x] **Fix `O(F²)` hash-set & `O(n²)` buffer copy churn** (`LinkMessage.swift:107-109`, `LinkOutbox.swift:149, 161`, `LinkTransport.swift:112-113`):
  - Compute `let needed = update.hashes` once outside loops in `LinkInbox`.
  - Track a read cursor offset in `LinkConnection.buffer` and compact only once per read batch instead of `Data(self.buffer)` after every frame.
- [x] **Tests**: Add `PaperLinkTests` for hash mismatch error handling, oversized frame failure reporting, and multi-frame coalesced buffer reads.

---

## Wave 2 — Runtime/Editor Performance, Lifecycle & Correctness

### W2.1 — Assistant Subprocess (`ProcessTransport`/`sidecar.mjs`) & `AppleIntelligence` Lifecycle
**Files:** `Sources/PaperEditor/AssistantTransport.swift`, `Sources/PaperEditor/Assistant/sidecar.mjs`, `Sources/PaperEditor/AssistantSession.swift`, `Sources/PaperEditor/AssistantChats.swift`, `Sources/PaperEditor/ChatTransport.swift`, `Sources/PaperEditor/EditorView.swift`, `Sources/PaperHost/AppleIntelligence.swift`

- [x] **Fix subprocess & task leaks on window close** (`EditorView.swift:61, 261`, `AssistantChats.swift`, `AssistantSession.swift`, `ChatTransport.swift`):
  - Stop active assistant chats in `EditorView.onDisappear` and add `isolated deinit` cleanup to `AssistantChats` / `AssistantSession` / `ProcessTransport` / `ChatTransport` (cancelling tasks, stopping child processes, resuming pending continuations).
- [x] **Fix `ProcessTransport` & `sidecar.mjs` framing/races** (`AssistantTransport.swift:78-266`, `sidecar.mjs:28-52, 269-279`):
  - Clear `readabilityHandler = nil` on EOF (`data.isEmpty`) to eliminate 100% CPU spin.
  - Drain remaining buffered `stdout` bytes before closing in `terminationHandler`; in `sidecar.mjs`, flush `stdout` before `process.exit(1)` and guard against duplicate `start` messages.
  - Move `stdin.write` off `MainActor` onto a dedicated serial writer queue/actor (prevents UI freeze and pipe deadlock on large base64 PNGs).
  - Cap `LineBuffer.pending` size and parse with a cursor index instead of `O(N²)` `removeSubrange` per line.
  - Coalesce/serialize concurrent `npm ci` installs in `Application Support/Tango/Assistant` using a single shared in-flight `Task`.
  - Add a timeout to `findNode()`, escalate `SIGTERM` → `SIGKILL` after grace period in `stop()`, and single-quote `claude.path` in `AssistantSession.signIn()` (`:562-566`).
  - Fix `sidecar.mjs` `claim()` to pair tool calls by tool-call ID (not `JSON.stringify` order-sensitive fallback).
- [x] **Fix `AppleIntelligence` leaks & iOS audio ducking** (`AppleIntelligence.swift:19-65, 125-205, 285-375`):
  - Add `isolated deinit` cancelling all tasks/voices.
  - Implement `speechSynthesizer(_:didCancel:)` on `Voice`; deactivate `AVAudioSession` with `.notifyOthersOnDeactivation` when the last voice finishes/cancels/quiets on iOS.
  - Cancel any existing `tasks[id]`/`voices[id]` before overwriting, and use `defer` so cancellation paths always clear `tasks[id]`.
  - Ensure `words(in:)` cancels `collected` and calls `analyzer.cancelAndFinishNow()` on error/cancellation, and align `makeObject()`'s missing-image guard with `respond()`.
- [x] **Tests** _(no Node test for `sidecar.mjs` `claim()`: no JS test harness; `node --check` only)_: Add unit tests for `LineBuffer`, `ProcessTransport` EOF/drain/install coalescing, and `AppleIntelligence` task replacement/cancellation.

---

### W2.2 — Editor Drag/Inspector/Canvas/PatchEditor Performance & UI Bugs
**Files:** `Sources/PaperEditor/DocumentStore.swift`, `Sources/PaperEditor/CanvasView.swift`, `Sources/PaperEditor/PatchEditorView.swift`, `Sources/PaperEditor/InspectorView.swift`, `Sources/PaperEditor/SceneInspector.swift`, `Sources/PaperEditor/ShaderEditorView.swift`, `Sources/PaperEditor/LayerListView.swift`, `Sources/PaperEditor/EditorView.swift`, `Sources/PaperEditor/ExtensionStore.swift`

- [x] **Decouple `DocumentStore.interactive` from full structural normalization** (`DocumentStore.swift:38-44, 377-392, 479-491`):
  - For lightweight interactive drags (position/size/node coords/literal sliders), skip full `normalize()`, `settlePublished()`, `usedExtensionIDs` package snapshot, and `scheduleWebAssets()`, running them once on `endInteractive` (or only when topology/shader/component inputs changed).
  - Avoid building `baseRegistry.with(components:)` twice inside `changing(_:_:)` + `settlePublished`.
- [x] **Fix `SceneSections.problem` instantiating `LayerRenderer()` inside `View.body`** (`SceneInspector.swift:52, 77-83`):
  - Cache model validation results keyed by `(assetName, contentHash)` outside SwiftUI `body`.
- [x] **Eliminate SwiftUI re-render storms**:
  - Extract a shared leaf `LiveValueText` view for `store.liveTick` and remove direct `store.liveTick` reads from `FrameOutputRow`, `ComponentInputRow`, `CustomInputRow`, `PatchInputRow`, `PatchOutputRow`, `SceneInputRow`, and `ShaderInputRow`.
  - Narrow `EditorView.body` observations by wrapping `CanvasRepresentable`, `PatchEditorRepresentable`, and `ExtensionOfferBar` in subviews so unrelated state changes don't trigger full AppKit redraws.
  - Pre-compute `layersWithInteractions` and component `useCount` per document revision instead of `O(layers × nodes)` scans inside `LayerRow`/`ComponentRow`.
  - Stop `EditorView.onAppear` (`:259`) from overwriting global `UserDefaults` `showsCanvas` when opening a multi-screen document.
- [x] **Fix `CanvasView` perf & state bugs** (`CanvasView.swift:58, 149-166, 311-353, 414, 1246-1280, 1818-1855`):
  - Cache resolved component layouts during drag so `CanvasView.resolve` doesn't instantiate a fresh `Runtime` + 3 ticks on every drag pixel.
  - Cache flow arrow `CGPath`s (and stroked hit paths) when layout/flows change instead of running BFS + `copy(strokingWithWidth:)` on every `mouseMoved`.
  - Diff inputs in `CanvasView.update(...)` so selection/tool/viewerScreen changes only call `drawOverlays()` instead of re-rendering every `LayerRenderer` twice.
  - Reset `spaceDown = false` in `resignFirstResponder()` / window resign, and clean up `store.drawnWebAssets` entries when renderers shrink or `CanvasView` deinits.
- [x] **Fix `PatchEditorView` perf & state bugs** (`PatchEditorView.swift:53-60, 97-109, 411-420, 490-529, 1071-1081, 1455-1472, 1567-1571`):
  - Clear `NSColorPanel.shared` target/action on deselection, window detach, and `deinit`.
  - Tile grid `NSImage` using `pan mod (spacing * 4)` instead of reallocating a full-window bitmap every pan pixel.
  - Make cable reroute onto Inspector rows atomic (1 undo step; restore old cable if `connect` fails), and fix `DropTargetReporter` (`InspectorView.swift:759-798`) to unregister on `window == nil` and clip to `visibleRect`.
  - Diff graph/selection/level before running `rebuildLayouts()`, prune `pulseTimes`/`lastValues`/`changeTimes`, initialize `fitRequest` in `makeCoordinator()`, and move `ExtensionStore`'s 1 Hz linked-folder scan off `@MainActor` (or onto `FSEvents`/`DispatchSource`).

---

### W2.3 — Engine `Layout`, `Graph` & `Runtime` Performance & State Leaks
**Files:** `Sources/PaperModel/Graph.swift`, `Sources/PaperModel/Layer.swift`, `Sources/PaperModel/Document.swift`, `Sources/PaperEngine/Layout.swift`, `Sources/PaperEngine/Runtime.swift`, `Sources/PaperEngine/ComponentExpansion.swift`, `Sources/PaperEngine/Drawing.swift`, `Sources/PaperEngine/AI.swift`, `Sources/PaperEngine/ShaderSource.swift`

- [x] **Eliminate `O(n²)` & `O(3^d)` in `Layout.swift`** (`Layout.swift:59-103, 153-244`):
  - Replace `flow.contains(index)` (`:153, :212`) with `O(1)` `children[index].takesPartInLayout`.
  - Memoize `preferredSize()` per layout pass so nested Auto stacks don't re-traverse subtrees exponentially.
  - [-] *Separately tested, not kept*: changed the `live` example's `contentLength` 103 → 85, so reverted. Evaluate fixing `Layout.swift:190` to pass `width: crossLength` for vertical-stack children with `widthMode == "Grow"`; verify against `MigrationTests` and gallery snapshots before keeping.
- [x] **Eliminate `O(E²)` in `Graph.init` & `Document.normalize`** (`Graph.swift:226-261`, `Layer.swift:865-867`, `Document.swift:254-291, 436-443`):
  - Deduplicate connections by target `PortRef` in `O(E)` using a dictionary instead of calling `removeAll` per connection.
  - Build `Layer.flattened` via an `inout` accumulator instead of `[self] + children.flatMap(\.flattened)`.
  - Share one `Placer` index across newly added layers in `Document.normalize()` instead of rebuilding per layer.
- [x] **Fix `Runtime`, `ComponentExpansion` & `Drawing` leaks/bugs**:
  - Prune `NetworkState.pending`, `videos`, and `fieldText` in `Runtime.compile(keepingState:)` (`Runtime.swift:259, 448, 755-768`).
  - Use lossy `String(decoding: response.body, as: UTF8.self)` at `Runtime.swift:1851` instead of returning `""` on non-UTF-8 bytes.
  - Pass actual AI task (not hardcoded `.text`) when cancelling AI requests (`Runtime.swift:533, 765`).
  - Use already-indexed `layersByID` instead of `O(L)` `screen.find` in touch/key/scroll paths (`Runtime.swift:859, 921, 957, 962, 1157`).
  - Fix nested 2+-level published-port precedence in `ComponentExpansion.swift:85-95` so outer cables always win over inner cables.
  - Fix `Drawing.==` (`Drawing.swift:8-15, 400`) to use a global atomic counter (or painter ID + stamp) so two `ViewPainter`s can't collide on `stamp == 1`.
  - Pre-compile the uniform regex in `ShaderSource.swift:168` once as a `static let` instead of per uniform member.
- [x] **Tests**: Add regression tests for nested 2-level published-port precedence, `Runtime` network response pruning on patch delete, `Drawing` inequality across two `ViewPainter`s, and `EnginePerformanceTests` benchmark comparison.

---

### W2.4 — Host Caches (`VideoFiles`, `WebAssets`, `PictureStore`) & GPU Stalls/Thrashing
**Files:** `Sources/PaperHost/VideoFiles.swift`, `Sources/PaperHost/WebAssets.swift`, `Sources/PaperHost/PictureStore.swift`, `Sources/PaperRender/SceneRenderer.swift`, `Sources/PaperRender/ShaderRenderer.swift`, `Sources/PaperRender/LayerRenderer.swift`

- [x] **Bound & fix `VideoFiles`, `WebAssets`, `PictureStore`**:
  - `VideoFiles.swift:12, 35-56`: Key cache by content hash (not asset name), stop retaining raw multi-MB `Data` in process-global RAM after writing to disk, and add eviction/cleanup of old temp files.
  - `WebAssets.swift:37-89`: Add a byte-based cap on `memory` and disk cache, and move `Data(contentsOf:)` / `data.write` off `MainActor`.
  - `PictureStore.swift:22-70, 122-135`: Add a pixel/byte budget with LRU eviction instead of 256-entry clear-all; preserve EXIF orientation on iOS `PictureStore.decode`; key `ExtensionImages` by content hash instead of `data.count` and set `NSCache.totalCostLimit`.
  - `LayerRenderer.swift:864, 890`: Cap `reportedFonts` and replace `symbolCache` clear-all with bounded LRU/cost eviction.
- [x] **Eliminate live-frame GPU stalls & Metal allocation thrashing** _(TLAS now built in the frame's own command buffer with a kept scratch buffer; refit and persistent materials/instance buffers deferred — refit risks near-tie pixel changes, shared buffers need a frames-in-flight semaphore now that live frames don't wait)_ (`SceneRenderer.swift:1143-1621`, `ShaderRenderer.swift:77-83, 264-346`):
  - Make `waitUntilCompleted()` opt-in (`synchronous: Bool`, `true` for snapshots/recordings/backdrops, `false` for live display-link ticks).
  - Reuse persistent `materials` buffer, `instanceDescriptorBuffer`, scratch buffer, and refit/reuse TLAS encoded into the main render command buffer instead of allocating & submitting a second command buffer every moving frame.
  - Lazily allocate `solidDepth` and the 4 bloom mip textures only when clouds/bloom are active; move 1×1 `dark` texture to shared `SceneRendering`; cap iOS render target scale sensibly to avoid jetsam OOM.
  - Fix `Standing` (`SceneRenderer.swift:1516, 1535`) to key geometry by a monotonic ID rather than reusable `ObjectIdentifier`.
  - Fix `cloud_fragment` (`:693`) division-by-zero `NaN` when `way` has a zero component.
  - Deduplicate `makeTexture`/`makeOutput` between `ShaderRenderer` and `SceneRenderer`; stop caching transient compile errors into `ShaderCompiler.compiled` (`ShaderRenderer.swift:77-83`) so typing errors don't evict valid pipelines; fix `behind == nil` self-refraction fallback (`:292`).
  - In `LayerRenderer.swift:606-608`, only build `CGPath(roundedRect:)` when `shadowRadius > 0`.

---

### W2.5 — `AssistantToolbox` Bugfixes & `DocumentStore` Transaction/Leak Fixes
**Files:** `Sources/PaperEditor/AssistantToolbox.swift`, `Sources/PaperEditor/DocumentStore.swift`, `Sources/PaperEditor/DocumentWebAssets.swift`, `Sources/PaperEditor/SketchChanges.swift`, `Sources/PaperEditor/AssistantProgress.swift`, `Sources/PaperEditor/AssistantPrompt.swift`, `Sources/PaperEditor/InspectorView.swift`

- [x] **Fix `DocumentStore` leaks & undo corruption**:
  - Guard `endInteractive(_:)` (`DocumentStore.swift:485-491`) with `if transactionBase == nil` so delayed 450ms timers cannot corrupt active assistant transactions.
  - Add `isolated deinit` to `DocumentStore` removing `webAssetObserver` (`DocumentWebAssets.swift:15-19`).
  - Replace `nonisolated(unsafe) static weak var current` (`DocumentStore.swift:35`) with `OpenDocuments.shared.front`.
  - Fix `changing(_:_:)` (`DocumentStore.swift:379-385`) to early-return instead of silently mutating root when `scope` is missing.
  - Wrap `InputGroupRow` multi-port toggle (`InspectorView.swift:502`) in `store.transaction(...)` (1 undo step instead of 2–4).
- [x] **Fix concrete `AssistantToolbox` & prompt/progress bugs**:
  - Wrap `x`/`y`/`width`/`height` in `Self.plain(...)` in `AssistantToolbox.swift:175-180` and `SketchChanges.swift:227-231` so `NaN` can't silently empty `get_document` to `"{}"`.
  - Fix `add_patch` `"inside": "screen"` typo (`AssistantToolbox.swift:1066`: `home == document.screen.id ? nil : home`).
  - Check node existence in `nodeID(_:)` (`AssistantToolbox.swift:626`) matching `layerID(_:)`.
  - Reject whitespace-only names in `rename_view`/`rename_patch`, reject malformed non-numeric `index`/`input_count`/`position`, fix `setScene` 200-object limit check to count only *new* objects, and distinguish cycle/invalid-target errors from type-mismatch errors in `connect`.
  - Fix `AssistantPrompt.swift:229` (`add_flow` style list: `Instant`, `Morph` instead of legacy `Switch`) and `AssistantProgress.swift:55` (`set_component_inputs` reading `"view"` instead of `"patch"`).
  - Remove dead `AssistantToolbox.toolNames` (`:38-41`).
- [x] **Tests**: Add tests for `endInteractive` during active transaction, `get_document` with non-finite coordinates, `add_patch` with `inside: "screen"`, deleted-patch ref rejection, and `setScene` updating existing objects at count 200.

---

## Wave 3 — Structural Cleanup, Build Speed & Deduplication

### W3.1 — Slim `AGENTS.md` (176 KB → <15 KB + `docs/*.md`)
**Files:** `AGENTS.md`, `docs/*.md`

- [x] Keep `AGENTS.md` under ~15 KB containing _(17.0 KB: Build/test/run + Layout alone are ~9.5 KB and both are on the keep-list)_:
  - Build/test/run commands (`swift test`, `xcodegen`, `TangoPlayer`, `papertool`, release notes)
  - Module layout & one-way dependency diagram
  - Core invariants ("Views are patches", deterministic runtime, conventions, gotchas)
  - An index table pointing to `docs/<topic>.md` with clear triggers for when to read each file
- [x] Move deep subsystem narratives into `docs/`:
  - `docs/engine-and-patches.md` (Engine, Network, AI patches, Screens & flows)
  - `docs/rendering.md` (Shader views, Scene views, Icons/fonts/photos, Video views, Background blur)
  - `docs/ios-shelf-and-player.md` (iOS shelf, SwiftUI reference comparisons, Device player & live link)
  - `docs/editor-and-assistant.md` (Editor architecture, Assistant, MCP outside agents, Code scratch pad)
  - `docs/extensions.md` (Extensions architecture & security)
  - `docs/spec-status.md` (Status against `tango-product-spec.md`)
- [x] Verify no links or agent rules are lost, and `CLAUDE.md` (`@AGENTS.md`) remains unchanged.

---

### W3.2 — Extract `PaperGallery` out of `PaperEngine` + Move `PatchGuide` & `Reference*`
**Files:** `Package.swift`, `project.yml`, `Sources/PaperEngine/*`, `Sources/PaperGallery/*` (new), `Sources/PaperEditor/PatchGuide.swift` (moved), `Sources/papertool/*`, affected imports in `PaperEditor`, `PaperPlayer`, `papertool`, `Tests/`

- [x] Move `PatchGuide.swift` (1,142 lines) from `PaperEngine` → `PaperEditor` (only used by `PatchLibraryView` and `PatchLibraryTests`; removes dead code from iOS `TangoPlayer`).
- [x] Move `ReferenceCases.swift` & `ReferenceMotions.swift` (333 lines) out of `PaperEngine` (or into `PaperGallery`/`papertool`).
- [x] Create a new `PaperGallery` target in `Package.swift` depending on `PaperModel` and `PaperEngine`, moving:
  - All 26 sample/pattern files (`*Sample*.swift`, `Samples.swift`, `Patterns.swift`, `CollectionPatterns.swift`, `SkiModels.swift`, `WeatherModels.swift`, `OnDeviceChat.swift`, `ExampleStyle.swift`) + `Media/Sunset.mov`
  - `Library/` iOS shelf component templates (`ComponentLibrary` + `SystemStyle`, etc.)
- [x] Add `PaperGallery` dependency only to `PaperEditor`, `PaperPlayer`, `papertool`, and the test targets that reference `Gallery`/`ComponentLibrary` — keeping `PaperRender` and `PaperHost` completely decoupled from gallery samples!
- [x] Run `xcodegen generate`, `swift test`, and verify both `Tango` (macOS) and `TangoPlayer` (iOS Simulator) build cleanly.

---

### W3.3 — Parameterize `DocumentCommands` & Eliminate Selection-Hijacking
**Files:** `Sources/PaperEditor/DocumentCommands.swift`, `Sources/PaperEditor/AssistantToolbox.swift`, `Sources/PaperEditor/CanvasView.swift`, `Sources/PaperEditor/LayerListView.swift`, `Sources/PaperEditor/Screens.swift`

- [x] Add explicit-ID overloads on `DocumentStore` (`groupViews(_ ids:)`, `deleteViews(_ ids:)`, `deletePatches(_ ids:)`, `addView(_:into:at:...)`, `moveView(_:toParent:at:)`, `insertComponent(_:into:at:...)`) and have the selection-based UI commands delegate to them.
- [x] Update `AssistantToolbox` (`group_views`, `delete_patch`, `add_view`, `move_view`, `insert_component`, `insert_template`), `CanvasView`, and `LayerListView` to call the explicit-ID commands directly — never mutating `store.selectedLayers`/`selectedNodes`/`openView` as an implicit parameter, and collapsing multi-pass insert-remove-reinsert sequences into a single `apply`/`normalize` pass.
- [x] Deduplicate `freePatchPosition()` / `freeSpot(inLevel:)` and ensure rollback in `AssistantToolbox.apply` restores `fullDocument` cleanly (including any adopted library components/assets).

---

### W3.4 — Consolidate AI HTTP/SSE Stacks & Canonicalize `sidecar.mjs` Tool Schemas
**Files:** `Sources/PaperEditor/AIService.swift`, `Sources/PaperEditor/ChatTransport.swift`, `Sources/PaperEditor/AssistantTransport.swift`, `Sources/PaperEditor/AgentServer.swift`, `Sources/PaperEditor/Assistant/sidecar.mjs`, `Sources/PaperEngine/AI.swift`, `Sources/PaperEditor/AssistantProvider.swift`

- [x] Extract a shared SSE streaming helper (used by both `AIService` and `ChatTransport`) and shared OpenAI Responses request/stream parser — fixing `AIService` silently dropping `request.effort` for OpenAI models.
- [x] Pass canonical tool schemas derived from `AgentServer.tools` in the `start` payload from Swift to `sidecar.mjs` (or validate schema parity in a test), removing the manually duplicated & drifted Zod tool definitions in `sidecar.mjs:76-110` and dead `claudePath`/`{type:"ready"}`/`costUSD` code.
- [x] Reconcile `AIKeys` Keychain lookup (`AIService.swift:48-55`) so `UserDefaults` hints can't permanently desync from Keychain state.
- [x] Consolidate hardcoded Claude/OpenAI model ID lists into one source of truth.

---

### W3.5 — Build, Test Isolation, Performance Test Hygiene & GitHub CI
**Files:** `Package.swift`, `project.yml`, `Tests/PaperRenderTests/*`, `Tests/PaperEditorTests/*`, `.github/workflows/ci.yml` (new)

- [x] Add `swiftSettings: [.defaultIsolation(MainActor.self)]` to `PaperRenderTests` and `PaperEditorTests` in `Package.swift` (matching `PaperPlayerTests` and `PaperHostTests`) and remove redundant per-suite `@MainActor` boilerplate.
- [x] Align `SWIFT_VERSION` in `project.yml` with `Package.swift` (`6.4` / Swift 6).
- [x] Fix `ScenePerformanceTests.swift:56-119`:
  - Add `defer` cleanup for `weather-perf-<UUID>` temp directories.
  - Gate the 555-frame heavy ray-traced benchmark behind an env var (e.g. `SCENE_PERF=1`, matching `ENGINE_PERF=1`) while keeping a fast smoke test in default `swift test`.
- [x] _(count-based polls replaced by `Eventually`; sleeps that assert something does not happen, or that pace the code under test, kept)_ Replace `Task.sleep` polling loops in tests with deterministic expectations/continuations where practical.
- [x] Add `.github/workflows/ci.yml` running `swift test` and iOS Simulator `TangoPlayer` build on PRs and pushes to `main`.

---

## Wave 4 — Deeper Architectural Unification & iOS Player Polish

### W4.1 — Unify `ViewerSnapshot` & `ViewerView` onto `PrototypeHost`
**Files:** `Sources/PaperHost/PrototypeHost.swift`, `Sources/PaperEditor/ViewerSnapshot.swift`, `Sources/PaperEditor/ViewerView.swift`

- [x] Move `ViewerSnapshot` off AppKit `ViewerView` onto `PrototypeHost` directly (eliminates unused `DeviceServices`/`AIService`/finger layers, fixes `.deviceRGB` vs `sRGB` color mismatch, and unifies `startScreen` initial `dt: 0` tick behavior).
- [x] Move `ViewerView` onto `PrototypeHost` for runtime, renderer, picture/video/web-asset/network/AppleIntelligence wiring — leaving `ViewerView` strictly as the AppKit input, recording, display-link, and Mac `DeviceServices`/`AIService` host (~400 lines deleted).
- [x] Fix `ViewerView.tap(at:)` to tick 1 frame between down and up (matching `ViewerSnapshot`), refit dynamic screen size changes in `step(dt:)`, clear `ai.stopAll()` on `restartToken`, and prevent multiple `ViewerView`s from clobbering `store` hooks.

---

### W4.2 — Extract `.metal` Shaders out of `SceneRenderer.swift`
**Files:** `Sources/PaperRender/SceneRenderer.swift`, `Sources/PaperRender/Shaders/*.metal` (new), `Package.swift`

- [x] Move the 727 lines of embedded MSL strings (`SceneRenderer.swift:381-1107`) into `.metal` source files compiled by SwiftPM/Xcode so syntax/type errors are caught at build time instead of runtime `assertionFailure`s.
- [x] Keep `SceneSurface` / `SceneRendering` clean and eliminate the synchronous MainActor `cloud_noise` `waitUntilCompleted()` stall on first scene render.

---

### W4.3 — iOS `PaperPlayer` Lifecycle, Backgrounding & Missing Runtime Capabilities
**Files:** `Sources/PaperPlayer/PlayerScene.swift`, `Sources/PaperPlayer/PlayerView.swift`, `Sources/PaperPlayer/PlayerStore.swift`, `Sources/PaperPlayer/PlayerLibrary.swift`

- [x] **Pause on backgrounding & fix lifecycle leaks**:
  - On `scenePhase != .active`, set `host.isOnScreen = false` and pause `PlayerView`'s `CADisplayLink`; avoid tearing down/restarting `LinkBrowser` while already connected on every `.active` transition.
  - Break `PlayerView`'s `CADisplayLink(target: self, ...)` strong retain cycle.
  - Stop/clean up the previous `PrototypeHost` (`isOnScreen = false`, `apple.stopAll()`) when replacing `store.live`, fix infinite reconnect loop on protocol version mismatch, fix hardcoded `"too large"` error message on hash errors, and update `PlayingScreen` title on rename.
- [x] **Remove main-thread freezes**:
  - Move `PlayerLibrary.save()` package writes and thumbnail generation off `MainActor` (or render thumbnails lazily/asynchronously), and cache decoded `LibraryRow` thumbnails instead of reading from disk inside `View.body`.
  - Fix `PlayerLibrary.safe(_:)` filename collisions (append short hash) and delete stale `.png` when thumbnail rendering returns `nil`.
  - Fix `CodeScanner` to implement `dismantleUIViewController` (`stopScanning()`), debounce duplicate QR callbacks, and surface scanner errors.
- [x] **Close iOS prototype capability gaps**:
  - Implement `UIKeyInput` / first-responder keyboard support on `PlayerView` so TextField prototypes actually bring up the iOS keyboard.
  - Wire `PrototypeHost.onEffect` on iOS (haptics via `UIImpactFeedbackGenerator`/`UINotificationFeedbackGenerator`, sound, appearance, clock, and sensors where appropriate).
  - Replace one-shot `UIScreen.main.bounds.size` capture with reactive geometry sizing.

---

## Execution Log

_Subagents: append a one-line entry here whenever a Work Package completes._

| Date | Package | Summary & Verification |
|---|---|---|
| 2026-11-29 | W1.2 | Hardened `AgentListener` HTTP parser, loopback checks, half-close flushing, connection cap & timeouts (`6919960`); 57 Agent tests passed. |
| 2026-11-29 | W1.6 | Fixed `PaperLink` hash-mismatch/encode deadlocks, `NWListener` leak, `LinkBrowser.stop`, `KeychainLinkKeyStore`, and buffer/hash-set churn (`9713833`); 47 tests + iOS `TangoPlayer` build passed. |
| 2026-11-29 | W1.4 | Gemini merged `62910e7` (SceneModels UAF, LayerRenderer NaN guards, VideoPlayer timer leaks) without updating this file; recorded here by Claude. |
| 2026-11-29 | W1.1 | Gemini's uncommitted patch finished by a Claude subagent (`35618aa`): kept LAN IPv4 hosts valid in manifests, wired request cancellation into `PrototypeHost`; Mac `ViewerView` cancellation deferred to W4.1. Full `swift test` (995) + iOS build pass. |
| 2026-11-29 | W1.5 | Gemini's patch finished by Claude (`42f4504`): Viewer devices/display link stop when hidden or covered, keychain update-in-place, extension store rollback; full suite + iOS build pass. |
| 2026-11-29 | W1.3 | Gemini's patch finished by Claude (`beb9e61`): restored original Spring/Easing maths so playbacks don't shift, FontBook.generation is an `Atomic`, 16 new BridgeHardening tests; full suite + iOS build pass, EnginePerf 3789→3737 µs. |
| 2026-11-29 | Wave 1 | Combined branch at `beb9e61`: `swift test` 1,045 tests passed, TangoPlayer iOS Simulator build succeeded. |
| 2026-11-29 | W2.5 | `1b63076`: endInteractive folds into open transactions, `DocumentStore.current` → `OpenDocuments.front`, toolbox rejects blank names/malformed numbers, NaN frames → null, 200-object scene limit counts only new objects; 10 new ToolboxHardening tests, full suite pass. |
| 2026-11-29 | W2.1 | `cdc4cc6`: chats closed on window close, EOF/drain/serial stdin writer, coalesced `npm ci`, SIGTERM→SIGKILL, `claim()` pairs by tool-use id, AppleIntelligence runs replaced/cancelled cleanly; 18 new tests, full suite + iOS build pass. Unchecked: whether `onDisappear` can fire without the window closing (would drop the model's context). |
| 2026-11-29 | W2.4 | `5cf8cac`: content-hashed VideoFiles with 7-day cleanup, byte-budget LRU for WebAssets/PictureStore/symbols, EXIF orientation, `LayerRenderer.waitsForGPU` (off only for live Viewer/player frames), Standing IDs, cloud zero-division, compile errors cached apart; 21 new tests, full suite + iOS build pass. Storm scene 8.0 → ~4.9 ms/frame. |
| 2026-11-29 | W2.3 | `fb9453d`: preferred size cached per layout pass, O(E) cable dedupe, shared `Placer`, network/video/field state pruned on recompile, real AI task cancelled, outermost published cable wins at any depth, global Drawing stamps; frames and outputs of all 41 gallery examples identical before/after; EnginePerf ~4.03 → ~3.80 ms; 7 new tests, full suite + iOS build pass. |
| 2026-11-29 | W2.2 | `3d94632`: value-only drag steps skip normalize/settle (proven identical against settle-every-step over every gallery document), `LiveValueText` leaf, EditorView subviews, cached outline scans, canvas overlay-only redraws + cached arrows, patch-editor layout diffing, one-step cable reroute, linked-folder scan off main; new EditorDragTests. Note: a save mid-drag writes the pre-drag document. |
| 2026-11-29 | Wave 2 | Combined at `3d94632` + merge fix (W2.5's missing-scope early return vs W2.2's new `edited` return type): `swift test` 1,116 tests, `TANGO_RANDOM_SEEDS=300` RandomizedTests, TangoPlayer iOS build all pass. |
| 2026-11-29 | W3.4 | `d82a82a`: shared `EventStream` for AIService + ChatTransport (Generate Text now sends OpenAI effort), sidecar tools built from `AgentServer.tools` sent in `start` (checked against installed zod/SDK without calling Claude), AIKeys drops hints only when the keychain says the key is gone, text model ids live only in `AIRequest`; 5 new tests, full suite pass. |
| 2026-11-29 | W3.2 | `ea7072b`: new `PaperGallery` target (examples, iOS shelf `Library/`, Reference cases, `Media/Sunset.mov`); `PatchGuide` → PaperEditor; PaperRender/PaperHost don't depend on it; `Catalogs/` and `ComponentShelf` stay in PaperEngine; LibraryIDTests unchanged, full suite + both Xcode builds pass. |
| 2026-11-29 | W3.3 | `655f763`: explicit-id store commands (UI commands delegate, same selection), toolbox never moves selection/open view except `open_view`, `insert_component` is one change, `DocumentStore.Snapshot` rollback restores components + assets. Behaviour: parentless views in a batch go to the batch's last-used screen. `insertTemplate`'s second apply kept (layout positions). 5 new tests. |
| 2026-11-29 | W3.5 | `7cd8c72`: MainActor default isolation for PaperRenderTests/PaperEditorTests, SWIFT_VERSION 6.4 in project.yml, scene benchmarks behind `SCENE_PERF=1` with a smoke test, `Eventually` helper, new `.github/workflows/ci.yml` (swift test + TangoPlayer build; not yet run on GitHub). Default `swift test` 64.8 → 62.0 s. |
| 2026-11-29 | W3.1 | `5acc043`: AGENTS.md 176 KB → 17 KB index; moved verbatim into `docs/` (engine-and-patches, screens-and-flows, rendering, ios-shelf-and-player, editor-and-assistant, extensions, spec-status); a coverage script found every old line in exactly one file except 5 deliberate corrections. The "Cables go around patches" section was false: no branch has ever had `CableRoutingTests` or the routing it described, so it now describes the plain curve. |
| 2026-11-29 | Wave 3 | Combined at `3b2c984` (code) + `5acc043` (docs): `swift test` 1,127 tests, `TANGO_RANDOM_SEEDS=300`, Tango and TangoPlayer Xcode builds all pass. `.github/workflows/ci.yml` not yet run on GitHub. |
| 2026-11-29 | PR #18 | First CI run: GitHub's VM GPU traces no rays, so the 5 ray-traced scene tests now skip there (`.enabled` on `LayerRenderer.tracesRays`) instead of failing, and the emitter repeat-draw tolerance allows a VM GPU's tie-breaking. Codex P2: `VideoFiles` held no reference to the bytes it recognised, so an asset changed in place in its middle kept its address and fingerprint and got the old file; it now holds the `Data` (shared storage, so copy-on-write protects it) and lets go of names the assets no longer have. |
| 2026-11-29 | PR #18 | Second CI run: timing tests failed intermittently (assistant pipes, web assets, device link, chat transport, a script tripping the 0.25 s limit) — the VM runner's slow GPU tests hold the main actor while parallel tests wait, and its few cores are contended. CI now runs `swift test --no-parallel` (locally 89 s vs 62 s). |
| 2026-11-29 | PR #18 | Review fixes. (1) W2.4's non-waiting frames could show a shader/scene surface before the GPU finished it and draw into one still on screen (two surfaces, contents set at submit): new `SurfaceRing` — three surfaces, shown only when finished, the next frame first settles the one in flight; `finishGPUWork` settles before pictures. (2) `AssistantChats`' deinit closed chats mid-batch, registering undo outside any group (reproduced: NSInternalInconsistencyException); now chats building a batch are closed on the next run-loop turn, the rest only stop their line. (3) W1.5 stopped the Viewer's display link whenever out of sight, and the panel `hidesOnDeactivate`, so the prototype and the patch graph's live values froze whenever another app was in front; occlusion now gates only hardware, AI audio, video and keys, and an explicit hide still stops it. 3 new tests; full suite (1,131) + iOS build pass. |
| 2026-11-29 | PR #18 | Fourth CI run (serial): everything passed but `aGoogleFamilyIsSetInTheSystemFontUntilItsFileIsRegistered` — ABeeZee at weight 800 came back as the system font. Likely a 'no such face' answer cached while Core Text had not yet matched a font being registered; that cache is cleared only when a new font registers. `FontBook.face` no longer keeps a nil answer for a family registered here (unregistered families still cache it). Not reproduced locally. |
| 2026-11-29 | W4.2 | `6d987d2`: scene MSL moved to `Sources/PaperRender/Shaders/{Scene,SceneTraced,ScenePost}.metal`, compiled into `default.metallib` by SwiftPM and Xcode (checked: a typo fails `swift build`; Tango and TangoPlayer apps carry the library); `SceneTraced.metal` includes `Scene.metal` with `TANGO_TRACED`. `cloud_noise` no longer waits on the main actor (same queue, tracked hazards). Pipeline setup 440–520 ms cold → 2.2 ms. CI/release install the Metal Toolchain when missing. `ShaderRenderer`'s prelude/wrapper stay in Swift (only compiled around user code). Pixels identical for product/forecast/ski; new SceneShaderTests. |
| 2026-11-29 | W4.1 | `45ed38b`: ViewerSnapshot runs its own `PrototypeHost` (no DocumentStore/ViewerView/devices/AI/fingers), pictures tagged sRGB (no pixel moved; tests read pixels in the image's own space via `sRGBColorAt`); start-screen runs get the same 0 s + 1/60 s first frames. ViewerView keeps input, display link, recording, replays, DeviceServices/AIService (AI uses the host's AppleIntelligence; restart cancels requests); 1202 → 1163 lines (most is input/replay code that stays). `tap` spans two frames, size changes refit, restart stops AI, `DocumentStore.attach/detach` so several Viewers don't clobber hooks. 22 gallery docs pixel-identical vs before; 6 new ViewerHostTests; 500 random seeds. Deferred: assistant replay restart doesn't cancel in-flight requests; no cancellation test (static session). |
| 2026-11-29 | W4.3 | `d1155ce`: player stops the prototype when not active (frames, video, speech, fingers, keyboard, device services), no Mac-search restart while connected, weak display-link target, replaced/closed prototypes `stop()` (new `PrototypeHost.isStopped`), a Mac on another link version isn't retried until it reappears, bar follows renames; library writes off main in order (`save()` returns at once; a failed write removes the entry), thumbnails decoded once, `safe()` adds a short hash, stale PNG removed, scanner stops/dedupes/shows errors; `UIKeyInput` keyboard follows text-field focus; haptics, system sounds, clock, appearance wired (`PlayerDevice.swift`). Already fixed: damaged-file message (W1.6). Skipped: camera/mic/location/Take Photo (needs `DeviceServices` moved to PaperHost). Launch crash on the iOS 27.0 simulator is the runtime missing a FoundationModels symbol; 27.2 runs (card, signin, keyboard checked). 13 new PaperPlayer tests incl. loopback-TLS `PlayerLinkTests`. |
| 2026-11-29 | Wave 4 | Combined at `d1155ce`: `swift test` 1,153 tests, TangoPlayer iOS build pass. |
| 2026-11-29 | PR #19 | Codex: a `.tango` opened from Files read before its write landed (library now serves `unwritten` packages from memory); hardware keys never reached Keyboard patches with no field focused (player stays first responder, empty `inputView` unless editing); display link paused on the step's answer from before device sync (now reads the runtime after). CI: the ABeeZee weight-800 test failed again, so PR #18's cache fix was not the cause — Core Text's match by family name can miss a font registered just before; `FontBook` now also picks from the faces of each file it registered (`ownFaces`), and the test checks every weight. Full suite (serial) passes. |
