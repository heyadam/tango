import Foundation
import PaperModel

/// Poly Haven's HDRIs, models and textures for scene views (polyhaven.com, all CC0).
extension StandardPatches {
    static let polyHaven: [PatchDefinition] = [polyHavenHDRI, polyHavenModel, polyHavenTexture]

    static let polyHavenHDRI = polyHavenPatch(
        .hdri, kind: PatchKind.polyHavenHDRI, name: "Poly Haven HDRI",
        summary: "Finds an HDRI on Poly Haven (CC0) to light a scene view and stand behind it: cable Environment into a scene's Environment.",
        output: PortSpec("environment", "Environment", .text)
    )

    static let polyHavenModel = polyHavenPatch(
        .model, kind: PatchKind.polyHavenModel, name: "Poly Haven Model",
        summary: "Finds a 3D model on Poly Haven (CC0), with its textures: cable Model into a scene object's Model.",
        output: PortSpec("model", "Model", .text)
    )

    static let polyHavenTexture = polyHavenPatch(
        .texture, kind: PatchKind.polyHavenTexture, name: "Poly Haven Texture",
        summary: "Finds a material on Poly Haven (CC0): color, bumps, roughness and metal as maps. Cable Texture into a scene object's Texture.",
        output: PortSpec("texture", "Texture", .text)
    )

    private static func polyHavenPatch(_ kind: PolyHaven.Kind, kind id: String, name: String, summary: String, output: PortSpec) -> PatchDefinition {
        PatchDefinition(
            kind: id, name: name, category: .media, summary: summary,
            inputs: [
                PortSpec("query", "Search", .text, .text("")),
                PortSpec("category", "Category", .text, .text("All"), options: kind.categories),
                PortSpec("index", "Index", .number, .number(0)),
                PortSpec("next", "Next", .pulse),
                PortSpec("resolution", "Resolution", .text, .text("1K"), options: kind.resolutions),
            ],
            outputs: [
                output,
                PortSpec("name", "Name", .text),
                PortSpec("authors", "Authors", .text),
                PortSpec("thumbnail", "Thumbnail", .text),
                PortSpec("id", "ID", .text),
                PortSpec("count", "Count", .number),
                PortSpec("loading", "Loading", .bool),
                PortSpec("error", "Error", .text),
            ]
        ).wholeLoop { ctx in PolyHaven.evaluate(kind, &ctx) }
    }
}

extension PatchKind {
    public static let polyHavenHDRI = "polyHavenHDRI"
    public static let polyHavenModel = "polyHavenModel"
    public static let polyHavenTexture = "polyHavenTexture"
}

/// Poly Haven (polyhaven.com/our-api): HDRIs, models and textures, every one CC0, no key.
/// Its terms ask that every request carry a User-Agent naming the app (the host adds one
/// to requests with the service `polyhaven`) and that people be told where the assets
/// come from (the Inspector's "Powered by Poly Haven").
///
/// A patch lists what there is and names one asset as `polyhaven:<slug>@<resolution>`.
/// That name is all a scene is given: the host downloads the files it stands for when the
/// scene is drawn, keeps them on disk, and the editor copies the ones a document uses into
/// it as `web.polyhaven.…` assets, so the runtime never handles a file.
public enum PolyHaven {
    public static let service = "polyhaven"
    public static let apiHost = "api.polyhaven.com"
    public static let thumbnailHost = "cdn.polyhaven.com"
    public static let fileHost = "dl.polyhaven.org"
    /// Where requests and downloads may go, redirects included.
    public static let hosts: Set<String> = [apiHost, thumbnailHost, fileHost]
    public static let prefix = "polyhaven:"
    /// What document assets made from Poly Haven's files are called.
    public static let assetPrefix = "web.polyhaven."

    public enum Kind: String, Sendable, CaseIterable {
        case hdri, model, texture

