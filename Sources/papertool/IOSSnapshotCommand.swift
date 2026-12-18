import Foundation
import PaperGallery
import PaperModel

/// Fetch the reviewed revision into a disposable checkout. Builds never run this command.
func refreshIOSSnapshot(commit: String) throws {
    let checkout = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: checkout) }

    func git(_ arguments: String...) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = checkout
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw DesignSystem.Problem.invalid("Git could not check out \(commit).")
        }
    }
    try git("init", "--quiet")
    try git("fetch", "--depth=1", "--no-tags", "https://github.com/heyadam/tango-ios.git", commit)
    try git("checkout", commit, "--", "iOS.tangolibrary")
    let package = try DocumentPackage(libraryAt: checkout.appending(path: "iOS.tangolibrary"))
    guard package.document.designSystem?.id.uuidString == "F7B221C6-2498-40B4-A0F2-955A97EA26CD" else {
        throw DesignSystem.Problem.invalid("The official iOS library ID changed.")
    }
    let destination = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "PaperGallery/DesignSystems")
    try IOSSnapshot.write(package, commit: commit, to: destination)
    print("Updated the bundled iOS library from heyadam/tango-ios at \(commit).")
}
