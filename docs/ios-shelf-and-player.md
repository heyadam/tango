# The iOS shelf and the device player

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

Contents:

- [The iOS shelf](#the-ios-shelf)
- [Holding the shelf against real SwiftUI](#holding-the-shelf-against-real-swiftui)
- [The device player](#the-device-player)
- [Play on iPhone: the live link](#play-on-iphone-the-live-link)
- [Conventions](#conventions)
- [Gotchas](#gotchas)

## The iOS shelf

Spec 7.3 ("familiar iOS … interface elements"). The system's controls, bars, rows and presentations, ready to drop in, so nobody rebuilds a switch to try an idea.

### Why replicas and not UIKit

UIKit cannot draw inside a macOS app, and every pixel of a prototype has to be the same in a picture as in the Viewer, so these are replicas made of views and patches.

A view drawn by Apple's own code was tried as a spike and is not built:

- A bare Mac Catalyst process with no window does build real UIKit controls and draw them in about 10 ms, in the iPad idiom.
- But `CALayer.render(in:)` leaves out what iOS 26 draws with glass (knobs come out square; a stepper, a navigation bar and a search field's body are missing), and `drawHierarchy` throws without an app and a window.
- So the real thing needs a helper app with a real window whose pixels come back from the window server: late, and not the same in a picture as in the Viewer. That is a device player's job more than a painter's.

### Components and templates

- **A component** (`ComponentDefinition`, in `ComponentLibrary.iOS`) is a control with inputs and outputs.
- **A template** (`ViewTemplate`, in `ComponentLibrary.templates`) is a container that holds a person's own views, which a component cannot: a tree of plain views, the patches that run it (their `home` is inside its root), and the ports its root publishes. `store.insertTemplate` copies it in under new ids through `Clipboard.insert`, as a paste does.
- `ComponentLibrary.groups` (Controls, Bars, Lists, Presentations, Materials) is the order both are listed in.

### What is on it

- **Controls**: Button (Style: Filled, Tinted, Gray, Plain), Toggle, Slider (Minimum, Maximum), Stepper (Value, Minimum, Maximum, Step), Segmented Control, Text Field, Search Field, Menu Button, Progress Bar, Activity Indicator, Page Control.
- **Bars**: Status Bar, Navigation Bar (glass buttons for Back and an Action, no bar behind them), Large Title Bar (Scroll Offset), Tab Bar (a floating capsule of glass as wide as its tabs; Floating off makes it a flat bar), Toolbar (round glass buttons), Home Indicator.
- **Lists**: List Row (Subtitle, Symbol, Accessory: Chevron, None, Checkmark, Switch; Separator), Swipe Actions Row; templates List Section (Header and Footer, each with a Shows switch, the footer hidden to begin with) and Form.
- **Presentations**: Alert, Action Sheet (a card in the middle; a tap outside cancels), Context Menu, Keyboard (a picture: typing still comes from the Mac); templates Sheet and Photo Picker. Photo Picker includes a Choose Photo button wired to Photo Library and publishes Choose, Dark, Select Multiple, Preview Photos, Photo, Photos and Selected. On Mac the sheet slides up inside the phone frame and can be dragged down to dismiss. The framed viewer faces forward while the sheet is open so its controls track the pointer, then resumes its current tilt. In the Mac sheet, drag, scroll the mouse wheel, or use the trackpad to browse Photos and Collections. The content scrolls behind both rows of floating controls, with black labels on pale glass in light appearance and white labels on darker glass in dark appearance. Album rows scroll horizontally. The Photos grid opens with a provisional page of up to 60 recent captures, preferably from Recently Saved. It reorders when the date-added index of the whole library is ready, so an older photo saved today can move to the top. The in-frame picker loads display-sized copies of confirmed photos in order, with a 4,096-pixel longest edge and a 16 MiB per-image storage limit. Pinned album names load alongside the Photos index. Collections shows regular albums in batches, looks up covers as cards come into view, and fetches a full album when it opens. Viewer windows reuse the library results and a bounded in-memory thumbnail cache until Photos or access permissions change. Closing the last picker cancels unfinished library scans and keeps completed results for the next opening. Preview Photos adds a Prototype album in Collections. On iPhone it opens the native Photos picker with the configured selection mode. In Play on iPhone, paired viewers that advertise the photoSheet feature mirror opening, confirming and dismissing the sheet for the same live prototype. If two viewers open the picker at once, the first request received by the Mac stays open. Each viewer browses its own library. When both peers advertise photoSelection, confirming sends upright, display-sized copies over the paired link. The receiving Photo Library patch publishes its ordered Photos array and Selected pulse together. Cancelling keeps the previous selection. The images live in temporary viewer storage.
- **Materials**: template Glass, a pane of Liquid Glass to put anything on (see [Liquid Glass](#liquid-glass)).

### Files

[Tango iOS](https://github.com/heyadam/tango-ios) is the source for controls and templates. The [bundled snapshot](../Sources/PaperGallery/DesignSystems/iOS.snapshot) supplies the player, offline startup, tools and tests. The Mac editor also follows the official main branch when automatic sync is enabled. See [Design system libraries](design-system-components-plan.md) for authoring and update behavior. `Sources/PaperGallery/Library/ComponentLibrary.swift` reads groups and projects editable template subtrees into `ViewTemplate`. The builder helpers, `Lists.swift`, `SystemStyle.swift`, `Glass.swift`, `ReferenceCase` and `ReferenceMotion` support tests and the SwiftUI comparison rig.

### Refreshing the offline snapshot

Edit `iOS.tangolibrary` in [heyadam/tango-ios](https://github.com/heyadam/tango-ios). After reviewing the upstream diff, run these commands in Tango with the full commit SHA.

```sh
swift run papertool snapshot-ios <40-character-commit-sha>
swift test --filter 'LibraryIDTests|DesignSystemTests|LibraryQATests|LibraryTemplateTests'
```

The refresh command fetches that commit in a temporary checkout, validates the library ID and checks that compression preserves the document and assets. Commit both `iOS.snapshot` (a zlib-compressed Tango archive) and [iOS.json](../Sources/PaperGallery/DesignSystems/iOS.json) (the source commit and SHA-256 checksum). Review changes with the two commit IDs at `https://github.com/heyadam/tango-ios/compare/OLD...NEW`. Normal builds and offline tests use the committed files directly.

### Tokens and measures

The iOS package stores each control’s colors and measures in its views and patches. `SystemStyle` supplies reference colors in both appearances (`Dynamic`), text styles and measures for the comparison rig.

The measures were taken from a phone: a screenshot of Settings on an iPhone 17 Pro with iOS 26 (402 × 874 points), read pixel by pixel beside a picture of the `kit` example at the same scale until the two agreed to about a point.

- A status bar is 62 points.
- A row's content stood 20 in, its symbol a 28-point tile 17 in with the text at 58, a chevron ending 22 from the edge and a switch 18. (The rows are now SwiftUI's, from the simulator: see [What the stills found](#what-the-stills-found).)
- A switch is 63 × 28 with a 37 × 24 knob.
- The line between rows is a point thick, from the text to 20 short of the edge.
- A grouped section has 26-point corners, 16-point margins, and 35 points to the next (46 with one line of footer).
- That phone's text was one size down from the default (body 15, rows of 50). The text styles here are the default ones and a row is 52, which is inferred from the line height and not measured.
- Colors were not matched: the two pictures' color spaces differ.

### Ids never change

A document stores a component's id and the ids of the ports it cables (the Component Input and Output patches).

- Keep the definition and its Component Input and Output patches when editing the source in `tango-ios`. Their IDs are stored in the component files. A rename preserves the existing ID.
- `Tests/Fixtures/library/ids.json` holds every id that has shipped, and `LibraryIDTests` fails if one moves. Record new ones with `TANGO_LIBRARY_IDS_OUT=1 swift test --filter LibraryIDTests`.
- A document keeps its adopted copy until the designer applies a reviewed update.

### How the pieces behave

- **Dark is an input, not the Mac's appearance.** What a person draws around a control has fixed colors, so a control that followed the Mac would turn dark alone on a light screen, and only in the Viewer. Every component has a `Dark` input; the List Section and the Sheet publish one. Cable Device Info's Dark Mode in to follow the device.
- **Placement** (`ComponentDefinition.Placement`, optional, and on a template):
  - `top` and `bottom` give a new use the screen's width at that edge, against the bars already there (`store.barEdge`: a navigation bar lands under the status bar).
  - `fill` covers the screen (Alert, Action Sheet, Sheet).
  - `bottomOverlay` lies along the bottom over whatever is there and takes no room from the bars (the Home Indicator, which a Tab Bar's 21 points of clear room are for).
  - A place that was asked for is kept.
- **A section's captions are the text views' own words**, published as they are, so the Canvas shows what the Viewer does; whether each shows is its row's `visible`, published too. The footer's row is 4 points high with its words reaching past it: that makes the space after a section right both with a footer and without, with nothing to compute.
- **A template's port must not be named like a view's own input** (the Sheet's is "Sheet Height"): both are on one patch and found by name. `LibraryTemplateTests` holds that.
- **A chosen segment or tab is one pill that slides**, measured against iOS 26's motion (see [Motion](#motion)). A Segmented Control's segments and a Tab Bar's tabs keep their own fill and Pill, clear now, because the loop into a segment's fill is what repeats it and the patches keep their ids.
- **Presentations** use a `Presented` input, a `Present` pulse, a Switch that remembers and a spring from 0 to 1, with the root's `visible` off while nothing of it shows, so what is behind it is touched again. Each dismisses itself and says so (`Dismissed`, `Chosen`, `Showing`).
- **Bars are glass, not slabs**, as on iOS 26: the buttons of a Navigation Bar and a Toolbar are glass over the content, and only the Large Title Bar has a material (`SystemStyle.bar` with Background Blur), which comes in as its title collapses.
- **Patches the shelf needed**, which anyone can use: Counter has Step, Minimum, Maximum and Start (limits count when Minimum is below Maximum); Switch has Starts On; Loop Option Switch has a Picked output (also for the copy already picked); Either joins two pulses; Gate lets a pulse through while a condition is on.

### Liquid Glass

Liquid Glass is a shader (`SystemStyle.glassShader`, `Library/Glass.swift`), fitted to iOS 26's own glass (see [The glass cases](#the-glass-cases)). Over `behind`, in linear light:

- a wide blur (Blur, 24 points) with a share of what is behind still sharp (Detail, 0.3),
- seen through a lens at the rim that shows what is further in (Refraction 25 over a Rim of 19),
- under a light veil (Tint, white at 0.275),
- then made more vivid on the stored values (Vibrancy, 2) so color comes through the veil;
- light catches the edge (Shine), and the views inside are drawn on top.

Using it:

- Radius must be the view's corner radius. `ComponentLibrary.glass(…)` makes such a view.
- The shelf's glass (the Tab Bar, the Navigation Bar's and Toolbar's buttons) uses the shader's own numbers: `SystemStyle.glassRefraction`, `glassShine` and `glassTint` are written into it, so they cannot drift apart.
- The Tab Bar floats unless Floating is turned off (flat against the edge, no lens and no light).
- The Glass template under Materials is a pane of it to put anything on. It is also the first of the shader recipes agents are shown.
- 128 samples a pixel: it costs more than a plain view while it is drawn, nothing at rest.

### In the editor and for agents

- **The interface**: the Patch Library lists the shelf (`LibraryItem.component`, `.template`, category `.shelf`), in its groups, with a picture of each (`LibraryPreview`, made once from a hidden run). The toolbar's Components menu and the Component menu have the same groups. Extension shelves are listed there too.
- **Agents**: `insert_component` as before; `insert_template {template, name?, parent?, properties?, ref?}`; `set_inputs` on a view that publishes inputs sets those by name. The reference lists every component and template with its ports, and the sketch guide maps SwiftUI and React Native controls to them.

### Text measuring

- **Text of several lines is measured as tall as all its lines**, leading included (`TextMeasurer.measure`). The size Core Text suggests leaves the last line's leading off, and a `CATextLayer` given only that drops the last line and runs its words off the edge of the one before. One line is measured as before. `TextMeasurerTests` draws it as the renderer does.
- **Text is measured at the weight it is drawn with** (`TextMeasurer.weightTrait`, the renderer's nine steps); before, medium and semibold were measured as regular and bold.

### Testing and looking at the shelf

- **`LibraryQATests`** is where a way the shelf went wrong is written down:
  - every component with odd inputs (empty and endless text, numbers at a billion, every choice and one that is not a choice) and odd sizes under a wandering finger, which must stay finite, come to rest and never take seconds to play (a Page Control asked for a billion pages did; it now shows thirty at most);
  - saving and reading; undo; copies of a template; the selected screen; and the names agents find ports by.
  - `TANGO_LIBRARY_QA_FULL=1` runs every odd input, about a minute; one in eight run otherwise.
- **Pictures**: `TANGO_LIBRARY_PICTURES_OUT=<folder> swift test --filter everyShelfItemHasAPictureForThePatchLibrary` writes a picture of every item; `swift run papertool viewer kit out.png` shows them together.

### Limits

- The glass is a look, not Apple's: no light that moves with the device, no merging of two panes that touch, no lifting under a finger.
- Alerts and menus are opaque, and a sheet's glass is a translucent fill with Background Blur, not the shader.
- The keyboard's keys do nothing, and a tap on it takes focus from the field as any tap elsewhere does.
- A Menu Button's menu and a Context Menu are drawn in their place in the tree, so a later sibling can cover them.
- An existing component updates only through review. Templates remain editable copies.
- No Button sizes, date or wheel pickers, or search bar with Cancel.

## Holding the shelf against real SwiftUI

A rig that says, in points and in red, how each component differs from the real thing. Not in the product spec.

```bash
Reference/run.sh                 # every case: build the reference app, take its pictures, compare
Reference/run.sh tab-bar alert   # only these
REFERENCE_KEEP=1 Reference/run.sh tab-bar   # compare again with the pictures already taken (after changing ours)
REFERENCE_DARK=1 Reference/run.sh            # the same in dark appearance: shots-dark, redline-dark
REFERENCE_MOTION=1 Reference/run.sh          # the moving cases: recordings in motion, the report in motion-redline
REFERENCE_DEVICE=<udid> Reference/run.sh     # another simulator (the newest iPhone 17 Pro otherwise)
```

Everything goes to `build/reference`; the stills' report is `build/reference/redline/report.md`.

### How it works

- **The real side** is `Reference/ReferenceApp.swift`: one SwiftUI screen per case.
  - It is compiled straight with `swiftc` for the iOS Simulator (no Xcode project), installed on an iPhone 17 Pro simulator (402 × 874, as the shelf is drawn for) in light appearance at the default text size, and opened case by case with `simctl launch … -case <id>`; `simctl io screenshot` takes each picture.
  - A control alone stands with its corner at (20, 100) on the gray of Settings.
  - The simulator composites real iOS, so this is true Liquid Glass.
- **Our side** is `ReferenceCase.all` (`Library/ReferenceCases.swift`): for each id, a document that should look the same and the part of the screen to compare. A new case needs an entry in both, under one id; no test checks that the two lists agree.
- **The comparison** is `Redline` (PaperEditor; pure functions on pixels, with no tests of their own: the rig is run by hand). It finds:
  - the box round each one's content, and how far ours is off in x, y, width and height;
  - where each has edges along the lines through its middle;
  - the share of pixels that differ;
  - and draws the real thing, ours, and the real thing washed out with what differs in red.
  
  `papertool redline <pictures> <out>` writes them and `report.md` (`papertool redline-motion` for the moving cases); `<out>/ours/` has our whole pictures, to measure with anything else.
- **Reading it**: a size off by a point or more is a real difference. The share of pixels that differ is small for a control alone on a whole strip of screen, so read it against the same case before a change, not against other cases. Colors differ a little everywhere (the simulator's blue is the newer system blue).

### What the stills found

Every case is within a point or two, most within half a point, with about 1% of pixels differing or less (the list, 1.6%, is mostly the Dynamic Island). The Toggle, Text Field, Progress Bar, Activity Indicator, Alert and Action Sheet are exact.

Rebuilt from it:

- **Tab Bar**: a capsule as wide as its tabs, 86 points each, 62 high, 21 above the bottom, nearly clear glass with a hairline and a faint shadow.
- **Slider**: a 6-point track and the switch's pill for a knob.
- **Text Field**: white with a hairline, 34 high.
- **Alert**: a gray card 320 wide with two gray capsules, neither tinted.
- **Action Sheet**: a card of glass 240 wide in the middle of the screen with no Cancel, as a confirmation dialog is on iOS 26.
- **Navigation Bar and Toolbar**: no bar at all; glass buttons, their words and symbols the color of text.
- **Large Title Bar**: draws nothing until its title has gone into the row.
- **Search Field**: 44 high, as `.searchable` draws it under a large title, the glyph the color of text; that case compares it there, not alone.
- **Activity Indicator**: 20 points, UIKit's medium.
- **Sheet**: iOS 26 floats a sheet that is not full height: 8 points in from the sides and the bottom, glass over the dim, top corners 36, a 56 × 4 grabber.
- **Keyboard**: iOS 26's: a panel with corners of 26, a strip of suggestions, white keys 43 high, capitals, the emoji and dictation buttons under the last row.
- **The status bar's places.**
- **List rows**: 52 points with the content 16 in, as a SwiftUI `List` has it (Settings stands it 20 in).
- `SystemStyle.glassTint` is only a shade lighter than what is behind, as the real glass is.

Where the two still differ, and why:

- the Dynamic Island, soft shadows, and the simulator's newer blue;
- the Sheet's bottom corners (53 on the phone, following its own; a view has one radius, so ours are 36);
- the hairlines round glass (outside its edge there, inside ours);
- a few symbols drawn a point larger or smaller than Apple draws them at the same size (the tab bar's person, the keyboard's Delete and Return).
- The Activity Indicator's picture is taken mid-turn, so which spoke is darkest differs.
- The list case draws Settings' tiles in SwiftUI (`Tile`), since a bare `Label` has none.

### The glass cases

`glass-checker`, `glass-stripes` and `glass-circle` put a pane of `.glassEffect(.regular)` over a checkerboard of black and white and over stripes of pure red, green, blue and yellow (pure, so neither side's color space changes them). Ours, with the shader's own inputs, sits over the same backdrop drawn by a shader view.

- `papertool glassfit <shots> name=start:step …` searches the shader's inputs (and `tintLevel`, `tintAlpha`) for the least mean difference over the panes, `Redline.glassError`. A run takes a minute or two.
- What it found: the real glass mixes light in linear terms (a checkerboard comes out 195 and 224, which is 72% wide blur and 28% sharp under a 29% veil, in linear light), keeps color vivid under the veil, and its lens bends what is further in.
- The mean difference went from 17.9 (of 255) to 5.6, and pixels that differ from 26%, 45% and 18% to under 1%, 3.4% and under 1%.
- What is left: the real glass's thin dark rim and its own soft shadow, and the stripes' colors at their purest.

### Dark appearance

`REFERENCE_DARK=1` takes the simulator's pictures in dark, and ours are `ReferenceCase.makeDark()`: each case with every component's Dark input on, a template's Dark value on, the grouped background dark and glass given its dark tint (`papertool redline … --dark`, `glassfit … --dark`).

- Every case holds in both, within 1.6% of pixels, but the stripes under glass in dark (10.8%: dark glass keeps color deeper than one Vibrancy for both appearances gives).
- What dark found: the glass's dark tint (gray 0.174 at 0.655, the gray real dark glass lifts black to), the selected tab's pill near black, a stepper's body near black (`SystemStyle.stepperFill`, not the gray of a track), and the keyboard's board and keys (32 and 68 gray, every key alike).

### Motion

`ReferenceMotion` (`Library/ReferenceMotions.swift`) and `RedlineMotion.swift` compare a toggle turning on, a segmented control and a tab bar choosing, a sheet, an alert and an action sheet coming up, a push and a full-screen cover (our Modal). `REFERENCE_DARK` works with it.

How it records:

- The reference app's `MotionCase` makes each change from code 5 seconds after it opens (the simulator takes no taps from a script), while `simctl io recordVideo` records the screen.
- Ours is the same document at rest, tapped where `tap` says (a presentation has a screen-sized Trigger view whose Tap sets it going), with a picture every sixtieth of a second.
- A recording holds a frame only when the screen changed, so `Redline.clip(ofVideo:)` holds each frame until the next, starts at the frame held longest (the case at rest, not the launch) and ends at the last change: the recording must outlast the motion.

How it measures (each side against itself):

- Progress is each frame's change from the first, projected on the whole change to the last (so a color that differs everywhere does not count), and time 0 is where it passed 5%.
- A `Track` is a line along which the first edge is found in every frame (a knob, a sheet's top, a pushed screen's edge). Progress cannot show a slide overshooting (a box past its end is only unlike its last frame); the tracks do.
- The report gives half way, 90%, settled (within 2%), overshoot and how far apart the curves are, with a filmstrip, a chart per measure and a CSV.

What it found, and what was changed for it (light):

- The sheet (1.1%) and the alert (1.7%) already moved as the real ones do.
- **Segmented control and tab bar**: the segmented control faded its chosen segment and the tab bar switched its pill at once; on iOS 26 one pill slides and stretches toward the new choice. Both now have one, from 10.1% and 17.8% to 4.6% and 4.1%. The sliding animation works as follows.
  - each edge follows a quick and a slow spring and takes the one further out, so the edge in front leads either way;
  - it reads the copies' frame outputs;
  - until the first choice its springs follow at once, so nothing slides in as the control appears;
  - it says how much of each copy the pill covers, which turns a tab's tint and a segment's bold as the pill comes over them.
- **Toggle**: the track fills more slowly than its knob slides (its own spring, 0.45): 12.4% to 5.3%.
- **Push and Modal** settled in 400 ms where the real ones take 260 to 300: `Navigation.defaultResponse` is 0.33 (was 0.45): 8.3% to 3.8% and 3.9% to 1.1%. The real push starts faster than our critically damped spring.
- **Action sheet**: the real one appeared within a frame in two recordings; ours fades in over half a second and was left so, until a recording made another way says otherwise.

### Quirks of the simulator's pictures

- **The Dynamic Island** is in some of the simulator's pictures and not others, and the shelf draws none: `Redline.dynamicIsland` is left out of every comparison.
- **A picture of the simulator has a few black pixels in its very corner**; `Redline.content` leaves them out, or every region that starts at the top of the screen measures to the corner.

### Not compared, and limits

- Not compared yet: the Context Menu and the Swipe Actions Row (they need a long press and a swipe, which `simctl` cannot send), and the Home Indicator.
- The keyboard case needs the simulator's hardware keyboard disconnected (I/O > Keyboard), as it is by default.
- Still pictures only, apart from the motion cases; a picture of the simulator has no home indicator; the status bar's glyphs are Apple's own and not SF Symbols.
- Each capture waits 4.5 seconds for the launch screen to go, so a full run takes over a minute.

## The device player

Spec 7.9 (a companion player; device mirroring). An iOS app that runs prototypes with the same engine and renderer, under real fingers: the gallery's examples, and the prototype in the Mac's front window, live, as it is edited. What the Mac sent is kept and plays later with no Mac.

### Running a prototype on the phone

Hold three fingers or shake the simulator to open the player menu. **Show GPU Timing** displays the [compact readout](rendering.md#gpu-timing) without intercepting touches. **3D Debug Views…** selects a [diagnostic display](renderer-debugger.md) with a legend. **Normal Rendering** exits that display. Hide timing and return to normal to stop sampling. The simulator uses single-sample raster rendering because it cannot resolve multisampled depth. Physical devices use four samples. Traced local shadows and [MetalFX temporal previews](rendering.md#weather-and-temporal-previews) require a supported device.

- **The phone runs the real thing**, not a stream of pictures: `PrototypeHost` (PaperHost) with a `Runtime` and a `LayerRenderer`, in `PlayerView`, the player's one UIKit view.
  - The Mac's Viewer and `ViewerSnapshot` run on the same host, so what the phone and the Mac do with a prototype is one piece of code. The Mac adds its own through the host's hooks (`handlesAI`, `forwardsRequest`, `assetSource`, `usesWebAsset`), which the player leaves nil.
  - It forwards every `UITouch` as `touchBegan(id:)`… (the lowest number no finger has, so one finger is finger 0).
  - It runs a `CADisplayLink` at up to 120 Hz that rests when `needsAnotherFrame` is false. Its target is a small `Ticker` that holds the view weakly, so the link does not keep the view alive.
  - It plays video while it is in a window.
- **The screen is fitted** to the phone with `Viewport.fit`, filling it; a phone of another shape shows black beside it. `PrototypeHost.step` fits it again when an edit changes the device's size, since the view's own bounds do not change then.
- **Only what is on screen, in an app that is in front, runs.** `PlayerView` sets `PrototypeHost.isOnScreen` as it enters and leaves a window and as the scene stops being `.active` (`PlayerView.isActive`, from `scenePhase`). Going off screen:
  - stops video and on-device speech (`AppleIntelligence.quiet`),
  - pauses the display link,
  - lifts fingers that were down and keys held down, and puts the keyboard away,
  - so the live prototype the store keeps after Close is never heard over another.
- **A host that is done with is stopped** (`PrototypeHost.stop`, `isStopped`): the store's live one when another prototype replaces it, the Mac closes it or the phone unpairs (`PlayerStore.live`'s `didSet`); an example or a kept one when its cover closes or something else comes up (`PlayerRoot.show`).
- **Every touch is the prototype's.** The status bar is hidden and the system's edge gestures are deferred, so a prototype's own swipe back works. Three fingers held down bring up the player's bar (Design…, Restart, Close). The simulator cannot hold three fingers down, so in a simulator build a shake does it instead (Device > Shake, ⌃⌘Z, or `xcrun simctl spawn <device> notifyutil -p com.apple.UIKit.SimulatorShake`), and the hint and the footer say so; a shake reaches the player only while it is first responder, not with the design sheet's field focused. The player is resizable (no `UIRequiresFullScreen`, which iOS 27 ignores) though portrait only: the prototype is fitted to whatever window it gets, split view and an iPhone Duo's two screens included. Since nothing on screen shows the way out, `MenuHint` says it: a card in the middle over a dim, a moment after each prototype opens, gone after three seconds and never taking a touch. It stops once the gesture has been used twice (`menuGestureUses`), and it is not shown over an open design sheet or with `-example`, so `player-shots.sh` does not catch it. The list's first footer says it too.

### Device services

`PlayerDevice` gives the prototype:

- the system photo picker, opened by the Photo Library patch. The person selects one or more images and the patch receives their ordered references on this device;
- haptics (`UIImpactFeedbackGenerator`, `UISelectionFeedbackGenerator` for Alignment);
- sound: an imported audio file plays at the patch's volume. Built-in sounds use the nearest iOS system sound to the Mac's name, at the ringer's volume (the patch's Volume is not heard, and a silenced phone plays none);
- the clock;
- the appearance: the phone's name, dark mode (reported again when it changes) and its scale;
- the camera (`PlayerCamera`): the back camera's live picture in Camera views (`LayerRenderer.cameraLayerProvider`), and photos from the Camera patch, upright, kept by the host's `PictureStore` (`keepPhoto`, the last five) so a live prototype closed and opened again, a new view on the same host, still shows them. Available turns on only once the session runs, and off while it is interrupted or failed; Take Photo does nothing until then, since AVFoundation stops the app when asked for a photo with no live picture. The phone asks for the camera the first time a prototype shows one; the purpose string in `project.yml` names both uses. A phone with no camera (the simulator) does not offer it, and Camera views show their glyph.
- motion (`PlayerDevice.phoneMotion`, Core Motion's device motion at 60 Hz, which needs no permission) for the Device Motion patch: the tilt is counted from how the phone was held when the prototype began, in its own axes as it was then (`motionAngles`), so a phone held tipped back reads 0 until it moves. Core Motion's attitude matrix is read whichever way round it is, by which way turns the reference frame's down into the gravity the phone feels (`attitudeMapsWorldToDevice`). The simulator has no motion sensors, so there the patch says it is unavailable.

On-device Speak plays through PaperHost’s `SpeechPlayback` and exposes the same [audio readings](voice-design.md#read-the-audio) as the Mac. Stopping speech releases its audio session after the last voice ends.

They run only while the prototype is showing. Not on the phone: the microphone and location, whose patches say they are unavailable. The Mac's `DeviceServices` has them. `PlayerDeviceTests` hold the clock, what starts and the effects, with the iOS parts handed in as closures.

### The keyboard

`PlayerView` is a `UIKeyInput`.

- It is first responder whenever it is showing, so a hardware keyboard's keys reach it (UIKit sends presses only up from the first responder).
- The on-screen keyboard follows a text field's focus (`Runtime.isEditingText`, checked after every frame) by switching `inputView` between the system keyboard and an empty view. Focus is taken back only when a field gains it, so a sheet's own field above the player keeps it.
- Typed text is `.text`, Delete `.deleteBackward`, Return `.submit`. No autocorrection or predictions: the caret is always at the end, as on the Mac.
- A hardware keyboard's keys reach Keyboard patches (`pressesBegan`, named as the Mac's Viewer names them) while no field has focus.
- The keyboard covers the bottom of the prototype; nothing moves it up.

### The app around it

- **One thing plays at a time**, in one full-screen cover (`Playing`): an example, a kept prototype, or what the Mac sends.
  - Another prototype from the Mac comes up over whatever is playing; an edit to the one already sent does not, so once closed it stays closed and its row under Your Mac brings it back.
  - The phone does not sleep while something plays (`isIdleTimerDisabled` follows `playing != nil` in `PlayerRoot`, not the cover's content, which is made again when one prototype replaces another).
  - A prototype that arrives while the pairing sheet is up plays from the sheet's `onDismiss`: a cover presented while a sheet is still going is dropped by UIKit.
  - A file that cannot be opened says so in an alert over whatever is up, and the list's footer shows both the link's notice and the library's problem.
- **Pairing by camera**: `CodeScanner` (`PlayerCamera.swift`) is an `AVCaptureSession` with a metadata output for QR codes and its own preview layer, shown once `CameraAccess.ask` says the camera may be used (it asks only while the answer is not known). It starts its session once it is in a window, and says what went wrong a turn later, never while SwiftUI is making it; a session that fails to start or stops with an error (`SessionWatch`) says so too. VisionKit's `DataScannerViewController` was here before and showed a black picture on a real iPhone. Where it cannot scan (no camera, the camera refused, or the session could not be made), the pairing sheet takes the code's text pasted instead, and a refused camera gets a button to Settings.
- **The window's size** goes to the Mac in `hello` from the scene's geometry (`PlayerStore.screen`, set by `onGeometryChange`), not from `UIScreen.main` once at launch.
- **Shared prototypes** travel as one file, a `.tangoz` (`com.tango.prototype`, conforming to `public.data`; exported by the Mac app, imported by the player): a zip of the package's `document.json`, `assets/<name>` and `extensions/<id>/<path>`, every entry stored, not compressed, so any unzip reads it and nothing needs inflate (`DocumentPackage.archived()` and `init(archive:)`, `PackageArchive.swift` in `PaperModel`). A package is a folder, which does not survive a download or AirDrop well. Share on the Mac makes one ("On the Mac", below).
  - The file is untrusted, and reading it refuses: compressed, encrypted or zip64 entries; names with `..`, `.`, an empty part, a leading `/`, a backslash or a control character; the same name twice (case ignored); symbolic links; sizes that do not fit the file; files whose bytes overlap (each local header must start at or after the end of the file before it, so a small zip cannot read as many copies of one blob); more than 4,000 files besides the document (`archiveMostFiles`, as the link's `Update.mostFiles`); more than 1 GiB in all (`archiveMostBytes`, as `LinkInbox.mostBytes`) on the Mac, or 256 MB on the phone (`PlayerLibrary.mostArchiveBytes`, passed to `init(archive:mostBytes:)`: reading holds the file and a copy of each entry at once, and iOS ends an app that takes much more), added up from the directory before a byte is copied. Writing names two files that differ only in their capitals (`ArchiveError.namesDifferOnlyByCase`), which reading would refuse as one name twice. A file is refused by its size before it is read (`mostArchiveFileSize`), on the phone and on the Mac. Every entry's CRC-32 is checked where it lies, and only then copied, and the document is decoded as a package's is. Entries it does not know (`__MACOSX/`, folders) are passed over; an extension copy over `PaperExtension`'s limits is left out, as from a folder.
  - **On the phone**, `PlayerLibrary.add(fileAt:)` takes a `.tangoz` from Files or AirDrop as it takes a `.tango` (known by its extension or its first bytes), keeps it as a package and plays it, either one kept from this device's network (below); the inbox copy goes as before. It is `async`: the file is read, checked and hashed in a detached task, off the main actor, and only the keeping comes back to it. A kept prototype's id is a hash of everything in it (document, assets and extension files, by name), so the same prototype as a folder or a `.tangoz` is one entry, and one with the same document but other assets is another (ids made before this hashed the document alone: such a prototype opened again is a second entry).
  - **A page's "Open in tango"** is `tango://open?url=<https link>` (the player's URL scheme, `CFBundleURLTypes`). `SharedPrototype.link(from:)` takes only an https link with a host on the internet and no name or password in it: not this device or its network (`PrototypeNetwork.isLocalDestination(host:)`: `localhost`, single-label names, `.local`, `.lan`, `.home`, `.internal`, `.home.arpa` and the like, and loopback, private, link-local, CGNAT, unique-local, multicast and reserved addresses in every spelling a URL allows, IPv4 in IPv6 included). The player then asks "Open a prototype from <host>? It can make network requests. Only open prototypes from people you trust." (`AsksToOpen`, over the list or the cover) and only on Open downloads it (`SharedPrototype.download`): an ephemeral session with no cookies, cache or credentials, 30 s for any one piece and 120 s in all, redirects followed only to https on the same host the person agreed to (another host, even through a trusted site's open redirect, is refused with `DownloadError.redirected(from:to:)`, naming both), refused if the connection reached an address on this network (`PrototypeNetwork.reachedLocalAddress`), stopped as soon as it would pass 256 MB. What arrives goes through `PlayerLibrary.add(archive:name:link:)`; a failure shows in the Could Not Open alert.
  - **A shared prototype may not reach this device's network.** Every file the phone opens (`add(fileAt:)`: from Files, AirDrop or a message), a `.tangoz` or a `.tango` package alike, and every one downloaded from a page's link (`add(downloadingFrom:)`, `add(archive:name:link:)`, which also keeps the link's host in `Entry.link`), is kept with `Entry.reachesLocalNetwork` off: trust goes by where a prototype came from, not its form, since a zipped `.tango` in a message expands to a package in Files. Once off for an id it stays off, whatever later arrives under that id, the same prototype as a `.tango` included, until the entry is deleted; the library's saved index keeps it over a relaunch, and an index written before it was kept reads an entry with a link as off and every other as the person's own. Only what the paired Mac sends is the person's own and reaches the network as before. On the Mac everything does, a `.tangoz` opened there included: it runs as any document does.
  - The player plays such an entry with `PrototypeHost(reachesLocalNetwork: false)`, and `PrototypeNetwork.restrictedRefusal(for:)` decides what it may reach. A Network Request to a local address or name is answered at once with "A shared prototype cannot reach devices on this network." (`PrototypeNetwork.localRefusal`), and one that is not https on port 443 with "A shared prototype can only reach https and wss addresses on port 443." (`PrototypeNetwork.secureOnly`), with nothing sent; a redirect to either is not followed. The name is checked before the connection, but DNS can answer differently by the time the connection is made, and URLSession cannot be held to the address that was checked: TLS is what keeps the request from a local service a public name now leads to. That service gets a TLS hello and nothing more, since it cannot show a certificate for the name and the request is written only after one is shown; port 443 keeps even the hello (whose session ticket the server chose, and which a text protocol such as memcached's could read as commands) away from other services. The session trusts only the system's certificates, and neither app has an App Transport Security exception. The address the connection reached (`URLSessionTaskMetrics`, which arrive before the request ends; a proxy's address is passed over) still withholds any answer from a local one. A request's name is also looked up before it is sent (`getaddrinfo`, `PrototypeSockets.addresses(of:)`), and one that leads to a local address, or to none that could be found, is refused with nothing sent (`PrototypeNetwork.lookupRefusal`): that is what stops a public name pointing at a local device that holds a certificate for it, which would otherwise read the whole request. A WebSocket goes by the same rules (wss on 443, not local, its name looked up first, `PrototypeSockets.handle(_:refusesLocal:)`; what is sent meanwhile waits, up to `mostWaiting` messages and `mostWaitingBytes`, past which the socket fails; its redirects are never followed), and a video from the web is not played at all (`PrototypeHost`'s `videoURL` gives only files the prototype carries): AVFoundation loads a video's redirects and an HLS playlist's segments itself, where no check sees them. `LocalNetworkTests` sends through the app's session to a real server on 127.0.0.1 with the name and port checks left out, standing for a rebound name, and checks it hears no HTTP request: no connection for http, only a TLS hello for https. Not checked: a redirect through a real https server to a rebound name (the tests' redirects go through a stub `URLProtocol`, which exercises the same redirect check).
  - **On the Mac, Share makes one** (spec 7.9): Share… in the toolbar, beside Play on iPhone, is a `ShareLink` (`SharePrototypeLink`, `SharePrototype.swift`) whose item, `SharedPrototypeFile`, is `Transferable` as a `.tangoz` file. Nothing is written until the person has chosen where it goes (AirDrop, Mail, Messages, Save to Files); File > Share… writes the same file and shows AppKit's `NSSharingServicePicker` over the window (`SharePrototypeMenu`), since a `ShareLink` is not dependable inside a menu. Either way `DocumentStore.package`, the document as it would be saved, is archived off the main actor into `Tango Share/<uuid>/<Name>.tangoz` in the temporary folder, named after the document with what a file name cannot hold replaced. Files shared more than a day ago are removed the next time one is shared and when the app starts (`TangoAppDelegate`). Not checked by hand: the share sheet in the running app (tests drive the file it writes and its name).
  - **On the Mac**, a `.tangoz` opens as a gallery example does, an untitled copy named after the file, however it came (the Finder, File > Open, a restored window): the document scene opens the file in place (the app delegate never hears of a document type), and that window makes the copy, reading and staging the file off the main actor, and closes (`opensSharedPrototypeAsCopy`, `SharedPrototypeOpening` in `AppOpening.swift`; seen in the running app, into one already open and at launch). The document the scene makes for a `.tangoz` (`readableContentTypes`) is an empty stand-in, since SwiftUI makes it on the main thread and the file may be a gigabyte: the copy is what reads and checks it, and the window closes whether or not the copy could be made, after saying why not. What follows is the guard under that. AppKit does not treat it as an import: an edited one is autosaved in place, and ⌘S saves in place, both asking for the `.tangoz` type, which with a package writer put a package folder where the `.tangoz` was (seen in a minimal `DocumentGroup` app with the same Info.plist roles). `PaperDocument.writes(as:)` refuses any type but `.tango`, so those fail with "A shared prototype cannot be saved over the file it came in. Choose File > Save As…", the `.tangoz` stays as it came, and Save As (which asks for a `.tango`) writes the package and the document moves to it.
  - Not checked: AirDrop or Files on a real phone, and the URL scheme from Safari (tests drive the parsing, the download through a stub `URLProtocol`, and the library).
- **`project.yml`** has the target `TangoPlayer`. `Player/Signing.xcconfig` is committed and includes `Player/Signing.local.xcconfig` if there is one: put `DEVELOPMENT_TEAM` and a `PRODUCT_BUNDLE_IDENTIFIER` you own there to run on a phone. The simulator needs neither.

### Running it in the simulator

- **Use a simulator on the SDK's iOS version** (the iPhone 18 Pro with iOS 27.2: see AGENTS.md). An iOS runtime older than the SDK cannot launch the app (`dyld: Symbol not found` in FoundationModels for `Attachment(_:orientation:)`, on 27.0 with the 27.2 SDK).
- **`-example <gallery id>`** on the command line opens an example at once, and `-tap x,y` taps it a second later (`simctl` sends no touches).
- **`-linkkey <key>`** pairs without a camera, and **`-linkhost 127.0.0.1:47900`** connects straight to `papertool link` with no search (see [Tests and trying it](#tests-and-trying-it)).
- **`-designsend "<text>"`** opens the live prototype's design chat when it arrives and sends that message, **`-designopen 1`** only opens the chat, **`-designpeek 1`** opens the chat in the compact peek detent, **`-designhome 1`** returns to the connected home list, **`-designnew 1`** opens `NewPrototypeSheet`, **`-design "<prompt>"`** asks the Mac for a new prototype, and **`-designpicture test`** attaches a picture drawn in the app to whichever is sent, or leaves it in the composer when nothing is (`simctl` can pick no photo). See [Designing from the phone](#designing-from-the-phone-experimental).
- **`scripts/player-shots.sh [gallery id…]`** builds the player, opens each example with `-example` on an iPhone 18 Pro with iOS 27.2 (`PLAYER_DEVICE=<udid>` for another), and writes `build/player-shots/<id>.ios.png` beside `<id>.mac.png` from `papertool viewer`. With no ids it takes `kit`, `video`, `holo`, `player` and `forecast`. It compares nothing: look at them. An example that moves by itself is caught at a different moment on each side.

### What iOS does differently

Found in the simulator:

- A view's layer is y-down there, so `LayerRenderer.flipsRoot` is off (`ShaderSurface.flipsRoot`, for the root a `CARenderer` draws, stays on).
- SF Symbols are drawn through `UIImage`.
- Text inside a shader view showed twice when the pixel density changed after its first drawing, so `LayerRenderer` draws a text layer again at once when it does.

### What does not run on the phone yet

- Extensions: `PrototypeHost.registry(for:)` registers what a document carries as unavailable, so its patches keep their ports and run nothing.
- AI patches other than Apple's on-device ones: a cloud model fails at once with `PrototypeHost.noAI`; Transcribe does not record there.
- The microphone and location (see [Device services](#device-services)).

### Player tests

- **`PrototypeHostTests`** (in `PaperEditorTests`) holds how the host fits the screen, finds points on it, keeps state over an edit and runs none of the extensions a document carries. `ViewerHostTests` holds the Mac's Viewer and pictures on it.
- No test compares what the player draws with what the Mac's Viewer draws, and nothing tests pixels on iOS: `scripts/player-shots.sh` puts the two side by side to look at.
- Not checked: touch in the simulator (`simctl` sends none), a real phone, and the glass shader's frame time on one.

## Play on iPhone: the live link

```
EditorView  ->  DeviceLinkBridge  ->  DeviceLink  ->  LinkServer  == TLS with the key ==  LinkConnection  ->  PlayerStore  ->  PrototypeHost
```

### What the Mac sends

- **The whole prototype, every time it changes**, and the phone runs it. `DeviceLinkBridge` (beside `ViewerWindowBridge` in `EditorView`) hands `DeviceLink.shared` what the Viewer gets, from the front window only: `store.runtimeDocument` in `store.package`, `restartToken`, `previewScreen`. While the link is off or no phone is connected its trigger is a constant, so an edit costs nothing.
- **The window that was in front last is the one sent** (`OpenDocuments.shared.front`), also while another app is in front, so an agent building from a terminal shows on the phone.
- **`LinkMessage.update`** carries everything about the prototype but its files:
  - an id (a hash of the file's path, or one per untitled window) and a revision;
  - `restartToken` and `startScreen`, in every update, because updates are skipped and a restart sent alone could be lost with one;
  - `keeps` (off while a component is edited, when the document is a preview);
  - the assets and carried extensions by SHA-256.
  
  The payload is the document, compact JSON, zlib (`LinkCoding`). The phone asks for the files it lacks (`need`, `blob`), so a video crosses once.
- **Latest wins, one in flight** (`LinkOutbox`, a pure value): the Mac sends a phone its next update only when the phone has said `applied` or `refused` for the last, and what waits meanwhile is only the newest.
- **The phone's tilt comes back** (`LinkMessage.motion`, link version 2): while the Mac's prototype reads Device Motion on the phone, `PlayerDevice.onMotion` hands each reading through `PrototypeHost.onMotion` to `PlayerStore.sendMotion`, which sends at most thirty a second and always the stop (nil angles). `DeviceLink.phoneMotion` holds the last phone's, for the prototype being sent, and lets go when that phone stops or leaves, or when the Mac stops sending the prototype (the phone stops showing it before its sensors stop, so its own word may never come; it is let through anyway, and a reading for a prototype no longer sent is not followed). While it follows, the Viewer's controls offer **Recenter iPhone Tilt** (`scope`), which sends the phone being followed `LinkMessage.recenterMotion`: its player counts the tilt from how it is held now (`PlayerDevice.recenterMotion`, through `PrototypeHost.onRecenterMotion`), so its patches, the Mac's and the Mac's 3D phone all read 0 from there, for a person who holds it another way. `DeviceLinkBridge` hands it to its window's Viewer (`ViewerPanelController.followPhone`), whose own phone springs to each reading, framed or not, so its patches feel the same tilt whatever the orbit setting says (`DeviceServices.orbitFollowsPhone`); then back to where orbit mode left it.
- **What is done on the phone is played on the Mac** (`LinkMessage.input`): every touch and key the player sends its live prototype (`PrototypeHost.onInput`, `PlayerStore.linkInput`) goes to the Mac in the prototype's points with the phone's screen size, and `DeviceLink` hands it to the window that sends that prototype (`playInput(for:with:)`, set by `DeviceLinkBridge`). Its Viewer plays it as a touch mirrored from another Viewer (`ViewerView.receiveMirrored`): the finger is drawn, scaled to the Mac's screen, nothing new starts under the person's own pointer, and the variations get it too while Mirror Touches is on. `PhoneInputs` keeps what each phone holds in each prototype: its fingers get ids of their own (1000 a phone, so never the mouse's 0 and 1, another phone's, or a Viewer's mirrored ones, which `dropMirrored` leaves alone), and only what a phone holds moves or ends. It is let go of when that phone leaves, when the Mac stops sending the prototype (before the phone's own late release, which is then not played again), and when the window goes or its prototype's id changes. The phone sends what ends even after its prototype stopped being the live one; the Mac plays input only for the prototype it is sending, endings excepted, so a touch that crossed the link as it switched windows is not played in the one left behind. A phone's keys are counted by holder in the Viewer (`receivePhone`), apart from another Viewer's, so a key is up only when the last phone holding it lets go. A sender's size and points past any phone's are not played, and the Viewer keeps every mirrored point finite. A paused Viewer starts nothing, and what ends reaches every Viewer whatever Mirror Touches says. The phone and the Mac still each run their own copy, so a prototype that counts time or fetches can drift apart.
  - `DeviceLink.build` encodes, compresses and hashes off the main actor, one at a time, and only while a phone is connected.
  - `LinkHashes` remembers a file by its bytes' storage, as `VideoFiles` does.
  - Whole documents, not diffs: `Runtime.update(document:)` keeps state, and skipping documents is safe.
- **`hello`** carries the protocol version (`LinkMessage.version`; sides that differ do not talk), the newest document version the side reads, its name, the phone's window size, and `PrototypeHost.kinds`, a hash of the patch and view kinds a build knows: when the kinds differ each side says the other is a different version.
- **A prototype that is closed stays closed**: `DeviceLink.close` empties every outbox before it says `close`, and the phone lets go of an update still waiting for files (`LinkInbox.close`).

### What the phone does with it

`PlayerStore`: `LinkInbox` holds an update until every file it names is here and is what its hash says. Then the same prototype id updates the running `PrototypeHost` (state kept, a finger down included), and another id makes a new one. A document from a newer app is `refused` with a reason the Mac shows beside the phone.

### Pairing

- **Pairing is a key in a QR code** (`LinkKey`, 32 random bytes, `tango-link:…`). It keys TLS as a pre-shared key (`LinkTransport.parameters`: TLS 1.2, `TLS_PSK_WITH_AES_128_GCM_SHA256`, the classic `NWListener`/`NWConnection` API, which is the one that takes a PSK).
- Not a typed code: a short one can be guessed from a recorded handshake.
- **Session resumption and tickets are off**: with them a connection with the wrong key was let in on an earlier one's session, which `aPhoneWithTheKeyTalksAndOneWithoutDoesNot` caught. Keep that test.
- The phone keeps the key in its keychain (`KeychainLinkKeyStore`). The Mac keeps it in a file only the person can read, `~/Library/Application Support/Tango/device-link-key` (`FileLinkKeyStore`): the keychain guards nothing more there and asks about every differently signed build. The Mac reads it only when the link is turned on, never at launch, and copies a key an older build left in the keychain into the file once. New Code makes another and drops every phone.
- **A pairing key the keychain will not hand over is not replaced** (`LinkKeyStore.isUnreadable`): making a new one would unpair every phone. The panel says so.
- TLS with a pre-shared key has no forward secrecy: someone who records the link and later gets the key can read what was sent. New Code ends what a lost key can do from then on.

### Finding the Mac

- The Mac advertises `_tango._tcp` with peer-to-peer on; the phone browses (`LinkBrowser`) and connects to a Mac it found.
- The browser is started again when it fails and when the app comes back to the front, unless a connection lived through the time away: then once that connection ends.
- A Mac whose `hello` has another protocol version is not tried again (`PlayerStore.incompatible`) until the browser loses it, a new code is scanned or the app comes back to the front, so the phone does not say so every fifteen seconds for ever.
- A Mac that is not the paired one fails the handshake, so after a connection that ended before a hello the next try is the next Mac in the list, after a wait that doubles up to fifteen seconds (`PlayerStore.wait(after:)`).
- Both Info.plists name the service and say why (`NSLocalNetworkUsageDescription`).
- A listener macOS holds in `.waiting` (its Local Network question on first run) is kept, and the server says `waiting` until it is `listening`; only a port already taken fails there.
- A connection that loses its path waits `waitingTimeout` (5 seconds) whether it had connected or not, then closes.
- The sockets' callbacks go through `listenerChanged`, `browserChanged` and `connectionChanged`, which hear only the object they belong to: a weak capture that is nil is not the stopped side's nil (a stopped browser started itself again that way).

### On the Mac

- **Off by default** (`deviceLinkEnabled`): the toolbar's iPhone button (`DeviceLinkButton`) and Settings have the switch, the code and the phones connected (`DeviceLinkPanel`).
- Only `DeviceLink.shared` advertises and uses the key file; tests and `papertool link` make their own with `advertises: false`, which listens on loopback only.

### Designing from the phone (experimental)

A chat on the phone that drives the **Mac's** assistant. Nothing of the assistant runs on the phone: no agent loop, no tools, no keys. The phone sends requests over the link, the Mac's `AssistantSession` does the work on the document in its front window, and the phone sees the prototype change because the Mac sends every edit as it always does. Not in the product spec; it hangs off 7.9.

```
DesignSheet  ->  PlayerDesign  -- design -->  DeviceLink  ->  PhoneDesignRelay  ->  AssistantChats.current
             <-  PlayerStore   <-- chat, designAck --        (one a window, while it is the one sent)
```

- **Two things can be asked for**: a change to the live prototype (the one the Mac's front window sends), and a new prototype from a prompt, which opens as a new untitled window on the Mac and plays on the phone as it is made. A prototype kept on the phone or an example cannot be edited: there is no document on the Mac for it.
- **No new link version.** `hello` carries `features` (`LinkMessage.Feature.design`), which a side from before does not read and does not send. `design`, `designAck` and `chat` go only to a side that said it, since a `LinkMessage` case a side does not know fails its whole frame and closes the connection. Saying `hello` again on a live connection is safe both ways, which is how the Mac's switch turns it on and off for phones already connected; a phone takes only what is offered from a hello after the first, and leaves its notice as it is.
- **Off by default on the Mac** (`DeviceLink.allowsDesign`, the default `deviceLinkDesign`): "Design from iPhone" in the link's panel (`DeviceLinkPanel`). With it on, anyone holding the pairing key can spend the Mac's assistant account and edit the front document, which the panel says.
- **`design(DesignRequest)`**, phone to Mac, with a JPEG as the frame's payload when a photo goes with it. Kinds: `send`, `newPrototype`, `stop`, `undo` (naming the `changes` entry), `answer` (naming the question) and `model` (naming one of the chat's `models`). The Mac answers each with **`designAck(request:problem:prototype:)`**: no problem once it is done or on its way, or why not, in words the phone shows. A new prototype is answered only when its window has opened, with the id it is sent under, or after `WelcomePromptLaunch.maxAge` that none opened.
- **`chat(DesignChat)`**, Mac to phone: the window's current chat **whole**, each time it changes: its entries as text (`user`, `assistant`, `thought`, `action`, `problem`, `notice`, `changes`, `question`), whether it is working and its status line, what waits its turn, the open question with its options, which `changes` entry can be undone now, and the model answering with the ones it can be changed to. Whole, not deltas, so a phone that connects late or a Mac that switches chats needs only the next one. Pictures, agents' own Viewers and sign-in buttons stay on the Mac (a sign-in entry says "Sign in on your Mac.").
- **Kinds are text, not enums** (`DesignRequest.Kind`, `DesignChat.Kind`): one a newer side adds still reads here, and is refused in words or shown as a notice.
- **`PhoneDesignRelay`** (`PhoneDesign.swift`), one a window, made by its `DeviceLinkBridge` (`PhoneDesignFollower`) only while the link and the switch are on, a phone that designs is connected and the window is the one sent:
  - It reads `chats.current` inside `withObservationTracking` and sends a snapshot when anything it read changes: a lone change at once, an answer streaming in at most every `interval` (0.25 seconds), never the same snapshot twice.
  - `DesignChat.fitted()` drops the oldest entries until the chat is under `DesignChat.budget` (256 KiB; a frame's header may be 1 MiB) and says how many in `dropped`. A thought is cut to its last `longestThought` characters.
  - What a phone asks maps onto what the person does at the Mac: `send` is `session.send(_:references:)` with an explicit list (the photo, or none), so what the person has pointed at in the Mac's composer is never taken; `stop` is `stop()`; `undo` is `undoChanges` on the named entry while `canUndo` says so; `answer` is `answer(_:_:)` on the open question. Text sent while a question waits answers it, as typing does on the Mac.
  - `model` is `chats.setModel`, only for a model the Mac's own menu offers now (`PhoneDesignRelay.offeredModels`: every provider that is set up, with the models it lists) and only while no answer is in progress. As from the Mac's menu, a chat that has begun is left for a new chat with that model, which the phone then shows, and the choice is remembered for new chats and windows, so a new prototype asked for from the phone answers with it too.
  - It follows the window's **current** chat: switching chats on the Mac switches what the phone shows. `send` and `stop` go to that chat, so one sent in the moment the Mac changes chats lands in the new one (`answer` and `undo` name what they are for, and are refused then).
- **`DeviceLink`** routes: `design(for:with:)` registers a window's handler under its prototype id (as `playInput(for:with:)` does), `publish(chat:)` sends a chat to every phone that designs, and a phone that says hello late, or a front window that changes, is sent the chat it should show (`sendChat`). `makesPrototype` is what a `newPrototype` request calls, with no window needed: in the app `PhoneDesignRelay.openNewPrototype`, which queues a `WelcomePromptLaunch` (with the photo, and `fromPhone`) and opens a new document. `EditorView` brings that window to the front of `OpenDocuments` when it takes the launch, because a window opened while tango is in the background never becomes the one sent by itself, and tells `PhonePrototypeLaunch` its prototype's id (`untitledPrototype`, which its `DeviceLinkBridge` sends it under), which is when the phone is answered. One is opened at a time: a second asked for meanwhile, or while the person's own Welcome prompt waits for its window, is refused in words, since `WelcomePromptLaunch` holds one request and a second would replace the first; the person's own prompt typed while a phone's waits does replace it, and the phone is told so. A phone's prompt goes only to a window with no file (`consume(for:hasFile:)`): a document opened from disk at that moment is not changed by it, and would be sent under another id. The switch says hello again to every connection, also one that has not said its own hello yet.
- **On the phone**, `PlayerDesign` (portable, owned by `PlayerStore`) holds `availability` (`noMac`, `macWithoutDesign`, `ready`), the chat as last sent, what was sent and is not acked yet (shown as "Sending…" under the chat), in-progress per-prototype composer drafts and photos (preserved while dismissing the sheet to play the prototype, and pruned when the live prototype closes, is replaced, or sends), and the last `problem` (the Mac's, or its own for a message over `DesignRequest.longestText` or a photo too large, which are not sent). A new prototype is waited for by id (`newPrototype`, from the Mac's ack): another prototype that arrives meanwhile plays without the chat, and after `patience` (45 seconds) it is not waited for any more. Everything is forgotten when the Mac goes or says hello without the feature.
- **The UI** (`PlayerDesignView.swift`, with portable helpers in `PlayerDesignFormatting.swift`): `DesignSheet` is a sheet **inside** the playing cover with three detents (a compact 160-point peek for composer + live prototype interaction, a 0.46 split default, and large) that lets touches through to the prototype above it up through the split detent, so the prototype is watched and played while it changes. It has a compact empty state with starter prompt chips, a smart-scrolling transcript (with a floating Liquid Glass scroll-to-bottom button, block-level Markdown with copyable code blocks, collapsible thoughts, grouped collapsible action steps, and elevated checkpoint cards with inline Undo), a question card that deduplicates the active `.question` entry (by `questionID`, falling back to text for older Macs), auto-expands the sheet to large, shows progress, and validates every item before submission, a leading prototype actions menu (Restart Prototype, Undo Last Change, detent resize shortcuts, Close Prototype), the model answering under the title with the Mac's models in the title's menu (not while an answer is in progress), a docked queued-message strip, and `DesignComposer` in a `GlassEffectContainer`: a photo menu (`PhotosPicker` or `CameraPicker`, resized to `DesignRequest.longestPictureSide`, 1,568 pixels, as JPEG, with tap-to-preview), a glass text field with contextual prompts and character limit warning, and Stop kept reachable beside Send/Queue while an answer is in progress. When the sheet is dismissed while the assistant is still working or waiting on a question, a subtle floating Liquid Glass `DesignActivePill` appears at the bottom of the live prototype to jump back in, and when an edit finishes with a new undoable change while closed, a brief `DesignUpdatedPill` offers one-tap Undo (never shown on non-editing turns, when idle, or on examples/kept prototypes). `NewPrototypeSheet` pairs tappable starter ideas with the same composer and model title menu: there is no chat to read models from yet, so they are the ones the Mac's `hello` said (`Hello.models`, and `Hello.model`, the one a new chat there starts with; `DeviceLink.offersModels`, set by the app to `PhoneDesignRelay.offered`). The one shown, chosen or the Mac's own, goes in the `newPrototype` request's `model` and answers that prototype only; it is not remembered on the Mac, and one the menu does not offer is refused in words. The list is as it was at the last hello: a provider set up on the Mac afterwards shows once the phone connects again or the switch is turned.
  - It is reached from the **Design** (or **Answer**) pill on `LivePrototypeCard` and **New Prototype from a Prompt…** under Your Mac in the list (shown only when `availability` is `ready`), and from **Design…** in a live prototype's three-finger menu.
  - A new prototype the Mac acked opens with its chat up when it arrives (`PlayerDesign.takeNewPrototype`).
  - A live prototype that goes away with its chat up and comes back within three seconds opens with the chat again (`chatClosedAt`): saving an untitled document on the Mac gives it another id, which the phone sees as one prototype closing and another arriving.
  - A phone may have eight messages waiting behind an answer (`PhoneDesignRelay.mostQueued`); more are refused in words.
  - The Mac takes no payload from a phone larger than the largest picture (`LinkConnection.largestPayload`, set in `DeviceLink.accept`): a frame that announces more closes the connection at its lengths, before it is buffered.
  - A chat is kept by `DeviceLink` whether or not it can be sent yet, so one said before the link or the switch was on is shown when they are.
  - Three fingers held with the chat up close the chat first, and the menu comes when it has gone: a view presenting a sheet presents nothing else.
  - `PlayerSurface` takes the keys back when the sheet closes (`keyClaim`), or a prototype with a text field would hear none.
- **Limits**: a prototype arriving from the Mac closes the New Prototype sheet with what was typed in it; one chat, the window's current one, for every paired phone alike; requests carry the Mac's selection as the Mac's own would; a problem with the account or a first-run setup can only be fixed at the Mac (the phone shows its text); variations and agents show as their notices only.

### What comes off the wire is not trusted

Only a paired device gets this far, but a key can leak, and a Mac can be someone else's.

- Asset names and extension paths end up on the phone's disk, so an update whose names could leave their folder is refused (`Update.hasSafeNames`; `FileWrapper` writes a child named `../x` outside the package).
- The document is inflated with a limit (`LinkCoding.inflate`), not whole and then measured.
- A file is kept only if it was asked for and is what its hash says, and each is sent once however often it is asked for.
- A prototype names at most `Update.mostFiles` files (4,000) and holds at most `LinkInbox.mostBytes` (1 GiB). The Mac does not send one that is more (`LinkSnapshot.make` throws), and a phone sent more anyway lets the update go and says `refused`, so the Mac is not left waiting for an answer.
- `LinkFrame.parse` copies nothing until a frame is whole, so a video arriving in pieces is not copied each time.
- The Mac holds at most `DeviceLink.mostPeers` connections (16) and drops one that has not said hello in `helloWait` (10 seconds).
- A file too large for a frame is a `problem` the panel shows, not a phone left waiting.
- A `design` request is acted on only from a phone that said hello with the feature, while the Mac's switch is on, when it is well formed (`DesignRequest.isWellFormed`: text of at most 8,000 characters, at most 8 answers, short ids, what its kind needs), its picture is at most `largestPicture` (8 MiB), and, a new prototype excepted, it names the prototype being sent now. Anything else is acked with why and touches nothing (`DeviceLinkDesignTests`).
- A phone's picture is measured before it is decoded (`AssistantMediaLoader.picture(data:name:)` reads the size from the header and refuses a side over 4,096 pixels, where a phone sends 1,568), and decoded no larger than a picture is sent on to a model.
- A chat from the Mac is only shown: its text is drawn as text (an answer's inline Markdown, no pictures or HTML), and a chat for a prototype the phone is not showing is not shown.
- `PaperLinkTests` has a test for each.

### The library on the phone

`PlayerLibrary` keeps every update that was shown and is to be kept (`keeps`).

- **What is written**: a `.tango` package in Application Support/Prototypes, with a small PNG of its first frame and an index (`library.json`), under the prototype's id, so the same document replaces its copy.
- **When**: once nothing has arrived for `PlayerLibrary.pause` (0.8 seconds; each update starts the wait again, so a drag on the Mac writes nothing until it ends), and at once when the app leaves the foreground (`flush`, inside a `beginBackgroundTask` that ends when `written()` returns, so a suspended app does not stop a write halfway).
- **In order**: the entry is listed at once; the package, the index and the picture's PNG are written and deleted on one serial queue, in order, so two saves in a row land as the second and a delete after a save leaves nothing (`written()` waits for it, for tests). Until its write is done, reading the entry gets the package from memory (`unwritten`), so a file opened from Files plays at once instead of reading a half-written folder.
- **The picture** is drawn on the main thread, where the renderer runs, only for the newest save of an entry, and kept decoded in `pictures`, so a row reads no file; one that cannot be drawn deletes the old PNG. Reading a package to play it, or one opened from Files, is still on the main thread.
- **File names**: an id comes from outside, so only its letters, digits and hyphens name a file, with a short hash of the whole id when that dropped or cut anything (`fileName(for:)`), so `a/b` and `ab` are two files.
- **Opened from Files or AirDrop** (`onOpenURL`, the document type in the player's Info.plist): a `.tango` is copied in under an id made from its document, so the same file opened again is the same entry. The copy iOS left in Documents/Inbox (the player does not open documents in place) is deleted on the disk queue after the kept one is written. The document type is a package (`LSTypeIsPackage`), imported, at rank Default: the Mac app owns it.
- A package made with a newer tango is refused with a reason.

### Tests and trying it

- **`PaperLinkTests`**: frames cut at every byte, forged and unasked files, the outbox, the key, and the one socket test of the transport.
- **`DeviceLinkTests`** (in `PaperEditorTests`): the editor's `DeviceLink` to a `PlayerStore` to its `Runtime` over loopback TLS: an edit with a finger down, a restart, a drag of sixty documents, another key, a closed prototype, a connection that never says hello; and one that reads the QR code back as a camera would. They set `helloWait` long, since other tests hold the main thread for seconds.
- **`PlayerLinkTests`** run `PlayerStore` against a `FakeMac` (a `LinkServer` on loopback that says hello with any version and can damage the files it sends): another version not retried, a damaged file named as such and refused, a rename followed, a replaced host stopped, the browser left alone while connected, and the window size in `hello`.
- **`PlayerStoreTests`**: pairing remembered and forgotten, an unpaired player connecting to nothing, and tries coming less often the longer nothing answers.
- **`PlayerLibraryTests`** holds the library, with a `later` the test runs itself.
- **Designing**: `LinkTests` has the new messages, a hello from before features, a kind not known here, what each kind needs and a long chat cut to fit. `PlayerDesignTests` and `PlayerLinkTests` run the phone's side against the `FakeMac` (never a request to a Mac without the feature, the chat shown, an ack ending what was sent, a new prototype opening its chat only under the id the Mac names and not waited for for ever, a message too long saying so, a model chosen only among those offered, everything forgotten on disconnect, a photo made small). `DeviceLinkDesignTests` runs a `PlayerStore` against the editor's `DeviceLink` and a relay over loopback TLS with a fake transport for the assistant: the switch saying hello again, a request reaching the chat and leaving the Mac's composer alone, the answer streaming back, stop, a tapped answer, undo, a photo, an older phone sent no chat, a model chosen from the phone (at once in a chat not begun, a new chat after, refused while answering), a second new prototype refused while the first opens, and each refusal. `PhoneDesignRelayTests` holds the snapshot and the throttle.
- **By hand**: `papertool link card --edit "Hi"` (port 47900 unless `--port`) with the player started `-linkkey <key> -linkhost 127.0.0.1:47900` shows it in the simulator.
- **Designing by hand**: `papertool link card --design --rehearse` is a Mac side with a document, a chat and a relay, whose scripted assistant (`RehearsedTransport.Config.answersEveryTurn`, Debug builds) answers each request by adding its text to the screen (it does not stop: Stop cannot be tried with it) and offers three Claude models to choose between; `--rehearse ask` asks a two part question first, and `--model <model>` uses a real one instead. It prints what the phone asks and the chat. Start the player with the key it prints and `-designsend "Say hello"` (or `-design "<prompt>"`, for which it swaps in an empty document as the app opens a new window).
- Not checked, since they need a person: a real finger on the glass, finding the Mac over Bonjour, macOS's and iOS's local-network questions, and scanning the code with a camera.
- Not checked for designing: the real app's switch and a new window opened from a phone's prompt (the tests and `papertool` stand in for the window), a real photo picked or taken on a phone, and the sheet opened by a real three-finger hold.
- Not built: `status` is defined and never sent; whether AirDrop hands a `.tango` package over whole has not been tried; only the front window's prototype is sent, to every paired phone alike.

## Conventions

- Library component ids must be stable across launches (`ComponentLibrary.stableID`), because documents store them. A patch's id comes from its place among the component's patches that are not view patches, so add new patches to a library component after everything it already has (see the Button, and [Ids never change](#ids-never-change)).

## Gotchas

- An ad hoc build that advertises on the local network (Play on iPhone) may be asked about the network again after a rebuild, as with the keychain below.
- A listener stopped and started again at once on a fixed port fails with "address in use": `DeviceLink.listen` makes its first key without restarting.
- The login keychain ties a key to the signature of the app that saved it, and the app is signed ad hoc: after a rebuild macOS asks before handing a key to the new build. `ExtensionKeys` reads a key once per launch, when a request first needs it.
