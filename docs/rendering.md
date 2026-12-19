# Rendering: shaders, scenes, media and blur

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

## Contents

- [Shader views](#shader-views)
- [Scene views](#scene-views)
- [Icons, fonts and photos](#icons-fonts-and-photos)
- [Video views](#video-views)
- [Background blur](#background-blur)
- [3D iPhone 18 Pro frame](#3d-iphone-18-pro-frame)
- [Gotchas](#gotchas)

## Shader views

Spec 7.8. A view drawn through Metal code the person (usually an agent) writes.

### The model

- **A shader view is a View with a setting**, like a stack: `Layer.shader` (`ShaderUse`: the source and the stored values of its inputs) makes `Layer.type` `.shader`. So it holds views, can also be a stack or grid, is stepped into, and Change To keeps its children and cables.
- **The source** is Metal Shading Language: `float4 shader(Frame frame, Inputs in)` and an optional `struct Inputs`.
  - `ShaderSource.interface(of:)` (PaperEngine, text only) reads the members of `Inputs` as inputs (`float`/`int` number, `float2` point, `float3`/`float4` color, `bool`) and takes the value after `=` as each one's default. It blanks comments and those defaults in place, so the compiler's line numbers are the person's.
  - `ShaderCompiler` (PaperRender) wraps it in a prelude (`Frame`, `content`) and an entry point, and reports the first error as "Line N: …".
  - `ShaderUse.template` is what a new one starts with and what the agent reference shows.
- **Inputs are ports on the view's patch**, with ids prefixed `shader.` (`ShaderUse.portID`), so an input called `opacity` is not the view's own.
  - `normalize` mirrors the source onto the view patch's `script`, which is how `PatchRegistry.ports(for:)` knows the ports without the layer.
  - Values live on the layer (`ShaderUse.inputs`); `store.setLiteral`/`literal` route there, and `store.setShader` drops values and cables that no longer fit. `settlePublished` removes a cable left on an input that is gone.
- **The code is an input too**: `ShaderUse.codePort` ("Code", text) comes first among the shader's ports. Its row says "Edit…" and a click opens the code pane; `literal`/`setLiteral` read and write the source. A text cable into it replaces the source in `ResolvedShader` for that frame (empty text leaves the view's own).
- **Code that arrives by cable adds its inputs to the patch.** It is only known while the prototype runs:
  - `store.noteArrivingShaderCode` (called from `frameDidTick`) writes it to `ShaderUse.arriving` when it is not the view's own. This is not an undo step.
  - The patch's inputs are `ShaderSource.uniforms(of:)`: the own code's, then those only the arriving code declares, so switching between looks loses no cable.
  - `normalize` mirrors it to `PatchNode.arrivingScript`; `Document.forgetUncabledShaderCode` drops it once nothing is cabled into Code. Only the last arriving code is remembered.
- **At run time** the cabled inputs of a view patch that start with `shader.` go to `ResolvedLayer.shader` (`ResolvedShader`: source, values, time) through `setShaderInputs`. A shader whose source mentions `time` keeps `needsAnotherFrame` true; any other costs nothing while idle.

### Local texture inputs

A shader can use up to eight named, mipmapped 2D textures. Declare each as a `texture` in `Inputs` without a default. Choose the image file in the Inspector, set the input to the name of an existing document asset in `set_shader`, or cable in that name as text.

```metal
struct Inputs { texture atlas; };
float4 shader(Frame frame, Inputs in) {
    return sampleTexture(frame, in.atlas, frame.uv);
}
```

- UV runs from (0, 0) at the top left to (1, 1) at the bottom right. Edges clamp. Filtering is linear within and between mip levels. An optional fourth argument sets a specific level (0 for full resolution).
- The shader reads the stored channels without sRGB decoding, useful for data maps. `SceneAssetClient` looks up document assets only. A missing or unreadable texture samples transparent black.
- `ShaderSource` substitutes an integer slot for each texture declaration. The Metal wrapper binds the maps after content and behind. Shaders and scenes share the device's `SceneTextures` cache. Flight Tracker uses one texture for land, population and coastal water.

### Drawing

- **How a frame is drawn** (`LayerRenderer.sync`, `ShaderSurface.draw`): the view's fill and children go into a layer that is not on screen, which `CARenderer` draws into a Metal texture. The shader reads that as `content` and writes an IOSurface, which is the `contents` of a layer inside the view's own.
  - Corner radius, border, shadow, opacity and transforms stay Core Animation's.
  - The renderer skips drawing content when the shader does not sample it or the content is empty and clear.
  - Shader views are drawn after the frame's transaction is committed, innermost first.
  - An IOSurface shows up in `CALayer.render(in:)`, so snapshots, recordings and thumbnails need nothing special.
- **Waiting for the GPU is opt-out, for frames that are only shown** (`LayerRenderer.waitsForGPU`, on by default).
  - Snapshots, papertool, recordings, thumbnails and tests wait until each scene and shader view is drawn (`ShaderCompiler.submit`).
  - Moving scene previews in the Viewer, player and 3D editor can submit work without waiting for Metal to schedule it. When both pending slots are occupied, the next motion update skips drawing. If the last completed GPU draw took more than two 60 Hz refresh intervals, the limit drops to one pending frame to reduce latency after release. A stopped camera, still refinement, recording or readback drains pending work. Shader views and scenes needed by glass keep ordered submission so the backdrop comes from the current frame.
  - Background Blur still reads back on the CPU and makes earlier passes wait. Glass uses the same Metal queue and can read a submitted surface before it is displayed. After a frame that did not wait, call `finishGPUWork()` before `render(in:)` (`PrototypeHost.picture` does).
- **Compiled shaders and failures are cached apart** (`ShaderCompiler.programs`, `failures`), so a person typing never pushes out a pipeline that draws. A shader reading `behind` with no picture of it reads a clear pixel, not its own content.
- While the source does not compile, the view keeps drawing with the last source that did (or shows what is in it, unchanged). With no Metal device it is an ordinary view.

### Reading what is behind

- **A shader can read what is behind its view**: `behind(frame, point)`, in the view's own coordinates and up to `LayerRenderer.behindMargin` (32) points outside it. `ShaderSource.Interface.readsBehind` says whether the source calls it.
- Such a view is drawn after the others, back to front in one pass with the blurring views (`LayerRenderer.backToFront`, by the order `sync` visits the tree), so a blur or a pane of glass in front of another sees this frame's picture of it.
  - `GlassBackdrop` mirrors the visible layers up to the pane, crops to the sample region and composites them into a private Metal texture with `CARenderer`. It keeps the layer copies and target across frames. The visible tree stays attached to its window. `SurfaceRing.latest` gives the mirror this frame's IOSurface for earlier scenes and shaders. The bitmap path remains a fallback if the Metal target cannot be made. Compare the two with `SCENE_PERF=1 swift test --filter flightTrackerGlass`.
  - `BackgroundBlurTests` checks it pixel for pixel with a shader that only returns `behind`.

### GPU timing

The [3D Renderer Debugger](renderer-debugger.md) and [papertool profile](scene-profile.md) share the Metal timing path. Bare `LayerRenderer.onGPUTiming` samples at most four frames a second by default. While attached, `PrototypeHost.showSceneDiagnostics` observes every render and samples stage counters and publishes reports at most four times per second. Attaching requests one refresh. There is no idle render timer. Frame IDs match submission metrics and debug state with asynchronous completions. Detaching invalidates outstanding callbacks.

`GPUTimingSample` measures the union of submitted scene and shader command-buffer intervals. Missing timestamps, failed passes and skipped scenes invalidate the total even when other passes completed. Cached scenes can retain their last measurements. Removing the scene clears the previous scene details and stage timings. This excludes CPU work, Core Animation's own buffers (including backdrop composition), the phone frame and display latency. The compact overlay shows the first scene's draw calls, triangles, internal dimensions, effective ray quality and tracked target size. These counts exclude extra passes, spray triangles, the output ring, geometry buffers, acceleration structures and asset memory. For the directional depth pass, `GPUTiming.Scene` separately reports `shadowCasters` (submitted mesh parts, counting a particle emitter once per part) and `shadowDraws` (indexed draw calls). Both are zero when that pass was skipped or reused.

The [frame inspector](frame-inspector.md) copies available normal-frame intermediates into bounded CPU thumbnails at freeze time. [Mesh overdraw and ray query views](scene-density.md) use diagnostic shaders. The [regression suite](scene-regression.md) compares revisions locally.

### Editing and agents

- **Editing:** the code opens in a pane under the patch graph (`ShaderEditorPane`, `store.editingShader`; Patch > Edit Shader…, Shift-Command-E, the patch's context menu, or the Inspector's Shader section).
  - The text is a `CodeTextView` (an `NSTextView`) colored by `ShaderHighlighter`, a regular expression over the text, which also marks the line a compile error names.
  - It applies what is typed after a short pause as one undo step per burst, and follows changes made elsewhere (undo, the assistant).
- **Agents:** `add_view` kind `shader` takes `shader` and `inputs`; `set_shader {view, shader?, inputs?}`; `connect` takes an input by its name. `get_document` gives the source, `in`, `inputs` and `shader_error`.
  - Code that does not compile fails the operation and is rolled back.
  - `AssistantPrompt.shaderExample` is run by a test, like the other two, and every shader in `AssistantPrompt.shaderRecipes` (shown whole in the reference) is compiled by one.
  - After each operation of a batch, `store.settleArrivingShaderCode` runs the prototype for three frames without a Viewer, so an agent can cable code and then cable to that code's inputs in the same batch.

### Limits

What a shader reads behind its view is what is on the screen, so one inside another shader view sees nothing there; views inside are clipped to its bounds; a live Camera view or a blinking caret inside one only moves when something else asks for frames.

## Scene views

The spec's table of later work ("3D: a scene layer, USDZ model support, and image-based lighting"). A view that shows things in three dimensions, drawn by Metal. Authoring scripts can bake meshes into ordinary model assets before playback.

### The model

- **A scene view is a View with a setting**, like a shader view: `Layer.scene` (`SceneUse`, `Scene.swift`) makes `Layer.type` `.scene`. So it holds views, can be a stack, is stepped into, and Change To keeps its children and cables. The scene is drawn over the view's fill and **under the views inside it**, where an extension's drawing goes.
- **A scene is a list of objects and its own inputs**, all stored sparsely by input id (`SceneObject.inputs`, `SceneUse.inputs`: the one list says what is stored, what the Inspector shows and which ports there are).
- **An object** is a shape made in code (`SceneObject.Shape`: box, roundedBox, sphere, cylinder, cone, capsule, torus, plane; `SceneMesh.shape`, pure Swift, one unit across), a `model` named by an asset, a light, a cloud, an ocean or an emitter (below). Its inputs include:
  - x, y, z, and rotationX/Y/Z in degrees;
  - a `scale`, with `scaleX`/`scaleY`/`scaleZ` that follow it until stored (`SceneObject.follows`; `SceneMath.size(of:)`). Normals go through the inverse transpose, so a squashed shape is lit as its shape is;
  - `color`, `metalness`, `roughness` and `visible`;
  - the material inputs described below (emission, opacity and transmission, softness, texture).
- **The scene's own inputs**: `cameraOrthographic`, `cameraYaw`, `cameraPitch`, `cameraDistance`, `cameraTargetX/Y/Z`, `focusDistance`, `aperture`, `fieldOfView`, `lightYaw`, `lightPitch`, `shadowSpan`, `sunShafts`, `lightSoftness`, `lightIntensity`, `lightColor`, `environment` (Studio, Daylight, Sunset, Night, Softbox, Alpenglow or an HDRI), `environmentRotation`, `environmentIntensity`, `backdrop`, `fogColor`, `fogStart`, `fogDensity`, `weatherTime`, `rain`, `snow`, `windX`, `windZ`, `wetness`, `snowCover`, `mistHeight`, `mistDensity`, `temporal`, `exposure`, `rayTracing`, `rayQuality`, `bloom`, `bloomThreshold`, `toneMap`, `saturation`, `contrast`, `vignette`, `contactShade`, `bounceLight`, `edgeSmoothing` and `refineStill`.
- y is up; the camera circles its target (the origin by default); the field of view is across the view's shorter side (`SceneMath`, pure and tested: `screenPoint` says where a point of the scene lands).
- **Inputs are ports on the view's patch**, ids `scene.<input>` and `scene.<object id>.<input>` (`SceneUse.portID`, `SceneUse.key(port:)`).
  - An object's id is short, never changes and names its ports, so a rename keeps cables; the port's name is "<Object> Rotation Y".
  - `normalize` mirrors the objects (`SceneEntry` with id, name and shape, rebuilt on open for older files) onto `PatchNode.scene`, which is how `PatchRegistry.ports(for:)` (`scenePorts`) knows them without the layer; `settlePublished` drops a cable whose object is gone.
  - Object ports depend on the shape. They **show only when chosen or cabled** (`store.shownScenePorts`, `setScenePort`; `ViewType.scene.preset` starts with Camera Yaw and Pitch). Runtime compilation requests connected scene ports in declaration order. The editor requests visible ones. A value-only change to a root scene can reuse the compiled graph when the object entries, expansion and all other document data match. Camera-only edits reuse the prepared draw list. For partial edits, a single surface without light spill can reuse its uniforms if the object, fitted transform and model and map revision still match.
- **At run time** cabled `scene.` ports go to `ResolvedLayer.scene`, which is simply the `SceneUse` with what cables bring written over it (`setSceneInputs`). A scene has no clock: it asks for no frame, and `SceneSurface` draws again only when the scene, the size, the scale or a model's file changed. As with a shader's inputs, a loop into one does not repeat the view.

### Groups, materials and picking

These extend the scene view and its ports (spec 8 and 6.5), gesture input (7.2) and direct manipulation (5 and 12).

- **Group** is a pivot with local position, rotation, uniform scale and visibility. Set **Parent** on any spatial object. The stored transform becomes local to that group. Groups can nest. A hidden or zero-scale group hides its branch. Removing a group releases direct children to the root with their local values unchanged. Duplicate Object on a group copies its subtree with fresh IDs and keeps links to shared materials. Cables stay on the original objects.
- **Material** stores a shared surface finish, including texture maps and UV controls, for primitives, models and particles. Choose **Make Shared Material** to move an object's stored finish to a new material, or add one directly. Assign it using **Material** on another object. Local stored values and cables take precedence. Reset a single override from the row menu or use **Reset Material Overrides** to clear stored overrides together. Cables remain. Removing a material clears its references.
- Group and material nodes use ordinary scene input ports. Both are invisible. The document stores optional scene-local `parentID` and `materialID` references. Normalization drops invalid links and breaks cycles. `SceneUse.applyingMaterials()` merges sparse values after cables arrive. `SceneSpace` computes inherited visibility and world matrices, including for local lights, emitters and water. While preparing a changed scene the renderer can reuse an unchanged root object’s placement at the same array index. Children still resolve against the current parent chain, including visibility changes. Light range stays in world units.
- **Scene Pick** casts from the rendered camera through the touch, filters the closest hit by Target and reports the hit position in world units. Turn off **Pickable** on decorative objects to pass touches through them. The editor can still select these objects. Primitives and loaded models use triangles. File meshes have bounds per block of 32 triangles, evaluated at the same animated pose as rendering. Models with no file assigned pass touches through. Live hosts skip models still loading and refresh hover under a stationary pointer when geometry arrives. A host without file information uses a unit box for a named model. Water and displaced planes use flat footprints. Displaced spheres and imported models use the undisplaced mesh for picking. Texture alpha is ignored. Light sources, clouds and particles are skipped.
- In `set_scene` use `shape: "group"` or `shape: "material"`. Set `parent` and `material` by name or ID, including objects defined later in the same operation. An empty string unlinks a reference. Send null for an input to drop its stored override.

### Drawing

- **`SceneRenderer.swift`**: `SceneRendering.shared` (one a device, on `ShaderCompiler.shared`'s device and queue) holds the pipelines, made from the shaders compiled when Tango is built (below), the shapes as `SceneGeometry`, and the surroundings.
- `SceneSurface.draw` renders with a depth buffer and four samples a pixel into a rotating set of IOSurface textures (`SurfaceRing`). That is the `contents` of a layer under the view's children, as a shader view's result is: pictures, recordings and the Canvas need nothing special.
- Apple GPUs keep the four color and depth samples per pixel in tile memory for a single pass. When clouds need a separate pass to read solid depth, the two multisample textures use private storage so the next pass can reload them. Changing between these paths at a fixed size preserves the three output surfaces. The GPU readout counts backed render targets and excludes memoryless attachments.
- Rasterization and ray tracing share each mesh’s packed vertices and triangle indices. This saves a separate 60-byte normal and UV buffer per triangle, even for meshes loaded with tracing off. For each view, the renderer projects each mesh’s local bounds through the current object and camera matrices. It skips camera draws wholly outside the clip volume, keeps emitters and displaced surfaces whose vertices can move beyond the source bounds, and sorts visible draws by depth. Shadow maps and ray tracing still see geometry outside the camera.
- `LayerRenderer` draws scenes right after the frame's transaction, before shader views and blurs, so those see them.
- Every object has one physically based material (Cook-Torrance with GGX for the directional and local lights; Karis's fit for the surroundings), tone-mapped (ACES by default) and written as sRGB, clear where nothing is.
- **A scene is drawn as light, then toned.** The scene pass renders into a 16-bit float picture (`SceneRendering.lightFormat`, four samples, resolved), light times coverage, so what is brighter than white stays brighter. `post_tone` (`Shaders/ScenePost.metal`) then applies the selected tone curve and sRGB conversion into the IOSurface. Clear pixels stay clear.

- The shared model cache retains up to 32 models for small assemblies. Once the estimated geometry buffer and texture footprint exceeds 64 MiB it falls back toward the original 12-model limit. Live renderers retain their active models independently.
- Surface Grain (`surfaceGrain`, 0–1) uses four bands of object-space value noise to vary color, roughness and surface normals. Detail Scale controls frequency. Bands fade when their period approaches a pixel. Zero skips this work.

### Framing, focus and atmosphere

- Orthographic cameras use the same framing at the target plane as perspective. Distance changes the visible extent. A top view looks straight down. The engine offsets the pick origin and uses parallel rays for Screen to World and Scene Pick. Lens blur is disabled in this projection.
- Rendering controls add a threshold for bloom, saturation and contrast multipliers (neutral at 1), corner darkening with Vignette, and ACES, Reinhard or Linear tone mapping. Edge Smoothing filters high-contrast edges along their tangent after the four-sample resolve. Contact Shade uses eight paired depth samples to approximate occlusion from nearby surfaces in the image. Bounce Light (0…1) uses the same depth pairs to gather a limited amount of nearby foreground color on the receiving surface. All three strengths default to zero. Contact Shade and Bounce Light need resolved depth and miss objects outside the view.
- Softbox reflects three rectangular studio panels that soften with roughness. Backdrop shows a dark sweep behind the subject. Alpenglow places a sun disc and halo along the directional light and blends a warm horizon into blue sky. With either preset, Shadow Span enables a four-tap shadow filter for surfaces. The shader adjusts sample depths for the slope of the receiving plane. The 24 air samples in Sun Shafts keep their single shadow lookup.
- Clearcoat and Coat Roughness control a glossy second layer. Sheen adds a fabric rim. Anisotropy stretches the highlight. The extended shader variant in `SceneFinish.metal` keeps these options and traced local shadows out of the ordinary traced pipeline.

- Move the orbit center with `cameraTargetX`, `cameraTargetY` and `cameraTargetZ`. The camera and target move together. `SceneMath.screenPoint` uses the same projection as the renderer.
- `aperture` is a lens diameter in scene units. Zero skips the depth-of-field pass. Try 0.08 with the camera at 3. A positive `focusDistance` puts the focus plane that far along the viewing direction. Zero follows the target. Cable both to Transitions to pull focus while moving.
- `post_focus` gathers a disk of linear HDR samples before bloom, using the resolved solid depth and the projection coefficients. The disk radius is capped at 14 pixels. This is a screen-space approximation. Glass and vapor share the depth of what is behind them. Thin details can show halos and hidden surfaces cannot be recovered at blurred edges.
- `fogDensity` sets exponential extinction per scene unit past `fogStart` (try 0.1 starting at 3). Light tends toward `fogColor` before exposure. Fog respects coverage, leaves the backdrop and clear areas alone and includes extra distance traveled by reflections and refractions. Clouds use their entry distance.
- `lightSoftness` controls the angular spread of shadow rays. Zero gives hard shadows. The default is 0.045. Without rays this has no effect.

### Weather and temporal previews

Select a Scene view, open **Weather** and set Rain or Snow to 0.6. Cable a Time patch to **Weather Time** for motion. The input is in seconds, so you can scrub or freeze the entire effect with the same graph. No weather input starts an internal clock. These controls extend the scene and patch model in spec 6.4–6.5, 7.2, 7.8 and 8.

- Rain and Snow range from 0 to 1. They scale the number of streaks and flakes in a 22-unit cube around the camera. A single depth-tested draw handles up to 24,000 drops and 16,000 flakes. With both amounts zero the draw is skipped. Wind X and Wind Z are velocities in world units per second.
- Wetness and Snow Cover also range from 0 to 1. They affect upward-facing surfaces independently of precipitation. Leave Wetness high as Rain falls to zero for reflective pavement after a shower. The wet film responds to wind and rain impacts. Snow Cover lightens and roughens surfaces. These are material effects without collision or accumulation simulation.
- Mist Height sets the bank’s world Y coordinate. Mist Density controls extinction per unit below its wind-driven boundary. It shades scene geometry using Fog Color, alongside the existing distance fog.

Under **Rendering → Temporal Preview**, Off is the default. MetalFX AA uses native resolution, MetalFX Upscale renders at two thirds of each dimension and MetalFX Performance renders at half. These modes apply to moving live previews with Backdrop enabled. At rest, the renderer releases temporal history and can run Refine Still. Synchronous captures, transparent scenes, unsupported devices and output dimensions outside 64–4096 pixels skip temporal reconstruction. The Mac and physical iOS devices use four samples per pixel. The iOS simulator cannot resolve multisampled Depth32Float, so its scene pass writes single-sample color and depth directly. For a second pass with clouds or frosted glass, it copies opaque depth and, for glass, color before loading the attachments again.

Rain, snow, ocean surfaces and spray generate vertices from IDs. Only mesh pipelines declare a vertex layout, so precipitation can draw even when no mesh has bound a vertex buffer.

Each eligible view owns its scaler in `SceneTemporal.swift`. Eight subpixel offsets vary the projection. The motion pass removes the current projection jitter, reprojects resolved depth through the previous camera and adds the previous jitter when looking up depth. It rejects history where the projected surface disagrees with the previous depth, even if the colors match. It also reduces history on radiance changes. The scaler and surface swap two resolved depth textures each frame, costing one extra 32-bit depth image (2.34 MiB at 960×640) without a copy. This approximates motion on independently animated objects, so fast silhouettes can leave trails. A change of size or mode replaces the scaler. If setup fails, the view retries when its size or mode changes or a new live preview starts. Model, environment, ray toggle and ray quality changes reset history. MetalFX resolves HDR color before bloom and tone mapping. `WeatherPreviewTests` exercises the three modes, fallback, motion, clock freezing and surface changes.

### The scene's Metal shaders

- **They are `.metal` files, compiled when Tango is built** (`Sources/PaperRender/Shaders/`):
  - `Scene.metal`: the scene pass (vertices, emitters, shading, clouds and `cloud_noise`).
  - `SceneLights.h` supplies local lights, mapped directional shadows and shaft integration. `SceneCutout.metal` compiles the alpha-test variant separately so ordinary surfaces keep early depth rejection.
  - `SceneTraced.metal`: `#define TANGO_TRACED 1` and `#include "Scene.metal"`, which adds only `scene_fragment_traced`. The other entry points are behind `#if !TANGO_TRACED`, so each is in the library once.
  - `Ocean.metal` draws the displaced grid and spray. It shares the scene uniforms, surroundings and fog in `SceneLighting.h` with the main scene shaders.
  - `SceneWeather.metal` draws rain and snow. The surface response lives in `Scene.metal` and the low mist in `SceneLighting.h`.
  - `ScenePost.metal` handles reprojection, depth of field, bloom and toning.
- `swift build`/`swift test` and Xcode (both apps, through the package) compile a target's `.metal` files into its `default.metallib` in `Bundle.module` (`TangoKit_PaperRender.bundle`), which `SceneRendering.library` loads. Nothing is compiled from source at run time.
- So a mistake in a shader **fails the build**, with the compiler's message and line, instead of an `assertionFailure` the first time a scene is drawn. And the first scene no longer waits for the source to compile: that took about half a second on an M4 Max when Metal's own cache was cold, 10 ms warm; now setting up takes about 2 ms in all (`ScenePerformanceTests.settingUpScenesIsQuick`, `SCENE_PERF=1`).
- It needs Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`; CI fetches it when `xcrun metal` is missing).
- The structs there must match `SceneUniforms`, `ParticleUniforms`, `ObjectUniforms` and `TracedInstance` in Swift. `SceneShaderTests` checks that every function the pipelines name (`SceneRendering.functions`) is in the built library and that every pipeline is made.
- The clouds' noise is made on the GPU when the pipelines are, and nothing waits for it: scenes are drawn after it on the same queue and its hazards are tracked, so a frame that waits for its own drawing (a snapshot) has waited for the noise.
- A shader view's code is the person's and is still compiled at run time (`ShaderCompiler`); its `prelude` and `wrapper` stay Swift strings, since they are only ever compiled around that code.

### Surroundings and HDRIs

- **Surroundings are a preset function or an HDRI** (`Surroundings.named`, `scene_surroundings` in `Shaders/SceneLighting.h`).
  - **A preset** is a sky from horizon to zenith, a ground and up to three lamps, each blurred by the roughness of what gathers or mirrors it: nothing shipped or loaded, a mirror as sharp as the view is large.
  - **An HDRI** is an `environment` that is not a preset (`SceneUse.environmentFile`): a Poly Haven one (`polyhaven:<id>@<res>`) or a `.hdr` asset, found through `LayerRenderer.environmentURL`. That is the spec's image-based lighting.
- **Reading the file.** `SceneEnvironments` caps HDRI files at 128 MiB. `RadianceHDR` (`SceneEnvironment.swift`, ours rather than ImageIO's so the phone reads the same) decodes RGBE, flat (with Radiance's old run-length), or run-length, refusing other formats and anything past 8192 wide.
- **Loading.** `SceneEnvironments` (on `SceneRendering.shared`, four kept by URL) reads it off the main actor for a frame that does not wait for the GPU (the Viewer, the player: a 4K HDRI is tens of millions of numbers). Meanwhile it draws the Studio and then posts `LayerRenderer.sceneEnvironmentDidLoad`, on which `PrototypeHost` draws again (the redraw stamp includes whether it is ready). A frame that waits (pictures, the Canvas) reads it at once.
- **On the GPU.** It shrinks it to `mostWidth` (4096, 2048 on iOS), keeps it as rgba16Float with its mips (`radiance`), and blurs it once on the GPU into `blurred`: 256 by 128 with five levels for roughness 0.2 to 1 (`environment_prefilter`: GGX importance sampling, each sample read from the mip as wide as the share of the sphere it stands for).
- **Sampling.** `scene_surroundings` reads it turned by `environmentRotation`: sharp below roughness 0.2, blended into the blurred levels above. A matte surface (roughness 1) reads the last level, which stands for its irradiance (no spherical harmonics). Every caller passes it (`SCENE_ENV`: textures 3 and 4, sampler 2): the raster and traced fragment shaders, a ray that leaves the scene or finds a thing (`scene_found`), and clouds.
- `environmentIntensity` scales any surroundings, a preset's too.
- Until the file is here, or when it cannot be read, the scene stands in the Studio (`environmentProblem` says why, in the Inspector's footer).
- **`backdrop`** draws the surroundings behind everything, opaque, at roughness 0: a triangle over the view at the far plane (`scene_backdrop`, `SceneRendering.backdrop`, `inverseViewProjection`), first in the solid pass with depth ignored.
- The HDRI's sun does not move the scene's directional light; set `lightIntensity` low and aim it by hand.

### Surface finishes

Choose **Finish** on an object or shared material (spec 6.4–6.5, 7.8 and 8). The patch input is `surfaceFinish`. Presets supply defaults. Stored values and cables override them, so resetting a single property returns it to the preset. An ARM map continues to supply unset roughness and metalness. Standard is the default for existing scenes.

- **Brushed Aluminum** combines anisotropic GGX highlights with two frequencies of fine grooves that change the normal, roughness and reflectance.
- **Carbon Fiber** weaves alternating pairs of fibers over and under each other with a glossy coating. The pattern fades to its average as it gets too small to resolve.
- **Frosted Glass** resolves the solid scene and backdrop into a mipmapped HDR texture only when visible glass needs it. Roughness widens the filter and Transmission admits more of the result. This works without rays. The blur excludes other transparent objects and other views. Ordinary glass keeps its existing transmission path.
- **Detail Scale** controls pattern frequency in texture space. Scratches, Fingerprints and Edge Wear each take 0–1. Wear uses distance to the edge on plane and box faces, and local curvature on other surfaces. These details affect primary shading. Secondary ray hits still use the underlying material and maps.
- **Subsurface Scattering** (0–1) approximates single scattering under the directional light. Scatter Color and Optical Thickness control how far each color travels. With Shadow Span enabled, the light’s depth map estimates the distance from the first lit surface to the visible point. Separate occluders can add to that distance. Without the map the shader assumes a one-unit path. The surface stays solid unless opacity or transmission is changed separately.

`SceneMaterials.h` implements the primary surface effects. The renderer specializes opaque pipelines using a Metal function constant so ordinary opaque geometry skips the procedural code. `SceneReflections.metal` omits shadow, occlusion and refraction ray code for ordinary opaque surfaces at Reflections quality. The solid draw list permits transmission up to 0.001, so pipeline selection separately requires exactly zero transmission. Even slightly transmissive surfaces retain the general traced shader. `SceneFinishTests` covers shared values, rendered finishes, glass blur, backlighting and displaced rock silhouettes.

### Materials' maps

- **An object's `texture` input** (`SceneTextures.swift`) names a Poly Haven texture (color, a normal map in OpenGL's convention and an ARM map: occlusion, roughness, metalness in red, green and blue) or a picture asset (color only). It is found through `LayerRenderer.textureFiles` and read once for every renderer (`SceneRendering.textures`, MTKTextureLoader, sRGB only for color, with mips).
- A Poly Haven model gets its own normal and ARM maps the same way (`LayerRenderer.modelMaps`, `Name.modelMaps`); its color is in its USDZ, so no color map is downloaded or kept for it.
- Individual local maps can be used alone or layered over a material. `normalMap` (OpenGL, green up) and `armMap` are linear data. `normalStrength` scales the normal's lateral components from 0 (flat) to 10. `emissionMap` is sRGB at texture 7 and multiplies the emission color and strength. Missing maps leave the underlying material in place. Map names are text ports, resolved like shader textures. URLs participate in the redraw stamp.
- `textureScale` repeats all maps. `textureScaleY` follows it until set separately. `textureOffsetX` and `textureOffsetY` add tile coordinates after scaling. Sampling uses mipmaps and up to 8× anisotropy. Rounded boxes distribute UVs by face position across their bevels.
- `ScenePart` carries `normalMap` and `armMap`, bound at textures 5 and 6, and `ObjectUniforms.maps` says which are there and which inputs the ARM map gives. **Each map gives way to `roughness` or `metalness` once that is stored or cabled, and a stored `color` tints a texture** (where on a model's own picture it replaces it).
- The normal is turned through a cotangent frame made from screen derivatives of the place and the coordinates (Schüler), so no shape or model needs tangents and the vertex layout is unchanged. Occlusion dims what the surroundings give.
- Secondary hits use the same color, ARM and emission maps, with geometric shading normals. Clouds take no maps.

### Light of its own and bloom

- An object's `emission` (strength, 0 by default) adds `emissionColor` before toning. `emissionColor` follows `color` until it is stored (`SceneObject.follows`, as padding sides follow), and on a model follows the file's color.
- **Glows light the others.** `lightSpill` scales that light independently of visible emission and bloom (1 by default, 0 disables it). A mapped emitter still casts a uniform light based on its emission color. Up to `SceneRendering.mostGlows` (4) glowing objects, the brightest first, light the others as soft balls of light the size of the object (`scene_glows`: falls off with the square of the distance from the rim; no shadows), traced or not. A mirror ray sees what it hits glow.
- **Bloom.** The scene's `bloom` (0 by default, so older scenes are unchanged) spills light brighter than white round it: `post_bright` picks it out at a quarter of the size, `post_blur` blurs it both ways, again at an eighth, and `post_tone` adds both. Over clear pixels the glow is drawn as light, with as much coverage as it is bright.
- Tests: `SceneViewTests` (emission, bloom only when asked and the same every time, a glow lighting a wall), `SceneTests`.

### Clear things

- An object's `opacity` (1) and `transmission` (0) with `ior` (1.45).
- **Drawing order.** A thing that is not wholly solid (`ObjectUniforms.isSolid`: opacity 1, no transmission, no softness) is drawn after every solid one, the furthest first by its middle, blended (light times coverage over what is behind) and testing depth without writing it (`SceneRendering.blended`, `depthKept`).
- It covers what is behind by `opacity × (1 − transmission)`, and what it mirrors is added over whatever shows through.
- **With rays**, a refracted ray (`refract` by `1/ior`) finds the solid thing behind and shows it tinted by the thing's color (`scene_found`); one that finds nothing lets the view behind show through unbent. Without rays transmission only makes a thing clearer.
- **Ray masks.** Rays tell solid things (instance mask 1) from clear and soft ones (mask 2): shadow rays stop at mask 1 and are dimmed by the first mask 2 thing they meet (`scene_passing`), occlusion rays see only mask 1, mirror rays see both. A sphere enclosing the combined world bounds of all mask 2 meshes lets directional rays skip the second traversal when they miss the sphere. Rotation, inherited scale and off-camera blockers contribute to the bounds.
- **Not order-independent.** Clear things are sorted whole, by the camera-space depth of their middles, so two that cross or one inside another can blend in the wrong order where they overlap. A clear thing does not blend with itself: only its side toward the eye is drawn (back faces culled), so a glass sphere shows no inner back wall.
- Tests: `SceneViewTests` (a half-clear ball, back to front whatever the order, glass tinting, a lighter shadow).

### Soft things

- An object's `softness` (0 to 1): vapor rather than a surface, for clouds, smoke and foam. Chosen over raymarched volumes, which would cost many times a frame and could not be shared by rays, the Canvas and the phone alike.
- In the fragment shader (`softness`, `scene_fluff`, a 3D value noise in the scene's space): light wraps round it past the terminator (`wrap`), its shadow is lifted, a rim lit from behind glows (the silver lining), occlusion barely darkens it, its density varies a little, and its edge thins out where the surface turns away, unevenly by the noise.
- A soft thing is not solid: it is drawn with the clear things, and rays are dimmed rather than stopped by it.
- Tests: `SceneViewTests` (the edge thins and the middle is whole; the rim glows lit from behind).

### Clouds

- **`SceneObject.Shape.cloud`** ("Cloud"): vapor raymarched through the object's box (its size is `scaleX/Y/Z`), in `cloud_fragment`, drawn on the box’s far faces so the camera can enter the volume.
- **The density** is a cumulus (`cloud_sdf`: a long base and five billows joined with small fillets, flattened beneath) grown or shrunk by `coverage`.
  - It is worn by the red channel of a 64³ noise texture (`SceneRendering.cloudNoise`, Perlin-Worley, made once on the GPU by `cloud_noise`, wrapping, so the same every time) read at cumulus-billow size.
  - At its thin edge, finer Worley (green, blue, alpha) wears it into wisps above and ragged wisps below, by `fluffiness`.
  - `drift` moves the noise, `seed` picks another cloud.
- **The march**: 56 steps across the box with a hashed start per pixel, stopping where vapor has let through under 1% (Beer-Lambert, by `density`), or at the depth of the solid things in front. The shader reuses the distance at each step for density, skipping empty space and ambient shading. Clouds only need a second pass when a solid draw or the ocean writes depth. In that case the first pass resolves depth to one sample per pixel (`solidDepth`). Zero-density clouds submit no draw.
- **Lighting each sample**: the light through six longer and longer hops toward it (self-shadow), the powder term, a two-lobe Henyey-Greenstein phase (forward for the silver lining, back for the lit side), the surroundings from above to the top and reflected sky to the base (less of both deeper inside), the scene's glows (lightning inside a cloud lights it), and its own emission.
- Rays do not see clouds (no ray-traced shadow from or onto them), and clouds draw the same without rays.
- Inputs only a cloud has: `SceneObject.cloudInputs` (`density`, `coverage`, `fluffiness`, `drift`) and `seed`.
- Tests: `SceneViewTests` (fills its middle and not its box, the same every time and without rays, drift changes it, a ball inside its box in front of the vapor), `SceneTests`.

### Local lights and shadows

Choose **Add to Scene → Light**. Set Position, Color, Intensity and Range. Beam Angle 360° gives a point source. Narrow it for a spotlight. Aim Yaw 0 points along +Z and 90 toward +X, with negative Aim Pitch pointing down. Haze integrates light along the eye ray up to the visible surface. A visible fixture can be an independent emissive object.

- `SceneLight` binds the first 12 visible sources with positive power and usable range in scene order. Falloff is inverse square with a finite core and fades out at Range. The main material shader, secondary hits and water share the local lighting calculation. Enable Cast Shadows on individual sources for traced shadows in Full and Interactive on the main surface pass. Source Radius (`lightRadius`, in scene units) broadens the specular lobe. With Cast Shadows, a positive radius traces three samples across a receiver-facing disk, rotating the pattern between still samples. Zero retains the single point shadow ray. For point lights the haze integral is analytic, with fog evaluated at the closest point. Spots use 20 samples.
- **Lighting → Shadow Span** enables a 1536² directional depth map centered on the camera target. Set the width in scene units. Zero (default) disables the pass. The extent snaps to texels and fades at the edges. Sun Shafts uses the same map for 24 visibility samples on the view ray. These work without hardware ray tracing.
- `SceneShadows` tests rigid caster bounds against the light’s clip volume, independently of camera visibility. The CPU groups opaque rigid casters by shared mesh across materials. Metal draws up to 64 transforms per indexed instance batch with a depth-only vertex shader. Alpha cutouts retain their texture test. Displaced meshes and particles retain the full vertex path and bypass bounds rejection because they can move outside their source mesh. Transparent objects, clouds and the ocean do not cast into the map. The depth map can be reused while the projection and prepared objects stay unchanged. Camera-facing billboards disable reuse. Water can receive mapped shadows. The main directional light uses the darker of mapped and traced shadows where both are present.

### Terrain and surface scatter

1. Add a Plane. Set Scale X and Z to its width and depth. Choose a grayscale Height Map in Surface. A shared 192×192 grid samples the red channel as linear data. Black stays at the origin and white rises by Relief × Scale Y. Tiling the color texture leaves the height field in place.
2. Choose **Scatter on Plane**. The new Particles object copies the plane's stored position, rotation, dimensions, height map and relief. It is independent. Cable shared values to keep later edits synchronized. Spread X and Z describe the field. Copy size is independent of field width.
3. Choose Surface for random headings on upright copies or Billboard to turn toward the camera around the local vertical. Plane copies stand upright in both modes. The local bottom sits at the sampled height. Scatter Mask uses linear red as a probability, with black empty and white full. The seed keeps surviving copies fixed. Cable Time to animate Sway from the base. Velocity and Spread Y only apply in Volume.
4. Choose an RGBA texture and raise Alpha Cutoff above zero for foliage, fencing or perforated signs. Rejected pixels write neither color nor depth. Cutout and displaced surfaces are excluded from the static ray structure. Use mapped shadows for them.

For rocks, choose **Sphere → Surface → Height Map**. A shared high-density sphere displaces vertices along the normal, sampling the height field from three directions and blending by orientation. The base color uses those projections too, avoiding a pinched pole. Other maps use the original UVs. A **Model** uses its own UVs and vertex normals. Its existing vertices set the detail limit, and discontinuous normals or UVs can open seams. Relief defaults to 0.05 for spheres and models. Both cast displaced directional shadows, and both use the same static-ray and picking limitations as other displaced surfaces.

### Ocean

Choose **Add to Scene → Ocean**. Cable Time to the object's Time input in seconds. Hold or scrub it for stills and replays. For a rough sea try Scale X and Z 70, Wavelength 10, Wave Height 2, Choppiness 1.1, Foam 0.9 and Spray 1.5. Use a low sun behind the crest to bring out its color. Place the action near the object's center where the grid is densest.

- One unit represents one meter. Scale X and Z set the finite surface extent. Scale Y multiplies Wave Height, limited to 24% of Wavelength to bound folding. Wind Direction goes from +Z at 0° toward +X at 90°. Seed changes phase. Choppiness (0–1.5) compresses crests. Foam and Spray (each 0–2) control the whitecaps and airborne droplets independently.
- `OceanWaves` computes the phases of 15 directional Gerstner waves with deep-water dispersion. The [Ocean Sample patch](engine-and-patches.md#ocean-sample) evaluates a point on the same surface for the graph. `SceneOcean` sends the spectrum to Metal. `ocean_swell` differentiates the orbits for normals and local compression. Crests leave a short foam trail. Droplets follow ballistic paths from earlier positions of the crest. A shared mipmapped tile supplies small ripples and foam detail.
- The surface writes depth for other geometry, clouds and focus. Color tints the water and Roughness softens highlights. Reflections use the environment. Backlighting approximates light passing through the crest. Water is opaque to the depth pass and absent from the ray structure. It has no underwater refraction, shore breaking, collisions or wakes from objects. Ocean Sample tracks a moving point on a surface, without solving buoyancy or forces.

### Emitters

- **`SceneObject.Shape.particles`** ("Particles"): many copies of the shape named by `particle` (`Shape.particleShapes`) or of the object's `model`, in one instanced draw (`particle_vertex`, `SceneRendering.particles`/`particlesBlended`).
- **Inputs only an emitter has** are `SceneObject.particleInputs` (`inputs(for:)` keeps them off other objects in the Inspector and `get_document`): `count` (held to `mostParticles`, 20,000), `time`, `spreadX/Y/Z` (the box, in the object's own space, so the object's place, turn and scale move and size it), `velocityX/Y/Z`, `size`, `sizeRange`, `stretch` (along the way it moves), `sway`, `seed`.
- **Volume placement (default).** Each copy is placed by a hash of its number and the seed, moved by velocity × time and wrapped inside the box, shrunk near the box's ends along its way so wrapping never pops, and turned to point along its way.
- So the picture is a function of the inputs: the scene has no clock, and an emitter moves only when a cable moves its `time` (a Time patch).
- Copies are lit like everything else (surroundings, the light, glows; untraced shading) but are not in the ray structure: they can cast mapped shadows, are not mirrored and are not seen through glass.
- A solid emitter is drawn with the solid things; a clear one with the clear ones, sorted by its box's middle, its copies blended in their numbered order (not by depth). An emitter is not a glow light.
- Tests: `SceneViewTests` (scattered through the box, the same at the same time and moved at another, none at count 0; one copy stretched along its way), `SceneTests`.

### Ray tracing

- **`rayTracing`, on by default.** Where `device.supportsRaytracing`, a second pipeline (`scene_fragment_traced`: `Shaders/SceneTraced.metal`, which is `Scene.metal` with `TANGO_TRACED`) is given an instance acceleration structure over ordinary mesh parts (`SceneSurface.trace`; each `SceneGeometry` builds its triangle structure once).
- In `rayQuality` Full (the default) the fragment shader traces up to 24 rays to the light for a soft shadow, up to 16 for the shade where things meet, and one mirror ray (for a roughness under 0.5) whose hit is shaded with its own material and a shadow ray.
- Interactive keeps one hard shadow ray and the reflection and transmission rays. It skips the ambient occlusion rays. Material occlusion still comes from ARM. Reflections skips traced shadows and occlusion, including on secondary hits. It traces reflections below roughness 0.32 and keeps transmission. All three modes use the same resolution. Automatic uses Reflections at up to 1.5 pixels per point while a live host needs another frame. It returns to Full at rest by default. Recordings and unrefined snapshots use one frame at the requested quality (Full for Automatic). A continuously animated scene stays at preview quality during playback. The quality input can be cabled like any other text choice.
- Refine Still is opt-in for live scenes and Viewer snapshots. When the runtime rests, the host combines five full-resolution samples with subpixel offsets without advancing prototype time. If the last preview exactly matches the pose, assets, size, scale and quality, its linear color after depth of field supplies the center sample. That leaves four new draws. Temporal previews and Automatic always start fresh because their sampling can change at rest. On tracing devices Automatic keeps the glossy preview reflections and samples a different ambient occlusion direction each frame. It reuses the directional shadow map when present, otherwise it samples a different part of the light each frame. Explicit Full retains its full ray count per sample. A single temporary RGBA16Float target holds the running average of premultiplied linear light before bloom and tone mapping. A change of pose, model revision, size or scale invalidates the average. Motion cancels it, and the last sample releases the target and lets the display link sleep. A replay still ticks for the requested number of frames. With Edge Smoothing on, the final sample reuses four edge taps for a contrast-weighted noise filter before tone mapping.
- Outside temporal previews the rays' places come from a hash of the pixel, so **the same scene is the same picture every time** (`theSamePictureEveryTime`).
- A GPU that traces no rays (the iOS Simulator's) draws the scene without them: `LayerRenderer.tracesRays`, and the Inspector's footer says so.
- Mirrors and refracted rays interpolate UVs from barycentric coordinates. Each `TracedInstance` includes texture handles, with resources declared resident for the pass. Reflection and transmission use roughness to select a mip level. Secondary hits skip normal maps.

### Ray Room comparison

[Install the optional studies](scene-profile.md#optional-studies). Open [Ray Room](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/RayRoom.tango) in Tango on a Mac with ray tracing support. The room starts on **Full**. Tap the image to switch rays off and tap again to restore the last selected quality. The top row selects a mode directly. Camera, lights, materials and geometry stay fixed. The label shows the requested mode. Check the scene Inspector for hardware support.

- **Off** keeps environment lighting and highlights. The floor loses the reflected strips of light. The five vertical bars behind the glass stay straight.
- **Reflections** brings back the floor reflection, the image of the cube in the chrome sphere and the distorted bars in the glass. The pedestal still receives unoccluded light.
- **Interactive** adds hard directional shadows. Look at the boundary of the shadow on the pedestal and floor.
- **Full** softens the directional shadow and adds ambient occlusion. Look at the base of the spheres and the recesses between the wall fins.

Shadow Span and Contact Shade are zero so neither a shadow map nor screen-space contact shading can mask a missing traced shadow. Refine Still is on for every mode. This is a visual comparison, so let the Viewer settle before judging the result. For a reproducible capture use `swift run papertool viewer Examples/RayRoom.tango full.png`. Add `--tap 546,38 --seconds 0.2` for Off, `657,38` for Reflections or `767,38` for Interactive. Run `swift test --filter rayRoom` to exercise the controls and compare pixels in the chrome, glass and floor regions. The pixel check requires a ray-capable GPU.

Ray Room enables Backdrop and MetalFX Performance for moving previews. At 1920×1280 output this shades 960×640 and reconstructs HDR color using previous frames. This includes the color of reflected objects. It does not cache individual ray intersections. The Interactive shader distributes a local area lamp’s three shadow samples across three frames, offset by pixel and light. Point lights, detailed opaque materials and other quality settings keep their usual samples. Motion can soften fine reflections or show noise at shadow edges. Pausing restores full resolution and all shadow samples.

Run `SCENE_PERF_MOTION=1 swift test --no-parallel --filter rayRoomMotionCost` to compare native rendering with both temporal upscale modes on a ray-capable Mac with MetalFX. It checks GPU completion and input width on every frame. Each pass warms up for six frames and times 32 through GPU completion. Set `SCENE_TEST_PICTURES` to an existing folder for eight captures per pass, including frames 11–13 at the reversal and 23–25 around the camera cut. Compare the chrome sphere, bright strips, glass and the floor in the same pose. The static benchmark below exercises the unscaled path separately.

M4 Debug medians in milliseconds across three runs without readback are below. Each frame includes the CPU submission and the wait for GPU completion. These are render rates before display pacing. The full-size output is the same in all three columns.

| Ray Room motion | Native | MetalFX Upscale | MetalFX Performance |
| --- | ---: | ---: | ---: |
| Reflections | 28.60 | 18.71 | 13.70 |
| Interactive | 133.31 | 70.59 | 36.89 |

Most of the speedup comes from using the existing MetalFX Performance mode. At that same resolution, Interactive took 45.47 ms with the original area-light sampling and 36.89 ms with the specialized shader and interleaved samples. Reflections clears the 16.67 ms target at the median. Interactive still exceeds the 33.33 ms target. The 16 native reference captures matched except for 64 pixels in the refined Full image, each differing by one 8-bit level at most.

Run `SCENE_PERF=1 swift test --filter rayRoomCost` for a repeatable camera sweep. Add `SCENE_TEST_PICTURES=/path/to/existing/folder` to save three poses and the refined still in each mode. The benchmark selects each mode through the room controls, warms up for five frames, checks GPU completion, then times 30 synchronous renders at 1920 × 1280. It times refinement of the last pose separately. Runtime ticks and PNG encoding are outside the measurements. Set `SCENE_REFERENCE_PICTURES` to a previous capture directory to check all 16 PNGs byte-for-byte on the same system. Use separate directories for input and output.

On an M4 in Debug, sharing mesh buffers, tightening the shadow and occlusion loops and reusing the center sample gave the following times in ms. All 16 rendered viewports matched the baseline pixel for pixel. Small differences in moving frames can vary between runs.

| Mode | Moving median before | Moving median after | Refinement before | Refinement after |
| --- | ---: | ---: | ---: | ---: |
| Off | 4.90 | 4.26 | 26.92 | 21.30 |
| Reflections | 29.71 | 29.52 | 152.87 | 121.94 |
| Interactive | 134.89 | 131.88 | 676.79 | 527.28 |
| Full | 351.37 | 340.46 | 1747.94 | 1357.17 |

`SCENE_PERF=1 swift test --filter meshUploadCost` measures a 131,072-triangle grid separately. On the same Debug build, median upload time fell from 75.25 to 39.82 ms and the grid uses 7.5 MiB less buffer storage. These measurements exclude building the ray acceleration structure.

#### Measuring input latency

Run `SCENE_PERF=1 swift test --no-parallel --filter rayRoomInputCost`. It sends ten camera updates with 16 ms pauses and then requests the exact final pose synchronously. It reports the number of motion draws submitted, time spent submitting or skipping an input, time waiting for the final pose and elapsed time for the burst. Skipped inputs are excluded from the submission count. Use `rayRoomCost` for GPU throughput.

On an M4 in Debug at 1920 × 1280, serial Full rendering submitted all ten poses in 3.30 s including a 304 ms final wait. The bounded preview submitted one intermediate pose and the final pose in 0.66 s including a 418 ms final wait. The preview reuses the last complete frame between updates. Explicit Full retains its resolution and sampling. Only an opt-in MetalFX preview reprojects earlier frames.

Compared with `1c83776`, the mask 2 bounds check reduced the Full median from 340.46 to 330.95 ms and refinement from 1357.17 to 1320.88 ms. Reflections (29.84 ms) and Interactive (132.56 ms) stayed near baseline. The 16 PNGs matched the earlier run exactly. The remaining GPU cost limits smooth motion at this resolution.

### What it costs

`ScenePerformanceTests` times a turning scene only with `SCENE_PERF=1`, which prints it; a default run draws a few frames as a smoke test. `SCENE_PERF_PARTS=1` also times the storm without rays, rain, card or sky. Not measured: a real phone.

- **A traced frame is kept cheap five ways:**
  - Six of the shadow rays and five of the others are sent first, and the rest only where those disagree (a shadow's edge) or find something near, since most of a picture is wholly lit or wholly shaded.
  - Reflected and refracted hits use the primitive ID to fetch three vertex indices, then interpolate the original normals and UVs. The renderer declares the vertex and index buffers resident once per distinct geometry, including off-camera meshes.
  - The renderer reuses the acceleration structure while geometry, transforms and opacity classification hold steady. Camera and scene lighting adjustments also reuse the material buffer and the list of resources the GPU needs. Edits confined to local lights rebuild the light list with inherited transforms and visibility while preserving the draw list, ray bindings and directional shadow map. Other object edits and new asset versions invalidate those bindings. Turning off bloom, lens blur or the last depth consumer releases its optional targets.
  - Things are drawn nearest first, so what is hidden fails the depth test before it is shaded.
  - A traced scene is drawn with at most two pixels a point (`tracedScale`) and shown larger on a 3x phone or a zoomed Canvas.
- **What that bought** on an M4 Max: the Product example went from 7.1 ms a frame to 3.5, and with 32 more mirror balls from 17.4 to 6.0. Without rays it is under a millisecond.
- **What the effects cost.** The turning Product went from 0.62 / 3.45 / 5.66 ms (untraced, traced, traced with 32 more mirror balls) to 0.58 / 3.78 / 6.86 with the HDR picture, toning and the larger shader.
- **The Weather in 3D screen in a storm** (soft clouds, about a thousand drops, lightning, bloom, the sky shader and the glass card) was 9.3 ms a frame, the same in debug and release (the GPU is the cost). It was 27 before three changes:
  - the six first shadow rays are taken as agreeing within a little, not only when all or none arrive, since through clear and soft things light arrives in part;
  - a soft thing sends only those six and no occlusion rays;
  - of a clear or soft thing only the side toward the eye is drawn (culled back faces).
- With its clouds as raymarched volumes it measured 7 to 12 ms, with another program using the GPU at the time (a quiet run would be at the low end).

#### Measuring a scene edit and a moving camera

Run `SCENE_PERF=1 swift test --filter SceneVignetteTests` on an idle Mac. An Apple M4 Debug run averaged these times over 60 synchronous frames after warmup. The Automatic column measures the moving preview. These examples leave Refine Still off. At rest the full-size render costs the same as Full, then the scene can reuse it.

| Scene | Automatic, 1080×720 | Interactive, 1440×960 | Full, 1440×960 |
| --- | ---: | ---: | ---: |
| Afterlight | 7.45 ms | 19.17 ms | 66.93 ms |
| Meridian | 7.95 ms | 17.47 ms | 101.95 ms |

The same command alternates exposure in Greenhouse and Velocity, taking the median of 15 `Runtime.update(document:)` calls. Greenhouse took 0.053 ms and Velocity took 0.051 ms on this machine. The edit measurement excludes undo, evaluation and drawing. Neither benchmark predicts a phone’s frame rate.

`SCENE_PERF=1 swift test -c release --filter spatialPreviewCost` measures the ten newer studies at 2× display scale with live preview quality. The test warms up for 10 frames, then reports the median runtime tick and the median and 95th percentile of 90 complete frames. It waits for GPU completion on each frame and excludes window compositing. Cloudline is sampled near the start, 10 seconds and 19 seconds into its forecast. At 60 Hz a frame has 16.67 ms, including work outside this benchmark.

The preview benchmark reports draw counts for the final frame of each sample. To check visual parity, set `SCENE_TEST_PICTURES` to an existing folder on the baseline run, then set `SCENE_REFERENCE_PICTURES` to that folder on the next run. Compare on the same machine and build configuration. This checks twelve PNGs across ten demos, including three Cloudline poses.

Run `SCENE_PERF_PARTS=1 swift test --no-parallel --filter midnightCost` on a ray-capable Mac to isolate the cost of reflections, local lights, haze, wetness, rain and postprocessing. Each pass replays the same camera motion and omits one effect. The first and last passes include everything. Costs overlap, especially for wet surfaces that become reflective. The test times rendering through GPU completion for 50 frames after 10 warmups, excluding runtime ticks. The picture variables above save or check frames 10, 30 and 59 of the first pass.

On the M4 in Debug, removing the unused refraction query reduced Midnight’s median render time from 13.02 to 12.22 ms against `e791c0c` at 1800×1200 output with moving preview quality. The repeat measured 13.00 and 12.24 ms respectively. All three captures matched byte-for-byte in that isolated test. With the hit bounds checks and temporal depth rejection also enabled, the median was 12.50 ms (80 rendered frames/s). Midnight already used MetalFX Performance. It remains above the 8.33 ms target. Temporal history changes its moving pixels.

In an M4 Debug comparison against `01848c3`, Alpine submitted 269 shadow casters in 9 draws and Mountain Drive submitted 206 in 7. Color draws stayed at 218 and 182 respectively. Median complete frame times fell from 9.32 to 8.81 ms for Alpine and from 4.99 to 4.54 ms for Mountain Drive. All twelve benchmark captures matched byte-for-byte. These measurements include placement reuse, shadow culling and instancing together.

Use `SCENE_PERF=1 swift test -c release --filter stillPreviewCost` to measure the five live frames after motion stops in Mountain Drive, Product Studio and Mechanical Keyboard. It reports 50 frames after one warm-up cycle and excludes asset loading and synchronous resets. Set `SCENE_TEST_PICTURES` to an existing directory to save each final frame.

### Model files

- Live Viewer and player hosts can show the scene while a serial background queue loads meshes and prepares Metal buffers. Completion wakes idle hosts. Each renderer resolves a model filename once per frame across all views and retries missing files on the next render. A renderer retains the models in its active frame and the device cache keeps the last 12 files. Explicit diagnostics, snapshots and recordings can load synchronously.
- Model I/O supplies base color, normal and emission pictures. A material map assigned on the object takes precedence. For a USD file with rigid animation, mesh transforms are sampled across the asset timeline, up to 30 samples per second, 1,800 intervals per mesh and 60,000 poses per file. The rest bounds set the scale. Translation and scale interpolate linearly, rotation by quaternion. Scrub with Animation Progress, or crossfade to Second Pose with Pose Blend. All three inputs use 0…1. The Model Animation patch drives them. Particle copies share the same pose.

- **`SceneModels`** (one for the device on `SceneRendering.shared`, so a file is read once however many renderers show it) reads USDZ, USD and OBJ through Model I/O, from the document's assets by way of `LayerRenderer.modelURL`. Hosts give `SceneAssetClient`, which reads the document's assets and Poly Haven's files, never a web address.
- **Which model.** The model an object shows is `SceneObject.modelName`: its `model` input (stored or cabled: a Poly Haven model, `polyhaven:<id>@<res>`, or an asset's name), else the file chosen in the Inspector (the stored `model` field, which old documents keep).
- **Reading.** Normals are made when a file has none; every mesh is a part with its material's base color (or its picture), metalness and roughness; the whole is fitted to one unit, centered (`SceneMesh.fitting`). Each part holds only the points its own triangles use.
- **A model keeps its file's material until `color`, `metalness` or `roughness` is stored or cabled on the object**; a color set there replaces the file's picture too, it does not tint it.
- A file larger than `mostBytes`, with more than `mostTriangles` or `mostPoints`, or that is no model draws nothing and says why (`modelProblem`, the Inspector's footer, `shape_error` for agents).
- Assets travel to the phone like any other.

### Editing and agents

- **Editing**: the Inspector's Scene sections (`SceneInspector.swift`): the scene's inputs, a section an object, Add to Scene (shapes, Model from File…), each row's dot showing or hiding its port. `store.setScene`, `setSceneInput`, `addSceneObject`, `removeSceneObject`, `renameSceneObject`; `setLiteral`/`literal` route `scene.` ports there. `convertibleTypes` has `.scene`.
- In the Inspector, Add to Scene > Model for a Cable makes an empty model for a Poly Haven Model patch to fill; choosing a file for a model clears a model its input named; and the model's footer judges what a cable brings while the prototype runs.
- **Agents**: `add_view` kind `scene` with `objects` and `inputs`; `set_scene {view, inputs?, objects?, remove?}` (an object is found by its `id` from `get_document`, or else by name, and changed, or added; with `id` a new name renames it); `connect` by the input's name ("Body Rotation Y", "cameraYaw"); `get_document` gives `scene` and, for small scenes or `full_scenes:true`, `in`. `get_changes` reports a scene's changes as `scene_inputs`, `scene_objects` and `scene_removed`.
- Agents can [import staged Blender geometry and maps](editor-and-assistant.md#bringing-meshes-from-blender), use a model already in the document, or name a Poly Haven model (`"model": "polyhaven:<id>@1k"`, stored on the object's `model` input); a model object may wait without one for a cable. `environment` takes a preset, a Poly Haven HDRI or a `.hdr` the document has.
- [Scene authoring](editor-and-assistant.md#authoring-scenes-with-agents) covers procedural generation, camera fitting, lighting and weather presets, motion, compact inspection and temporary preview shots.
- `AssistantPrompt.scenes` is the reference's section. `sceneExample` and `polyHavenExample` (an HDRI, a model and a texture cabled into a scene) are each run by a test as written.

### The examples

The original eight vignettes remain in `Examples/`. The extra studies below are [optional developer fixtures](scene-profile.md#optional-studies) under `.build/scene-studies/Examples/`. Their links point to the archived versions.

[Material Study](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/MaterialStudy.tango) demonstrates [surface finishes](#surface-finishes) in a stack of five samples (spec 7.11). Tap to separate them and sweep the light around the resin. Tap again to close. The orange fins move with the frosted pane. The basalt uses an original color texture and a local height field from Wildwood. [Inspect the stack and four close-ups](https://github.com/heyadam/tango/blob/d661f796b353b131566c8ec5c46183394100425b/docs/assets/material-study.jpg).

Open either [weather study](https://github.com/heyadam/tango/blob/d661f796b353b131566c8ec5c46183394100425b/docs/assets/weather-studies.jpg) from `.build/scene-studies/Examples/` in Tango (spec 7.11). Tap anywhere to ease the weather over 3.6 seconds, then tap again to reverse it. Both work offline and keep their models, textures and editable graphs in the document.

- [Midnight](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/Midnight.tango) moves toward a neon cinema as the rain lets up. Watch the signs reflected in the wet crossing. The street uses Blender lanterns and overhead cables, original sign artwork and materials from Rainfall. Its live preview uses MetalFX Performance.
- [Alpine](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/Alpine.tango) sends four gondolas along two cables above a village as snow and mist thin in sunlight. One graph clock drives the cars and weather. The landscape combines a Blender ridge with local rock and spruce assets. Its live preview uses MetalFX Upscale.

The original eight standalone vignettes (spec 8 and 6.4) in `Examples/` exercise scene inputs without network access. Open any of them in Tango. Tap anywhere in the first five or the indicated assembly in the last three. Tap again to return. Afterlight and Meridian use Interactive ray quality for playback. Switch to Full under Rendering for softer shadows.

- [Afterlight](../Examples/Afterlight.tango) uses an animated water normal map, packed ARM, atmospheric perspective, glowing strips and 1,400 drifting sparks. The same easing curve moves the camera and offsets the ripples.
- [Meridian](../Examples/Meridian.tango) moves from a turned brass compass to a macro shot. The enamel dial and its luminous markings use separate maps. The faceted OBJ needle turns as the focus shifts. The fluted edge stresses repeated geometry.
- [Breakwater](../Examples/Breakwater.tango) cables a slowed clock and changing wave height into Ocean and Ocean Sample. The camera rides the swell. Tap to ease from rough water to calm over 2.6 seconds.
- [Rainfall](../Examples/Rainfall.tango) uses Reflections quality, local lights, textured signs, a wet ARM material and moving streaks. Tap for a low angle. In Tools, tune Downpour, Wet stone, Neon and Bloom. Disable rays to compare the analytic highlights with the reflected signs.
- [Wildwood](../Examples/Wildwood.tango) combines a procedural sunrise HDRI, layered terrain, masked billboard trees and flowers, stones, drifting pollen and mapped sun shafts. Tap to travel up the trail. In Tools, tune Wind, Sunbeams, Mist and Wildflowers. The foliage uses original cutout textures, so a side view will differ from full mesh trees.
- [Greenhouse](../Examples/Greenhouse.tango) opens when you tap the illuminated gate lock. The gate, brasswork and light turn around one hinge. Try the Glass slider on the shared panes.
- [Velocity](../Examples/Velocity.tango) changes camera angle when you tap the car. Speed drives an animated road, wheels and sparks in a looping chase shot. The landscape stays fixed. Lacquer changes the shared finish across the body panels.
- [Sanctum](../Examples/Sanctum.tango) raises and rotates a nested mechanism when you tap its glowing center. A cutout dial lets touches pass through. Fire controls a shared emissive material.
- `SCENE_PERF=1 swift test --filter SceneVignetteTests` measures Afterlight and Meridian at 1440×960 with rays off, moving Automatic (1080×720), Interactive and Full, Breakwater at 1280×1280 with rays off, and the two landscapes at 1600×1000 (Wildwood raster, Rainfall raster, Reflections and Interactive). The ordinary tests exercise the tap, movement and return.

[Compare the Viewer renders before and after the lighting changes](https://github.com/heyadam/tango/blob/d661f796b353b131566c8ec5c46183394100425b/docs/assets/scene-lighting.jpg), including Cloudline at dawn, 10 seconds and 19 seconds. The captures use synchronous 2× rendering. These comparison captures predate five-sample snapshot refinement.

Six more offline studies (spec 6.4–6.5, 7.2, 7.11 and 8) have commented graphs. Open a package directly and select Stage to inspect its objects. Each package keeps its Blender meshes in `assets/` as OBJ files. The scene sets their materials and reuses meshes for repeated parts such as keycaps, bumpers and trees.

| Document | Try it | Follow in the graph |
| --- | --- | --- |
| [Product Studio](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/ProductStudio.tango) | Drag the camera, pinch to zoom and tap for mint enamel | Pan and Pinch into Orbit Camera, then the finish and key light. A textured face and coated lens reflect Softbox panels |
| [Interactive Globe](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/InteractiveGlobe.tango) | Tap an orange pin, then turn the globe | Scene Pick and Sample & Hold remember the city. Project to Screen pins labels. Atlas.png is derived from Flight Tracker’s Natural Earth map |
| [Mechanical Keyboard](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/MechanicalKeyboard.tango) | Hold a key, then tap it for a click | Each key has a pick filter and spring for the dished cap and mark. A normal map adds grain to the keys |
| [Marble Playground](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/MarblePlayground.tango) | Tilt to steer or tap to drop again | Eight colliders feed a spherical body. Impacts trigger haptics |
| [Mountain Drive](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/MountainDrive.tango) | Tap to drive, then tap to rewind | Path 3D moves the van. Camera Follow eases the shot past eroded sandstone and spruces under Alpenglow |
| [Exploded View](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/ExplodedView.tango) | Tap to open the speaker | One easing curve separates the parts and a projected label follows the driver |

[Cloudline](https://github.com/heyadam/tango/tree/d661f796b353b131566c8ec5c46183394100425b/Examples/Cloudline.tango) is a standalone alpine weather study (spec 6.4–6.5, 7.2 and 8). Leave **Now** selected for about 18 seconds to see the morning inversion burn off. The sun climbs, the temperature rises and humidity falls as the glacier emerges. Tap **Now** to replay or choose another hour for showers or moonlight. Alpine forecast uses sample data and integrates wind speed so switching hours preserves cloud motion.

The Sky shader draws cirrus above the Massif texture and samples Inversion at six depths, with nearer billows traveling faster. The view eases into the pass as the deck lifts. Gaps in the moving layer cast shadows across the snow and reveal shafts of light that weaken as the mist clears. Both textures are generated interpretations of Chamonix. The `clearing` input opens gaps according to local moisture and exposure to sunlight. Eight 3D cloud volumes thin at different rates, leaving mist on the valley floor after the higher wisps disappear. Four travel across the valley and wrap offscreen, while the others roll along its edges.

The bundled gallery includes the following scenes (spec 7.11 and 8).

- **`tahoe`** and **`flight`** put a transparent Scene view over shader scenery. Inspect Coupe and Airliner for groups and shared materials. See [the showcase notes](engine-and-patches.md#the-showcase-section) for how the cameras line up.
- **`muir`** adapts Wildwood for a phone. A single easing patch changes the camera, mist, sun shafts, directional light and wind as the forecast changes.
- **`product`** (Product in 3D, `ProductScene.tango`): a Poly Haven horse statue (`horse_statue_01`, a downloaded USDZ with its maps in `assets/`) on a stand under a studio HDRI. A 3.6-unit shadow map projects the statue onto the stand. A Pan's translation, held by a spring, circles the camera and lets it home; looped swatches pick the statue's finish (color, metalness, roughness); and a Lighting design tool tunes the key light and the room live.
- **`forecast`** (Weather in 3D, `WeatherScene.tango`) layers a scene between a sky shader and glass forecast cards. Drag to orbit or tap a tab to switch cities. Weather Brain drives three cloud volumes, a glowing orb and emitters for rain, snow and drifting motes. In a storm, tap the sky to trigger lightning. The same flash drives the emissive core and a blue local light with haze. `WeatherSceneExampleTests` checks the interaction.

### Tests

- `SceneTests` (engine: ports, cables, rename, save and read, every shape sound and wound outwards, the camera).
- `SceneViewTests` (pixels: up is up, depth, children on top, a cable moves what is drawn, the shadow and the mirror with rays and their absence without, numbers no matrix can hold; and the effects above).
- `SceneModelTests` (an OBJ fixture, a USD file Model I/O writes in the test, `label.usdz` for which way up a model's picture is, files that are not models).
- `SceneStoreTests` (commands, undo, ports shown, agents).
- `SceneEnvironmentTests` (Radiance files read and refused; a mirror shows the HDRI the right way up and turned; a matte thing gathers it, scaled by intensity; the backdrop; a missing or unreadable one is the Studio; rays read it).
- `SceneTextureTests` (a picture asset covers a card the right way up and repeats; a set color tints it; a normal map turns the light; the ARM map's roughness and metal give way to set inputs; a missing texture leaves the color).
- `SceneShaderTests`, `ProductSceneExampleTests`, `WeatherSceneExampleTests`, `ScenePerformanceTests`.
- `SCENE_TEST_PICTURES=<folder>` keeps the pixel tests' pictures.
- `PrototypeHost.kinds` hashes the view types too, so a player built before scene views says it is a different version.

### Limits

- **Light**: one directional source casts shadows. An HDRI does not aim that source automatically. Environment lamps and emissive spill are unshadowed. Local shadow rays require a capable GPU.
- **Models** support rigid mesh animation on a single timeline. Skeletal skinning, morph targets, shear interpolation and named clip selection remain open. An OBJ asset has no sidecar files. Use USDZ to bundle pictures. Model I/O reads the supplied file.
- **HDRIs**: only Radiance `.hdr` (not EXR).
- **Rays**: secondary rays skip normal maps; traced and untraced devices draw different pictures of the same scene; the traced grain is per pixel, fine at 2x and visible at 1x in a soft shadow.
- **Effects**: one picture of the scene, so bloom spills only within the scene view and a glow lights nothing outside it; refraction sees only solid things, and what it misses shows the views behind unbent; clear things are sorted whole (see [Clear things](#clear-things)); emitter copies cast only mapped shadows and are absent from mirrors; a soft thing is a surface that thins at its rim, not a volume (it does not fill with light inside or cast a soft volume shadow).
- **Pixel ties**: where many things overlap, the GPU can resolve a near tie between two differently from one drawing to the next (a few pixels a level or two apart; so it was before these effects), so pixel tests of crowded scenes compare within that.
- **Interaction**: Scene Pick uses the approximations above. Drag to orbit in Edit in 3D. The Canvas continues to arrange views.

## Icons, fonts and photos

**Clone View** (§7.8) is attached to the source and emits a live Image reference per repeated view. An empty source loop produces no copies and resumes when rows return. Image values of the form `clone:<view UUID>:<nonnegative row>` reference the local view even when supplied as text. Malformed references follow normal image lookup. Wire the patch to an Image view to give the mirror its own frame, transforms and styling. LayerRenderer draws visible source subtrees after synchronizing the frame and shares a capture across destinations. To prevent recursive feedback the capture omits mirrors inside a source. This is a live rendering reference, not an asset for export. Bitmap readback may wait for the GPU. The longest side is capped at 2,048 pixels and all mirrors share a 16-megapixel budget per frame.

**Image Info** (§7.7) reads a decoded picture through the host’s PictureStore. Width and height are points, with scale inferred from an @2x or @3x filename suffix, otherwise 1. Dominant Color samples a 24 × 24 sRGB thumbnail and averages the most common RGB bucket. The bounded cache holds weak image identities so replacing a picture refreshes its metadata. Missing pictures report Ready off and zero dimensions.

**Snapshot** (`snapshot`) attaches to a view. A Capture pulse queues the view and loop row in the runtime. After drawing, `PrototypeHost.renderCurrent` renders that layer’s bounds and children into an RGBA bitmap at the renderer’s scale. The next tick publishes a temporary `snapshot:` picture name on Image and pulses Captured. A missing or oversized layer pulses Failed and leaves the previous name intact. Pictures share the bounded in-memory cache with fetched images. They are local to the host and are never written to the document.

Not in the product spec. Icon sets, typefaces and stock photos from outside the app, as patches and as values a view stores. What is shipped and what is fetched follows each one's licence and terms:

| | Ships in the app | Fetched | Kept in the document |
|---|---|---|---|
| SF Symbols | the system's | — | — |
| Lucide (ISC) | every icon (`Catalogs/lucide.json`) | — | — |
| Material Symbols (Apache 2.0) | the names (`material-symbols.json`) | each glyph as SVG from `fonts.gstatic.com`, once | yes, `web.<set>.<name>.<variant>.svg` |
| Google Fonts (OFL, Apache, UFL) | the families (`google-fonts.json`) | each style's TTF through `fonts.googleapis.com/css2`, once | yes, `web.font.<Family>.<style>.ttf` |
| Apple's families | the system's | — | never (Apple's licence; every device has them) |
| Unsplash photos | — | every run, with the person's key | never (Unsplash asks for hotlinking and credit) |
| Poly Haven HDRIs, models, textures (CC0) | — | the listing every run; each file from `dl.polyhaven.org` once, checked | yes, `web.polyhaven.<id>.<res>.hdr` / `.usdz` / `.diff.jpg` `.nor.jpg` `.arm.jpg` |

### Icons and type

- **Icons are a Symbol view's name.** `symbol` is an SF Symbol as before, or a set and a name: `lucide:heart`, `material:home`, `material-rounded:favorite.fill`, `material-sharp:…` (`IconName`). No new view type or property, so cables, the Inspector and old documents are untouched.
  - Lucide and Material are drawn here from vector shapes (`VectorGlyph`, `SVGPath`, which reads all of SVG's path grammar), fitted into the view's frame. The renderer draws Lucide itself and asks `iconProvider` for Material.
  - `fontWeight` is Lucide's line width (`weight / 200`) and Material's weight (100–700, only the 24-point optical size).
- **Type has a family.** `fontFamily` (empty for SF Pro) and `italic` are properties of a text and a text field.
  - `FontBook` (PaperEngine, Core Text only) turns family, weight and slant into one `CTFont` for both `TextMeasurer` and `LayerRenderer`, so text takes the room it is drawn in.
  - SF Pro Rounded, New York and SF Mono are the system font's designs (the `NSCTFontUIFontDesignTrait` trait AppKit itself uses).
  - `FontBook.systemFamilies` is only Apple families on both macOS and iOS; add one only after checking it on both.
  - A family that is not here yet is set in the system font until its file is registered (`FontBook.register`, process-wide, idempotent, through a file in the temporary folder).
  - A document's font is registered only when its asset names a Google family and the font is that family, so no document can replace Georgia or SF Pro for every open document; keep that check.

### Fetching and caching

- **Fetching is the host's** (`WebAssets.shared`, PaperHost): memory, then a cache in Caches/Tango/Web, then Google (`fetchFromGoogle` refuses any other host; `transport` is replaced in tests).
- **Arrivals** post `WebAssets.didArrive`; the Viewer, the Canvas and the player then ask for a frame (`Runtime.setNeedsFrame`) and lay out again.
- **Hooking up a renderer.** `WebAssetClient.attach(to:)` gives a renderer the `iconProvider` and `onFont` hooks. `fetches` is the host's `sendsRequests` (the Canvas's is the store's `keepsWebAssets`), so pictures, `papertool editor --canvas` and the assistant's hidden runs fetch nothing and draw only what the document carries.
- Each render also collects the `web.` assets it drew and reports the whole set when it changes (`onDrawnWebAssets`).
- **Budgets.** Memory is held to `mostMemoryBytes` and the cache on disk to `mostDiskBytes`, the files used longest ago going first.
  - A host that fetches is answered from memory while it draws, and the disk is read and written off the main actor (the file arrives like a fetch).
  - One that does not fetch (pictures) reads the cache at once, so it is the same every time.
- `PictureStore` holds decoded and kept pictures to budgets of bytes, one at a time, and turns photos stored turned (EXIF) upright.
- `VideoFiles` names a file by the digest of its bytes, shares the document's bytes rather than copying them, and deletes files unused for a week.

### The document keeps what it uses

- **`DocumentWebAssets.swift`**: with `keepsWebAssets` on (the app's documents, from `PaperDocument`), the store looks, after each burst of changes, at:
  - what its stored values name (Symbol views, texts, the Icon and Font patches' literal inputs);
  - what each Viewer or Canvas renderer drew in its last render (`setDrawnWebAssets`, which replaces that renderer's last report, for names a cable chose).
- It copies the arrived files into `assets`, and drops a `web.` asset only once it was seen in use this session and no longer is (`usedWebAssets`). A file a document comes with stays until then, since a cable may pick it once the prototype runs.
- An Icon or Font patch is kept at the weights of the views it feeds.
- Not an undo step.
- Assets travel to the phone like any other, so the player draws them offline; `FontBook.register(assets:)` runs whenever assets change (store, `PrototypeHost`).

### Patches and Unsplash

- **Media patches** (`MediaPatches.swift`):
  - **Icon** (`icon`: Set, Name, Filled → Symbol, Known).
  - **Font** (`font`: Family → Font, Source).
  - **Unsplash Photo** (`unsplashPhoto`: Search, Orientation, Index, Next, Size → Image, Photographer, Profile, Description, Color, Count, Loading, Error).
- **Unsplash Photo sees its whole loop** (`.wholeLoop`, whose `LoopContext` has `requests` and `replies` too), so a loop of indexes is one search and one row per index. A photo that failed is not asked for again until another search or a restart.
- **Its API requests** carry `NetworkRequest.service` `unsplash`, which only built-in patches can set, and the Viewer adds `Authorization: Client-ID` only for `https://api.unsplash.com` (`Unsplash.signed`).
- **Pictures** come from `images.unsplash.com` only, kept by the host as `fetched:<request id>` (`ScriptReply.id`). Each photo shown is reported once to its `download_location`, as Unsplash's guidelines ask.
- **The key** is `AIKeys` account `unsplash`, in Settings > AI. The player refuses Unsplash requests (the key stays on the Mac).

### Poly Haven

- **Patches** (`PolyHaven.swift`, PaperEngine): **Poly Haven HDRI**, **Model** and **Texture** (`polyHavenHDRI`, `polyHavenModel`, `polyHavenTexture`: Search, Category, Index, Next, Resolution → Environment / Model / Texture, Name, Authors, Thumbnail, ID, Count, Loading, Error).
- **One listing a run.** Each fetches its type's whole listing (`/assets?type=…`, about a megabyte) once a run and searches it here, most downloaded first, since Poly Haven's search is rate limited. A loop of indexes is one listing (`.wholeLoop`).
- **A document keeps the listing its patches chose from** (`PolyHaven.listingAsset`, `web.polyhaven.list.<type>.json`, slimmed to what the patches read by `PolyHaven.slimmed`).
  - The host answers a listing request from the document's copy before anything else, whether or not it sends requests, so a patch chooses the same asset offline, on the phone and in a picture as when it was saved, and the files it names are then the document's too.
  - The newest listing fetched is kept on this device (`PolyHavenFiles.keepListing`) and copied in by `DocumentWebAssets` for any document with a Poly Haven patch that has none, so it is the one its patches just chose from.
  - A document's own is never replaced, so a later listing (download counts change daily) cannot change what an index picks in it.
- A host that sends no requests answers a Poly Haven thumbnail as not loaded, so Loading settles in a picture.
- **Output is only a name**: `polyhaven:<id>@<1k|2k|4k>` (`PolyHaven.Name`; ids are letters, digits, `_` and `-`, so one can be part of a file's name). The runtime never handles a file.
- **Requests** carry the service `polyhaven`, which every host (the player too: there is no key) sends itself, only as a GET to Poly Haven's hosts (redirects too: `PrototypeNetwork.send`'s `redirectsTo`), with the app's `User-Agent` (`PrototypeHost.polyHaven`, `PrototypeNetwork.appUserAgent`), as Poly Haven's terms ask. Prototypes and scripts still cannot set one.
- **Files are the host's**: `PolyHavenFiles` (PaperHost) reads an asset's `/files` listing and downloads what the use needs:
  - an HDRI's `.hdr`;
  - a texture's or model's color, `nor_gl` and `arm` JPGs;
  - a model's USD layer with the JPG and PNG pictures it includes, packed into one USDZ by `USDZPacker` (stored, 64-byte aligned), since assets are single files and Model I/O cannot read Poly Haven's EXR normal maps.
- **It refuses** anything not on Poly Haven's hosts (redirects included), larger than `mostFileBytes` (a download is cancelled as soon as it grows past what it should be), or not matching Poly Haven's MD5 and size.
- **Caching.** It asks again for a map the cache let go of (but not one Poly Haven does not have), marks a file used once a run so trimming lets go of what was used longest ago, and keeps each under its asset name in Caches/Tango/PolyHaven (2 GB, trimmed like `WebAssets`), posting `WebAssets.didArrive` per file so hosts draw again and the document keeps it.
- Files are handed to renderers by where they are, never held in memory. `SceneAssetClient.attach(to:)` gives a renderer `modelURL`, `environmentURL` and `textureFiles`: the document's asset, then this device's file, then (when the host fetches) a download.
- The renderer reports the `web.polyhaven.` names a scene drew, and `DocumentWebAssets` copies them (and those a scene's stored values name) in like fonts.
- **Credit.** Poly Haven asks to be credited: the Scene section's footer links "powered by Poly Haven" whenever a scene or graph uses it, and the patches' guide says so.

### Inspector, agents and catalogs

- **In the Inspector**: Font and Italic rows under Text, with a searchable list of every family (`FontPicker`); the Symbol row has an icon browser (`IconPicker`, Lucide drawn, Material by name). Both are in `AssetFields.swift`.
- **Agents** read "Icons, fonts and photos" in the reference (`AssistantPrompt.assets()`, generated from the catalogs; `assetsExample` is run by a test). Outside agents get a mapping from lucide-react, vector-icons, Jetpack icons, `.font(.custom…)` and expo-google-fonts in the sketch guide.
- **Catalogs**: `python3 -I scripts/update-catalogs.py` rewrites them from npm (lucide-static) and Google's metadata. Lucide's licence ships beside them.

### Tests

- `MediaAssetTests` (engine: paths, every Lucide icon in its box, names, fonts with the ABeeZee fixture in `Tests/Fixtures/fonts`, Unsplash's requests and key).
- `WebAssetTests` (editor: a document keeps and lets go of what it uses, with a fake Google; a scene's Poly Haven HDRI too).
- `PolyHavenTests` (engine: names, one listing a run searched here, loops, a refused listing and Next).
- `PolyHavenRequestTests` and `PolyHavenFilesTests` (host: only Poly Haven, the app's User-Agent; downloads checked, kept under asset names, a model packed into a USDZ Model I/O reads, a zip `unzip` accepts; a renderer finding the files once they arrive).

### Limits

- Material at one optical size and grade; no italic for SF Symbols or icons.
- A Google font on the Mac but not yet in a document draws in the system font in `papertool viewer`.
- A Material or Google file that only a script's text names is fetched again on a Mac without it until the Viewer has drawn it once.
- Unsplash's rate limit (50 an hour for a new app) is the person's to watch; the phone cannot search Unsplash.
- A Poly Haven patch's Loading covers only the listing and thumbnails, not the files a scene downloads (the Inspector says when one is on its way).
- Poly Haven's 8K and 16K files are refused; a scene with several Poly Haven models can add tens of megabytes to a document; the category lists are fixed in the app.

## Video views

Spec 7.7 (media layers: video). A view that plays a movie.

- **A stored kind** (`LayerKind.video`, `ViewType.video`), like Camera: it holds no views. Its properties are `video` (an asset's file name or an http(s) address), `contentMode` (Fill, Fit), `playing`, `loops`, `time`, `playbackRate`, `muted` and `volume`, plus the usual ones. `fill` is what shows around a picture that does not fill it (black).

### The playhead

- **The runtime owns the playhead** (`Runtime.advanceVideos`, after layout). Per repetition (`ResolvedLayer.Hit`):
  - a change to `time` jumps there;
  - a playing video advances by `dt × playbackRate` (the rate held to ±16, `Runtime.maxVideoRate`, which `VideoPlayer` keeps too, and a time that overflows made finite before it wraps);
  - at an end it wraps (`loops`) or stops there; played again after stopping, it starts from the other end.
- It writes `ResolvedLayer.playhead` (time, isPlaying). Only a moving video (or one that just reached an end) keeps `needsAnotherFrame` true; a paused one, a rate of 0 or an empty `video` costs nothing. `restart()` clears playheads.
- **The host says how long a video is**: `runtime.setVideoDuration(_:for:)`, by the `video` value; until then a video plays on with no end. `LayerRenderer.onVideoDuration` reports it, and `PrototypeHost` passes it on (the Viewer's and the player's alike). Durations survive `restart()`.
- **A video the host cannot load** (a missing asset, an address that is not a movie, a player that failed) is reported with `setVideoUnplayable` and stands still, so a typo costs no frames. A duration arriving later or `restart()` clears it.
- Times go to AVFoundation through `videoTime`, which clamps, since `CMTimeValue(Double)` traps.
- **Video Time** (`PatchKind.videoTime`) is how the playhead gets out, since view patches have no outputs. Attached to a video like View Size, it reports time, duration, progress, playing and an ended pulse as of the end of the frame before (`videoRows`). `DocumentStore.viewKind(for:)` says it fits only a video (Text Input only a text field); the outline's Touch menu, the Patch Library and `add_patch` go by it.

### Drawing

- **Drawing follows the playhead** (`LayerRenderer.showVideo`).
- **With `playsVideo` off** (the default: pictures, `papertool viewer`/`record`, the assistant's hidden runs, the gallery, the Canvas) each frame is the picture at exactly the playhead, made at once by `VideoStills` (AVAssetImageGenerator, cached), so it is the same every time. A web address shows a placeholder and nothing is fetched.
- **`ViewerView` turns `playsVideo` on only while its window is visible** (`syncVisibility`, by occlusion).
  - The same check stops the camera, microphone, location, clock, AI audio and keys of a Viewer out of sight, but not its display link: a covered Viewer, or one the panel's `hidesOnDeactivate` hid while another app is in front, goes on running the prototype, so the patch graph's live values still move.
  - Hiding the Viewer on purpose calls `setActive(false)`, which stops that too, and closing calls `stop()`.
- **While on**, a `VideoPlayer` (AVPlayer and AVPlayerItemVideoOutput) plays it with sound at the prototype's rate, seeking when it drifts more than a quarter second or the playhead jumps. Its frames go on the layer as IOSurfaces, so a recording made from the Viewer has them. A file at rest shows its still.
- The Canvas shows the frame its stored `time` names.

### Files and the example

- **Files**: an asset is bytes in memory and players read files, so `VideoFiles.url(for:assets:)` writes each one once to a temporary folder under a name from a hash of its bytes. The Inspector's Video row takes a typed address or Choose…, which copies a movie into the assets as `ImageField` does for pictures.
- **The example**: `Gallery` item `video` (Video Scrubbing) plays `Sunset.mov` from its file's assets (`VideoScrubbing.tango/assets/`), a four-second clip that `papertool sample-video` draws in code with frequent keyframes.

### Limits

No subtitles, picture-in-picture or sound in recordings; a video from the web plays only in the Viewer, and its length is unknown (so it never ends) in pictures; played backwards where AVPlayer cannot, the Viewer follows by seeking frame by frame; agents can name a web address but cannot add a file to the assets.

## Background blur

Spec 8 ("glass and material effects, background effects"). Any plain view can blur what is behind it.

- **A property**, `backgroundBlur` (points, 0 by default), of a view, a stack, a grid and a scroll view; in the Inspector under Appearance, and an input on the view's patch like any other. With a fill that is partly clear the view is a material.
- **Drawing** (`LayerRenderer.backdrop`, `drawBackdrop`): such a view has a layer under its children holding the blurred picture and, over it, the view's fill (the view's own layer has no background then).
  - After the frame's layers are in place and shader views that only read their own content are drawn, each blurring view (back to front, in the same pass as shaders that read what is behind them) takes a picture of the tree with itself and everything painted after it hidden: `CALayer.render(in:)` of the root, only where the view stands, at half size.
  - It blurs that with Core Image and shows it.
  - The picture is taken the way snapshots are, so it is the same in the Viewer, on the Canvas, in a recording and with no window.
- **Cost.** It is made again on every frame that is rendered and costs nothing while the prototype is idle (about 2 ms a frame for the two blurred bars and the glass tab bar of the `kit` example).
- **Scale.** The radius, and how far a shader reaches behind its view, are in the prototype's points: both are scaled by the zoom the view is shown at (`LayerRenderer.zoom(of:)`). A view that is not in the tree on screen (one inside a shader view) is given no picture.
- **Tests.** `BackgroundBlurTests` checks pixels: the right way up, in place off-center and partly off screen, the fill over the blur, and nothing in front of the view in its picture. A view tested must not stand the same distance from the top as from the bottom: the first version read the mirrored place, and every such test passed.
- Limits: the picture is of what is on the screen, so a view inside a shader view blurs nothing; a view in something turned or scaled blurs the box around itself; the blur of a container that is itself partly clear counts that container's opacity twice.

## 3D iPhone 18 Pro frame

Renders the iPhone 18 Pro hardware chassis (`PhoneFrameGeometry.swift`, `PhoneFrameRenderer.swift`, `Shaders/PhoneFrame.metal`) in true 3D so the Viewer can be tilted or rotated in 3D space (now via interactive orbit and in the future for gyroscope / device-motion simulation).

- **Procedural mesh (`PhoneFrameMesh.iPhone18Pro`):** Watertight, counter-clockwise multi-material mesh built once per process and shared by every Viewer cell: contoured Grade-5 Titanium perimeter rail swept around an Apple `.continuous` squircle perimeter, black Ceramic Shield display bezel, top earpiece micro-slit, five 3D side hardware buttons (Action, Volume Up/Down, Side/Power, recessed sapphire Camera Control), rear frosted matte glass, raised Pro camera plateau with triple sapphire lenses, LiDAR and flash, plus the calibrated Dynamic Island pill (`Redline.dynamicIsland`) and front TrueDepth lens.
- **Shaders (`Shaders/PhoneFrame.metal`):** Precompiled into `PaperRender`'s `default.metallib`. Shades with Cook-Torrance GGX PBR, brushed titanium micro-grain, procedural antenna bands and bottom USB-C / speaker perforations, studio softbox + grazing rim lighting tuned for **Natural Titanium** (Light mode) and **Black Titanium** (Dark mode), and a tilt-reactive cover-glass Fresnel sheen (0 opacity at straight-on `0°`). There is no drop shadow.
- **Depth-split compositing (`PhoneFrameSurface`):** Draws into two `IOSurface`-backed `CALayer`s (`backLayer` behind the screen for the full solid chassis; `frontLayer` above it for the Dynamic Island + tilt sheen, skipped entirely when straight-on with Dynamic Island off or when flipped past 90°). Both front parts lie in front of the screen, so the front pass needs no depth of the screen's. Because both layers display `IOSurface`s, idle GPU cost is 0.
  - **Memory.** Every draw is synchronous (it must land in the same `CATransaction` as the screen's transform), so two surfaces a layer are enough, and the front ones are made only the first time something is drawn in front. The 4× MSAA colour and depth targets are memoryless on Apple GPUs: resolved into the surface and never stored. `release()` lets go of everything when a cell loses the frame.
  - **Pictures.** `cacheDisplay` leaves out IOSurface contents and the screen's 3D transform, so `ViewerDeckPicture` hides framed Viewers while it caches the row, then has each cell draw its back layer, its screen (warped with Core Image when tilted) and its front layer itself (`ViewerDeckCell.renderComposite`).
- **Shared projection (`PhoneFrameProjection`):** Generates matching Metal `viewProjection` (`simd_float4x4`), Core Animation `CATransform3D` (`m34 = -1 / cameraDistance`), and ray-plane `unprojectToScreen` so tilted touch input and live screen pixels stay locked to sub-pixel precision. Auto-fits rotated 3D bounds inside the stage rect so corners never clip: `scale` shrinks as the phone turns, while `flatScale` and `screenFrameInStage` stay what they are straight on. The screen is laid out at its flat size and `screenTransform3D` does the shrinking, so tilting never resizes the prototype; `unprojectToScreen` answers in the flat screen's points.
- **Tests:** `PhoneFrameTests` (compiled shaders, mesh soundness/bounds, exact Metal-vs-CoreAnimation projection equivalence, ray-plane unprojection round-trip, deterministic Natural/Black Titanium pixel output, front surfaces made only when needed and released).

## Gotchas

- A view that clips and also has a shadow clips in an inner layer (`LayerRenderer.contentHost`), because clipping its own layer would cut the shadow off.
- Metal does not pick between `max(float, int)` overloads: shader code needs `max(x, 1.0)`. The agent reference says so; any gallery shader that breaks this fails `everyShaderInTheGalleryCompiles`.
- `CARenderer` only sees layer changes after `CATransaction.flush()`, and it must share the command queue (`kCARendererMetalCommandQueue`) with the pass that reads its texture.
- A layer shows a new IOSurface only when given a different one, so shader and scene views normally draw into three in turn (`SurfaceRing`, `ShaderRenderer.swift`). Overlapping scene previews allocate a fourth surface on demand to protect both recent presentations while two frames are in flight.
  - The main actor presents successful completions in order. The displayed surface and all pending surfaces stay reserved. A failed command leaves the last good surface on screen. Its queued dependents drain without presentation. The next scene draw rebuilds the top-level acceleration structure and bindings and starts new shadow, refinement and temporal histories.
  - `LayerRenderer.finishGPUWork` shows what is still in flight before a picture is taken.
  - With two surfaces, live frames could be shown unfinished and drawn into while still on screen.

Mirrors of unchanged plain view and ellipse subtrees reuse their last bitmap at the same scale. Media, shaders and other dynamic content are captured afresh, with a shared GPU wait. A source containing effects is drawn with empty mirror destinations before capture, then shaders and backdrops see the finished mirrors. Missing, zero-sized or over-budget sources leave their destinations clear. The capture limit is shared in first-use order.

Image Info checks the host on every tick. The host wakes on picture arrival, so missing assets need no polling loop. Decoded assets and retained pictures keep the same image identity until replacement or eviction. Only file-style names conventionally carry the scale suffix.

For a mirror containing effects the renderer draws the source effects first, including the earlier passes needed for backdrop readers. Those passes can run twice in that frame. Other effects run once. Plain subtree cache entries use a bottom-up fingerprint. The renderer logs a change in the count of skipped sources. Repeated Image Info lookups for the same name share one host query per tick.

PrototypeHost.answer retains a fetched image before waking the host. AI delivery also wakes it. Completing a Snapshot sets needsFrame for its next output. The 128 most recently used metadata samples track the identity of pictures held by the asset, camera and retained-picture caches. Eviction, a new camera frame or replacement under the same name can require resampling.
