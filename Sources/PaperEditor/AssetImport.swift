import AppKit

/// Reads a file the person chose to bring into the document (a picture, a movie, a model),
/// and says so in an alert when it cannot be read, rather than doing nothing.
enum AssetImport {
    static func read(_ url: URL) -> Data? {
        do {
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Could not add \(url.lastPathComponent)"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return nil
        }
    }
}
