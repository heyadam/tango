import Foundation
import PaperModel

/// The prototypes that ship with the app, for the gallery, `papertool` and `Examples/`.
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
        GalleryItem(id: "chat", title: "On-Device Chat", summary: "A chat answered by Apple's model on this device: answers stream in, the chat is kept, and the composer glows while it thinks.",
                    section: .showcase, fileName: "OnDeviceChat") { SampleDocuments.onDeviceChat().document },
        GalleryItem(id: "recipe", title: "Recipe from What You Have", summary: "Type ingredients or tap a chip: Apple's on-device model streams a structured recipe card with cook time, ingredients and steps.",
                    section: .showcase, fileName: "Recipe") { SampleDocuments.recipe().document },
        GalleryItem(id: "player", title: "Now Playing", summary: "A music player alive while it plays: a shader mesh of light, a shimmering cover and glass controls, all following one spring.",
                    section: .showcase, fileName: "NowPlaying") { SampleDocuments.nowPlaying().document },
        GalleryItem(id: "holo", title: "Holographic Card", summary: "Drag the card to tilt it: its foil shader slides a rainbow and moves the glare, and it settles back with a spring.",
                    section: .showcase, fileName: "HoloCard") { SampleDocuments.holoCard().document },
        GalleryItem(id: "forecast", title: "Weather in 3D", summary: "A forecast whose weather is three-dimensional: tap a day and the sun sinks away, clouds gather and darken, and rain, snow or a storm with lightning sets in.",
                    section: .showcase, fileName: "WeatherScene", assets: { WeatherModels.assets }) { SampleDocuments.weatherScene().document },
        GalleryItem(id: "card", title: "Card That Opens", summary: "One tap opens a story: one spring value moves its place, size, corners and the dimming together.",
                    section: .patterns, fileName: "Card") { SampleDocuments.card().document },
        GalleryItem(id: "kit", title: "Settings from the Shelf", summary: "A whole screen from the iOS components: bars, grouped rows, a switch, an alert. Three cables.",
                    section: .patterns, fileName: "SystemKit") { SampleDocuments.systemKit().document },
        GalleryItem(id: "flow", title: "Screens and Flows", summary: "Four screens and three transitions: a row pushes one in, a card morphs into a story, and a button brings up a sheet.",
                    section: .patterns, fileName: "ScreenFlow") { SampleDocuments.screenFlow().document },
        GalleryItem(id: "header", title: "Sticky Header", summary: "A tall header that shrinks to a bar as the trips scroll under it.",
                    section: .patterns, fileName: "StickyHeader") { SampleDocuments.stickyHeader().document },
        GalleryItem(id: "pinch", title: "Pinch to Zoom", summary: "Fingers move, zoom and turn a picture at once; it springs back.",
                    section: .patterns, fileName: "PinchZoom") { SampleDocuments.pinchZoom().document },
        GalleryItem(id: "video", title: "Video Scrubbing", summary: "A clip that plays on its own and follows a finger along a bar.",
                    section: .patterns, fileName: "VideoScrubbing", assets: { SampleDocuments.VideoScrubbing.assets }) {
            SampleDocuments.videoScrubbing().document
        },
        GalleryItem(id: "product", title: "Product in 3D", summary: "A speaker with a glass lens in three dimensions: drag to circle it, pick a finish, or tune materials with its tool.",
                    section: .patterns, fileName: "ProductScene") { SampleDocuments.productScene().document },
    ]

    public static func item(_ id: String) -> GalleryItem? { items.first { $0.id == id } }
}
