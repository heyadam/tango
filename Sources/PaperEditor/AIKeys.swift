import Foundation
import Observation
import PaperEngine

/// The API keys of the AI patches and of the assistant: in this Mac's keychain, one per
/// account (a provider's name). Whether a key is saved, and its last characters, are kept
/// in the defaults, so Settings can say so without opening the keychain.
@Observable
final class AIKeys {
    /// The app's keys. Headless previews put an in-memory store in `replacement` so they
    /// never touch macOS Keychain. Mirrors `DeviceLink.replacement`.
    static var shared: AIKeys { replacement ?? keychainBacked }
    static var replacement: AIKeys?
    private static let keychainBacked = AIKeys(vault: KeychainVault(service: KeychainVault.aiService, label: "tango AI key"))

    /// Every account a key can be saved for: the AI patches' providers, which the assistant
    /// shares, and the ones only the assistant uses.
    static let accounts = AIProvider.keyed.map(\.rawValue) + [gemini, xai, openRouter, openCode, local, unsplash]
    /// The access key of Unsplash Photo patches.
    static let unsplash = "unsplash"
    static let gemini = "gemini"
    static let xai = "xai"
    static let openRouter = "openrouter"
    /// An OpenCode Go key, from the OpenCode console.
    static let openCode = "opencode"
    /// The key of a local server, for the few that want one.
    static let local = "local"

    private let vault: any KeyVault
    private let defaults: UserDefaults
    /// The last four characters of each saved key, by account.
    private(set) var hints: [String: String] = [:]
    /// Values read this launch. The keychain is asked once per account.
    @ObservationIgnored private var cache: [String: String] = [:]

    init(vault: any KeyVault = MemoryVault(), defaults: UserDefaults = .standard) {
        self.vault = vault
        self.defaults = defaults
        for account in Self.accounts {
            if let hint = defaults.string(forKey: Self.hintKey(account)) { hints[account] = hint }
        }
    }

    private static func hintKey(_ account: String) -> String { "aiKeyHint." + account }

    func hasKey(account: String) -> Bool { hints[account] != nil }

    /// The key, read from the keychain once a launch. A hint whose key the keychain says is
    /// not there (removed by another build, or by Keychain Access) is dropped, so Settings
    /// stops saying a key is saved; a keychain that is locked or refuses keeps the hint, since
    /// the key is still there.
    func key(account: String) -> String? {
        if let cached = cache[account] { return cached }
        guard hasKey(account: account) else { return nil }
        let value: String?
        do {
            value = try vault.readValue(for: account)
        } catch {
            return nil
        }
        guard let value, !value.isEmpty else {
            forgetHint(account)
            return nil
        }
        cache[account] = value
        return value
    }

    private func forgetHint(_ account: String) {
        hints[account] = nil
        defaults.removeObject(forKey: Self.hintKey(account))
    }

    func set(_ value: String, account: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try remove(account: account) }
        try vault.set(trimmed, for: account)
        cache[account] = trimmed
        let hint = String(trimmed.suffix(4))
        hints[account] = hint
        defaults.set(hint, forKey: Self.hintKey(account))
    }

    /// Forgets the key. If the keychain refuses, the key is still there, and so is its hint.
    func remove(account: String) throws {
        try vault.remove(account)
        cache[account] = nil
        forgetHint(account)
    }

    func hasKey(for provider: AIProvider) -> Bool { hasKey(account: provider.rawValue) }
    func key(for provider: AIProvider) -> String? { key(account: provider.rawValue) }
    func set(_ value: String, for provider: AIProvider) throws { try set(value, account: provider.rawValue) }
    func remove(_ provider: AIProvider) throws { try remove(account: provider.rawValue) }

    /// Where a person gets a key.
    static func consoleURL(for provider: AIProvider) -> URL {
        switch provider {
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")!
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        case .apple: URL(string: "https://www.apple.com/apple-intelligence/")!
        }
    }

    /// Settings' switch: whether a prototype must be allowed before it uses a key.
    static let asksFirstKey = "aiAsksBeforeUsingKeys"
}
