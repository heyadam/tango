import Foundation

/// Designing from the phone (experimental): what a phone asks of the Mac's assistant, and
/// the chat the Mac shows it back. Only sides that both said `LinkMessage.Feature.design`
/// in their hello say any of this, so a side that does not know it never reads it.
///
/// The kinds here are text, not enums: a kind this version does not know still reads, and
/// is answered or shown as unknown, where an enum would fail the whole frame and with it
/// the connection.

/// From the phone: something for the assistant in the window whose prototype it plays.
/// A picture sent with it is the frame's payload, as JPEG.
public struct DesignRequest: Codable, Equatable, Sendable {
    public struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// A message for the chat: `text`, and the picture in the payload.
        public static let send = Kind(rawValue: "send")
        /// A new document on the Mac, made from `text` (and the picture).
        public static let newPrototype = Kind(rawValue: "newPrototype")
        /// Stop the answer in progress.
        public static let stop = Kind(rawValue: "stop")
        /// Take back the changes of the answer `entry`.
        public static let undo = Kind(rawValue: "undo")
        /// `answers` to the waiting `question`, one for each thing it asks.
        public static let answer = Kind(rawValue: "answer")
        /// Answer with `model` from now on: one of the chat's `models`.
        public static let model = Kind(rawValue: "model")
    }

    /// The phone's own count, which the Mac's `designAck` names.
    public var id: Int
    public var kind: Kind
    /// The prototype whose chat this is for; nil only for a new one.
    public var prototype: String?
    public var text: String?
    public var question: String?
    public var answers: [String]?
    public var entry: String?
    /// A model's id, as the chat's `models` name it.
    public var model: String?

    public init(
        id: Int, kind: Kind, prototype: String? = nil, text: String? = nil, question: String? = nil,
        answers: [String]? = nil, entry: String? = nil, model: String? = nil
    ) {
        self.model = model
        self.id = id
        self.kind = kind
        self.prototype = prototype
        self.text = text
        self.question = question
        self.answers = answers
        self.entry = entry
    }

    public static let longestText = 8000
    /// The largest picture, as it is sent.
    public static let largestPicture = 8 << 20
    /// The longest side a picture is sent with: the phone makes it this small first.
    public static let longestPictureSide = 1568
    static let mostAnswers = 8
    static let longestAnswer = 2000
    static let longestID = 100
    /// A model's id carries its maker's own name for it, which can be long.
    static let longestModel = 300

    /// Whether it has what its kind needs and nothing longer than a person would send. It
    /// comes from the other side: the Mac acts on none that is not.
    public var isWellFormed: Bool {
        func short(_ id: String?) -> Bool { (id?.count ?? 0) <= Self.longestID }
        let said = !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard id >= 0, (text?.count ?? 0) <= Self.longestText, short(prototype), short(question), short(entry),
              (model?.count ?? 0) <= Self.longestModel, (answers?.count ?? 0) <= Self.mostAnswers, answers?.allSatisfy({ $0.count <= Self.longestAnswer }) ?? true
        else { return false }
        switch kind {
        case .send: return prototype != nil && said
        // With a model or without: without, the Mac's own choice answers.
        case .newPrototype: return said && model?.isEmpty != true
        case .stop: return prototype != nil
        case .undo: return prototype != nil && entry != nil
        case .answer: return prototype != nil && question != nil && answers != nil
        case .model: return prototype != nil && model?.isEmpty == false
        // One this version does not know: read, and answered as unknown.
        default: return true
        }
    }
}

