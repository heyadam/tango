// swift-tools-version: 6.4
import PackageDescription

// The web player's engine: PaperModel and PaperEngine built for WebAssembly, with the
// functions a page calls. A package of its own, so TangoKit needs nothing the web does and
// Xcode never tries to build this. Built by `scripts/build-web.sh` with the swift.org
// toolchain (`scripts/web-toolchain.sh`); see `docs/web-player.md`.
let package = Package(
    name: "TangoWeb",
    platforms: [.macOS(.v27)],
    dependencies: [
        .package(name: "TangoKit", path: ".."),
    ],
    targets: [
        .executableTarget(
            name: "PaperWeb",
            dependencies: [
                .product(name: "PaperModel", package: "TangoKit"),
                .product(name: "PaperEngine", package: "TangoKit"),
                "PaperScriptQuickJS",
            ],
            // `scripts/build-web.sh` also passes `-Xswiftc -Osize`, which reaches PaperModel
            // and PaperEngine too: a setting here applies to this target alone.
            swiftSettings: [
                .unsafeFlags(["-Osize"], .when(configuration: .release)),
                // `@_extern(wasm, …)`: the functions the page gives the module (`Imports.swift`).
                .enableExperimentalFeature("Extern"),
            ],
            // Each for WebAssembly only: on the Mac (`swift test` here builds every product)
            // it links as an ordinary program that does nothing.
            linkerSettings: [
                // A library the page calls into, not a program that runs once and ends.
                .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"], .when(platforms: [.wasi])),
                // The linker's default stack is 64 KB, below the data, where running out
                // overwrites the data without a word. This one is the size of the Mac's main
                // thread, and it comes first in memory, so running out of it traps.
                .unsafeFlags([
                    "-Xlinker", "--stack-first", "-Xlinker", "-z", "-Xlinker", "stack-size=8388608",
                    "-Xlinker", "--global-base=8388608",
                ], .when(platforms: [.wasi])),
                // No debug information or function names in what ships: a third of the file.
                .unsafeFlags(["-Xlinker", "--strip-all"], .when(platforms: [.wasi], configuration: .release)),
            ]
        ),
        // QuickJS (quickjs-ng, vendored: `Sources/CQuickJS/README.md`), the JavaScript engine
        // scripts run in on the web, and `QuickJSEngine`, which puts it behind the engine's
        // `ScriptEngine`. Both build for the Mac too, where the tests hold it against
        // JavaScriptCore.
        .target(
            name: "CQuickJS",
            exclude: ["LICENSE", "README.md"],
            cSettings: [
                .define("_GNU_SOURCE"),
                .define("QUICKJS_NG_BUILD"),
                .define("NDEBUG", .when(configuration: .release)),
                // QuickJS's own code, as it comes: its warnings are not ours to fix.
                .unsafeFlags(["-w"]),
                // Optimised in debug builds too: unoptimised, its interpreter's frames are
                // so large that scripts recurse only a few dozen calls deep.
                .unsafeFlags(["-O2"], .when(configuration: .debug)),
            ]
        ),
        .target(
            name: "PaperScriptQuickJS",
            dependencies: [
                "CQuickJS",
                .product(name: "PaperModel", package: "TangoKit"),
                .product(name: "PaperEngine", package: "TangoKit"),
            ],
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]
        ),
        // Run on the Mac: `swift test --package-path Web --scratch-path Web/.build-mac`.
        // The same scripts through JavaScriptCore and QuickJS, and the gallery's examples
        // frame by frame with each; and the engine's own script suites (`NativeSuites/`,
        // links to `Tests/PaperEngineTests`) with QuickJS installed (`InstallQuickJS`).
        .testTarget(
            name: "ScriptConformanceTests",
            dependencies: [
                "PaperScriptQuickJS", "InstallQuickJS",
                .product(name: "PaperModel", package: "TangoKit"),
                .product(name: "PaperEngine", package: "TangoKit"),
                .product(name: "PaperGallery", package: "TangoKit"),
            ],
            path: "Tests/ScriptConformanceTests",
            // A link to the engine tests' fixtures, which `BridgeHardeningTests` finds beside it.
            exclude: ["Fixtures"]
        ),
        // Installs QuickJS as the test process loads, before any suite runs.
        .target(name: "InstallQuickJS", path: "Tests/InstallQuickJS"),
        // A tool for the Mac, never built for WebAssembly: writes the bundle a shared page
        // carries (`Web/BUNDLE.md`) for a gallery example or a `.tango` file, to try the web
        // player before the app exports one. Run with the Mac's own toolchain, in a build
        // folder of its own (the web build sets TANGO_WASM, which changes TangoKit):
        // `swift run --package-path Web --scratch-path Web/.build-mac BundleFixture <doc> <out.json>`.
        .executableTarget(
            name: "BundleFixture",
            dependencies: [
                .product(name: "PaperModel", package: "TangoKit"),
                .product(name: "PaperEngine", package: "TangoKit"),
                .product(name: "PaperGallery", package: "TangoKit"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