        /// The `type` the API lists them under.
        public var apiType: String {
            switch self {
            case .hdri: "hdris"
            case .model: "models"
            case .texture: "textures"
            }
        }

        /// The categories offered, "All" first; each is one of Poly Haven's, lowercased.
        public var categories: [String] {
            switch self {
            case .hdri: ["All", "Outdoor", "Indoor", "Studio", "Nature", "Urban", "Skies", "Sunrise-Sunset", "Midday", "Night", "Overcast"]
            case .model: ["All", "Props", "Furniture", "Decorative", "Plants", "Nature", "Food", "Containers", "Tools", "Electronics", "Lighting", "Rocks", "Industrial"]
            case .texture: ["All", "Floor", "Wall", "Wood", "Brick", "Rock", "Concrete", "Plaster", "Metal", "Fabric", "Terrain", "Sand", "Tiles", "Roofing"]
            }
        }

        /// Larger ones are refused: an 8K HDRI is half a gigabyte on the GPU.
        public var resolutions: [String] {
            switch self {
            case .model: ["1K", "2K"]
            case .hdri, .texture: ["1K", "2K", "4K"]
            }
        }
    }

    /// An asset as a scene names it: `polyhaven:<slug>@<resolution>`.
    public struct Name: Hashable, Sendable, CustomStringConvertible {
        public var slug: String
        /// `1k`, `2k` or `4k`.
        public var resolution: String

        public init?(slug: String, resolution: String = "1k") {
            let resolution = resolution.lowercased()
            guard PolyHaven.isSlug(slug), ["1k", "2k", "4k"].contains(resolution) else { return nil }
            self.slug = slug
            self.resolution = resolution
        }

        /// Reads a whole name; nil for anything else (a preset, an asset's name).
        public init?(_ text: String) {
            let text = text.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix(PolyHaven.prefix) else { return nil }
            let rest = text.dropFirst(PolyHaven.prefix.count)
            let parts = rest.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
            self.init(slug: String(parts[0]), resolution: parts.count > 1 ? String(parts[1]) : "1k")
        }

        public var description: String { PolyHaven.prefix + slug + "@" + resolution }

        /// The document asset an HDRI is kept as.
        public var hdriAsset: String { "\(PolyHaven.assetPrefix)\(slug).\(resolution).hdr" }
        /// The document asset a model is kept as: its geometry and pictures in one USDZ.
        public var modelAsset: String { "\(PolyHaven.assetPrefix)\(slug).\(resolution).usdz" }
        /// The document assets a texture is kept as: color, a normal map (OpenGL's
        /// convention, green up) and ambient occlusion, roughness and metalness packed in
        /// red, green and blue. A model has the normal and ARM maps too, read the same way
        /// (its color is in its USDZ).
        public var textureAssets: TextureSet<String> {
            TextureSet(
                baseColor: "\(PolyHaven.assetPrefix)\(slug).\(resolution).diff.jpg",
                normal: "\(PolyHaven.assetPrefix)\(slug).\(resolution).nor.jpg",
                arm: "\(PolyHaven.assetPrefix)\(slug).\(resolution).arm.jpg"
            )
        }

        /// A model's own maps: its normal and ARM maps.
        public var modelMaps: TextureSet<String> {
            TextureSet(normal: textureAssets.normal, arm: textureAssets.arm)
        }

        /// The document assets the files of an asset used as `kind` are kept as.
        public func assets(as kind: Kind) -> [String] {
            switch kind {
            case .hdri: [hdriAsset]
            case .model: [modelAsset] + modelMaps.all
            case .texture: textureAssets.all
            }
        }
    }

    /// The maps of a material, each optional where it is a file not yet found.
    public struct TextureSet<Item: Hashable & Sendable>: Hashable, Sendable {
        public var baseColor: Item?
        public var normal: Item?
        /// Ambient occlusion, roughness and metalness in red, green and blue.
        public var arm: Item?

        public init(baseColor: Item? = nil, normal: Item? = nil, arm: Item? = nil) {
            self.baseColor = baseColor
            self.normal = normal
            self.arm = arm
        }

