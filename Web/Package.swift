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
            ],
            // `scripts/build-web.sh` also passes `-Xswiftc -Osize`, which reaches PaperModel
            // and PaperEngine too: a setting here applies to this target alone.
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))],
            linkerSettings: [
                // A library the page calls into, not a program that runs once and ends.
                .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"]),
                // The linker's default stack is 64 KB, below the data, where running out
                // overwrites the data without a word. This one is the size of the Mac's main
                // thread, and it comes first in memory, so running out of it traps.
                .unsafeFlags([
                    "-Xlinker", "--stack-first", "-Xlinker", "-z", "-Xlinker", "stack-size=8388608",
                    "-Xlinker", "--global-base=8388608",
                ]),
                // No debug information or function names in what ships: a third of the file.
                .unsafeFlags(["-Xlinker", "--strip-all"], .when(configuration: .release)),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
