import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct VideoScrubbing {
        public let document: Document
        public let clip: LayerID
        public let scrubber: LayerID
        public let knob: LayerID
        public let time: NodeID

        /// The clip it plays, written by `papertool sample-video`: four seconds.
        public static let clipName = "Sunset.mov"
        public static var assets: [String: Data] {
            guard let url = Bundle.module.url(forResource: "Sunset", withExtension: "mov", subdirectory: "Media"),
                  let data = try? Data(contentsOf: url) else { return [:] }
            return [clipName: data]
        }

        public static let track = (x: 20.0, y: 372.0, width: 362.0)
    }

    /// A video that plays and loops by itself. A finger on the bar under it pauses it and
    /// moves its time; let go and it plays on from there. The knob follows the video.
    public static func videoScrubbing() -> VideoScrubbing {
        typealias S = ExampleStyle
        let track = VideoScrubbing.track
        let clip = Layer(name: "Clip", kind: .video, properties: [
            .position: .point(Point2(x: S.margin, y: 150)), .size: .size(Size2(width: S.column, height: 204)),
            .video: .text(VideoScrubbing.clipName), .cornerRadius: .number(24),
        ])
        let rail = Layer(name: "Track", kind: .view, properties: [
            .position: .point(Point2(x: track.x, y: track.y + 21)), .size: .size(Size2(width: track.width, height: 6)),
            .fill: .color(S.hairline), .cornerRadius: .number(3),
        ])
        let played = Layer(name: "Played", kind: .view, properties: [
            .position: .point(Point2(x: track.x, y: track.y + 21)), .size: .size(Size2(width: 0, height: 6)),
            .fill: .color(S.accent), .cornerRadius: .number(3),
        ])
        let knob = Layer(name: "Knob", kind: .ellipse, properties: [
            .position: .point(Point2(x: track.x - 12, y: track.y + 12)), .size: .size(Size2(width: 24, height: 24)),
            .fill: .color(.white), .shadowRadius: .number(4), .shadowColor: .color(ColorValue(white: 0, alpha: 0.3)),
            .shadowOffset: .point(Point2(x: 0, y: 1)),
        ])
        // What the finger touches: the whole height around the thin track.
        let scrubber = Layer(name: "Scrubber", kind: .view, properties: [
            .position: .point(Point2(x: track.x, y: track.y)), .size: .size(Size2(width: track.width, height: 48)),
        ])
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(S.paper),
        ], children: S.header("Golden Hour", "Sunset") + [
            clip, rail, played, knob, scrubber,
            S.text("Caption", "It plays and loops on its own. Under a finger it stops and follows; let go and it plays on.",
                   at: Point2(x: S.margin, y: 436), size: 15, color: S.secondary, width: S.column, height: 44),
            S.hint(S.pointing(mac: "Click or drag along the bar", touch: "Drag along the bar"), symbol: "hand.draw.fill"),
        ])

        var b = Builder(screen: screen)
        // The finger's place along the track, as seconds of the clip.
        let touch = b.interaction(on: scrubber.id, at: Point2(x: 48, y: 96))
        let split = b.add("splitPoint", at: Point2(x: 336, y: 96))
        let along = b.add("progress", at: Point2(x: 624, y: 96), name: "Along the Track", inputs: [
            "start": .number(track.x), "end": .number(track.x + track.width),
        ])
        let clamp = b.add("clamp", at: Point2(x: 912, y: 96))
        let seconds = b.add("multiply", at: Point2(x: 1200, y: 96), name: "Seconds")
        // It plays except under the finger.
        let still = b.add("not", at: Point2(x: 336, y: 264), name: "Not Touching")
        let video = b.view(clip.id, at: Point2(x: 1488, y: 96))
        // The bar follows the clip.
        let time = b.attach(PatchKind.videoTime, to: clip.id, at: Point2(x: 48, y: 528))
        let fill = b.add("transition", at: Point2(x: 336, y: 528), name: "Played Width", type: .number, inputs: [
            "start": .number(0), "end": .number(track.width),
        ])
        let slide = b.add("transition", at: Point2(x: 336, y: 696), name: "Knob X", type: .number, inputs: [
            "start": .number(track.x - 12), "end": .number(track.x + track.width - 12),
        ])
        let playedView = b.view(played.id, at: Point2(x: 912, y: 528))
        let knobView = b.view(knob.id, at: Point2(x: 912, y: 696))
        b.connect(touch, "position", to: split, "point")
        b.connect(split, "x", to: along, "value")
        b.connect(along, "progress", to: clamp, "value")
        b.connect(clamp, "result", to: seconds, "a")
        b.connect(time, "duration", to: seconds, "b")
        b.connect(seconds, "result", to: video, "time")
        b.connect(touch, "down", to: still, "value")
        b.connect(still, "result", to: video, "playing")
        b.connect(time, "progress", to: fill, "progress")
        b.connect(time, "progress", to: slide, "progress")
        b.connect(fill, "value", to: playedView, "width")
        b.connect(slide, "value", to: knobView, "x")
        b.note("Scrub · The finger's place is a time", around: [touch, split, along, clamp, seconds, still])
        b.note("Follow · The bar shows where the clip is", around: [time, fill, slide])
        return VideoScrubbing(document: b.document, clip: clip.id, scrubber: scrubber.id, knob: knob.id, time: time)
    }
}
