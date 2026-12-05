import AppKit
import Foundation
import UserNotifications

/// Tells the person, with a system notification, that a chat finished answering, asked them
/// something or stopped on a problem while its window was not in front, as the Claude app
/// does. A click brings that window forward with the chat shown. While notes are waiting the
/// Dock icon counts them, until Tango is in front again.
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
    /// when Tango is behind another app, the window is in the Dock, or another window of
    /// Tango's is in front of it.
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

    /// Whether the person turned Tango's notifications off in System Settings.
    static func isBlocked() async -> Bool {
        guard let center = shared.center else { return false }
        return await center.notificationSettings().authorizationStatus == .denied
    }

    /// System Settings at Tango's notifications.
    static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Windows

    private final class Watched {
        weak var chats: AssistantChats?
        weak var store: DocumentStore?
        let window: WindowFinder.Found
        var name: String

        init(chats: AssistantChats, store: DocumentStore, window: WindowFinder.Found, name: String) {
            self.chats = chats
            self.store = store
            self.window = window
            self.name = name
        }
    }

    private var watched: [ObjectIdentifier: Watched] = [:]
    /// Notes posted since Tango was last in front: the Dock icon's count.
    private(set) var unseen = 0
    private var observers: [NSObjectProtocol] = []
    private var askedLeave = false

    /// Notes post only from the app itself: anything else has no bundle to post as.
    private var canPost: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private var center: UNUserNotificationCenter? {
        canPost ? UNUserNotificationCenter.current() : nil
    }

    /// Notifies for `chats`, which belong to the window `window` finds, shown as `name`.
    func watch(_ chats: AssistantChats, store: DocumentStore, window: WindowFinder.Found, name: String) {
        let key = ObjectIdentifier(chats)
        if let known = watched[key] {
            known.name = name
            return
        }
        startObserving()
        watched[key] = Watched(chats: chats, store: store, window: window, name: name)
        chats.onTurnStarted = { [weak self] _ in self?.askLeaveOnce() }
        chats.onTurnEnded = { [weak self, weak chats] session, end in
            guard let self, let chats else { return }
            self.ended(session, end, in: chats)
        }
    }

    /// The window closed: its chats are not notified for, and its notes go.
    func forget(_ chats: AssistantChats) {
        guard let gone = watched.removeValue(forKey: ObjectIdentifier(chats)) else { return }
        chats.onTurnEnded = nil
        chats.onTurnStarted = nil
        removeNotes(for: gone.chats?.chats.map(\.id) ?? chats.chats.map(\.id))
    }

    private func ended(_ session: AssistantSession, _ end: AssistantSession.TurnEnd, in chats: AssistantChats) {
        guard let entry = watched[ObjectIdentifier(chats)], let center else { return }
        let window = entry.window.window
        let inFront = window.map { ($0.isKeyWindow || $0.isMainWindow) && !$0.isMiniaturized && $0.isVisible } ?? false
        guard Self.shouldNotify(enabled: Self.isEnabled, appIsActive: NSApp.isActive, windowIsInFront: inFront) else { return }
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
        center.add(request)
        unseen += 1
        NSApp.dockTile.badgeLabel = String(unseen)
    }

    /// Asks the system to let Tango notify, the first time a message goes out with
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
        // Back in front: the count is seen.
        observers.append(notifications.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AssistantNotifier.shared.clearCount() }
        })
        // A window brought in front shows its chat: that chat's note is read.
        observers.append(notifications.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { AssistantNotifier.shared.windowCameToFront(window) }
        })
    }

    private func clearCount() {
        unseen = 0
        NSApp.dockTile.badgeLabel = nil
    }

    private func windowCameToFront(_ window: NSWindow?) {
        guard let window, let entry = watched.values.first(where: { $0.window.window === window }),
              let shown = entry.chats?.current.id else { return }
        removeNotes(for: [shown])
    }

    private func removeNotes(for chats: [UUID]) {
        guard !chats.isEmpty else { return }
        center?.removeDeliveredNotifications(withIdentifiers: chats.map(\.uuidString))
    }

    /// A note was clicked: its window comes forward with its chat shown.
    fileprivate func show(chat id: UUID) {
        guard let entry = watched.values.first(where: { $0.chats?.chats.contains { $0.id == id } == true }),
              let chats = entry.chats else { return }
        NSApp.activate()
        if let window = entry.window.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        chats.select(id)
        if let store = entry.store, store.viewMode == .design {
            // IDE mode keeps the chat in the sidebar.
            store.sidebarMode = .assistant
            store.showsSidebar = true
        }
    }
}

extension AssistantNotifier: UNUserNotificationCenterDelegate {
    /// A note that lands while Tango is in front (the person came back before it showed)
    /// waits in Notification Center rather than as a banner over what they are doing.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let chat = (response.notification.request.content.userInfo["chat"] as? String).flatMap(UUID.init) else { return }
        await MainActor.run { AssistantNotifier.shared.show(chat: chat) }
    }
}
