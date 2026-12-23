#if os(WASI)
import FoundationEssentials
#else
import Foundation
#endif

/// Kept with an adopted definition so that moving the checkout never breaks the link.
public struct LibraryOrigin: Codable, Hashable, Sendable {
    public let libraryID: UUID
    public let revision: String
    public let localRevision: String

    public init(libraryID: UUID, revision: String, localRevision: String) {
        self.libraryID = libraryID
        self.revision = revision
        self.localRevision = localRevision
    }
}

/// The index of a .tangolibrary. Its editable contents use the same views and graphs as a prototype.
public struct DesignSystem: Codable, Hashable, Identifiable, Sendable {
    public static let maximumBytes = 256 * 1024 * 1024
    public static let fileExtension = "tangolibrary"
    public var id: UUID
    public var name: String
    public var sections: [Section]

    public struct Section: Codable, Hashable, Sendable {
        public var name: String
        public var components: [ComponentID]
        public var templates: [Template]

        public init(name: String, components: [ComponentID], templates: [Template] = []) {
            self.name = name
            self.components = components
            self.templates = templates
        }
    }

    public struct Template: Codable, Hashable, Sendable {
        public var root: LayerID
        public var summary: String
        public var placement: ComponentDefinition.Placement?
        public var contentName: String?

        public init(root: LayerID, summary: String, placement: ComponentDefinition.Placement?, contentName: String?) {
            self.root = root
            self.summary = summary
            self.placement = placement
            self.contentName = contentName
        }
    }

    public init(id: UUID = UUID(), name: String, sections: [Section] = []) {
        self.id = id
        self.name = name
        self.sections = sections
    }

    /// New definitions are available immediately. Imported dependencies remain private.
    public func organized(in document: Document) -> Self {
        var result = self
        let own = document.components.filter { $0.library == nil }.map(\.id)
        var remaining = Set(own)
        var roots = Set<LayerID>()
        for index in result.sections.indices {
            result.sections[index].components.removeAll { remaining.remove($0) == nil }
            result.sections[index].templates.removeAll { document.layer($0.root) == nil || !roots.insert($0.root).inserted }
        }
        if !remaining.isEmpty {
            let added = own.filter(remaining.contains)
            if let i = result.sections.firstIndex(where: { $0.name == "Components" }) {
                result.sections[i].components += added
            } else {
                result.sections.append(Section(name: "Components", components: added))
            }
        }
        result.sections.removeAll { $0.components.isEmpty && $0.templates.isEmpty }
        return result
    }

    public enum Problem: LocalizedError, Equatable, Sendable {
        case invalid(String)
        public var errorDescription: String? {
            switch self { case let .invalid(message): message }
        }
    }

    /// The manifest enumerates every file needed by the remote reader. Only flat asset names
    /// and UUID-derived component names can reach the filesystem.
    public struct Manifest: Codable, Sendable {
        public var format: Int
        public var system: DesignSystem
        public var components: [UUID]
        public var assets: [String]

        public static func read(_ data: Data) throws -> Self {
            let index = try JSONDecoder().decode(Self.self, from: data)
            guard index.format == 1, !index.system.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  index.components.count + index.assets.count <= 4000,
                  Set(index.components).count == index.components.count,
                  Set(index.assets.map { $0.lowercased() }).count == index.assets.count,
                  index.assets.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 &&
                      !$0.contains("/") && !$0.contains("\\") && !$0.contains("\0") }) else {
                throw Problem.invalid("Invalid or unsupported design system index.")
            }
            return index
        }

        public var paths: [String] {
            ["workspace.json", "tokens.json"] + components.map { "components/\($0.uuidString).json" } + assets.map { "assets/\($0)" }
        }
    }

    /// A library's literal Broadcast patches are editable named tokens. The graph keeps
    /// their IDs and positions while the values have their own diffable file.
    struct Token: Codable {
        var name: String
        var value: Value
    }
}

