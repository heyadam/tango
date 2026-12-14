import Foundation
import Network
import Observation
import PaperEngine
import PaperHost
import PaperLink
import PaperModel

/// Sends the front document's prototype to the phones paired with this Mac, as it is
/// edited. The phone's player runs it with the same engine; this only says what the
/// prototype is now (`LinkMessage.update`), to each phone as fast as that phone shows it.
///
/// Off until the person turns it on: unlike the agent port it listens on the network, and
/// macOS asks about that. A phone gets nothing without the key the QR code holds.
@Observable
public final class DeviceLink {
    /// The app's link. papertool puts one with its key in memory here before it draws the
    /// editor, so a picture never touches the person's pairing key.
    public static var shared: DeviceLink { replacement ?? fileBacked }
    /// Used in place of the app's link when set, before anything has asked for it: the
    /// keychain-backed one is made only when it is first used.
    public static var replacement: DeviceLink?
    /// The key is kept in a file; builds before it kept it in the keychain, which is read
    /// once, only for a person who had turned the link on, so their phones stay paired.
    private static let fileBacked = DeviceLink(
        keys: FileLinkKeyStore(url: FileLinkKeyStore.defaultURL, migratingFrom: KeychainLinkKeyStore()),
        advertises: true, remembers: true
    )
    static let enabledKey = "deviceLinkEnabled"
    static let designKey = "deviceLinkDesign"

    /// What a window hands over: its prototype as the Viewer would run it.
    public struct Source: Sendable {
        public var prototype: String
        public var name: String
        public var package: DocumentPackage
        public var restartToken: Int
        public var startScreen: LayerID?
        /// Off while a component is edited: the document is then a preview, not the file.
        public var keeps: Bool

        public init(prototype: String, name: String, package: DocumentPackage, restartToken: Int = 0, startScreen: LayerID? = nil, keeps: Bool = true) {
            self.prototype = prototype
            self.name = name
            self.package = package
            self.restartToken = restartToken
            self.startScreen = startScreen
            self.keeps = keeps
        }
    }

