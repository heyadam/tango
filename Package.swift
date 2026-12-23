// swift-tools-version: 6.4
import PackageDescription

// Set by `scripts/build-web.sh`, which builds PaperModel and PaperEngine for WebAssembly
// (`Web/Package.swift`). There is no resource bundle there: a resource would make SwiftPM
// write a `Bundle.module` that needs all of Foundation, and the page hands the engine its
// catalogs itself (`Catalogs.provide`). Every other build, Xcode's included, is unchanged.
let webAssembly = Context.environment["TANGO_WASM"] != nil

let package = Package(
    name: "TangoKit",
    platforms: [.macOS(.v27), .iOS(.v27)],
    products: [
        .library(name: "PaperModel", targets: ["PaperModel"]),
        .library(name: "PaperEngine", targets: ["PaperEngine"]),
        .library(name: "PaperGallery", targets: ["PaperGallery"]),
        .library(name: "PaperRender", targets: ["PaperRender"]),
        .library(name: "PaperHost", targets: ["PaperHost"]),
        .library(name: "PaperLink", targets: ["PaperLink"]),
        .library(name: "PaperEditor", targets: ["PaperEditor"]),
        .library(name: "PaperPlayer", targets: ["PaperPlayer"]),
    ],
    targets: [
        .target(name: "PaperModel"),
        .target(
            name: "PaperEngine",
            dependencies: ["PaperModel"],
            // The catalogs of icons and fonts (`scripts/update-catalogs.py`).
            exclude: webAssembly ? ["Catalogs"] : [],
            resources: webAssembly ? [] : [.copy("Catalogs")]
        ),
        // The gallery's examples and the iOS shelf. Isolation-free like the engine; the
        // renderer and the host never see it.
        .target(
            name: "PaperGallery",
            dependencies: ["PaperModel", "PaperEngine"],
            // The examples, as `.tango` files made in Tango (`docs/authoring-examples.md`).
            resources: [.copy("Examples"), .copy("DesignSystems")]
        ),
        .target(
            name: "PaperRender",
            dependencies: ["PaperModel", "PaperEngine"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // The wire between the Mac and a phone's player. It knows documents, not the engine.
        .target(name: "PaperLink", dependencies: ["PaperModel"]),
        // What any host of a running prototype does that is not a view: its requests,
        // pictures and video files. The Mac's Viewer uses it, and so will the player.
        .target(
            name: "PaperHost",
            dependencies: ["PaperModel", "PaperEngine", "PaperRender"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .target(
            name: "PaperEditor",
            dependencies: ["PaperModel", "PaperEngine", "PaperGallery", "PaperRender", "PaperHost", "PaperLink"],
            // The assistant's Node program, installed in Application Support on first use.
            // And elkjs, the engine that lays out patches agents add and Tidy (`ElkLayout`).
            // And the web player a shared page inlines, which `scripts/build-web.sh` copies
            // into WebPlayer/ (`SharePage`).
            // The forest generator embeds this mesh in the document for the player.
            resources: [.copy("Assistant"), .copy("Elk"), .copy("WebPlayer"), .copy("Spruce.obj")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // The iOS player. Its views are iOS only; the Mac builds what is left, for tests.
        .target(
            name: "PaperPlayer",
            dependencies: ["PaperModel", "PaperEngine", "PaperGallery", "PaperRender", "PaperHost", "PaperLink"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(
            name: "papertool",
            dependencies: ["PaperModel", "PaperEngine", "PaperGallery", "PaperRender", "PaperHost", "PaperEditor", "PaperLink"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // Test fixtures for engine and editor features that no longer ship in the gallery.
        // Isolation-free like PaperGallery; only test targets depend on it.
        .target(
            name: "PaperFixtures",
            dependencies: ["PaperModel", "PaperEngine", "PaperGallery"]
        ),
        .testTarget(name: "PaperModelTests", dependencies: ["PaperModel"]),
        .testTarget(name: "PaperEngineTests", dependencies: ["PaperEngine", "PaperGallery", "PaperFixtures", "PaperModel"]),
        .testTarget(
            name: "PaperRenderTests",
            dependencies: ["PaperRender", "PaperEngine", "PaperModel"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "PaperLinkTests", dependencies: ["PaperLink", "PaperModel"]),
        .testTarget(
            name: "PaperPlayerTests",
            dependencies: ["PaperPlayer", "PaperLink", "PaperHost", "PaperEngine", "PaperGallery", "PaperFixtures", "PaperModel"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "PaperHostTests",
            dependencies: ["PaperHost", "PaperEngine", "PaperGallery", "PaperFixtures", "PaperModel"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "PaperEditorTests",
            dependencies: ["PaperEditor", "PaperPlayer", "PaperLink", "PaperHost", "PaperRender", "PaperEngine", "PaperGallery", "PaperFixtures", "PaperModel"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ],
    swiftLanguageModes: [.v6]
)
