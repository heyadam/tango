import Foundation
import Observation
import PaperEngine
import PaperGallery
import PaperModel

/// The same immutable snapshot drives the picker, insertion and an update review.
struct LibrarySnapshot: Identifiable {
    let id: UUID
    let name: String
    let package: DocumentPackage
    let groups: [ComponentLibrary.Group]
    let definitions: [ComponentDefinition]
    let assetPorts: LibraryAssetPorts
    let revisions: [UUID: String]
    var offered: [ComponentDefinition] { groups.flatMap(\.components) }
    var templates: [ViewTemplate] { groups.flatMap(\.templates) }
    var shelf: ComponentShelf { ComponentShelf(name: name, components: offered) }

    init(_ package: DocumentPackage) throws {
        guard let system = package.document.designSystem else {
            throw DesignSystem.Problem.invalid("This file is not a design system.")
        }
        id = system.id
        name = system.name
        self.package = package
        groups = ComponentLibrary.groups(in: package.document)
        let items = groups.flatMap(\.components)
        let owned = Set(items.map(\.id))
        definitions = items + package.document.components.filter { !owned.contains($0.id) }
        assetPorts = LibraryAssetPorts(definitions)
        var fingerprints: [UUID: String] = [:]
        for item in definitions { fingerprints[item.id] = try item.fingerprint(assets: package.assets, ports: assetPorts) }
        revisions = fingerprints
    }
}

@Observable final class DesignSystems {
    static let shared = DesignSystems()
    static let builtin = try! LibrarySnapshot(ComponentLibrary.bundled)
    private static let key = "designSystemSources.v1"
    private static let directory = URL.applicationSupportDirectory.appending(path: "Tango/DesignSystems")
    typealias Problem = DesignSystem.Problem

    struct Source: Codable, Identifiable {
        var id: UUID
        var name: String
        var enabled = true
        var local: URL?
        var remote: GitHubLibrary?
        var commit: String?
        var authenticated = false
        var automatic: Bool?
        var checksAutomatically: Bool { enabled && remote != nil && automatic != false }

        var isBuiltIn: Bool { id == DesignSystems.builtin.id }
        var cache: URL { DesignSystems.directory.appending(path: id.uuidString + ".tangolibrary") }
        var location: String {
            if let remote { return "\(remote.repository) · \(remote.branch) · \(remote.path)" }
            return local?.path ?? "Included with Tango"
        }
    }

    private(set) var sources: [Source]
    private(set) var loaded: [UUID: LibrarySnapshot]
    private(set) var issues: [UUID: String] = [:]
    private(set) var lastChecked: [UUID: Date] = [:]
    private(set) var refreshing = Set<UUID>()
    var pendingLink: URL?
    private var timer: Task<Void, Never>?
    private var defaults: UserDefaults?
    private var cachedRevisions: [UUID: String] = [:]

    init() {
        let ios = Self.builtin
        sources = [Source(id: ios.id, name: ios.name, remote: .official, commit: ComponentLibrary.bundledCommit)]
        cachedRevisions = [ios.id: ComponentLibrary.bundledCommit]
        loaded = [ios.id: ios]
    }

    var enabled: [LibrarySnapshot] { sources.filter(\.enabled).compactMap { loaded[$0.id] } }

    /// Only the app opts into persistent sources and network access.
    func start() {
        guard timer == nil else { return }
        defaults = .standard
        var cachedIOSCommit: String?
        if let data = defaults?.data(forKey: Self.key), let saved = try? JSONDecoder().decode([Source].self, from: data) {
            if let previous = saved.first(where: \.isBuiltIn) {
                sources[0].enabled = previous.enabled
                sources[0].automatic = previous.automatic
                cachedIOSCommit = previous.commit
            }
            sources += saved.filter { !$0.isBuiltIn }
        }
        timer = Task { [weak self] in
            for source in self?.sources ?? [] {
                // A missing or unreadable cache leaves both the bundled package and its
                // revision in place, so the next check compares what is actually loaded.
                if source.isBuiltIn && (cachedIOSCommit == nil || cachedIOSCommit == source.commit) { continue }
                if source.remote != nil, let cached = try? await Self.read(source.cache) {
                    guard var current = self?.sources.first(where: { $0.id == source.id && $0.commit == source.commit }) else { continue }
                    if source.isBuiltIn { current.commit = cachedIOSCommit }
                    do {
                        try self?.install(cached, source: current)
                        self?.cachedRevisions[current.id] = current.commit
                    } catch { self?.issues[current.id] = error.localizedDescription }
                } else if source.local != nil {
                    await self?.reload(source.id)
                }
            }
            while !Task.isCancelled {
                for source in self?.sources ?? [] where source.checksAutomatically {
                    await self?.reload(source.id)
                }
                try? await Task.sleep(for: .seconds(900))
            }
        }
    }

    private func save() {
        defaults?.set(try? JSONEncoder().encode(sources), forKey: Self.key)
    }

    @concurrent private static func read(_ url: URL) async throws -> DocumentPackage {
        try DocumentPackage(libraryAt: url)
    }

