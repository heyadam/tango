import AppKit
import Foundation
import PaperEngine
import PaperModel

extension AssistantSession {
    // MARK: Signing in

    /// How the program a provider answers through is signed in to from Terminal: the
    /// program's name, the arguments that sign in, and what to run by hand when it is not
    /// installed. Antigravity has no sign-in command: `agy` started with nothing asks how to
    /// sign in (Google's docs, antigravity.google/docs/install).
    static func signInCommand(for provider: AssistantProvider) -> (program: String, arguments: [String], byHand: String) {
        switch provider {
        case .openAI:
            ("codex", ["login"], "Install Codex, then run `codex login` in Terminal to sign in with your ChatGPT account.")
        case .gemini:
            ("agy", [], "Install Antigravity's command line program, then run `agy` in Terminal and sign in with your Google account.")
        case .openCode:
            ("opencode", ["auth", "login"], "Install OpenCode, then run `opencode auth login` in Terminal to sign in with your OpenCode account.")
        default:
            ("claude", ["auth", "login"], "Run `claude auth login` in Terminal to sign in.")
        }
    }

    /// What to run in Terminal to see what a provider's program says of its sign-in, when
    /// Tango could not tell. agy has no such command: started with nothing, it asks how to
    /// sign in.
    static func statusCommand(for provider: AssistantProvider) -> String {
        switch provider {
        case .openAI: "codex login status"
        case .gemini: "agy"
        case .openCode: "opencode auth list"
        default: "claude auth status"
        }
    }

    /// Opens Terminal on the sign-in of the program the model's provider answers through
    /// (Claude Code, Codex or Antigravity), which finishes in the browser.
    public func signIn() {
        let provider = model.provider
        guard provider.hasAccountSignIn else { return }
        let byHand = Self.signInCommand(for: provider).byHand
        Task {
            guard let launch = await Self.signInLaunch(for: provider) else {
                entries.append(Entry(kind: .problem, text: byHand))
                return
            }
            do {
                try Self.openSignIn(launch)
            } catch {
                entries.append(Entry(kind: .problem, text: byHand))
                return
            }
            // The next message starts fresh, so it picks up the new login.
            let kept = entries, waiting = queued
            newChat()
            queued = waiting
            entries = kept + [Entry(kind: .notice, text: "Finish signing in in Terminal and your browser, then send your message again.")]
        }
    }

    /// What Terminal runs to sign a provider's program in, found as Settings' check finds it:
    /// Claude Code the agent's SDK installed or the person did (`WelcomeAIStatus.findClaude`),
    /// and Codex, `agy` or `opencode` on the PATH or where their installers put them. Nil when the
    /// program is not on this Mac. Settings' Sign In button runs the same.
    static func signInLaunch(for provider: AssistantProvider) async -> (program: URL, arguments: [String], script: String)? {
        guard provider.hasAccountSignIn else { return nil }
        let command = signInCommand(for: provider)
        let found = provider == .openAI || provider == .gemini || provider == .openCode
            ? await ProcessTransport.findProgram(command.program)
            : await WelcomeAIStatus.findClaude()
        guard let program = found else { return nil }
        // Installed with npm, the program is a script Node runs, and a Terminal script may
        // not have the PATH the person's shell sets up: it is started with the one found.
        let environment = ProcessTransport.programEnvironment(program, node: try? await ProcessTransport.findNode())
        return (
            URL(fileURLWithPath: "/usr/bin/env"),
            ["PATH=\(environment["PATH"] ?? "/usr/bin:/bin")", program.path] + command.arguments,
            "Sign In to \(provider == .claude ? "Claude" : provider.accountProgram ?? provider.name).command"
        )
    }

    /// Writes the sign-in into a Terminal script in the app's Assistant folder and opens it.
    static func openSignIn(_ launch: (program: URL, arguments: [String], script: String)) throws {
        let text = ProcessTransport.signInScript(program: launch.program, arguments: launch.arguments)
        let script = try writeSignInScript(text, named: launch.script, in: ProcessTransport.directory)
        NSWorkspace.shared.open(script)
    }

    /// Writes a Terminal script named `name` into `directory`, made first if need be (only
    /// Claude's sidecar install makes the app's Assistant folder, so a Mac that has used only
    /// Codex or Antigravity has none), and makes it runnable.
    static func writeSignInScript(_ text: String, named name: String, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent(name)
        try text.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }
}
