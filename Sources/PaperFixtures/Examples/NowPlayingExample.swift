import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Now Playing example (`player`), with what its tests reach for.
    public struct NowPlaying {
        public let document: Document
        public let background: LayerID
        public let cover: LayerID
        public let play: LayerID
        public let glyph: LayerID
        public let played: LayerID
        public let playing: NodeID
        public let energy: NodeID

        public static let coverSide: Double = 330
        public static let trackWidth: Double = 330
        /// The song's length and where it starts, in seconds (its Clock script).
        public static let duration: Double = 223
        public static let start: Double = 72
    }

    public static func nowPlaying() -> NowPlaying {
        let file = ExampleFile("player")
        return NowPlaying(
            document: file.document, background: file.layer("Light"), cover: file.layer("Cover"),
            play: file.layer("Play"), glyph: file.layer("Play/Glyph"), played: file.layer("Played"),
            playing: file.node("Playing"), energy: file.node("Energy")
        )
    }
}
