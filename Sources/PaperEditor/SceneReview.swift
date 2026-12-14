import CoreGraphics
import Foundation
import ImageIO
import PaperModel

/// At most one compressed contact sheet per active turn. Custom shots always render afresh.
final class SceneReview {
    struct Key: Equatable {
        let scene: LayerID
        let screen: LayerID?
        let scope: ComponentID?
        let revision: Int
        let registry: Int
        let assets: [String: Data]
    }

    final class Capture {
        let state: SceneReview
        let scene: LayerID
        let key: Key?
        var yaw: Double?
        var notes = ""

        init(state: SceneReview, scene: LayerID, key: Key?) {
            self.state = state
            self.scene = scene
            self.key = key
        }
    }

    var cached: (key: Key, image: Data, notes: String)?
    var reference: SceneDiagnostics.Metrics?
    private var previous: (LayerID, SceneDiagnostics.Metrics)?
    var needsSheet: Bool { previous == nil }

    func assess(_ now: SceneDiagnostics.Metrics, scene: LayerID) -> String {
        var lines: [String] = []
        if let reference { lines.append("Hero vs attachment · " + now.compared(to: reference)) }
        if let previous, previous.0 == scene {
            lines.append("Hero vs previous preview · " + now.compared(to: previous.1))
        }
        previous = (scene, now)
        return lines.map { "\n" + $0 }.joined()
    }

    /// Two renders, one local crop. No extra GPU pass for the detail view.
    @concurrent static func compose(hero: Data, alternate: Data) async -> Data? {
        sheet(hero: hero, alternate: alternate)
    }

    nonisolated static func sheet(hero: Data, alternate: Data) -> Data? {
        func decode(_ data: Data) -> CGImage? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let first = decode(hero), let second = decode(alternate) else { return nil }
        let w = CGFloat(first.width), h = CGFloat(first.height)
        let edge = min(w, h) * 0.58
        guard let detail = first.cropping(to: CGRect(x: (w-edge)/2, y: (h-edge)/2, width: edge, height: edge)) else { return nil }
        let portrait = h > w * 1.15
        let size = portrait ? CGSize(width: 1104, height: 656) : CGSize(width: 1120, height: 720)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0.11, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        func draw(_ image: CGImage, _ box: CGRect) {
            let ratio = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
            let width = CGFloat(image.width)*ratio, height = CGFloat(image.height)*ratio
            context.draw(image, in: CGRect(x: box.midX-width/2, y: box.midY-height/2, width: width, height: height))
        }
        if portrait {
            for (i, image) in [first, second, detail].enumerated() {
                draw(image, CGRect(x: CGFloat(i)*368+4, y: 4, width: 360, height: 648))
            }
        } else {
            draw(first, CGRect(x: 4, y: 4, width: 744, height: 712))
            draw(second, CGRect(x: 756, y: 364, width: 360, height: 352))
            draw(detail, CGRect(x: 756, y: 4, width: 360, height: 352))
        }
        guard let result = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, result, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
