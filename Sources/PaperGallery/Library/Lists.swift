import Foundation
import PaperModel
import PaperEngine

extension ComponentLibrary {
    // MARK: List Section

    /// The views of an inset grouped section, as in Settings: a header, rows on a rounded
    /// surface, a footer.
    struct Section {
        let root: Layer
        let rows: Layer
        let captions: [(name: String, row: Layer, text: Layer)]

        /// A caption that is given no words is there and hidden, to be shown later.
        init(name: String = "List Section", header: String = "Section", footer: String = "", grows: Bool = false) {
            func caption(_ name: String, _ string: String, height: Double?) -> (name: String, row: Layer, text: Layer) {
                // As wide as it will be, so it is measured on the lines it will have.
                let label = ComponentLibrary.text(name, string.isEmpty ? name : string, size: SystemStyle.footnote.size, color: secondaryLabel, [
                    .size: size(330, 16), .widthMode: .text("Grow"), .singleLine: .bool(false),
                ])
                var properties: [LayerProperty: Value] = [
                    .widthMode: .text("Grow"), .heightMode: .text("Auto"), .layout: .text("Stack"), .axis: .text("Horizontal"),
                    .paddingHorizontal: .number(SystemStyle.rowInset), .paddingVertical: .number(0), .visible: .bool(!string.isEmpty),
                ]
                // The footer takes less room than its words: the space after a section is
                // 35 points with no footer and 46 with one line of it, and this is how a
                // footer that is only shown or hidden gets both right.
                if let height {
                    properties[.heightMode] = .text("Fixed")
                    properties[.size] = size(370, height)
                }
                return (name, group("\(name) Row", properties, [label]), label)
            }
            captions = [caption("Header", header, height: nil), caption("Footer", footer, height: 5)]
            rows = group("Rows", [
                .widthMode: .text("Grow"), .heightMode: .text("Auto"), .layout: .text("Stack"), .axis: .text("Vertical"),
                .fill: .color(.white), .cornerRadius: .number(SystemStyle.groupRadius), .clips: .bool(true),
            ])
            var properties: [LayerProperty: Value] = [
                .size: size(370, 150), .heightMode: .text("Auto"), .layout: .text("Stack"), .axis: .text("Vertical"), .spacing: .number(7),
            ]
            if grows { properties[.widthMode] = .text("Grow") }
            root = group(name, properties, [captions[0].row, rows, captions[1].row])
        }

        /// The rows it starts with, each by its inputs, and what the section publishes: the
        /// words of its header and footer and whether each shows, and Dark, which turns its
        /// surface. Returns the rows.
        @discardableResult
        func wire(
            _ b: inout Builder, column: Double = 0, row: Double = 0,
            rows starting: [[String: Value]] = [["Title": .text("First")], ["Title": .text("Second")]], patchesAt: ((Int) -> Point2?)? = nil
        ) -> [(layer: LayerID, node: NodeID?)] {
            let placed = starting.enumerated().map { index, inputs in
                var inputs = inputs
                // Every row but the last has a line under it.
                if inputs["Separator"] == nil { inputs["Separator"] = .bool(index < starting.count - 1) }
                let title = inputs["Title"]?.textValue ?? "Row"
                // A row with a second line is taller.
                let height = (inputs["Subtitle"]?.textValue ?? "").isEmpty ? SystemStyle.rowHeight : 64
                return b.place(
                    listRow, name: "\(title) Row", in: rows.id, inputs: inputs,
                    properties: [.widthMode: .text("Grow"), .size: size(370, height)], patchAt: patchesAt.flatMap { $0(index) }
                )
            }
            // The words are the text views' own, so the Canvas shows them as the Viewer does.
            for caption in captions {
                b.publish(caption.name, PortRef(node: b.view(caption.text.id), port: LayerProperty.text.rawValue), on: caption.row.id, output: false, type: .text)
                let outer = b.document.graph.viewNode(layer: caption.row.id)!
                b.publish(caption.name, PortRef(node: outer.id, port: outer.published!.last!.id), on: root.id, output: false, type: .text)
                b.publish("Shows \(caption.name)", PortRef(node: outer.id, port: LayerProperty.visible.rawValue), on: root.id, output: false, type: .bool)
            }
            let dark = b.add("value", at: at(column, row), name: "Dark", type: .bool, inputs: ["value": .bool(false)])
            let surface = b.add("if", at: at(column + 1, row), name: "Surface", type: .color, inputs: [
                "then": .color(SystemStyle.surface.dark), "else": .color(SystemStyle.surface.light),
            ])
            b.connect(dark, "value", to: surface, "condition")
            b.connect(surface, "value", to: b.property(.fill, of: rows.id, at: at(column + 2, row)), "value")
            b.publish("Dark", PortRef(node: dark, port: "value"), on: root.id, output: false, type: .bool)
            return placed
        }
    }
}
