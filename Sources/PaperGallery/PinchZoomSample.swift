import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct PinchZoom {
        public let document: Document
        public let photo: LayerID
        public let pan: NodeID
        public let pinch: NodeID
        public let rotation: NodeID
    }

    /// A picture that fingers move, zoom and turn, all at once, and that springs back when
    /// they lift. Pan, Pinch and Rotation on one view go together; each drives a spring
    /// that follows it while it is under way (Hold) and settles when it ends.
    public static func pinchZoom() -> PinchZoom {
        typealias S = ExampleStyle
        let side = 322.0
        // Centered across the screen: x counts from its middle to the screen's.
        let rest = Point2(x: 0, y: 180)
        var photo = S.scene("Photo", size: Size2(width: side, height: side), sky: ColorValue(hex: "#8FD3E8")!,
                            hills: (ColorValue(hex: "#4FB39B")!, ColorValue(hex: "#2E7F72")!),
                            sun: ColorValue(hex: "#FFF6D8")!, subject: "mountain.2.fill", radius: 32)
        photo.properties[.anchor] = .point(S.Pin.top)
        photo.properties[.position] = .point(rest)
        photo.properties[.shadowColor] = .color(S.shadow)
        photo.properties[.shadowRadius] = .number(24)
        photo.properties[.shadowOffset] = .point(Point2(x: 0, y: 12))
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(S.paper),
        ], children: S.header("Gestures", "Look Closer") + [
            photo,
            S.text("Caption", "Fingers move, zoom and turn the picture at once. Let go and it springs back.",
                   at: Point2(x: 40, y: 540), size: 15, color: S.secondary, width: S.device.width - 80, height: 44, align: "Center"),
            S.hint(S.pointing(mac: "Drag it; hold Option to pinch and twist", touch: "Drag it; pinch and twist with two fingers"), symbol: "hand.pinch.fill"),
        ])

        var b = Builder(screen: screen)
        func spring(_ name: String, target: Double, at position: Point2) -> NodeID {
            b.add("spring", at: position, name: name, inputs: [
                "target": .number(target), "response": .number(0.3), "damping": .number(0.7),
            ])
        }
        let pan = b.attach(PatchKind.pan, to: photo.id, at: Point2(x: 48, y: 96))
        let travel = b.add("splitPoint", at: Point2(x: 336, y: 96))
        let x = spring("X", target: rest.x, at: Point2(x: 624, y: 96))
        let y = spring("Y", target: rest.y, at: Point2(x: 624, y: 312))
        let pinch = b.attach(PatchKind.pinch, to: photo.id, at: Point2(x: 48, y: 648))
        let size = spring("Scale", target: 1, at: Point2(x: 624, y: 648))
        let rotation = b.attach(PatchKind.rotation, to: photo.id, at: Point2(x: 48, y: 960))
        let turn = spring("Turn", target: 0, at: Point2(x: 624, y: 960))
        let view = b.view(photo.id, at: Point2(x: 912, y: 96))

        b.connect(pan, "translation", to: travel, "point")
        b.connect(pan, "panning", to: x, "hold")
        b.connect(travel, "x", to: x, "held")
        b.connect(pan, "panning", to: y, "hold")
        b.connect(travel, "y", to: y, "held")
        b.connect(pinch, "pinching", to: size, "hold")
        b.connect(pinch, "scale", to: size, "held")
        b.connect(rotation, "rotating", to: turn, "hold")
        b.connect(rotation, "rotation", to: turn, "held")
        b.connect(x, "value", to: view, "x")
        b.connect(y, "value", to: view, "y")
        b.connect(size, "value", to: view, LayerProperty.scale.rawValue)
        b.connect(turn, "value", to: view, LayerProperty.rotation.rawValue)
        b.note("Move · Held, the springs follow the drag", around: [pan, travel, x, y])
        b.note("Zoom · Held, Scale follows the pinch", around: [pinch, size])
        b.note("Turn · Held, Turn follows the twist", around: [rotation, turn])
        return PinchZoom(document: b.document, photo: photo.id, pan: pan, pinch: pinch, rotation: rotation)
    }
}
