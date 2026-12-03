import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Video Scrubbing example (`video`), with what its tests reach for.
    public struct VideoScrubbing {
        public let document: Document
        /// The files the document uses by asset name: the clip.
        public let assets: [String: Data]
        public let clip: LayerID
        public let scrubber: LayerID
        public let knob: LayerID
        /// The clip's Video Time patch.
        public let time: NodeID

        /// The clip it plays, in the example's assets: four seconds.
        public static let clipName = "Sunset.mov"
        /// Where the bar is: the Scrubber view's place and width.
        public static let track = (x: 20.0, y: 372.0, width: 362.0)
    }

    public static func videoScrubbing() -> VideoScrubbing {
        let file = ExampleFile("video")
        return VideoScrubbing(
            document: file.document, assets: file.package.assets, clip: file.layer("Clip"),
            scrubber: file.layer("Scrubber"), knob: file.layer("Knob"),
            // The Video Time patch is unnamed: the one attached to the clip.
            time: file.node(kind: "videoTime", on: "Clip")
        )
    }
}
