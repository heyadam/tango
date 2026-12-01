import Foundation
import PaperModel

/// The prototypes that ship with the app, for the gallery, `papertool` and `Examples/`.
public struct GalleryItem: Identifiable, Sendable {
    /// Whether it only works with a pointer that hovers (a mouse or trackpad), which a
    /// phone's touch screen does not have: the iPhone player leaves it out.
    public var needsHoveringPointer: Bool { id == "hover" }

    public enum Section: String, Sendable, CaseIterable {
        /// Finished-looking prototypes where shaders, glass and motion work together.
        case showcase = "Showcase"
        /// Whole prototypes that show a workflow.
        case examples = "Examples"
        /// One reusable solution each.
        case patterns = "Patterns"
    }

    /// Short and stable: what `papertool` takes as a document name.
    public let id: String
    public let title: String
    public let summary: String
    public let section: Section
    /// The file in `Examples/`, without its extension.
    public let fileName: String
    /// The files the document uses, such as a video, by asset name.
    public var assets: @Sendable () -> [String: Data] = { [:] }
    public let make: @Sendable () -> Document

    /// The document with its assets, as it is opened or written.
    public func package() -> DocumentPackage { DocumentPackage(document: make(), assets: assets()) }
}

public enum Gallery {
    public static let items: [GalleryItem] = [
        GalleryItem(id: "player", title: "Now Playing", summary: "A music player alive while it plays: a shader mesh of light, a shimmering cover and glass controls, all following one spring.",
                    section: .showcase, fileName: "NowPlaying") { SampleDocuments.nowPlaying().document },
        GalleryItem(id: "weather", title: "Sky Through the Day", summary: "Drag to scrub the hour: one shader paints the sun, golden light, stars and clouds, and a script writes the forecast.",
                    section: .showcase, fileName: "Weather") { SampleDocuments.weather().document },
        GalleryItem(id: "holo", title: "Holographic Card", summary: "Drag the card to tilt it: its foil shader slides a rainbow and moves the glare, and it settles back with a spring.",
                    section: .showcase, fileName: "HoloCard") { SampleDocuments.holoCard().document },
        GalleryItem(id: "chat", title: "On-Device Chat", summary: "A chat in the manner of ChatGPT, answered by Apple's model on this device: answers stream in, the chat is kept, and the composer glows while it thinks. Free and private.",
                    section: .showcase, fileName: "OnDeviceChat") { SampleDocuments.onDeviceChat().document },
        GalleryItem(id: "snow", title: "Snow Report", summary: "A two-screen ski resort report: the mountain card morphs into a live summit view, and an elevation switcher animates the peaks and snow data.",
                    section: .showcase, fileName: "SnowReport") { SampleDocuments.snowReport().document },
        GalleryItem(id: "stocks", title: "Stock Picker", summary: "A two-screen watchlist and chart explorer: tapping a stock morphs the card into a live chart where you scrub the price curve and switch ranges.",
                    section: .showcase, fileName: "StockPicker") { SampleDocuments.stockPicker().document },
        GalleryItem(id: "product", title: "Product in 3D", summary: "A speaker drawn in three dimensions with real light: drag to circle it and it springs back, and a swatch gives it another finish.",
                    section: .showcase, fileName: "ProductScene") { SampleDocuments.productScene().document },
        GalleryItem(id: "forecast", title: "Weather in 3D", summary: "A forecast whose weather is three-dimensional: tap a day and the sun sinks away, clouds gather and darken, and rain, snow or a storm with lightning sets in.",
                    section: .showcase, fileName: "WeatherScene", assets: { WeatherModels.assets }) { SampleDocuments.weatherScene().document },
        GalleryItem(id: "ski", title: "Ski Track 3D", summary: "A two-screen 3D ski tracker: orbit the sculpted alpine peak, tap a run to morph full-bleed, and scrub or replay your descent along the glowing 3D trail.",
                    section: .showcase, fileName: "SkiTrack", assets: { SkiModels.assets }) { SampleDocuments.skiTrack().document },
        GalleryItem(id: "glass", title: "Liquid Glass", summary: "Drag a refractive droplet across vibrant artwork to melt into a glass capsule, with chromatic dispersion, velocity stretch and switchable finishes.",
                    section: .showcase, fileName: "LiquidGlass") { SampleDocuments.liquidGlass().document },
        GalleryItem(id: "thermostat", title: "Smart Thermostat", summary: "Drag the glowing thermal dial or tap − / + to adjust room climate as the ring shifts between cooling, eco and heating.",
                    section: .showcase, fileName: "SmartThermostat") { SampleDocuments.smartThermostat().document },
        GalleryItem(id: "eq", title: "Sound Equalizer", summary: "Pick an acoustic profile to morph five headphone frequency bands and a live spline response shader together.",
                    section: .showcase, fileName: "SoundEqualizer") { SampleDocuments.soundEqualizer().document },
        GalleryItem(id: "card", title: "Card That Opens", summary: "One tap opens a story: one spring value moves its place, size, corners and the dimming together.",
                    section: .examples, fileName: "Card") { SampleDocuments.card().document },
        GalleryItem(id: "signin", title: "Typing a Name", summary: "What is typed drives a greeting, and wakes the button once there is a name.",
                    section: .examples, fileName: "SignIn") { SampleDocuments.signIn().document },
        GalleryItem(id: "search", title: "Searching a List", summary: "A search field that narrows a list as you type.",
                    section: .examples, fileName: "SearchList") { SampleDocuments.searchList().document },
        GalleryItem(id: "people", title: "List from a Loop", summary: "One row repeated for every name; the graph knows which was tapped.",
                    section: .examples, fileName: "People") { SampleDocuments.people().document },
        GalleryItem(id: "live", title: "List from Live Data", summary: "A network request with loading, success and failure states.",
                    section: .examples, fileName: "LiveList") { SampleDocuments.liveList().document },
        GalleryItem(id: "controls", title: "iOS Controls", summary: "The prebuilt switch, slider, stepper, button and tab bar, wired up.",
                    section: .examples, fileName: "Controls") { SampleDocuments.controls().document },
        GalleryItem(id: "kit", title: "Settings from the Shelf", summary: "A whole screen from the iOS components: bars, grouped rows, a switch, an alert. Three cables.",
                    section: .examples, fileName: "SystemKit") { SampleDocuments.systemKit().document },
        GalleryItem(id: "camera", title: "Camera with Feedback", summary: "A viewfinder with a shutter, a haptic and a sound.",
                    section: .examples, fileName: "Camera") { SampleDocuments.camera().document },
        GalleryItem(id: "sheet", title: "Bottom Sheet", summary: "A sheet over a map that follows a finger, then settles open or closed.",
                    section: .patterns, fileName: "Sheet") { SampleDocuments.sheet().document },
        GalleryItem(id: "list", title: "Scrolling List", summary: "An inbox that scrolls with physics and sends its offset to the title.",
                    section: .patterns, fileName: "List") { SampleDocuments.scrollingList().document },
        GalleryItem(id: "header", title: "Sticky Header", summary: "A tall header that shrinks to a bar as the trips scroll under it.",
                    section: .patterns, fileName: "StickyHeader") { SampleDocuments.stickyHeader().document },
        GalleryItem(id: "swipe", title: "Swipe Menu", summary: "A message that slides aside on a swipe to show Delete.",
                    section: .patterns, fileName: "SwipeMenu") { SampleDocuments.swipeMenu().document },
        GalleryItem(id: "flow", title: "Screens and Flows", summary: "Three screens: a row pushes one in, a button brings one up, and each goes back.",
                    section: .patterns, fileName: "ScreenFlow") { SampleDocuments.screenFlow().document },
        GalleryItem(id: "morph", title: "Card to Screen", summary: "A card grows into its own screen and back: views named the same move between screens.",
                    section: .patterns, fileName: "MorphingCard") { SampleDocuments.morphingCard().document },
        GalleryItem(id: "pinch", title: "Pinch to Zoom", summary: "Fingers move, zoom and turn a picture at once; it springs back.",
                    section: .patterns, fileName: "PinchZoom") { SampleDocuments.pinchZoom().document },
        GalleryItem(id: "hover", title: "Hover Highlight", summary: "A button that lifts and glows while a pointer rests on it.",
                    section: .patterns, fileName: "HoverButton") { SampleDocuments.hoverButton().document },
        GalleryItem(id: "aurora", title: "Shader Background", summary: "A background drawn by Metal code, with an input a tap drives.",
                    section: .patterns, fileName: "ShaderBackground") { SampleDocuments.shaderBackground().document },
        GalleryItem(id: "lens", title: "Shader Lens", summary: "A shader over ordinary views: a lens that magnifies whatever is under a finger.",
                    section: .patterns, fileName: "ShaderLens") { SampleDocuments.shaderLens().document },
        GalleryItem(id: "carousels", title: "Nested Scrolling", summary: "Carousels inside a page: the drag's direction picks which one scrolls.",
                    section: .patterns, fileName: "NestedScroll") { SampleDocuments.nestedScroll().document },
        GalleryItem(id: "photos", title: "Selecting Photos", summary: "A grid from one repeated view, with checkmarks and a count.",
                    section: .examples, fileName: "PhotoSelection") { SampleDocuments.photoSelection().document },
        GalleryItem(id: "espresso", title: "Espresso Dial-In", summary: "Pick a brew style or drag target yield to see shot ratio, extraction time, tasting notes and crema fill update live.",
                    section: .examples, fileName: "EspressoDialIn") { SampleDocuments.espressoDialIn().document },
        GalleryItem(id: "pomodoro", title: "Focus Timer", summary: "Switch between Focus and Break moods and start a calm radial progress countdown that costs nothing while paused.",
                    section: .examples, fileName: "FocusTimer") { SampleDocuments.focusTimer().document },
        GalleryItem(id: "boarding", title: "Boarding Pass", summary: "Tap the flight pass to morph seamlessly into a full-screen high-contrast gate scanner and barcode.",
                    section: .examples, fileName: "BoardingPass") { SampleDocuments.boardingPass().document },
        GalleryItem(id: "splitbill", title: "Tip & Split", summary: "Pick a tip percentage and adjust diners to recalculate each share and the meal-to-tip bar smoothly.",
                    section: .examples, fileName: "TipSplit") { SampleDocuments.tipSplit().document },
        GalleryItem(id: "flashcards", title: "Language Deck", summary: "Tap a Japanese flashcard to spring open its meaning, then swipe or tap Got it to advance and track mastery.",
                    section: .examples, fileName: "LanguageDeck") { SampleDocuments.languageDeck().document },
        GalleryItem(id: "habit", title: "Daily Habits", summary: "Check off morning rituals with springy checkmarks, a live completion bar and an all-done celebration.",
                    section: .examples, fileName: "DailyHabits") { SampleDocuments.dailyHabits().document },
        GalleryItem(id: "booking", title: "Hotel Room Picker", summary: "Compare Kyoto suites, push to an itemized stay summary, and adjust nights to see pricing update live.",
                    section: .examples, fileName: "HotelBooking") { SampleDocuments.hotelBooking().document },
        GalleryItem(id: "video", title: "Video Scrubbing", summary: "A clip that plays on its own and follows a finger along a bar.",
                    section: .patterns, fileName: "VideoScrubbing", assets: { SampleDocuments.VideoScrubbing.assets }) {
            SampleDocuments.videoScrubbing().document
        },
        GalleryItem(id: "holdpay", title: "Hold to Send", summary: "Press and hold to charge the confirmation bar and send money safely; release early to cancel.",
                    section: .patterns, fileName: "HoldToSend") { SampleDocuments.holdToSend().document },
    ]

    public static func item(_ id: String) -> GalleryItem? { items.first { $0.id == id } }
}