    /// A phone that is connected.
    public struct Phone: Identifiable, Equatable {
        public let id: Int
        public var name: String
        /// The revision it last said it shows.
        public var shows: Int?
        /// Why it could not show the last one, or that its app is another version.
        public var notice: String?
        /// Whether its app can design (`LinkMessage.Feature.design`): only such a phone is
        /// sent a chat, or answered about a request.
        public var designs = false
        public var mirrorsPhotoSheets = false
        public var mirrorsPhotoSelections = false
    }

    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if remembers { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
            isEnabled ? listen() : stop()
        }
    }

    /// Design from iPhone (experimental): a paired phone may ask the assistant of the
    /// window being sent, and start new prototypes. Off until the person turns it on: it
    /// lets whoever holds a paired phone use this Mac's assistant. Phones are told as it
    /// changes, in a hello said again.
    public var allowsDesign: Bool {
        didSet {
            guard allowsDesign != oldValue else { return }
            if remembers { UserDefaults.standard.set(allowsDesign, forKey: Self.designKey) }
            // Every connection, not only the phones that have said hello: one that has ours
            // and has not said its own would keep the old answer. One not ready yet sends
            // nothing here and says the new one when it is.
            for peer in peers.values { peer.connection.send(.hello(hello)) }
            if allowsDesign { sendChat() }
        }
    }

    /// What this Mac says of itself, first and whenever what it offers changes.
    private var hello: LinkMessage.Hello {
        let offered = allowsDesign ? offersModels?() : nil
        return hello(offered)
    }

    private func hello(_ offered: (models: [DesignChat.Model], model: String?)?) -> LinkMessage.Hello {
        .init(
            kinds: PrototypeHost.kinds, name: Host.current().localizedName ?? "Mac",
            features: [LinkMessage.Feature.photoSheet, LinkMessage.Feature.photoSelection] + (allowsDesign ? [LinkMessage.Feature.design] : []),
            models: offered.map { Array($0.models.prefix(DesignChat.mostModels)) }, model: offered?.model
        )
    }

    public private(set) var state = LinkServer.State.stopped
    /// Why the prototype is not reaching phones, in words for the person.
    public private(set) var problem: String?
    /// The most connections held at once, phones and those still shaking hands.
    static let mostPeers = 16
    /// How long a connection has to say hello before it is dropped. Longer in tests, where
    /// other tests hold the main thread for seconds at a time.
    var helloWait = 10.0
    public private(set) var phones: [Phone] = []
    /// The tilt a phone reports while it plays the prototype with a Device Motion patch,
    /// for that window's Viewer to turn its 3D iPhone to (`DeviceLinkBridge`). Nil when
    /// none does. The last phone to report is the one followed.
    public private(set) var phoneMotion: LinkMessage.Motion?
    private var motionPhone: Int?
    /// Where touches and keys on a phone's prototype are played, by prototype: each window
    /// sets its own (`DeviceLinkBridge`).
    @ObservationIgnored private var inputHandlers: [String: (InputEvent, CGSize) -> Void] = [:]
    /// What each phone holds down in each prototype, so it is let go of when it should be.
    @ObservationIgnored private var phoneInputs = PhoneInputs()

    // MARK: Designing from a phone

    /// What does a phone's request for a prototype's chat, by prototype: each window sets
    /// its own (`DeviceLinkBridge`, `PhoneDesignRelay.handle`). It answers why not, or nil.
    @ObservationIgnored private var designHandlers: [String: (DesignRequest, Data?, String) -> String?] = [:]
    /// The chat each window last showed for its prototype, sent to a phone that connects
    /// or when that window becomes the one sent.
    @ObservationIgnored private var designChats: [String: DesignChat] = [:]
    /// Makes a new document from a phone's prompt and picture; it answers why not, or nil.
    /// The app sets it (`PhoneDesignRelay.openNewPrototype`): no window need be open.
    /// It answers once, when the prototype is open (with the id it is sent under) or
    /// when it could not be (with why): at once or later.
    @ObservationIgnored public var makesPrototype: ((
        _ prompt: String, _ picture: Data?, _ model: String?, _ answer: @escaping (_ problem: String?, _ prototype: String?) -> Void
    ) -> Void)?
    /// The models a phone may choose between for a new prototype, and the one a new chat
    /// starts with: said in `hello`, so a phone has them with no chat to read them from.
    /// The app sets it (`PhoneDesignRelay.offered`).
    @ObservationIgnored public var offersModels: (() -> (models: [DesignChat.Model], model: String?))?

    /// Does what phones ask of `prototype`'s chat with `handler`; nil stops, and forgets
    /// the chat shown for it.
    public func design(for prototype: String, with handler: ((DesignRequest, Data?, String) -> String?)?) {
        designHandlers[prototype] = handler
        if handler == nil { designChats[prototype] = nil }
    }

    /// A window's chat changed. Phones playing its prototype are shown it.
    public func publish(chat: DesignChat) {
        // Kept whether or not it can be sent now: the window says it once, and a link or
        // a switch turned on afterwards shows phones the chat as it is.
        designChats[chat.prototype] = chat
        guard isEnabled, allowsDesign, chat.prototype == source?.prototype else { return }
        for phone in phones where phone.designs { peers[phone.id]?.connection.send(.chat(chat)) }
    }

    /// The chat of the prototype being sent, to one phone or to all that can design.
    private func sendChat(to id: Int? = nil) {
        guard allowsDesign, let prototype = source?.prototype, let chat = designChats[prototype] else { return }
        for phone in phones where phone.designs && (id == nil || phone.id == id) {
            peers[phone.id]?.connection.send(.chat(chat))
        }
    }

    /// What a phone asked, done or refused: why not, in words for the person holding it.
    /// Does what a phone asked, and answers once with why not, or nil (and for a new
    /// prototype the id it is sent under). Only a new prototype is answered later.
    private func design(
        _ request: DesignRequest, picture: Data?, from phone: Phone, answer: @escaping (_ problem: String?, _ prototype: String?) -> Void
    ) {
        guard allowsDesign else { return answer("Design from iPhone is turned off in tango on the Mac.", nil) }
        guard request.isWellFormed, (picture?.count ?? 0) <= DesignRequest.largestPicture else {
            return answer("tango on the Mac could not read that.", nil)
        }
        if request.kind == .newPrototype {
            guard let makesPrototype else { return answer("tango on the Mac cannot start a new prototype now.", nil) }
            return makesPrototype(request.text ?? "", picture, request.model, answer)
        }
        // Only for the prototype being sent, as a touch is: a request that crossed the link
        // as the Mac changed windows is not done in the window left behind.
        guard let prototype = request.prototype, prototype == source?.prototype, let handler = designHandlers[prototype] else {
            return answer("That prototype is no longer the one in front on the Mac.", nil)
        }
        answer(handler(request, picture, phone.name), nil)
    }

    /// Plays the input a phone mirrors for `prototype` with `handler`; nil stops.
    public func playInput(for prototype: String, with handler: ((InputEvent, CGSize) -> Void)?) {
        inputHandlers[prototype] = handler
    }

    @ObservationIgnored private var sheetHandlers: [String: (PhotoSheetEvent) -> Void] = [:]
    private var activeSheet: (prototype: String, open: PhotoSheetEvent, phone: Int?)?

    @ObservationIgnored private var selectionHosts: [String: () -> PrototypeHost?] = [:]
    private var selectionPeers = Set<Int>()
    private var selectionRoute: (prototype: String, request: UUID, sender: Int?)?
    private var receivingSelectionFrom: Int?
    private var selectionTask: Task<Void, Never>?

    func playPhotoSheet(for prototype: String, host: (() -> PrototypeHost?)? = nil, with handler: ((PhotoSheetEvent) -> Void)?) {
        selectionHosts[prototype] = host
        sheetHandlers[prototype] = handler
    }

    /// The Mac coordinates a single presentation across the viewers playing this prototype.
    func mirrorPhotoSheet(_ event: PhotoSheetEvent, prototype: String, from phone: Int? = nil) {
        guard isEnabled, source?.prototype == prototype else { return }
        switch event {
        case .present:
            if let activeSheet {
                guard event.request != activeSheet.open.request else { return }
                // Keep the first presentation and reject the competing request at its source.
                let cancelled = PhotoSheetEvent.dismiss(request: event.request)
                if let phone { peers[phone]?.connection.send(.photoSheet(prototype: prototype, event: cancelled)) }
                else { sheetHandlers[prototype]?(cancelled) }
                return
            }
            clearSelectionRoute()
            selectionPeers = Set(phones.filter { $0.mirrorsPhotoSheets && $0.mirrorsPhotoSelections }.map(\.id))
            activeSheet = (prototype, event, phone)
        case .dismiss:
            guard activeSheet?.open.request == event.request else { return }
            activeSheet = nil
            selectionRoute = (prototype, event.request, phone)
        }
        if phone != nil { sheetHandlers[prototype]?(event) }
        for target in phones where target.mirrorsPhotoSheets && target.id != phone {
            peers[target.id]?.connection.send(.photoSheet(prototype: prototype, event: event))
        }
    }

    private func clearSelectionRoute() {
        selectionTask?.cancel()
        selectionTask = nil
        receivingSelectionFrom = nil
        selectionRoute = nil
        selectionPeers.removeAll()
    }

    func sendPhotoSelection(_ request: UUID, names: [String], prototype: String, host: PrototypeHost) {
        guard let route = selectionRoute, route.prototype == prototype, route.request == request,
              route.sender == nil, !selectionPeers.isEmpty else { return }
        selectionTask?.cancel()
        selectionTask = Task {
            do {
                let payload = try await host.photoSelectionPayload(names)
                guard !Task.isCancelled else { return }
                deliverPhotoSelection(request, payload: payload, prototype: prototype, from: nil)
            } catch {
                if !Task.isCancelled { problem = "The selected photos could not be sent to the paired viewer." }
            }
        }
    }

    func deliverPhotoSelection(_ request: UUID, payload: Data, prototype: String, from phone: Int?) {
        guard let route = selectionRoute, route.request == request, route.prototype == prototype, source?.prototype == prototype,
              route.sender == phone, !payload.isEmpty, payload.count <= LinkedPhotoSelection.maxBytes else { return }
        if let phone, !selectionPeers.contains(phone) { return }
        selectionRoute = nil
        let frame = LinkFrame(.photoSelection(prototype: prototype, request: request), payload: payload)
        for id in selectionPeers where id != phone { peers[id]?.connection.send(frame) }
        if phone != nil, let host = selectionHosts[prototype]?() {
            selectionTask?.cancel()
            receivingSelectionFrom = phone
            selectionTask = Task {
                do { try await host.receivePhotoSelection(request, payload: payload) }
                catch { if !Task.isCancelled { problem = "The selected photos could not be opened in the Mac viewer." } }
            }
        }
    }

    private func endPhotoSheet() {
        clearSelectionRoute()
        guard let sheet = activeSheet else { return }
        activeSheet = nil
        let end = PhotoSheetEvent.dismiss(request: sheet.open.request)
        sheetHandlers[sheet.prototype]?(end)
        for target in phones where target.mirrorsPhotoSheets {
            peers[target.id]?.connection.send(.photoSheet(prototype: sheet.prototype, event: end))
        }
    }

    /// Lets go of every finger and key phones hold in `prototype`, through its handler:
    /// its window is going, or the prototype has a new id.
    public func releaseInput(for prototype: String) {
        releaseInput(phone: nil, prototype: prototype)
        forgetMotion(of: prototype)
    }

    /// Asks the phone whose tilt is followed to count it from how it is held now: the
    /// person holds it another way. Its patches, and the Mac's, read 0 from there.
    public func recenterMotion() {
        guard let motion = phoneMotion, let phone = motionPhone else { return }
        peers[phone]?.connection.send(.recenterMotion(prototype: motion.prototype))
    }

    /// Stops following a phone's tilt of `prototype`. The phone's word that it stopped does
    /// not always come: it stops showing a prototype before its sensors stop.
    private func forgetMotion(of prototype: String) {
        guard phoneMotion?.prototype == prototype else { return }
        phoneMotion = nil
        motionPhone = nil
    }

    private func releaseInput(phone: Int?, prototype: String?) {
        for (prototype, event) in phoneInputs.release(phone: phone, prototype: prototype) {
            inputHandlers[prototype]?(event, .zero)
        }
    }
    /// The key phones pair with; read from the store, or made, when the link is turned on.
    /// Not before: the app makes its link at launch, and a person who never plays on an
    /// iPhone should never be asked about the keychain.
    public private(set) var key: LinkKey?

    private let keys: any LinkKeyStore
    private let advertises: Bool
    private let remembers: Bool
    private let fixedPort: UInt16
    private let server = LinkServer()
    private var peers: [Int: (connection: LinkConnection, outbox: LinkOutbox)] = [:]
    private var nextPeer = 1

    /// The newest prototype handed over, and the snapshot made of it.
    private var source: Source?
    private var snapshot: LinkSnapshot?
    private var revision = 0
    private var hashes = LinkHashes()
    private var isBuilding = false
    private var needsBuild = false

    /// `port` is where it listens when it does not advertise; 0 lets the system choose.
    public init(keys: any LinkKeyStore, advertises: Bool, remembers: Bool = false, port: UInt16 = 0) {
        self.fixedPort = port
        self.keys = keys
        self.advertises = advertises
        self.remembers = remembers
        isEnabled = remembers && UserDefaults.standard.bool(forKey: Self.enabledKey)
        allowsDesign = remembers && UserDefaults.standard.bool(forKey: Self.designKey)
        server.onState = { [weak self] state in
            guard let self else { return }
            self.state = state
            // A listener that failed (the Mac slept, the network went) is started again.
            if case .failed = state, self.isEnabled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, self.isEnabled, case .failed = self.state else { return }
                    self.listen()
                }
            }
        }
        server.onConnection = { [weak self] connection in self?.accept(connection) }
    }

    /// Called once when the app starts.
    public func startIfEnabled() {
        if isEnabled { listen() }
    }

    private func listen() {
        problem = nil
        if key == nil { key = keys.load() }
        // A key the keychain would not hand over is not replaced: that would silently
        // unpair every phone. New Code does it on purpose.
        if key == nil, keys.isUnreadable {
            problem = "tango could not read its pairing key from the keychain. Allow it when macOS asks, or make a New Code and pair again."
            return
        }
        if key == nil {
            let made = LinkKey.random()
            keys.save(made)
            key = made
        }
        guard let key else { return }
        server.start(key: key, name: Host.current().localizedName ?? "Mac", advertises: advertises, port: fixedPort)
    }

    private func stop() {
        endPhotoSheet()
        server.stop()
        for peer in peers.values { peer.connection.close() }
        peers = [:]
        phones = []
    }

    /// Makes another key: every phone has to scan the new code.
    public func newKey() {
        let key = LinkKey.random()
        keys.save(key)
        self.key = key
        if isEnabled {
            stop()
            listen()
        }
    }

    // MARK: Phones

    static func incomingPayloadLimit(after hello: LinkMessage.Hello?, photoLimit: Int = LinkedPhotoSelection.maxBytes) -> Int {
        guard let hello, hello.link == LinkMessage.version, hello.offers(LinkMessage.Feature.photoSelection) else {
            return DesignRequest.largestPicture
        }
        return max(DesignRequest.largestPicture, photoLimit)
    }

    private func accept(_ connection: LinkConnection) {
        // Anything can open a connection; only one with the key gets past the handshake.
        // So they are few, and one that has not said hello in time is dropped.
        guard peers.count < Self.mostPeers else { return connection.close() }
        // Bound incoming frames before hello. Only a paired photo-capable player
        // needs room for an entire confirmed selection.
        connection.largestPayload = Self.incomingPayloadLimit(after: nil)
        let id = nextPeer
        nextPeer += 1
        peers[id] = (connection, LinkOutbox())
        DispatchQueue.main.asyncAfter(deadline: .now() + helloWait) { [weak self] in
            guard let self, let peer = self.peers[id], !self.phones.contains(where: { $0.id == id }) else { return }
            peer.connection.close()
        }
        connection.onState = { [weak self, weak connection] state in
            guard let self else { return }
            switch state {
            case .connecting: break
            case .ready:
                connection?.send(.hello(self.hello))
            case .closed:
                if self.activeSheet?.phone == id { self.endPhotoSheet() }
                self.selectionPeers.remove(id)
                if self.selectionRoute?.sender == id || self.receivingSelectionFrom == id { self.clearSelectionRoute() }
                self.peers[id] = nil
                self.phones.removeAll { $0.id == id }
                if self.motionPhone == id { self.phoneMotion = nil; self.motionPhone = nil }
                self.releaseInput(phone: id, prototype: nil)
            }
        }
        connection.onFrame = { [weak self] frame in self?.receive(frame, from: id) }
        connection.start()
    }

    private func receive(_ frame: LinkFrame, from id: Int) {
        guard let peer = peers[id] else { return }
        switch frame.message {
        case let .hello(hello):
            guard hello.link == LinkMessage.version else { return peer.connection.close() }
            let receivesSelections = hello.offers(LinkMessage.Feature.photoSelection)
            peer.connection.largestPayload = Self.incomingPayloadLimit(after: hello)
            phones.removeAll { $0.id == id }
            phones.append(Phone(
                id: id, name: hello.name,
                notice: hello.kinds == PrototypeHost.kinds ? nil : "Its app is a different version from this tango.",
                designs: hello.offers(LinkMessage.Feature.design), mirrorsPhotoSheets: hello.offers(LinkMessage.Feature.photoSheet),
                mirrorsPhotoSelections: receivesSelections
            ))
            sendChat(to: id)
            // It gets the prototype as it is now.
            if let snapshot {
                peers[id]?.outbox.offer(snapshot)
                pump(id)
            } else {
                build()
            }
        case let .need(wanted):
            for blob in peers[id]?.outbox.blobs(for: wanted) ?? [] { peer.connection.send(blob) }
        case let .applied(prototype, revision):
            if let sheet = activeSheet, sheet.prototype == prototype, sheet.phone != id,
               phones.contains(where: { $0.id == id && $0.mirrorsPhotoSheets && $0.shows == nil }) {
                if phones.contains(where: { $0.id == id && $0.mirrorsPhotoSelections }) { selectionPeers.insert(id) }
                peer.connection.send(.photoSheet(prototype: prototype, event: sheet.open))
            }
            peers[id]?.outbox.answered(revision: revision)
            update(id) { $0.shows = revision; if $0.notice?.hasPrefix("Its app") != true { $0.notice = nil } }
            pump(id)
        case let .refused(_, revision, reason):
            peers[id]?.outbox.answered(revision: revision)
            update(id) { $0.notice = reason }
            pump(id)
        case let .motion(motion):
            // A tilt only for the prototype being sent: one for a prototype the Mac stopped
            // sending, crossing the link as it did, is not followed. One that stopped lets
            // go of the Viewer only if it was the phone followed.
            if motion.angles == nil {
                guard motion.prototype == phoneMotion?.prototype, motionPhone == id || motionPhone == nil else { break }
                phoneMotion = nil
                motionPhone = nil
            } else if motion.prototype == source?.prototype, phones.contains(where: { $0.id == id }) {
                phoneMotion = motion
                motionPhone = id
            }
        case let .photoSelection(prototype, request):
            deliverPhotoSelection(request, payload: frame.payload, prototype: prototype, from: id)
        case let .photoSheet(prototype, event):
            if phones.contains(where: { $0.id == id && $0.mirrorsPhotoSheets }) {
                mirrorPhotoSheet(event, prototype: prototype, from: id)
            }
        case let .input(input):
            // Only from a phone that said hello, for a prototype a window plays, with a
            // screen a phone could have; what it holds is kept, to be let go of.
            // Only for the prototype being sent, but for an ending: a touch that crossed the
            // link as the Mac switched windows is not played in the one left behind.
            let ends = [.touchEnded, .touchCancelled, .keyUp].contains(input.kind)
            guard ends || input.prototype == source?.prototype,
                  phones.contains(where: { $0.id == id }), let handler = inputHandlers[input.prototype],
                  let screen = PhoneInputs.screen(input),
                  let event = phoneInputs.receive(input, from: id) else { break }
            handler(event, screen)
        case let .design(request):
            // Only from a phone that said hello and that it can design: any other could not
            // read the answer, and would drop the connection on it.
            guard let phone = phones.first(where: { $0.id == id }), phone.designs else { break }
            design(request, picture: frame.payload.isEmpty ? nil : frame.payload, from: phone) { [weak self] problem, prototype in
                // To the phone that asked, if it is still there: a new prototype takes a while.
                self?.peers[id]?.connection.send(.designAck(request: request.id, problem: problem, prototype: prototype))
            }
        case .status, .update, .blob, .close, .recenterMotion, .designAck, .chat:
            break
        }
    }

    private func update(_ id: Int, _ change: (inout Phone) -> Void) {
        guard let index = phones.firstIndex(where: { $0.id == id }) else { return }
        change(&phones[index])
    }

    /// Sends a phone its next update if it is ready for one. Only phones that have said
    /// hello are sent anything.
    private func pump(_ id: Int) {
        guard phones.contains(where: { $0.id == id }), let frame = peers[id]?.outbox.next() else { return }
        peers[id]?.connection.send(frame)
    }

    // MARK: The prototype

    /// The front window's prototype changed. Cheap while no phone is connected: the
    /// document is only kept, and made ready to send when one is.
    public func publish(_ source: Source) {
        guard isEnabled else { return }
        let other = self.source?.prototype != source.prototype
        if let old = self.source, other { close(old.prototype) }
        if self.source?.restartToken != source.restartToken { endPhotoSheet() }
        self.source = source
        snapshot = nil
        build()
        // Another window is the one sent: its chat is the one phones show.
        if other { sendChat() }
    }

    /// The prototype's window closed.
    public func withdraw(prototype: String) {
        guard source?.prototype == prototype else { return }
        close(prototype)
        source = nil
        snapshot = nil
    }

    /// Tells every phone a prototype is over, and takes back what of it had not gone out:
    /// an update left waiting would bring it back.
    private func close(_ prototype: String) {
        clearSelectionRoute()
        if activeSheet?.prototype == prototype { endPhotoSheet() }
        // What phones held in it is let go of here: the phone's own releases may come
        // after it has stopped showing it.
        releaseInput(phone: nil, prototype: prototype)
        forgetMotion(of: prototype)
        for id in peers.keys {
            peers[id]?.outbox.forget()
            peers[id]?.connection.send(.close(prototype: prototype))
        }
    }

    /// Encodes, compresses and hashes off the main actor, one at a time: a change that
    /// arrives meanwhile is built next, and the ones between are never built.
    private func build() {
        guard !phones.isEmpty, let source else { return }
        guard !isBuilding else {
            needsBuild = true
            return
        }
        isBuilding = true
        needsBuild = false
        revision += 1
        let revision = revision
        var hashes = hashes
        Task.detached(priority: .userInitiated) { [weak self] in
            var made: LinkSnapshot?
            var failure: String?
            do {
                made = try LinkSnapshot.make(
                    of: source.package, prototype: source.prototype, name: source.name, revision: revision,
                    restartToken: source.restartToken, startScreen: source.startScreen?.uuidString, keeps: source.keeps, hashes: &hashes
                )
            } catch LinkError.tooLarge {
                failure = "“\(source.name)” has a file too large to send to an iPhone."
            } catch {
                failure = "“\(source.name)” could not be sent to an iPhone."
            }
            let kept = hashes
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBuilding = false
                self.hashes = kept
                self.problem = failure
                if let made, self.source?.prototype == made.update.prototype {
                    self.snapshot = made
                    for id in self.peers.keys {
                        self.peers[id]?.outbox.offer(made)
                        self.pump(id)
                    }
                }
                if self.needsBuild { self.build() }
            }
        }
    }

    /// The port in use; for tests, which connect to it directly.
    var port: UInt16? {
        if case let .listening(port) = state { return port }
        return nil
    }
}
