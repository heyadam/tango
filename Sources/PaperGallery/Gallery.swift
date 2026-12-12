import Foundation
import PaperModel

/// The prototypes that ship with the app, for the gallery, the player and `papertool`: each one
/// a `.tango` file in `Sources/PaperGallery/Examples/`, made and edited in Tango itself.
public struct GalleryItem: Identifiable, Sendable {
    public enum Section: String, Sendable, CaseIterable {
        /// Finished-looking prototypes where shaders, glass, 3D, AI and motion work together.
        case showcase = "Showcase"
        /// One reusable solution each.
        case patterns = "Patterns"
    }

    /// Short and stable: what `papertool` takes as a document name.
    public let id: String
    public let title: String
    public let summary: String
    public let section: Section
    /// The example's file in `Sources/PaperGallery/Examples/`, without its extension.
    public let fileName: String

    /// Where the bundled file is.
    public var url: URL? {
        Bundle.module.url(forResource: fileName, withExtension: DocumentPackage.fileExtension, subdirectory: "Examples")
    }

    /// The example is not in the app's bundle: a packaging fault, which the app reports as it
    /// would a file it cannot open.
    public struct Missing: LocalizedError {
        public let fileName: String
        public var errorDescription: String? { "The example \"\(fileName)\" is missing from the app." }
        public var recoverySuggestion: String? { "Reinstall tango to get it back." }
    }

    /// The document with its assets, read from its file each time, so every caller has its own
    /// copy. What the app, the player and `papertool` open an example with.
    public func load() throws -> DocumentPackage {
        guard let url else { throw Missing(fileName: fileName) }
        return try DocumentPackage(contentsOf: url)
    }

    /// `load()` for tests and tools, where a missing example is a broken build: it stops with
    /// the file's name instead of handing back an empty document.
    public func package() -> DocumentPackage {
        do { return try load() } catch {
            preconditionFailure("The gallery's \(fileName).\(DocumentPackage.fileExtension) did not load: \(error)")
        }
    }

    public func make() -> Document { package().document }
}

public enum Gallery {
    public static let items: [GalleryItem] = [
        GalleryItem(id: "tahoe", title: "Tahoe Drive", summary: "Drive from sunset to moonlight along Lake Tahoe. Tilt the phone to look around, tap Snow FX for flurries or compare recorded weather reports.",
                    section: .showcase, fileName: "TahoeDrive"),
        GalleryItem(id: "snow", title: "Tahoe Snow", summary: "Tap between the gondola, lake and forest to compare 24-hour snowfall at three Tahoe resorts during an archived storm.",
                    section: .showcase, fileName: "TahoeSnow"),
        GalleryItem(id: "flight", title: "Flight Tracker", summary: "Follow a jet through sunrise from San Francisco to Geneva via Lisbon. Drag to orbit or scrub the route.",
                    section: .showcase, fileName: "FlightTracker"),
        GalleryItem(id: "chat", title: "On-Device Chat", summary: "A chat answered by Apple's model on this device: answers stream in, the chat is kept, and the composer glows while it thinks.",
                    section: .showcase, fileName: "OnDeviceChat"),
        GalleryItem(id: "recipe", title: "Recipe from What You Have", summary: "Type ingredients or tap a chip: Apple's on-device model streams a structured recipe card with cook time, ingredients and steps.",
                    section: .showcase, fileName: "Recipe"),
        GalleryItem(id: "player", title: "Now Playing", summary: "A music player alive while it plays: a shader mesh of light, a shimmering cover and glass controls, all following one spring.",
                    section: .showcase, fileName: "NowPlaying"),
        GalleryItem(id: "holo", title: "Holographic Card", summary: "Drag the card to tilt it: its foil shader slides a rainbow and moves the glare, and it settles back with a spring.",
                    section: .showcase, fileName: "HoloCard"),
        GalleryItem(id: "forecast", title: "Weather in 3D", summary: "Live 3D weather behind glass cards: switch between sun, storm and snow, drag the sky to orbit it, and pull up the five-day forecast.",
                    section: .showcase, fileName: "WeatherScene"),
        GalleryItem(id: "card", title: "Card That Opens", summary: "One tap opens a story: one spring value moves its place, size, corners and the dimming together.",
                    section: .patterns, fileName: "Card"),
        GalleryItem(id: "kit", title: "Settings from the Shelf", summary: "A whole screen from the iOS components: bars, grouped rows, a switch, an alert. Two cables.",
                    section: .patterns, fileName: "SystemKit"),
        GalleryItem(id: "flow", title: "Screens and Flows", summary: "Four screens and three transitions: a row pushes one in, a card morphs into a story, and a button brings up a sheet.",
                    section: .patterns, fileName: "ScreenFlow"),
        GalleryItem(id: "header", title: "Sticky Header", summary: "A tall header that shrinks to a bar as the trips scroll under it.",
                    section: .patterns, fileName: "StickyHeader"),
        GalleryItem(id: "pinch", title: "Pinch to Zoom", summary: "Fingers move, zoom and turn a picture at once; it springs back.",
                    section: .patterns, fileName: "PinchZoom"),
        GalleryItem(id: "video", title: "Video Scrubbing", summary: "A clip that plays on its own and follows a finger along a bar.",
                    section: .patterns, fileName: "VideoScrubbing"),
        GalleryItem(id: "photos", title: "Photo Wall", summary: "Choose photos and see them appear in a scrollable grid in selection order.",
                    section: .patterns, fileName: "PhotoWall"),
        GalleryItem(id: "product", title: "Product in 3D", summary: "A statue in three dimensions: drag to circle it, pick a finish, or tune the studio lighting with its tool.",
                    section: .patterns, fileName: "ProductScene"),
    ]

    public static func item(_ id: String) -> GalleryItem? { items.first { $0.id == id } }
}
