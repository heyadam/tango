/// A screen size to design for. Choosing one sets the screen's size; the Viewer then takes
/// the same proportions. The document stores only the size, so a size that matches no
/// template is simply Custom. The Viewer's third mode, Resizable, is no template: the
/// screen takes whatever size the Viewer window is dragged to (`Document.resizable`).
public struct DeviceTemplate: Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    /// In points.
    public let size: Size2
    /// Display corner radius in points (0 for square screens).
    public let cornerRadius: Double
    /// Other names an agent may use for it, lowercased.
    public let aliases: [String]

    public init(id: String, name: String, size: Size2, cornerRadius: Double = 0, aliases: [String] = []) {
        self.id = id
        self.name = name
        self.size = size
        self.cornerRadius = cornerRadius
        self.aliases = aliases
    }

    public static let iPhone18Pro = DeviceTemplate(
        id: "iphone-18-pro", name: "iPhone 18 Pro", size: Size2(width: 402, height: 874), cornerRadius: 62
    )
    /// A MacBook Pro's 16:10 screen.
    public static let macBookPro = DeviceTemplate(
        id: "macbook-pro", name: "MacBook Pro", size: Size2(width: 1440, height: 900),
        aliases: ["desktop", "mac", "macbook", "laptop"]
    )

    public static let all: [DeviceTemplate] = [.iPhone18Pro, .macBookPro]

    /// The template a person or an agent means by `name`: its name, its id, an alias, or
    /// a part of its name ("iphone"), ignoring case.
    public static func named(_ name: String) -> DeviceTemplate? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        return all.first { $0.name.lowercased() == key || $0.id == key || $0.aliases.contains(key) }
            ?? all.first { $0.name.lowercased().contains(key) }
    }

    /// The template with exactly this size, if any.
    public static func matching(_ size: Size2) -> DeviceTemplate? {
        all.first { $0.size == size }
    }

    /// "402 × 874".
    public var dimensions: String {
        "\(size.width.whole) × \(size.height.whole)"
    }
}

extension Document {
    /// A new, empty document whose screen is sized for a device: what File > New makes.
    public static func blank(for device: DeviceTemplate = .iPhone18Pro) -> Document {
        Document(screen: Layer(name: "Screen", kind: .screen, properties: [.size: .size(device.size)]))
    }
}