/// From the Mac: the chat of the window whose prototype the phone plays, whole, as it is
/// now. Whole every time: a phone that connects late, or a Mac that changes chats, needs
/// nothing more than the next one.
public struct DesignChat: Codable, Equatable, Sendable {
    public struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let user = Kind(rawValue: "user")
        public static let assistant = Kind(rawValue: "assistant")
        public static let thought = Kind(rawValue: "thought")
        /// Something the assistant did to the document.
        public static let action = Kind(rawValue: "action")
        public static let problem = Kind(rawValue: "problem")
        public static let notice = Kind(rawValue: "notice")
        /// An answer's changes, which `undo` may name.
        public static let changes = Kind(rawValue: "changes")
        public static let question = Kind(rawValue: "question")
    }

    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var kind: Kind
        public var text: String
        /// An SF Symbol for what was done.
        public var symbol: String?
        /// The `Question.id` this entry represents, when `kind == .question`. Nil from older Macs.
        public var questionID: String?

        public init(id: String, kind: Kind, text: String, symbol: String? = nil, questionID: String? = nil) {
            self.id = id
            self.kind = kind
            self.text = text
            self.symbol = symbol
            self.questionID = questionID
        }
    }

    /// What the assistant asks, with the answers it offers.
    public struct Question: Codable, Equatable, Sendable {
        public struct Option: Codable, Equatable, Sendable {
            public var label: String
            public var detail: String

            public init(label: String, detail: String = "") {
                self.label = label
                self.detail = detail
            }
        }

        public struct Item: Codable, Equatable, Sendable {
            public var question: String
            public var header: String
            public var options: [Option]
            public var multiSelect: Bool

            public init(question: String, header: String = "", options: [Option], multiSelect: Bool = false) {
                self.question = question
                self.header = header
                self.options = options
                self.multiSelect = multiSelect
            }
        }

        public var id: String
        public var items: [Item]

        public init(id: String, items: [Item]) {
            self.id = id
            self.items = items
        }
    }

    /// A model the Mac can answer with, as its own menu offers it.
    public struct Model: Codable, Equatable, Sendable, Identifiable {
        /// What a `model` request names.
        public var id: String
        public var title: String
        /// Whose it is ("Claude", "OpenAI"): the menu's sections.
        public var group: String

        public init(id: String, title: String, group: String) {
            self.id = id
            self.title = title
            self.group = group
        }
    }

    public var prototype: String
    /// Which chat on the Mac: another one is another conversation.
    public var chat: String
    public var title: String
    public var entries: [Entry]
    public var isWorking: Bool
    /// What the assistant is doing, in words.
    public var status: String
    /// Messages waiting for their turn.
    public var queued: [String]
    /// The question waiting for an answer.
    public var question: Question?
    /// The `changes` entry that can be undone now.
    public var undo: String?
    /// How many older entries were left out to fit.
    public var dropped: Int
    /// The model that answers this chat, and the ones it can be changed to. Nil from a Mac
    /// that does not say.
    public var model: String?
    public var models: [Model]?

    public init(
        prototype: String, chat: String, title: String = "", entries: [Entry] = [], isWorking: Bool = false,
        status: String = "", queued: [String] = [], question: Question? = nil, undo: String? = nil, dropped: Int = 0,
        model: String? = nil, models: [Model]? = nil
    ) {
        self.model = model
        self.models = models
        self.prototype = prototype
        self.chat = chat
        self.title = title
        self.entries = entries
        self.isWorking = isWorking
        self.status = status
        self.queued = queued
        self.question = question
        self.undo = undo
        self.dropped = dropped
    }

    /// The most a chat takes on the wire. It travels in a frame's header, which a
    /// megabyte is the limit of; a frame past that closes the connection.
    public static let budget = 256 << 10
    static let mostQueued = 20
    public static let mostModels = 80
    static let longestLine = 500

    /// This chat made small enough to send: the oldest entries go first, then the start of
    /// what is still too long. The newest is what the person is watching.
    public func fitted(to budget: Int = DesignChat.budget) -> DesignChat {
        var chat = self
        chat.title = String(title.prefix(Self.longestLine))
        chat.status = String(status.prefix(Self.longestLine))
        chat.queued = queued.prefix(Self.mostQueued).map { String($0.prefix(Self.longestLine)) }
        chat.model = model.map { String($0.prefix(DesignRequest.longestModel)) }
        chat.models = models?.filter { $0.id.count <= DesignRequest.longestModel }.prefix(Self.mostModels).map {
            Model(id: $0.id, title: String($0.title.prefix(100)), group: String($0.group.prefix(100)))
        }
        func size(_ chat: DesignChat) -> Int { (try? JSONEncoder().encode(chat).count) ?? .max }
        while size(chat) > budget, chat.entries.count > 1 {
            let gone = max(chat.entries.count / 4, 1)
            chat.entries.removeFirst(gone)
            chat.dropped += gone
        }
        // One entry longer than everything allowed: its end is kept.
        var keeps = budget / 2
        while size(chat) > budget, keeps > 0, let last = chat.entries.indices.last {
            chat.entries[last].text = "…" + String(chat.entries[last].text.suffix(keeps))
            keeps /= 2
        }
        if size(chat) > budget {
            chat.dropped += chat.entries.count
            chat.entries = []
            chat.question = nil
        }
        return chat
    }
}
