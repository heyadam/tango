extension AgentServer {
    /// What an outside agent needs to bring a screen in from code and carry changes back.
    /// It follows the reference in `get_reference`; the built-in assistant has no code to read.
    static let sketchGuide = """
    # Sketching from code

    tango can be a scratch pad for a screen that already exists in code (SwiftUI, React Native, \
    Web, anything). The code stays the truth. You bring the screen in, the person plays with it, and you \
    carry what they changed back into the code. The app never reads the code: you are the bridge.

    ## Bringing a screen in

    - Read the code for the screen and everything it uses: subviews, theme and token files, the model its data comes from.
    - Call `get_document`. If the document already has views in it, ask the person to open a new one \
    (File > New) rather than building over their work.
    - Give the screen the device's size with `set_properties` on "screen", then build with `edit_document`.
    - Keep the code's structure. One container per view in the code, with the code's name. A subview \
    used several times with different data is built once per use, with the same structure and names each time. \
    A list drawn from an array is a `loopOverArray` into one row.
    - Write `source` on every view and patch: the file, the line, and what it is, such as \
    `ProfileScreen.swift:57 statsCard VStack`. This is how you will find your way back.
    - Keep tokens as tokens. A spacing, radius or color that the code reads from a theme becomes one \
    `value` patch named after the token (`Theme.spacing.m`), cabled to every input that uses it, with \
    `source` naming where the token is defined. The person then changes it once, as in the code.
    - Name state after the code. A `@State var expanded` or `useState` boolean is a `switch` named \
    "expanded"; an enum of up to three mutually exclusive modes within one screen is an `optionSwitch`. Give each the starting value the code has.
    - Keep the code's screens as screens. Each destination of a `NavigationStack`, `.sheet`, \
    `.fullScreenCover` or a stack/modal navigator is a screen (`add_view` kind `screen`), built once, \
    and each way between them is an `add_flow`: a `NavigationLink` or `navigation.navigate` is Push, \
    a sheet or modal is Modal, `dismiss()` or `goBack()` is `back: true`, tabs are Instant.
    - Reproduce motion with the code's numbers. `.spring(response:dampingFraction:)` is a `spring` patch \
    with the same `response` and `damping`. Reanimated's `withSpring({stiffness, damping, mass: 1})` is \
    response 2π/√stiffness and damping ratio damping/(2·√stiffness). A timed animation is an `easing` patch.
    - SwiftUI to tango: `VStack`/`HStack` are a `stack` with `axis`, `spacing` and `alignment`; \
    `ZStack` is a `view` with children placed by x and y; `Spacer()` is a clear view whose mode along the \
    stack is Grow; `.frame(maxWidth: .infinity)` is `widthMode` Grow; a view with no frame is Auto; \
    `.padding(.top, n)` is `paddingTop` on the stack around it; `if flag { view }` is that view's \
    `visible` cabled from the flag; `.background(color, in: RoundedRectangle(cornerRadius:))` is `fill` \
    and `cornerRadius`; `.shadow(color:radius:y:)` is `shadowColor`, `shadowRadius`, `shadowOffset`; \
    `Image(systemName:)` is a `symbol` whose height is about 1.25 times the font size; `.secondary` on \
    a light screen is "#3C3C4399" and `.tertiary` "#3C3C434D"; `Button`, `Toggle`, `Slider` and the \
    other system controls are the prebuilt components, never rebuilt from views: `Button` (its \
    `.buttonStyle` is Style: `.borderedProminent` Filled, `.bordered` Gray or Tinted, `.plain` Plain; \
    it has Corner Radius and Weight), `Toggle`, `Slider` (`in:` is Minimum and Maximum), `Stepper` \
    (`in:` and `step:`), `Picker` with `.segmented` is Segmented Control and with `.menu` Menu Button, \
    `TextField` is Text Field, `.searchable` is Search Field, `ProgressView(value:)` is Progress Bar \
    and `ProgressView()` Activity Indicator, `.navigationTitle` is Navigation Bar and with \
    `.navigationBarTitleDisplayMode(.large)` Large Title Bar (its Scroll Offset from the scroll \
    view's Offset; a `ToolbarItem` at the trailing end is its Action), `TabView` is Tab Bar \
    (Floating on for iOS 26), a bottom `.toolbar` is Toolbar; `List` or `Form` is the Form template \
    and each `Section` a List Section template with one List Row per row (`LabeledContent` is Title \
    and Detail, a `Label` is Title and Symbol, a `Toggle` in a row is Accessory Switch, a \
    `NavigationLink` Accessory Chevron, `.swipeActions` is Swipe Actions Row); `.alert` is Alert, \
    `.confirmationDialog` Action Sheet, `.contextMenu` Context Menu, and a `.sheet` with \
    `presentationDetents` that stays on its screen is the Sheet template (Sheet Height is the \
    detent), where a sheet that is a destination of its own is a screen shown with Modal; \
    `VideoPlayer` or an `AVPlayerLayer` is a `video` (its URL in `video`, `player.rate` in `playbackRate`, \
    a seek is a change to `time`); a `Model3D`, a `RealityView` or a SceneKit `SceneView` is a `scene` (each entity an \
    object: a `MeshResource` box, sphere or plane the shape of that name, a `SimpleMaterial` or \
    `PhysicallyBasedMaterial` its `color`, `metalness` and `roughness`; a model file is named in the report, \
    since only the person can add one). Gestures are patches on the view: `.onTapGesture` or `TapGesture` \
    is `tap` (`count` is `taps`), `LongPressGesture` is `longPress` (`minimumDuration` is `duration`), \
    `DragGesture` is `pan` (`value.translation` is `translation`; its `minimumDistance` of 10 is the \
    slop a pan already has), `MagnifyGesture` is `pinch` (`magnification` is `scale`), `RotateGesture` \
    is `rotation`, and `.simultaneously(with:)` is what `pan`, `pinch` and `rotation` on one view do \
    without being asked. A `@GestureState` that resets is the gesture's value through a `spring` with \
    Hold on while the gesture is under way. In UIKit each `UI…GestureRecognizer` is the patch of the \
    same name.
    - React Native to tango: a `View` is a `stack` (`flexDirection` is `axis`, `gap` is \
    `spacing`, `alignItems` is `alignment`, `justifyContent` is `distribution`, `flex: 1` is Grow); \
    `position: "absolute"` is `absolute`; `Text` is `text`; `borderRadius` is `cornerRadius`; \
    `Pressable` is an `interaction` patch on the view; `expo-video`'s `VideoView` is a `video`; \
    a react-three-fiber `Canvas` or an expo-gl scene is a `scene` (each `mesh` an object, a \
    `meshStandardMaterial` its `color`, `metalness` and `roughness`); \
    `Switch`, `Alert.alert`, `ActionSheetIOS`, `ActivityIndicator`, `TextInput` and a navigator's \
    header and tab bar are the prebuilt components of those names, as in the SwiftUI list above. \
    React Native Gesture Handler's `Gesture.Tap()` (`numberOfTaps` is `taps`), `LongPress()` \
    (`minDuration` in milliseconds is `duration` in seconds), `Pan()` (`translationX`/`Y` is \
    `translation`, `activeOffsetX` alone is `direction` Horizontal), `Pinch()` and `Rotation()` \
    (radians there, degrees here) are the patches of those names; `Gesture.Simultaneous` of the last \
    three is what they do on one view.
    - Web (HTML/CSS/React) to tango:
      - Layout and views: `display: flex` is a `stack` (CSS defaults to `row`, so set `axis` to \
    Horizontal unless `flex-direction: column` since tango stacks default to Vertical; `gap` is \
    `spacing`, `align-items` is `alignment`, `justify-content` is `distribution`, `flex: 1` is \
    `widthMode`/`heightMode` Grow, `padding-*` is \
    `paddingTop`/`paddingBottom`/`paddingLeft`/`paddingRight`); `display: grid` with equal columns \
    is a `grid` (`columns`); `overflow: auto`/`scroll` is a `scrollView` (or `scrolls` on a \
    `stack`); `position: absolute` is `absolute`; conditional render (`flag && <El />`) is that \
    view's `visible`; `<p>`/`<span>` is `text`, `<img>` is `image`, `<input>` is `textField` (map \
    `<textarea>` only as a single-line `textField` approximation because tango submits on Return and \
    flattens pasted line breaks; note the lost multiline behavior), `<video>` is `video`, and \
    Three.js / React Three Fiber (`Canvas`) is `scene` (each mesh an object with `color`, `metalness` \
    and `roughness`).
      - Visuals: `border-radius` is `cornerRadius`, `border` is `strokeWidth` and `strokeColor`, \
    `box-shadow` is `shadowColor`, `shadowRadius` and `shadowOffset`, `backdrop-filter: blur(...)` is \
    `backgroundBlur`, `opacity` is `opacity`, and `transform` scale/rotate is `scale` and `rotation`.
      - Tokens, state and events: CSS custom properties and Tailwind theme tokens are `value` patches; \
    a boolean `useState` is a `switch`, and up to three mutually exclusive modes are an `optionSwitch`; \
    `onClick` is `tap`, pressed state uses `interaction` (`down` is boolean) and `:hover` uses `hover` \
    (`hovering` is boolean). When a one-shot handler needs a pulse, `onPointerDown` is \
    `interaction.down` through `pulse.turnedOn` (`onPointerUp` through `pulse.turnedOff`) and \
    `onPointerEnter` is `hover.hovering` through `pulse.turnedOn` (`onPointerLeave` through \
    `pulse.turnedOff`).
      - Transitions and springs: a single-segment CSS `transition` is an `easing` patch with \
    `cubic-bezier(...)` control points (expand CSS keywords so they do not fall back to Tango's \
    curves: `ease` is `cubic-bezier(0.25, 0.1, 0.25, 1)`, `ease-in` is `cubic-bezier(0.42, 0, 1, 1)`, \
    `ease-out` is `cubic-bezier(0, 0, 0.58, 1)`, `ease-in-out` is `cubic-bezier(0.42, 0, 0.58, 1)`, and \
    `linear` is `"Linear"`; `steps(...)` timing, multi-step `@keyframes`, and arbitrary `linear(...)` \
    curves are not represented by a single `easing` or `spring` patch, though `get_changes` exports \
    springs as `linear(...)`), and Framer Motion / Motion `{stiffness, damping, mass}` springs are \
    `spring` (`response` is `2π·√(mass/stiffness)`, `damping` is `damping/(2·√(mass·stiffness))`).
      - Desktop screens: for sizing the prototype screen (in place of phone presets with \
    `set_properties`), call `set_device` with `"macbook-pro"` (`1440 × 900`, matched by template id \
    or name) or custom `width` and `height`.
    - Icons, fonts and images in code keep their source. SwiftUI's `Image(systemName:)` is an SF \
    Symbol; `lucide-react-native` / `lucide-react` (`<Heart />`, `<ShoppingCart />`) is `lucide:` \
    with the name in kebab case (`lucide:shopping-cart`), its `strokeWidth` times 200 the view's \
    `fontWeight` and its `size` the view's width and height; `@expo/vector-icons` or \
    `react-native-vector-icons` `MaterialIcons` / `MaterialCommunityIcons` and Jetpack's \
    `Icons.Rounded.Favorite` are `material-rounded:` (or `material:` for Outlined and Filled, \
    `material-sharp:` for Sharp) with the name in snake case, `.fill` for a filled one. An icon from \
    another set (Feather is close to Lucide; Ionicons, FontAwesome, Phosphor) is the nearest Lucide \
    or Material icon: say so to the person. `.font(.custom("Inter", size: 17))`, \
    `fontFamily: "Inter_600SemiBold"` from `@expo-google-fonts` or a `useFonts` map is `fontFamily` \
    "Inter" with the weight in `fontWeight`; `.font(.system(.body, design: .rounded))` is "SF Pro \
    Rounded", `.serif` "New York", `.monospaced` "SF Mono"; `.italic()` or `fontStyle: "italic"` is \
    `italic`. A font the app has not got (a licensed brand font) is the nearest Google family: say \
    which. Images in an asset catalog or `require("./photo.jpg")` are placeholders here: an \
    `unsplashPhoto` with a search for what the picture shows, or, when the person attaches the real \
    file, that file.
    - Check your work against the real thing. Get a picture of the real screen (a simulator screenshot, \
    a preview, a test render) and call `compare_prototype` with its path: it returns the picture and \
    the prototype side by side. Fix what differs and compare again, for each state worth checking \
    (`tap` and `seconds` work as in `view_prototype`).
    - When it matches, call `mark_baseline` with `source` naming the screen. Tell the person briefly \
    what you could only approximate.

    ## Carrying changes back

    - Call `get_changes` with `pictures` true. It lists what differs from the starting point: views \
    changed (each property from and to), added, removed, moved and reordered; patches and cables; and \
    under `motion` every animation whose feel changed, with what it drives, what starts it, and its \
    numbers as SwiftUI, Reanimated and CSS write them.
    - Find each change in the code by its `source` and make it there, in the code's own way. If the \
    value comes from a token or a shared style, either change the token (say how many places that \
    affects) or override it locally, whichever the change calls for; when unsure, ask.
    - A new view is new code beside what its `parent` and `after` name. A view that is gone is removed \
    from the code. New patches describe behavior to write: read them and their cables as a specification.
    - Tell the person what you changed and anything you could not carry over. Then call `mark_baseline` \
    again, so the next `get_changes` starts from here.
    """
}
