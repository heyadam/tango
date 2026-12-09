import CoreGraphics
import Foundation
import ImageIO
import Observation
import PaperLink
import UniformTypeIdentifiers

/// Designing from the phone (experimental): the chat with the Mac's assistant as the Mac
/// last sent it, and what the person asks of it. The assistant runs on the Mac, on the
/// document in its front window; this only sends requests and shows the chat. The
/// prototype itself arrives as it always does, with every change the assistant makes.
///
/// No UIKit: tests on the Mac run it against a link.
@Observable
public final class PlayerDesign {
    public enum Availability: Equatable {
        /// No Mac is connected.
        case noMac
        /// The Mac connected is an older tango, or has Design from iPhone turned off.
        case macWithoutDesign
        case ready
    }

    public private(set) var availability = Availability.noMac
    /// The chat as the Mac last sent it, for the prototype it names.
    public private(set) var chat: DesignChat?
    /// The models the Mac's assistant can answer with, and the one a new chat there starts
    /// with, as its hello said: what a new prototype is given a choice of.
    public private(set) var models: [DesignChat.Model] = []
    public private(set) var model: String?
    /// Why the last thing asked was not done, in the Mac's words.
    public private(set) var problem: String?
    /// A new prototype was asked for and has not arrived yet.
    public private(set) var isStartingNew = false
    /// The id the Mac sends that new prototype under, once it has said: only that one
    /// opens with its chat, not whatever arrives next.
    public private(set) var newPrototype: String?
    /// How long a new prototype is waited for. The Mac answers within its own wait
    /// (`WelcomePromptLaunch.maxAge`); this is for the one it opened and never sent.
    var patience: Duration = .seconds(45)
    @ObservationIgnored private var waiting: Task<Void, Never>?

    /// Something sent that the Mac's chat does not show yet.
    private struct Outgoing {
        var request: DesignRequest
        /// The Mac took it: it is in the next chat the Mac sends.
        var landed = false
    }

    private var outgoing: [Outgoing] = []
    /// In-progress composer drafts and photos, keyed by prototype id, so dismissing the
    /// design sheet to play the prototype full-screen never loses what was being written.
    private var drafts: [String: String] = [:]
    private var draftPhotos: [String: Data] = [:]
    private var nextID = 1
    /// Sends a frame to the Mac; false when there is none to send to. The store sets it.
    @ObservationIgnored var transmit: ((LinkFrame) -> Bool)?

    public init() {}

    /// The chat for `prototype`, if the Mac's is for that one.
    public func chat(for prototype: String) -> DesignChat? {
        chat?.prototype == prototype ? chat : nil
    }

    /// Messages for `prototype` on their way: shown at the end of the chat until the Mac's
    /// own copy of it has them.
    public func sending(to prototype: String) -> [String] {
        outgoing.compactMap { $0.request.kind == .send && $0.request.prototype == prototype ? $0.request.text : nil }
    }

    // MARK: Asking

    /// A message for the assistant, with a picture (`picture(from:)`) if one goes with it.
    @discardableResult
    public func send(_ text: String, picture: Data? = nil, to prototype: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard request(.init(id: 0, kind: .send, prototype: prototype, text: text), picture: picture) else { return false }
        drafts[prototype] = nil
        draftPhotos[prototype] = nil
        return true
    }

    public func draft(for prototype: String) -> String {
        drafts[prototype] ?? ""
    }

    public func setDraft(_ text: String, for prototype: String) {
        drafts[prototype] = text.isEmpty ? nil : text
    }

    public func draftPhoto(for prototype: String) -> Data? {
        draftPhotos[prototype]
    }

    public func setDraftPhoto(_ photo: Data?, for prototype: String) {
        draftPhotos[prototype] = photo
    }

    /// Drops any saved composer text and photo for a prototype that closed or was replaced.
    public func clearDraft(for prototype: String) {
        drafts[prototype] = nil
        draftPhotos[prototype] = nil
    }