    func add(_ url: URL, replacing id: UUID? = nil) async throws {
        let package = try await Self.read(url)
        guard let system = package.document.designSystem, system.id != Self.builtin.id,
              id == nil || id == system.id else {
            throw Problem.invalid("Choose the original library or use Duplicate Library to create an independent copy.")
        }
        if let existing = sources.first(where: { $0.id == system.id }), existing.local != url && id == nil {
            throw Problem.invalid("This library is already registered. Use Locate to move it or duplicate it for a separate design system.")
        }
        try install(package, source: Source(id: system.id, name: system.name, local: url))
    }

    func connect(_ remote: GitHubLibrary, token: String?, replacing local: Source? = nil) async throws {
        guard let (sha, package) = try await remote.fetch(after: nil, token: token) else {
            throw Problem.invalid("GitHub did not return a design system.")
        }
        try finishConnection(remote, sha: sha, package: package, token: token, replacing: local)
    }

    func finishConnection(_ remote: GitHubLibrary, sha: String, package: DocumentPackage, token: String?,
                          replacing local: Source? = nil, automatic: Bool = true) throws {
        guard let system = package.document.designSystem else { throw Problem.invalid("Missing library identity.") }
        var source = try subscription(to: system, remote: remote, sha: sha, authenticated: token != nil, replacing: local)
        source.automatic = automatic
        try Task.checkCancellation()
        if let token { try GitHubLibrary.vault.set(token, for: source.id.uuidString) }
        do { try install(package, source: source, cache: true) }
        catch {
            if token != nil { try? GitHubLibrary.vault.remove(source.id.uuidString) }
            throw error
        }
    }

    func subscription(to system: DesignSystem, remote: GitHubLibrary, sha: String,
                      authenticated: Bool, replacing local: Source?) throws -> Source {
        let existing = sources.first { $0.id == system.id }
        if let local {
            guard local.id == system.id, let url = local.local, existing?.local == url else {
                throw Problem.invalid("Choose the GitHub package with the same library ID as \(local.name).")
            }
        } else if existing != nil {
            throw Problem.invalid("This design system is already registered.")
        }
        return Source(id: system.id, name: system.name, enabled: existing?.enabled ?? true,
                      remote: remote, commit: sha, authenticated: authenticated)
    }

    func refreshLocalSources() async {
        for source in sources where source.enabled && source.local != nil {
            await reload(source.id)
        }
    }

    func reload(_ id: UUID) async {
        guard let source = sources.first(where: { $0.id == id }),
              refreshing.insert(id).inserted else { return }
        defer { refreshing.remove(id) }
        do {
            if let local = source.local {
                let package = try await Self.read(local)
                guard let current = sources.first(where: { $0.id == id && $0.local == local }) else { return }
                try install(package, source: current)
            } else if let remote = source.remote {
                let token = source.authenticated ? try GitHubLibrary.vault.readValue(for: id.uuidString) : nil
                let result = try await remote.fetch(after: cachedRevisions[id], token: token)
                if let (sha, package) = result, var current = sources.first(where: { $0.id == id && $0.remote == remote }) {
                    current.commit = sha
                    try install(package, source: current, cache: true)
                }
            }
            issues[id] = nil
            lastChecked[id] = .now
        } catch { issues[id] = error.localizedDescription }
    }

    func install(_ package: DocumentPackage, source: Source, cache: Bool = false) throws {
        let library = try LibrarySnapshot(package)
        guard library.id == source.id, !source.isBuiltIn || (source.remote == .official && library.name == Self.builtin.name) else {
            throw Problem.invalid("The library identity changed. Add it separately.")
        }
        for other in loaded.values where other.id != source.id {
            guard other.name.caseInsensitiveCompare(library.name) != .orderedSame,
                  Set(other.offered.map(\.id)).isDisjoint(with: library.offered.map(\.id)) else {
                throw Problem.invalid("A library with this name or component identity already exists. Duplicate it in Tango to create an independent copy.")
            }
        }
        if cache {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try package.libraryWrapper().write(to: source.cache, options: .atomic, originalContentsURL: nil)
        }
        var updated = source
        updated.name = library.name
        if let i = sources.firstIndex(where: { $0.id == source.id }) { sources[i] = updated }
        else { sources.append(updated) }
        LibraryPreview.shared.invalidate()
        loaded[source.id] = library
        issues[source.id] = nil
        if cache {
            cachedRevisions[source.id] = source.commit
            lastChecked[source.id] = .now
        }
        save()
    }

    func setAutomatic(_ id: UUID, _ value: Bool) {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[i].automatic = value
        save()
        if sources[i].checksAutomatically { Task { await reload(id) } }
    }

    func enable(_ id: UUID, _ enabled: Bool) {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[i].enabled = enabled
        save()
        if enabled && (sources[i].local != nil || sources[i].checksAutomatically) { Task { await reload(id) } }
    }

    func remove(_ source: Source) throws {
        guard !source.isBuiltIn else { return }
        if source.authenticated { try GitHubLibrary.vault.remove(source.id.uuidString) }
        if source.remote != nil { try? FileManager.default.removeItem(at: source.cache) }
        sources.removeAll { $0.id == source.id }
        loaded[source.id] = nil
        cachedRevisions[source.id] = nil
        lastChecked[source.id] = nil
        issues[source.id] = nil
        save()
    }
}
