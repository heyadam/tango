# Making a gallery example

For whoever adds or changes an example in Tango's starting gallery: a person in the app, or a
coding agent driving the app. It says what a good example is, how to make it, and how to check
it. If something here disagrees with the code, the code is right: say so.

Contents: [What you are making](#what-you-are-making) · [Where examples live](#where-examples-live) ·
[Changing an example](#changing-an-example) · [Adding an example](#adding-an-example) ·
[Use what Tango has](#use-what-tango-has-pick-what-serves-the-idea) ·
[Comments on the graph](#comments-on-the-graph) · [Laying out the graph](#laying-out-the-graph) ·
[The look](#the-look) · [Check your work](#check-your-work) · [Hard rules](#hard-rules) ·
[When to stop and ask](#when-to-stop-and-ask)

## What you are making

Tango is a native macOS app for designing interactive prototypes. A prototype is a tree of
**views** (what is drawn) and a **patch graph** (what makes them behave). Every view is also
a patch in the graph. The **gallery** is the window that opens with File > New from Gallery
and on the welcome screen.

A good gallery example:

1. **Shows one idea a person can take away**: "a like button that pops", "a row you swipe
   to delete", "a tab bar that switches screens". It is not a whole app.
2. **Looks finished.** It uses the shared look ([The look](#the-look)), real icons and
   real-looking words, never "Lorem ipsum" or "Button 1".
3. **Responds to a touch the moment it opens**, and its hint pill says what to try.
4. **Explains itself in its graph**: every group of patches that does something has a
   comment round it saying what it does.
5. **Uses what Tango has now**: icons from Lucide or SF Symbols, gesture patches (tap, pan,
   swipe, long press, pinch, hover), springs, screens and flows, components from the iOS
   shelf, and, where it fits, a shader or glass.
6. **Has a test** that plays the hint's promise and checks the result.

## Where examples live

- **Each example is a `.tango` file in `Sources/PaperGallery/Examples/`**, made and edited in
  Tango itself and bundled into the app and the iPhone player as it is. Nothing builds them in
  code.
- `Gallery.items` (`Sources/PaperGallery/Gallery.swift`) lists them: id, title, summary,
  section and file name. That one list feeds the gallery window, the welcome screen, the
  player, `papertool` (`swift run papertool viewer player out.png`) and the tests that run over
  every example (`PatternTests`, `PatchGridTests`, `TextAndGalleryTests`).
- **Tests reach into an example by name.** `Sources/PaperFixtures/Examples/` has one handle per
  example (`SampleDocuments.nowPlaying()` and the rest): it reads the bundled file with
  `ExampleFile` and finds the views and patches its tests need by their names
  (`file.layer("Play/Glyph")`, `file.node("Energy")`). A lookup that finds nothing, or more than
  one, stops the tests with the name, so **renaming a view or patch a test uses means updating
  its handle**.
- Assets (a video, a model) go in the file's own `assets/` folder, as any document's do.

## Changing an example

1. Open `Sources/PaperGallery/Examples/<Name>.tango` in Tango (double-click it, or File > Open).
   The app autosaves in place, so every edit lands in that file. (Opening the example from the
   gallery window instead gives an untitled copy: save that over the file when done.)
2. Make the change. Keep the names of the views and patches its tests reach for, or update the
   handle in `Sources/PaperFixtures/Examples/<Name>Example.swift`.
3. If the hint's promise changed, change its test.
4. Run the checks ([Check your work](#check-your-work)) and commit the `.tango` file.

An agent changes one the same way: open the file in the running app (`open <path>`), then edit
it with Tango's MCP tools, passing that document's id (`docs/editor-and-assistant.md`, "How
outside agents drive the app"). The app writes the file.

After a change to the document format, `swift run papertool examples` opens every example and
saves it back, upgraded and normalized, as the app would.

## Adding an example

1. **Pick the idea and its section.** `.showcase` (polished prototypes where shaders, glass, 3D,
   AI and motion work together) or `.patterns` (one reusable solution, a few views). The gallery
   is small and curated: **a new item must either replace an existing item or cover a
   capability none of the current items demonstrates.** Write the card's title (two to four
   words) and summary (one sentence saying what the person will see) first, and check
   `Gallery.items` so you do not repeat an idea.
2. **Make it in Tango** and save it as `Sources/PaperGallery/Examples/<Name>.tango`. Start
   from File > New (iPhone 18 Pro, 402 × 874) or from the nearest example.
3. **Add it to the gallery**: append a `GalleryItem` to `Gallery.items`, in its section's group:

   ```swift
   GalleryItem(id: "like", title: "Like Button", summary: "A tap pops the heart and tints it with one spring.",
               section: .patterns, fileName: "LikeButton"),
   ```

   `id` is short, lower case, unique, and is what `papertool` takes. `fileName` is the file's
   name without `.tango`. Add the id to the list of gallery ids in `AGENTS.md` ("`<doc>` is a
   `.tango` path, `empty`, or a gallery id").
4. **Give it a handle** in `Sources/PaperFixtures/Examples/<Name>Example.swift`, copying
   `NowPlayingExample.swift`: the document and the ids the test needs, found by name.
5. **Write its test**, `Tests/PaperEngineTests/<Name>ExampleTests.swift`. Play exactly what the
   hint says and check the result through `runtime.resolved.find(id)`:

   ```swift
   import Foundation
   import Testing
   import PaperModel
   @testable import PaperEngine
   import PaperGallery
   import PaperFixtures

   @Suite struct LikeButtonExampleTests {
       @Test func aTapPopsTheHeartAndTintsIt() {
           let example = SampleDocuments.likeButton()
           let runtime = Runtime(document: example.document)
           runtime.advance(seconds: 0.2)
           func heart() -> ResolvedLayer { runtime.resolved.find(example.heart)! }
           let middle = Point2(x: 201, y: 436)
           runtime.send(.touchDown(middle)); runtime.tick(dt: 1.0 / 60)
           runtime.send(.touchUp(middle)); runtime.advance(seconds: 0.15)
           #expect(heart().scale > 1.05)
           runtime.settle(within: 3)
           #expect(abs(heart().scale - 1.25) < 0.01)
       }
   }
   ```

   Find the point to tap from the layout (a view's position plus half its size, in screen
   coordinates). Drags: copy `drag` from `ShowcaseTests`. Typing: `runtime.send(.text("…"))`
   after a tap on the field. Hover: see `aRestingPointerLiftsTheButton` in `PatternTests`.

How the model works, in the few things worth knowing before you start: coordinates are points
from the parent's top-left with y going down, unless a view's anchor counts its position from
another point of its parent; a view in a stack is placed by the stack; a **pulse** lasts one
frame (`tapped`) and a **bool** lasts (`switch`'s `on`); motion is state → `spring` → one
`transition` per property; an array into a view's input repeats the view; several screens are
pages with `navigate` patches. `AGENTS.md` ("Views are patches", "How the engine works") and
`docs/engine-and-patches.md` say the rest, and `swift run papertool reference` lists every patch
with its exact port ids, every view property, every shelf component, icons and fonts.

## Use what Tango has (pick what serves the idea)

- **Icons.** A symbol view's `symbol` is an SF Symbol (`heart.fill`) or **Lucide**
  (`lucide:heart`, `lucide:shopping-cart`). Lucide ships in the app, so it draws everywhere,
  including the gallery's thumbnail. Give a Lucide icon a square frame (24–28 points) and
  weight 400 for Lucide's own 2-point line. Pick one set per example and keep to it: SF Symbols
  for an Apple-looking screen, Lucide for anything else. The **Icon** patch swaps icons with
  state. **Lucide has no filled glyphs**: to show "on", change the icon's fill color, swap to
  another name (`bookmark` → `bookmark-check`), or use SF Symbols. Search
  `Sources/PaperEngine/Catalogs/lucide.json` to check a Lucide name exists.
- **Do not use Material Symbols, Google Fonts or Unsplash in a gallery example.** They are
  fetched from the web, and gallery pictures and tests fetch nothing, so the thumbnail would be
  blank or in the wrong font. Apple's fonts are fine: SF Pro, SF Pro Rounded, New York, SF Mono.
- **Gestures.** Tap (two taps for a double tap), long press, pan (with a spring that settles
  back when released: Holographic Card and Product in 3D), swipe, pinch and rotation together,
  hover, and text input on a text field.
- **Frame outputs.** Every view patch outputs its laid-out frame (one frame late), for following
  a view or measuring text.
- **Screens and flows.** Push, Modal, Fade, Instant and Morph (views with the same name on both
  screens move between them). Swipe back from the left edge works by itself.
- **The iOS shelf**, when the idea is about behavior and the control is not the point.
- **Glass and shaders.** A view's background blur with a partly clear fill is a material; Liquid
  Glass is on the shelf. Showcase items only, and drive a shader from a spring or a script, not
  from `time`, unless it truly moves forever.
- **JavaScript**, for logic that would take ten patches (formatting a time, keeping a list).
  Keep it short and say in a comment at its top what it does.
- **Design tools**, for values a person would want to tune live (`docs/tools.md`).

## Comments on the graph

The graph is half of what an example teaches.

- One comment per group of patches that does one job. Every non-view patch is in a comment.
- The text is `Verb · what it does`, short enough for the width of what it surrounds:
  "Wake · Empty keeps the button dim", "Settle · Past half way it opens". Two to six words
  after the dot.
- Comments must not overlap. Put each job on its own row of patches.
- Name patches whose kind does not say what they mean ("Liked", "Pop"). A switch is named after
  the state it holds. Name what a test reaches for, so its handle can find it.

## Laying out the graph

- Patches sit on the editor's 12-point grid (`PatchGridTests` checks every example). Use
  columns 288 apart (x = 48, 336, 624, 912, 1200), starting at y = 96.
- Left to right is cause to effect: the touch, then state, then motion, then the view
  properties. Every cable should go to a column further right.
- Cables should never run behind a patch. If two rows cross, move one.
- A patch attached to a view inside a container lives at that container's level, so a person
  sees it after stepping in. Keep the graph shallow; put what you want seen first at the top.

## The look

The shared look is written down in `Sources/PaperGallery/ExampleStyle.swift`; match it.

- Page, card and text colors, the one accent color for what acts, and a few colors for
  pictures (coral, amber, sage, sky, plum, rose, teal).
- 20 points at the sides, a kicker and title at the top, and a hint pill near the bottom saying
  what to try (it takes no touches, so it never blocks one).
- Keep content below the status bar (62) and above the home indicator. **Pin what hugs an edge
  or the middle** with an anchor rather than working out where that is from the screen's size;
  leave unpinned what belongs with content of a fixed size (a hint under the controls).
- Pictures are drawn with views. No image files.
- Text sizes: 34/700 for a title, 17 for body, 15 or 13 for secondary.
- Real words: names, places, times, prices. Keep to a few views; a person must be able to read
  the whole outline at a glance.

## Check your work

Run these, and look at the pictures:

```bash
swift test --filter <Name>ExampleTests
swift test --filter PatternTests          # every cable joins real ports of fitting types; saves and reopens
swift test --filter PatchGridTests        # every patch on the grid
swift test --filter TextAndGalleryTests   # every gallery card gets a picture
swift run papertool viewer <id> build/<id>-start.png
swift run papertool viewer <id> build/<id>-tapped.png --tap x,y --seconds 1
swift run papertool editor <id> build/<id>-graph.png
swift test                                # everything, last
```

- [ ] Does the first picture look like a finished screen, inside the status bar and home
      indicator, with nothing cut off or overlapping?
- [ ] Is every icon drawn (no empty boxes), in one set?
- [ ] Does the tapped picture show the change the hint promises?
- [ ] In the graph picture, is every working patch inside a comment, are the comments readable
      and apart, and does no cable run behind a patch?
- [ ] Do the title and summary describe what the pictures show?
- [ ] Is nothing named "Layer 1", "Patch", "Untitled"?

## Hard rules

- No assets unless the idea is about media; examples draw their pictures with views.
- Keep the example offline: no network request to a real address, no AI patches that need a
  key. (`apple-on-device` models are allowed only in showcase items, and need a fake-host test
  plus a live test that skips when the model is missing; see `OnDeviceChatTests.swift`,
  `RecipeExampleTests.swift` and `Tests/PaperHostTests/AppleIntelligenceTests.swift`.)
- In a shader, Metal needs `max(x, 1.0)`, not `max(x, 1)`.
- Do not change other examples or tests you did not need to.

## When to stop and ask

Stop and report, instead of working round it, when:

- a port or patch you need is not in `papertool reference`;
- the prototype does something you did not cable (a touch reaches the wrong view, a value is
  not finite, it never comes to rest);
- a test outside your own fails;
- making it work would mean touching the engine, the renderer or the editor.

Say what you tried, what happened, and the smallest example that shows it.