extension DocumentPackage {
    // Reading and writing a library as files: what has a file system and `FileWrapper`.
    #if !os(WASI)
    public func libraryWrapper() throws -> FileWrapper {
        guard let system = document.designSystem else {
            throw DesignSystem.Problem.invalid("Create a design system before saving a library.")
        }
        try document.validateLibrary()
        guard extensions.isEmpty else {
            throw DesignSystem.Problem.invalid("This library uses an extension. Use built-in views and patches before saving a portable design system.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let index = DesignSystem.Manifest(format: 1, system: system.organized(in: document),
                                          components: document.components.map(\.id), assets: assets.keys.sorted())
        let manifest = try encoder.encode(index)
        _ = try DesignSystem.Manifest.read(manifest)
        var workspace = document
        workspace.components = []
        workspace.designSystem = nil
        var tokens: [String: DesignSystem.Token] = [:]
        for (i, node) in document.graph.nodes.enumerated() where node.kind == "broadcast" {
            guard let value = node.inputs["value"],
                  document.graph.connection(into: PortRef(node: node.id, port: "value")) == nil else { continue }
            tokens[node.id.uuidString] = .init(name: node.inputs["name"]?.textValue ?? "Variable", value: value)
            workspace.graph.nodes[i].inputs["value"] = nil
        }
        // Include the encoded metadata in the same budget the reader enforces.
        var remaining = DesignSystem.maximumBytes
        func file(_ data: Data) throws -> FileWrapper {
            guard data.count <= remaining else {
                throw DesignSystem.Problem.invalid("This library exceeds 256 MB. Remove or reduce large assets before saving.")
            }
            remaining -= data.count
            return FileWrapper(regularFileWithContents: data)
        }
        var files: [String: FileWrapper] = [:]
        for definition in document.components {
            files[definition.id.uuidString + ".json"] = try file(encoder.encode(definition))
        }
        return FileWrapper(directoryWithFileWrappers: [
            "library.json": try file(manifest),
            "workspace.json": try file(encoder.encode(workspace)),
            "tokens.json": try file(encoder.encode(tokens)),
            "components": FileWrapper(directoryWithFileWrappers: files),
            "assets": FileWrapper(directoryWithFileWrappers: try assets.mapValues(file)),
        ])
    }

    public init(library wrapper: FileWrapper) throws {
        var remaining = DesignSystem.maximumBytes
        func data(_ path: String) throws -> Data {
            var file = wrapper
            for part in path.split(separator: "/") {
                guard file.isDirectory, let child = file.fileWrappers?[String(part)], !child.isSymbolicLink else {
                    throw DesignSystem.Problem.invalid("Missing or unsafe library file \(path).")
                }
                file = child
            }
            guard file.isRegularFile, (file.fileAttributes[FileAttributeKey.size.rawValue] as? NSNumber)?.intValue ?? 0 <= remaining,
                  let contents = file.regularFileContents, contents.count <= remaining else {
                throw DesignSystem.Problem.invalid("Unreadable file or library larger than 256 MB.")
            }
            remaining -= contents.count
            return contents
        }
        let index = try DesignSystem.Manifest.read(data("library.json"))
        let decoder = JSONDecoder()
        var doc = try Document.decode(from: data("workspace.json"))
        let tokens = try decoder.decode([String: DesignSystem.Token].self, from: data("tokens.json"))
        doc.designSystem = index.system
        for (i, node) in doc.graph.nodes.enumerated() where node.kind == "broadcast" {
            if let token = tokens[node.id.uuidString] {
                doc.graph.nodes[i].inputs["value"] = token.value
                doc.graph.nodes[i].inputs["name"] = .text(token.name)
            }
        }
        doc.components = try index.components.map { id in
            let definition = try decoder.decode(ComponentDefinition.self, from: data("components/\(id.uuidString).json"))
            guard definition.id == id else { throw DesignSystem.Problem.invalid("Mismatched component ID.") }
            return definition
        }
        try doc.validateLibrary()
        doc.normalize()
        var assets: [String: Data] = [:]
        for name in index.assets { assets[name] = try data("assets/" + name) }
        self.init(document: doc, assets: assets)
    }

    public init(libraryAt url: URL) throws {
        try self.init(library: FileWrapper(url: url, options: []))
    }
    #endif

    public func duplicatingLibrary(named name: String) -> Self {
        var copy = self
        var system = document.designSystem ?? DesignSystem(name: name)
        system.id = UUID()
        system.name = name
        var ids: [UUID: UUID] = [:]
        for c in document.components where c.library == nil { ids[c.id] = UUID() }
        func remap(_ layer: inout Layer) {
            if let old = layer.component?.id, let new = ids[old] { layer.component?.id = new }
            for index in layer.children.indices { remap(&layer.children[index]) }
        }
        remap(&copy.document.screen)
        for i in copy.document.components.indices {
            if let new = ids[document.components[i].id] {
                copy.document.components[i].id = new
                copy.document.components[i].origin = nil
                remap(&copy.document.components[i].root)
            }
        }
        for i in system.sections.indices {
            system.sections[i].components = system.sections[i].components.compactMap { ids[$0] }
        }
        copy.document.designSystem = system
        copy.document.sketch = nil
        copy.document.normalize()
        return copy
    }
}

extension Document {
    public func validateLibrary() throws {
        var dependencies: [UUID: Set<UUID>] = [:]
        func check(_ root: Layer, _ graph: Graph) throws -> Set<UUID> {
            let layers = root.flattened
            guard Set(layers.map(\.id)).count == layers.count,
                  Set(graph.nodes.map(\.id)).count == graph.nodes.count else {
                throw DesignSystem.Problem.invalid("Duplicate view or patch ID.")
            }
            return Set(layers.compactMap(\.component?.id))
        }
        for c in components { dependencies[c.id] = try check(c.root, c.graph) }
        let uses = try check(screen, graph)
        guard uses.isSubset(of: dependencies.keys) else { throw DesignSystem.Problem.invalid("Missing component.") }
        for _ in 0..<8 {
            let ready = dependencies.filter { $0.value.isEmpty }.keys
            if ready.isEmpty { break }
            for id in ready { dependencies.removeValue(forKey: id) }
            for id in dependencies.keys { dependencies[id]?.subtract(ready) }
        }
        if !dependencies.isEmpty { throw DesignSystem.Problem.invalid("Missing, recursive or too deeply nested components.") }
    }
}
