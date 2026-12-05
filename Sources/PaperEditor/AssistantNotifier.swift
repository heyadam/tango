import AppKit
import Foundation
import UserNotifications

/// Tells the person, with a system notification, that a chat finished answering, asked them
/// something or stopped on a problem while its window was not in front, as the Claude app
/// does. A click brings that window forward with the chat shown. The Dock icon counts the
/// chats with a note not yet seen; a chat is seen once it is shown in a window in front.
///
/// Each editor window hands over its chats (`watch`) and takes them back when it closes
/// (`forget`). Nothing is posted from a process that is not the app (`swift test`,
/// `papertool`), which has no notification center to post to.
@MainActor
final class AssistantNotifier: NSObject {
    static let shared = AssistantNotifier()

    /// Whether to notify at all, from General settings. On by default.
    static let enabledKey = "notifiesAgentReplies"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// What a notification says, made from how an answer ended.
    struct Note: Equatable {
        var title: String
        var subtitle: String
        var body: String
        /// The chat it is about: notes of one chat are grouped, and a click shows it.
        var chat: UUID
    }

    /// How long a body may run before it is cut, about what a banner shows in two lines.
    static let bodyLength = 180

    static func note(for end: AssistantSession.TurnEnd, chat: UUID, title: String, document: String) -> Note {
        let body: String = switch end {
        case .answered(let text):
            plain(text).isEmpty ? "Finished." : plain(text)
        case .asking(let question):
            plain(question).isEmpty ? "Needs your answer." : "Needs your answer: " + plain(question)
        case .failed(let problem):
            "Stopped: " + plain(problem)
        }
        return Note(title: title, subtitle: document, body: cut(body), chat: chat)
    }

    /// Whether a note goes out: notifications on, and the person not looking at the window, as
    /// when tango is behind another app, the window is in the Dock, or another window of
    /// tango's is in front of it.
    static func shouldNotify(enabled: Bool, appIsActive: Bool, windowIsInFront: Bool) -> Bool {
        enabled && !(appIsActive && windowIsInFront)
    }

    /// Markdown as plain words on one line: what a banner can show.
    static func plain(_ markdown: String) -> String {
        var text = markdown
        // Links keep their words.
        text = text.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        // Code fences, headings, quotes and list marks at the start of a line.
        text = text.replacingOccurrences(of: #"(?m)^\s*(```.*|#{1,6}\s+|>\s?|[-*+]\s+|\d+\.\s+)"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\*\*|__|`|~~"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)|(?<!\s)\*(?![\w*])"#, with: "", options: .regularExpression)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func cut(_ text: String) -> String {
        guard text.count > bodyLength else { return text }
        let head = String(text.prefix(bodyLength))
        let atWord = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? head
        return atWord.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) + "…"
    }

    /// Whether the person turned tango's notifications off in System Settings.
    static func isBlocked() async -> Bool {
        guard let center = shared.center else { return false }
        return await center.notificationSettings().authorizationStatus == .denied
    }

    /// System Settings at tango's notifications.
    static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: The Dock's count

    /// The chats with a note the person has not seen, which the Dock icon counts. A chat
    /// counts once however many notes it posted, since each replaces the last; it is seen
    /// when it is shown in a window in front, or deleted.
    struct Unseen: Equatable {
        private(set) var chats: Set<UUID> = []

        mutating func posted(_ chat: UUID) { chats.insert(chat) }
        mutating func seen(_ seen: some Sequence<UUID>) { chats.subtract(seen) }
        mutating func clear() { chats = [] }

        var badge: String? { chats.isEmpty ? nil : String(chats.count) }
    }

    // MARK: Windows

    private final class Watched {
        weak var chats: AssistantChats?
        weak var store: DocumentStore?
        var window: WindowFinder.Found
        var name: String

        init(chats: AssistantChats, store: DocumentStore, window: WindowFinder.Found, name: String) {
            self.chats = chats
            self.store = store
            self.window = window
            self.name = name
        }

        /// Whether the person is looking at this window: it is key, or main under a panel of
        /// its own (the floating Viewer), on screen, while tango is in front.
        var isInFront: Bool {
            guard NSApp.isActive, let window = window.window else { return false }
            return (window.isKeyWindow || window.isMainWindow) && !window.isMiniaturized && window.isVisible
        }
    }

    private var watched: [ObjectIdentifier: Watched] = [:]
    private(set) var unseen = Unseen()
    private var observers: [NSObjectProtocol] = []
    private var askedLeave = false

    /// Notes post only from the app itself: anything else has no bundle to post as.
    private var canPost: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private var center: UNUserNotificationCenter? {
        canPost ? UNUserNotificationCenter.current() : nil
    }

    /// Notifies for `chats`, which belong to the window `window` finds, shown as `name`. Called
    /// again as the name changes. Hooks are set each time, and an entry left by chats that
    /// went without their window closing (whose address these may now have) is replaced.
    func watch(_ chats: AssistantChats, store: DocumentStore, window: WindowFinder.Found, name: String) {
        watched = watched.filter { $0.value.chats != nil }
        let key = ObjectIdentifier(chats)
        if let known = watched[key], known.chats === chats {
            known.name = name
            known.window = window
            known.store = store
        } else {
            watched[key] = Watched(chats: chats, store: store, window: window, name: name)
        }
        startObserving()
        chats.onTurnStarted = { [weak self] _ in self?.askLeaveOnce() }
        chats.onTurnEnded = { [weak self, weak chats] session, end in
            guard let self, let chats else { return }
            self.ended(session, end, in: chats)
        }
        chats.hooks.selected = { [weak self, weak chats] id in
            guard let self, let chats, self.watched[ObjectIdentifier(chats)]?.isInFront == true else { return }
            self.seen([id])
        }
        chats.hooks.deleted = { [weak self] id in self?.seen([id]) }
    }

