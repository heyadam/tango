import AppKit
import Foundation
import PaperModel
import SwiftUI

extension GitHubLibrary {
    static let official = try! GitHubLibrary(repository: "heyadam/tango-ios", branch: "main", path: "iOS.tangolibrary")
    static let landing = "https://heyadam.github.io/tango/install/"

    /// Keep the package details in the fragment. They never reach the Pages server.
    private var parameters: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/")
        func encode(_ part: String) -> String { part.addingPercentEncoding(withAllowedCharacters: allowed)! }
        return "repo=\(encode(repository))&branch=\(encode(branch))&path=\(encode(path))"
    }

    var deepLink: String { "tango://install?" + parameters }
    var installLink: String { Self.landing + "#" + parameters }
    var badge: String { "[![Install in Tango](\(Self.landing)badge.svg)](\(installLink))" }
    var repositoryLink: String { "https://github.com/" + repository }

    init(installURL url: URL) throws {
        let invalid = Problem.invalid("Invalid Tango library link. Ask the author for a new install link.")
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "tango", parts.host?.lowercased() == "install",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { throw invalid }
        var fields: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            guard ["repo", "branch", "path"].contains(item.name), fields[item.name] == nil,
                  let value = item.value, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { throw invalid }
            fields[item.name] = value
        }
        guard let repo = fields["repo"], let path = fields["path"] else { throw invalid }
        try self.init(repository: repo, branch: fields["branch"] ?? "main", path: path)
    }
}

struct ShareLibraryMenu: View {
    let remote: GitHubLibrary
    var body: some View {
        Menu("Share Library", systemImage: "square.and.arrow.up") {
            Button("Copy Install Link") { copy(remote.installLink) }
            Button("Copy GitHub README Badge") { copy(remote.badge) }
            Button("Copy Repository URL") { copy(remote.repositoryLink) }
        }
    }
    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// A link can only preview a pinned package. Only the Install button registers it.
struct InstallLibrarySheet: View {
    let systems: DesignSystems
    let remote: GitHubLibrary
    @Binding var selection: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var preview: LibrarySnapshot?
    @State private var commit = ""
    @State private var automatic = true
    @State private var token = ""
    @State private var problem: String?
    @State private var attempt = 0
    @State private var loading = true

    private var existing: DesignSystems.Source? {
        guard let preview else { return nil }
        return systems.sources.first { $0.id == preview.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Install Library", systemImage: "square.stack.3d.up").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow { Text("Repository").foregroundStyle(.secondary); Text(remote.repository).bold() }
                GridRow { Text("Branch").foregroundStyle(.secondary); Text(remote.branch) }
                GridRow { Text("Library").foregroundStyle(.secondary); Text(remote.path) }
            }.textSelection(.enabled)
            Divider()
            if loading {
                ProgressView("Reading library from GitHub…").controlSize(.small)
            } else if let preview {
                Text(preview.name).font(.headline)
                Text("\(preview.offered.count) components · \(preview.templates.count) templates · \(String(commit.prefix(8)))")
                    .foregroundStyle(.secondary)
                if let existing {
                    Label("This package shares its ID with \(existing.name).", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text("Open the existing library or ask the author to publish an independent copy. For the iOS template, run start.py in the new repository.")
                } else {
                    Toggle("Automatically sync with GitHub", isOn: $automatic)
                    Text("You choose when to apply changes to each prototype. Only install libraries from sources you trust.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("For a private repository, enter a token with read access to repository contents. Tango saves it in Keychain only after installation.")
                SecureField("Access token", text: $token)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if let existing {
                    Button("Show Existing Library") {
                        selection = existing.id
                        dismiss()
                    }
                } else if let preview {
                    Button("Install Library") {
                        do {
                            try systems.finishConnection(remote, sha: commit, package: preview.package,
                                                         token: credential, automatic: automatic)
                            selection = preview.id
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(.borderedProminent)
                } else if !loading {
                    Button("Retry") { attempt += 1 }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 480)
        .task(id: attempt) {
            loading = true
            problem = nil
            defer { loading = false }
            do {
                guard let (sha, package) = try await remote.fetch(after: nil, token: credential) else { return }
                try Task.checkCancellation()
                commit = sha
                preview = try LibrarySnapshot(package)
            } catch { problem = error.localizedDescription }
        }
    }

    private var credential: String? {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }
}