    /// A new document on the Mac, made from `prompt`. It plays here once the Mac sends it.
    @discardableResult
    public func newPrototype(_ prompt: String, picture: Data? = nil, model: String? = nil) -> Bool {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        // One at a time: the Mac starts one at a time too.
        guard !isStartingNew, request(.init(id: 0, kind: .newPrototype, text: prompt, model: model), picture: picture) else { return false }
        isStartingNew = true
        waiting?.cancel()
        waiting = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled, let self, self.isStartingNew else { return }
            self.endStarting()
            self.problem = "The new prototype did not arrive from your Mac."
        }
        return true
    }

    @discardableResult
    public func stop(_ prototype: String) -> Bool {
        request(.init(id: 0, kind: .stop, prototype: prototype))
    }

    /// Takes back the last answer's changes, while the Mac says they can be.
    @discardableResult
    public func undo(_ prototype: String) -> Bool {
        guard let entry = chat(for: prototype)?.undo else { return false }
        return request(.init(id: 0, kind: .undo, prototype: prototype, entry: entry))
    }

    /// Answers the question that is waiting, one answer for each thing it asks.
    @discardableResult
    public func answer(_ prototype: String, _ answers: [String]) -> Bool {
        guard let question = chat(for: prototype)?.question else { return false }
        return request(.init(id: 0, kind: .answer, prototype: prototype, question: question.id, answers: answers))
    }

    /// Has the Mac answer this chat with another of the models it offers. In a chat that
    /// has begun the Mac starts a new chat with it, as its own menu does.
    @discardableResult
    public func setModel(_ model: String, for prototype: String) -> Bool {
        guard let chat = chat(for: prototype), chat.model != model, chat.models?.contains(where: { $0.id == model }) == true else { return false }
        return request(.init(id: 0, kind: .model, prototype: prototype, model: model))
    }

    private func request(_ request: DesignRequest, picture: Data? = nil) -> Bool {
        var request = request
        request.id = nextID
        guard availability == .ready else { return false }
        // Said, not dropped: Send that does nothing looks broken.
        guard (request.text?.count ?? 0) <= DesignRequest.longestText else {
            problem = "That message is too long to send. Shorten it to \(DesignRequest.longestText.formatted()) characters."
            return false
        }
        guard (picture?.count ?? 0) <= DesignRequest.largestPicture else {
            problem = "That photo is too large to send."
            return false
        }
        guard request.isWellFormed, transmit?(LinkFrame(.design(request), payload: picture ?? Data())) == true else { return false }
        nextID += 1
        problem = nil
        outgoing.append(Outgoing(request: request))
        return true
    }

    // MARK: From the Mac

    /// The Mac said hello: whether it offers designing. It says hello again when the
    /// person turns that on or off there.
    func connected(macOffers: Bool, models: [DesignChat.Model] = [], model: String? = nil) {
        availability = macOffers ? .ready : .macWithoutDesign
        self.models = macOffers ? Array(models.prefix(DesignChat.mostModels)) : []
        self.model = macOffers ? model : nil
        if !macOffers { forget() }
    }

    func disconnected() {
        availability = .noMac
        forget()
    }

    private func forget() {
        models = []
        model = nil
        chat = nil
        outgoing = []
        drafts = [:]
        draftPhotos = [:]
        problem = nil
        endStarting()
    }

    private func endStarting() {
        isStartingNew = false
        newPrototype = nil
        waiting?.cancel()
        waiting = nil
    }

    func received(_ chat: DesignChat) {
        guard availability == .ready else { return }
        self.chat = chat
        // What the Mac took before it made this is in it.
        outgoing.removeAll(where: \.landed)
    }

    func acked(_ id: Int, problem: String?, prototype: String? = nil) {
        guard let index = outgoing.firstIndex(where: { $0.request.id == id }) else { return }
        let request = outgoing[index].request
        if let problem {
            self.problem = problem
            outgoing.remove(at: index)
            if request.kind == .newPrototype { endStarting() }
        } else if request.kind == .send {
            outgoing[index].landed = true
        } else if request.kind == .newPrototype {
            outgoing.remove(at: index)
            // Which one it is. A Mac that does not say cannot be waited for.
            if let prototype { newPrototype = prototype } else { endStarting() }
        } else {
            outgoing.remove(at: index)
        }
    }

    /// Whether the prototype the Mac sends as `id` is the new one that was asked for, which
    /// opens with its chat. Asked when a prototype arrives and when the Mac names the new
    /// one, whichever is second; true once.
    public func takeNewPrototype(_ id: String) -> Bool {
        guard isStartingNew, newPrototype == id else { return false }
        endStarting()
        return true
    }

    /// Dismisses the last reported problem message.
    public func clearProblem() {
        problem = nil
    }

    // MARK: Pictures

    /// A photo as it is sent: no longer than `DesignRequest.longestPictureSide` on a side,
    /// turned the way it was taken, as JPEG. Nil for what is not a picture.
    public static func picture(from data: Data, longestSide: Int = DesignRequest.longestPictureSide) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return jpeg(image)
    }

    /// `image` as JPEG, small enough to send.
    public static func jpeg(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination), data.length <= DesignRequest.largestPicture else { return nil }
        return data as Data
    }
}