    /// The window closed: its chats are not notified for, and its notes go.
    func forget(_ chats: AssistantChats) {
        guard watched.removeValue(forKey: ObjectIdentifier(chats)) != nil else { return }
        chats.onTurnEnded = nil
        chats.onTurnStarted = nil
        chats.hooks.selected = nil
        chats.hooks.deleted = nil
        seen(chats.chats.map(\.id))
    }

    private func ended(_ session: AssistantSession, _ end: AssistantSession.TurnEnd, in chats: AssistantChats) {
        guard let entry = watched[ObjectIdentifier(chats)], let center else { return }
        guard Self.shouldNotify(enabled: Self.isEnabled, appIsActive: NSApp.isActive, windowIsInFront: entry.isInFront) else { return }
        let note = Self.note(for: end, chat: session.id, title: session.title, document: entry.name)
        let content = UNMutableNotificationContent()
        content.title = note.title
        content.subtitle = note.subtitle
        content.body = note.body
        content.sound = .default
        content.threadIdentifier = note.chat.uuidString
        content.userInfo = ["chat": note.chat.uuidString]
        // One note per chat: a later one replaces the last, as a chat's state does.
        let request = UNNotificationRequest(identifier: note.chat.uuidString, content: content, trigger: nil)
        Task {
            // Not allowed to notify (turned off in System Settings, or never asked): no note,
            // and nothing for the Dock to count.
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional, self.stillWanted(note.chat) else { return }
            do {
                try await center.add(request)
            } catch {
                return
            }
            // While it was being posted the chat may have gone (deleted, its window closed),
            // notifications been turned off, or the person come back and looked at it: then
            // the note goes again and is not counted.
            guard self.stillWanted(note.chat), !self.isShown(note.chat) else {
                center.removeDeliveredNotifications(withIdentifiers: [note.chat.uuidString])
                return
            }
            self.unseen.posted(note.chat)
            self.showCount()
        }
    }

    /// Asks the system to let tango notify, the first time a message goes out with
    /// notifications on, while the person is here to answer.
    private func askLeaveOnce() {
        guard !askedLeave, Self.isEnabled, let center else { return }
        askedLeave = true
        Task {
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    private func startObserving() {
        guard observers.isEmpty, let center else { return }
        center.delegate = self
        let notifications = NotificationCenter.default
        // Back in front, or another window brought forward: the chat it shows is seen.
        observers.append(notifications.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AssistantNotifier.shared.windowCameToFront(NSApp.keyWindow) }
        })
        observers.append(notifications.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { AssistantNotifier.shared.windowCameToFront(window) }
        })
    }

    private func windowCameToFront(_ window: NSWindow?) {
        guard let window, let entry = watched.values.first(where: { $0.window.window === window }),
              let shown = entry.chats?.current.id else { return }
        seen([shown])
    }

    /// Whether a note about `chat` is still worth having: notifications are on and the chat is
    /// one of a window still watched.
    private func stillWanted(_ chat: UUID) -> Bool {
        Self.isEnabled && watched.values.contains { $0.chats?.chats.contains { $0.id == chat } == true }
    }

    /// Whether `chat` is the chat shown in a window the person is looking at.
    private func isShown(_ chat: UUID) -> Bool {
        watched.values.contains { $0.chats?.current.id == chat && $0.isInFront }
    }

    /// These chats' notes are read: they go from Notification Center and the Dock's count.
    private func seen(_ chats: [UUID]) {
        guard !chats.isEmpty else { return }
        center?.removeDeliveredNotifications(withIdentifiers: chats.map(\.uuidString))
        unseen.seen(chats)
        showCount()
    }

    /// Notifications turned off in Settings: every note and the count go.
    func clearAll() {
        center?.removeAllDeliveredNotifications()
        unseen.clear()
        showCount()
    }

    private func showCount() {
        guard canPost else { return }
        NSApp.dockTile.badgeLabel = unseen.badge
    }

    /// A note was clicked: its window comes forward with its chat shown. The chat is chosen
    /// first, so the window coming forward reads that chat's note and not the one shown before.
    fileprivate func show(chat id: UUID) {
        guard let entry = watched.values.first(where: { $0.chats?.chats.contains { $0.id == id } == true }),
              let chats = entry.chats else { return }
        chats.select(id)
        if let store = entry.store, store.viewMode == .design {
            // IDE mode keeps the chat in the sidebar.
            store.sidebarMode = .assistant
            store.showsSidebar = true
        }
        NSApp.activate()
        if let window = entry.window.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        seen([id])
    }

    /// Whether a note about `chat` would land on what the person is looking at.
    fileprivate func isAboutWhatIsInFront(_ chat: UUID?) -> Bool {
        guard let chat else { return false }
        return isShown(chat)
    }
}

extension AssistantNotifier: UNUserNotificationCenterDelegate {
    /// A note can land while tango is in front: another of its windows is (another document,
    /// Settings), which is exactly when it was posted, so it shows as a banner. One about the
    /// chat now in front (the person came back before it showed) only waits in the list.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let chat = (notification.request.content.userInfo["chat"] as? String).flatMap(UUID.init)
        let inFront = await MainActor.run { AssistantNotifier.shared.isAboutWhatIsInFront(chat) }
        return inFront ? [.list] : [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let chat = (response.notification.request.content.userInfo["chat"] as? String).flatMap(UUID.init) else { return }
        await MainActor.run { AssistantNotifier.shared.show(chat: chat) }
    }
}