        public var all: [Item] { [baseColor, normal, arm].compactMap { $0 } }
    }

    /// Poly Haven's ids are lowercase words joined by underscores (a few have capitals),
    /// which is what lets one become part of a file's name.
    public static func isSlug(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 96 && text.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" || $0 == "-" }
    }

    /// The address of the files of one asset.
    public static func filesURL(_ slug: String) -> URL? {
        guard isSlug(slug) else { return nil }
        return URL(string: "https://\(apiHost)/files/\(slug)")
    }

    public static func isAllowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.port == nil, let host = url.host else { return false }
        return hosts.contains(host)
    }

    static func listURL(_ kind: Kind) -> String { "https://\(apiHost)/assets?type=\(kind.apiType)" }

    /// The kind a listing request is for, or nil when `url` is not one.
    public static func listingKind(of url: String) -> Kind? {
        Kind.allCases.first { listURL($0) == url }
    }

    /// The document asset a listing is kept as. A document keeps the listing its patches
    /// chose from, and a host answers from it before asking Poly Haven, so a patch makes the
    /// same choice offline, on the phone and in a picture as when it was saved.
    public static func listingAsset(_ kind: Kind) -> String { "\(assetPrefix)list.\(kind.apiType).json" }

    /// A listing with only what the patches read: a fifth of its size.
    public static func slimmed(_ listing: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: listing) as? [String: Any] else { return nil }
        var kept: [String: Any] = [:]
        for (id, value) in object {
            guard isSlug(id), let item = value as? [String: Any] else { continue }
            var slim: [String: Any] = [:]
            slim["name"] = item["name"] as? String
            slim["categories"] = item["categories"] as? [String]
            slim["tags"] = item["tags"] as? [String]
            // The patch reads the author names (the keys). Keep their roles when supplied as text.
            slim["authors"] = (item["authors"] as? [String: Any])?.mapValues { $0 as? String ?? "" }
            slim["download_count"] = (item["download_count"] as? NSNumber)?.doubleValue.clampedFinite
            kept[id] = slim
        }
        guard JSONSerialization.isValidJSONObject(kept) else { return nil }
        return try? JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys])
    }

    static func thumbnailURL(_ slug: String) -> String {
        "https://\(thumbnailHost)/asset_img/thumbs/\(slug).png?width=256&height=256"
    }

    struct Asset: Sendable, Equatable {
        var id: String
        var name: String
        var authors: String
        var categories: [String]
        var tags: [String]
        var downloads: Double
    }

    /// The assets a listing names, the most downloaded first, so the same inputs choose the
    /// same asset every time.
    static func assets(in body: Data) -> [Asset] {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [] }
        let found: [Asset] = object.compactMap { id, value in
            guard isSlug(id), let item = value as? [String: Any] else { return nil }
            let authors = (item["authors"] as? [String: Any]).map { $0.keys.sorted().joined(separator: ", ") } ?? ""
            return Asset(
                id: id, name: item["name"] as? String ?? id, authors: authors,
                categories: (item["categories"] as? [String] ?? []).map { $0.lowercased() },
                tags: (item["tags"] as? [String] ?? []).map { $0.lowercased() },
                downloads: (item["download_count"] as? NSNumber)?.doubleValue.clampedFinite ?? 0
            )
        }
        return found.sorted { $0.downloads != $1.downloads ? $0.downloads > $1.downloads : $0.id < $1.id }
    }

    /// The assets in a category whose name, id, tags or categories hold every word searched.
    static func matching(_ assets: [Asset], query: String, category: String) -> [Asset] {
        let category = category.lowercased()
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
        return assets.filter { asset in
            if category != "all", !category.isEmpty, !asset.categories.contains(category) { return false }
            guard !words.isEmpty else { return true }
            let haystack = ([asset.name.lowercased(), asset.id] + asset.tags + asset.categories).joined(separator: " ")
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    struct State: Sendable {
        var list: [Asset]?
        var listToken: Int?
        var error = ""
        var nextCount = 0
        var token = 0
        var thumbnails: [String: String] = [:]
        var thumbnailTokens: [Int: String] = [:]
        var failed: Set<String> = []
    }

    /// The whole loop at once: one listing of the kind, fetched once, searched here (Poly
    /// Haven's search has a rate limit a loop would reach), each row the asset its Index
    /// chooses.
    static func evaluate(_ kind: Kind, _ ctx: inout LoopContext) {
        var state = ctx.state as? State ?? State()
        func first(_ port: Int) -> Value? { ctx.inputs[port].first }

        for reply in ctx.replies {
            if reply.token == state.listToken {
                state.listToken = nil
                if let error = reply.response.error {
                    state.error = error
                } else if reply.response.status != 200 {
                    state.error = reply.response.status == 429
                        ? "Poly Haven is busy: too many requests. Try again in a minute."
                        : "Poly Haven answered \(reply.response.status)."
                } else {
                    state.list = assets(in: reply.response.body)
                    state.error = ""
                }
            } else if let id = state.thumbnailTokens.removeValue(forKey: reply.token) {
                if reply.response.error == nil, reply.response.status == 200 {
                    state.thumbnails[id] = NetworkRequest.pictureName(for: reply.id)
                } else {
                    state.failed.insert(id)
                }
            }
        }

        let next = first(3)?.pulseValue == true
        // Next after a failed listing asks again; otherwise it moves on to the next asset.
        if next, state.list == nil, state.listToken == nil { state.error = "" } else if next { state.nextCount += 1 }
        if state.list == nil, state.listToken == nil, state.error.isEmpty {
            state.token += 1
            state.listToken = state.token
            ctx.requests.append(ScriptRequest(
                token: state.token, url: listURL(kind), method: "GET", headers: [:], body: "", timeout: 30, service: service
            ))
        }
        let found = matching(state.list ?? [], query: first(0)?.textValue ?? "", category: first(1)?.textValue ?? "All")
        let resolution = kind.resolutions.contains(first(4)?.textValue.uppercased() ?? "") ? first(4)!.textValue.lowercased() : "1k"
        let indexes = ctx.inputs[2]
        let count = ctx.inputs.contains(where: \.isEmpty) ? 0 : max(indexes.count, 1)
        let error = state.error.isEmpty && state.list != nil && found.isEmpty ? "Nothing on Poly Haven matches." : state.error
        var rows: [[Value]] = []
        for row in 0..<count {
            var values: [Value] = [
                .text(""), .text(""), .text(""), .text(""), .text(""),
                .number(Double(found.count)), .bool(state.listToken != nil), .text(error),
            ]
            if !found.isEmpty {
                let total = found.count
                let index = ((indexes[row % indexes.count].numberValue.whole + state.nextCount) % total + total) % total
                let asset = found[index]
                values[0] = .text(Name(slug: asset.id, resolution: resolution)?.description ?? "")
                values[1] = .text(asset.name)
                values[2] = .text(asset.authors)
                values[4] = .text(asset.id)
                if let thumbnail = state.thumbnails[asset.id] {
                    values[3] = .text(thumbnail)
                } else if !state.failed.contains(asset.id) {
                    // Loading until this row's thumbnail is here.
                    values[6] = .bool(true)
                }
                if state.thumbnails[asset.id] == nil, !state.failed.contains(asset.id), !state.thumbnailTokens.values.contains(asset.id) {
                    state.token += 1
                    state.thumbnailTokens[state.token] = asset.id
                    ctx.requests.append(ScriptRequest(
                        token: state.token, url: thumbnailURL(asset.id), method: "GET", headers: [:], body: "", timeout: 30, service: service
                    ))
                }
            }
            rows.append(values)
        }
        ctx.outputs = rows
        ctx.state = state
    }
}
