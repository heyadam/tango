import CoreGraphics
import PaperEngine
import PaperModel

/// Geometry of one patch in the Patch Editor, in graph coordinates (y-down).
/// Inputs run down the left edge and outputs down the right, sharing rows side by side.
struct PatchLayout {
    // Every measure that places a row or a port is a whole number of grid units (12), so
    // ports land on the grid. Measures inside a row (radii, value columns) are not.
    // The model keeps them (`PatchGrid`), so a document can find room for a patch itself.
    static let width = CGFloat(PatchGrid.nodeWidth)
    static let titleHeight = CGFloat(PatchGrid.titleHeight)
    static let subtitleHeight = CGFloat(PatchGrid.subtitleHeight)
    static let rowHeight = CGFloat(PatchGrid.rowHeight)
    static let bottomPadding = CGFloat(PatchGrid.bottomPadding)
    static let cornerRadius: CGFloat = 11
    static let portRadius: CGFloat = 3.75
    static let valueWidth: CGFloat = 76
    static let sharedValueOffset: CGFloat = 34
    static let sharedValueWidth: CGFloat = 42

    let node: PatchNode
    let ports: NodePorts

    var hasSubtitle: Bool { node.layerID != nil }
    var hasOutputs: Bool { !ports.outputs.isEmpty }

    var headerHeight: CGFloat {
        PatchLayout.titleHeight + (hasSubtitle ? PatchLayout.subtitleHeight : 0)
    }

    var size: CGSize {
        let rows = CGFloat(max(ports.inputs.count, ports.outputs.count))
        return CGSize(
            width: PatchLayout.width,
            height: headerHeight + rows * PatchLayout.rowHeight + PatchLayout.bottomPadding
        )
    }

    var frame: CGRect {
        CGRect(origin: CGPoint(x: node.position.x, y: node.position.y), size: size)
    }

    var headerRect: CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: headerHeight)
    }

    func inputRow(_ index: Int) -> CGRect {
        CGRect(
            x: frame.minX,
            y: frame.minY + headerHeight + CGFloat(index) * PatchLayout.rowHeight,
            width: frame.width,
            height: PatchLayout.rowHeight
        )
    }

    func outputRow(_ index: Int) -> CGRect {
        inputRow(index)
    }

    func inputPort(_ index: Int) -> CGPoint {
        CGPoint(x: frame.minX, y: inputRow(index).midY)
    }

    func outputPort(_ index: Int) -> CGPoint {
        CGPoint(x: frame.maxX, y: outputRow(index).midY)
    }

    /// Whether input row `index` shares its row with an output on the right.
    func isSharedRow(_ index: Int) -> Bool {
        index < ports.outputs.count
    }

    /// Where an unconnected input shows its editable value.
    func inputValueRect(_ index: Int) -> CGRect {
        let row = inputRow(index)
        if hasOutputs {
            let x = row.midX - PatchLayout.sharedValueOffset
            let width = isSharedRow(index) ? PatchLayout.sharedValueWidth : (row.maxX - 10 - x)
            return CGRect(x: x, y: row.minY + 2, width: width, height: row.height - 4)
        }
        return CGRect(
            x: row.maxX - PatchLayout.valueWidth - 8,
            y: row.minY + 2,
            width: PatchLayout.valueWidth,
            height: row.height - 4
        )
    }

    func inputPortCenter(id: String) -> CGPoint? {
        ports.inputs.firstIndex { $0.id == id }.map(inputPort)
    }

    func outputPortCenter(id: String) -> CGPoint? {
        ports.outputs.firstIndex { $0.id == id }.map(outputPort)
    }
}
