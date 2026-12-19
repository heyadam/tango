import Foundation
import Network
import Observation
import PaperEngine
import PaperHost
import PaperLink
import PaperModel

/// The player's state: whether it is paired with a Mac, the connection to it, and the
/// prototype the Mac is sending, running. No UIKit: a test on the Mac runs the whole
/// path from a `LinkServer` to the `Runtime` here.
@Observable
public final class PlayerStore {
    /// Where the link to the Mac stands.
    public enum Link: Equatable {
        /// No Mac's code has been scanned.
        case unpaired
        case searching
        case connecting(String)
        case connected(String)
    }

    /// A prototype the Mac is sending.
    public struct Live: Identifiable {
        public let id: String
        public var name: String
        public var revision: Int
        public let host: PrototypeHost
    }

    public private(set) var link = Link.unpaired
    /// The prototype the Mac sent. One that is replaced or let go is stopped: its requests,
    /// speech and video end, so nothing the person can no longer see keeps running.
    public private(set) var live: Live? {
        didSet {
            if oldValue?.id != live?.id { cancelPendingMotion() }
            if let old = oldValue, old.id != live?.id {
                design.clearDraft(for: old.id)
            }
            guard let old = oldValue?.host, old !== live?.host else { return }
            old.isOnScreen = false
            old.stop()
        }
    }
    /// Something the person should know: the Mac's app is a different version, or a
    /// prototype could not be shown.
    public private(set) var notice: String?
    /// Macs found nearby with the link on.
    public private(set) var found: [LinkBrowser.Found] = []
    /// Designing from the phone: the Mac's assistant, asked from here (experimental).
    public let design = PlayerDesign()

    private let keys: any LinkKeyStore
    private let deviceName: String
    /// The size of the phone's window, which the Mac is told in `hello`. The scene sets it
    /// as its geometry changes.
    public var screen: CGSize
    private let sendsRequests: Bool
    /// Whether the Mac is told this app can design; off, it is an app from before it could.
    private let advertisesDesign: Bool
    private var key: LinkKey?
    private var connection: LinkConnection?
    private var inbox = LinkInbox()
    private let browser = LinkBrowser()
    var searches = false
    /// Where the browser is: started again when the app comes back to the front, unless a
    /// Mac is connected then, when it is started again once that connection ends.
    private var browserStale = false
    /// How many times the browser was started; tests read it.
    private(set) var browserStarts = 0
    /// The Mac the connection in progress goes to, when it was one the browser found.
    private var tried: NWEndpoint?
    /// Macs found whose app speaks another version of the link: not tried again until the
    /// browser loses them (the app quit, perhaps to be updated), a new code is scanned or
    /// the app comes back to the front.
    private(set) var incompatible: Set<NWEndpoint> = []
    /// Connections in a row that ended before the Mac said hello: another Mac's, which
    /// has another key, or one that is going away. The next try is a later Mac in the
    /// list, after a longer wait.
    private var failures = 0
    private var greeted = false
    private var mirrorsPhotoSheets = false
    private var mirrorsPhotoSelections = false
    private var selectionTask: Task<Void, Never>?
    private var sendingSelection: UUID?

    public init(
        keys: any LinkKeyStore, deviceName: String, screen: CGSize, sendsRequests: Bool = true, advertisesDesign: Bool = true
    ) {
        self.keys = keys
        self.deviceName = deviceName
        self.screen = screen
        self.sendsRequests = sendsRequests
        self.advertisesDesign = advertisesDesign
        key = keys.load()
        link = key == nil ? .unpaired : .searching
        browser.onChange = { [weak self] found in self?.foundChanged(found) }
        design.transmit = { [weak self] frame in
            guard let self, self.greeted, let connection = self.connection else { return false }
            return connection.send(frame) == nil
        }
    }

    isolated deinit {
        motionFlushTask?.cancel()
    }

    public var isPaired: Bool { key != nil }

    // MARK: Pairing

    /// The code a Mac shows was scanned.
    public func pair(with key: LinkKey) {
        keys.save(key)
        self.key = key
        failures = 0
        incompatible = []
        drop()
        link = .searching
        if searches { connectToFirstFound() }
    }

    public func unpair() {
        keys.save(nil)
        key = nil
        drop()
        live = nil
        link = .unpaired
    }

    // MARK: Connecting

    /// Looks for Macs nearby and connects to the first that takes the key. iOS asks the
    /// person about the local network the first time.
    public func startSearching() {
        searches = true
        startBrowser()
    }

    /// The app came back to the front: a search that died while it was away starts again.
    /// A connection that lived through it is left alone, and so is the browser, which would
    /// forget every Mac it found; it starts again when that connection ends.
    public func resumeSearching() {
        guard searches else { return }
        guard connection == nil else {
            browserStale = true
            return
        }
        startBrowser()
        connectToFirstFound()
    }

    private func startBrowser() {
        browserStale = false
        browserStarts += 1
        browser.start()
    }

    /// The Macs nearby changed. One that spoke another version and is gone may come back
    /// updated, so it is tried again.
    func foundChanged(_ found: [LinkBrowser.Found]) {
        self.found = found
        incompatible.formIntersection(found.map(\.endpoint))
        connectToFirstFound()
    }

    public func stopSearching() {
        searches = false
        browser.stop()
    }

    private func connectToFirstFound() {
        let candidates = found.filter { !incompatible.contains($0.endpoint) }
        guard connection == nil, key != nil, !candidates.isEmpty else { return }
        // Not always the first: a Mac nearby that is not the paired one never lets this in.
        let next = candidates[failures % candidates.count]
        connect(to: next.endpoint, name: next.name)
        tried = next.endpoint
    }

    /// Connects to a Mac at a known place; tests come this way.
    public func connect(to endpoint: NWEndpoint, name: String) {
        guard let key else { return }
        drop()
        link = .connecting(name)
        greeted = false
        tried = nil
        let connection = LinkConnection(to: endpoint, key: key)
        self.connection = connection
        connection.onState = { [weak self, weak connection] state in
            guard let self, let connection, self.connection === connection else { return }
            switch state {
            case .connecting: break
            case .ready:
                self.link = .connected(name)
                connection.send(.hello(.init(
                    kinds: PrototypeHost.kinds, name: self.deviceName, width: self.screen.width, height: self.screen.height,
                    features: [LinkMessage.Feature.photoSheet, LinkMessage.Feature.photoSelection] + (self.advertisesDesign ? [LinkMessage.Feature.design] : [])
                )))
            case .closed:
                self.endPhotoMirroring()
                self.connection = nil
                self.inbox = LinkInbox()
                self.cancelPendingMotion()
                self.design.disconnected()
                self.link = self.key == nil ? .unpaired : .searching
                self.failures = self.greeted ? 0 : self.failures + 1
                if self.browserStale, self.searches { self.startBrowser() }
                // The Mac may only have gone to sleep: look again shortly, and less often
                // the longer nothing answers.
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.wait(after: self.failures)) { [weak self] in
                    guard let self, self.searches else { return }
                    self.connectToFirstFound()
                }
            }
        }
        connection.onFrame = { [weak self, weak connection] frame in
            guard let self, let connection, self.connection === connection else { return }
            self.receive(frame, from: connection)
        }
        connection.start()
    }

    /// Seconds before trying again: one, then doubling up to fifteen.
    static func wait(after failures: Int) -> Double {
        min(pow(2, Double(max(failures - 1, 0))), 15)
    }

    private func endPhotoMirroring() {
        selectionTask?.cancel()
        sendingSelection = nil
        live?.host.runtime.forgetPhotoSelection()
        mirrorsPhotoSelections = false
        mirrorsPhotoSheets = false
        if let runtime = live?.host.runtime, let request = runtime.mirroredPhotoSheet {
            runtime.receivePhotoSheet(.dismiss(request: request))
        }
    }

    private func drop() {
        endPhotoMirroring()
        let old = connection
        connection = nil
        old?.close()
        inbox = LinkInbox()
        cancelPendingMotion()
        design.disconnected()
    }

    // MARK: Messages

    private func receive(_ frame: LinkFrame, from connection: LinkConnection) {
        switch frame.message {
        case let .hello(hello):
            guard hello.link == LinkMessage.version else {
                notice = "This app and tango on \(hello.name) are different versions and cannot talk. Update both."
                // Trying it again would only say so again, every few seconds, for ever.
                if let tried { incompatible.insert(tried) }
                return connection.close()
            }
            // Only the first says what the Mac is. One said again (designing was turned on
            // or off there) leaves a notice about something else, a prototype refused, alone.
            if !greeted {
                notice = hello.kinds == PrototypeHost.kinds
                    ? nil : "tango on \(hello.name) is a different version from this app. Some things may not look right."
            }
            mirrorsPhotoSelections = hello.offers(LinkMessage.Feature.photoSelection)
            mirrorsPhotoSheets = hello.offers(LinkMessage.Feature.photoSheet)
            greeted = true
            failures = 0
            // Said again by the Mac when designing is turned on or off there.
            design.connected(
                macOffers: advertisesDesign && hello.offers(LinkMessage.Feature.design), models: hello.models ?? [], model: hello.model
            )
        case let .update(update):
            do {
                let wanted = try inbox.receive(update, payload: frame.payload)
                if !wanted.isEmpty { connection.send(.need(wanted)) }
                showIfReady(to: connection)
            } catch {
                let reason = (error as? Document.LoadError) != nil
                    ? "It was made with a newer tango. Update this app."
                    : (error as? LinkError) == .tooLarge ? "It is too large for this iPhone." : "It could not be read."
                notice = "“\(update.name)” was not shown. \(reason)"
                connection.send(.refused(prototype: update.prototype, revision: update.revision, reason: reason))
            }
        case let .blob(hash):
            let waiting = inbox.pending?.update
            do {
                try inbox.receive(blob: frame.payload, hash: hash)
                showIfReady(to: connection)
            } catch {
                guard let waiting else { break }
                let reason = (error as? LinkError) == .tooLarge
                    ? "It is too large for this iPhone."
                    : "A file arrived damaged."
                notice = "“\(waiting.name)” was not shown. \(reason)"
                connection.send(.refused(prototype: waiting.prototype, revision: waiting.revision, reason: reason))
            }
        case let .close(prototype):
            inbox.close(prototype: prototype)
            if live?.id == prototype { live = nil }
        case let .recenterMotion(prototype):
            if live?.id == prototype { live?.host.onRecenterMotion?() }
        case let .photoSelection(prototype, request):
            guard mirrorsPhotoSelections, let live, live.id == prototype, live.host.runtime.acceptsPhotoSelection(request),
                  sendingSelection != request, frame.payload.count <= LinkedPhotoSelection.maxBytes else { break }
            selectionTask?.cancel()
            selectionTask = Task {
                do { try await live.host.receivePhotoSelection(request, payload: frame.payload) }
                catch { if !Task.isCancelled { notice = "The selected photos could not be opened on this device." } }
            }
        case let .photoSheet(prototype, event):
            if mirrorsPhotoSheets, let live, live.id == prototype {
                if case .present = event { sendingSelection = nil; selectionTask?.cancel() }
                live.host.runtime.receivePhotoSheet(event)
            }
        case let .chat(chat):
            design.received(chat)
        case let .designAck(request, problem, prototype):
            design.acked(request, problem: problem, prototype: prototype)
        case .need, .applied, .refused, .status, .motion, .input, .design:
            // Only a phone says these.
            break
        }
    }

    private func showIfReady(to connection: LinkConnection) {
        guard let (update, package) = inbox.takeReady() else { return }
        let start = update.startScreen.flatMap(UUID.init(uuidString:))
        if let live, live.id == update.prototype {
            // The same prototype, edited: what is running keeps its state.
            live.host.update(
                document: package.document, assets: package.assets, registry: PrototypeHost.registry(for: package),
                restartToken: update.restartToken, startScreen: start
            )
            self.live?.name = update.name
            self.live?.revision = update.revision
        } else {
            let host = PrototypeHost(
                package: package, sendsRequests: sendsRequests, startScreen: start, restartToken: update.restartToken, loadsModelsInBackground: true
            )
            let prototype = update.prototype
            host.runtime.onPhotoSheet = { [weak self, weak host] event in
                guard let self, mirrorsPhotoSheets, live?.host === host else { return }
                selectionTask?.cancel()
                if case .dismiss = event { sendingSelection = event.request } else { sendingSelection = nil }
                self.connection?.send(.photoSheet(prototype: prototype, event: event))
            }
            host.runtime.onPhotoSelection = { [weak self, weak host] request, names in
                guard let self, let host, live?.host === host, mirrorsPhotoSelections, sendingSelection == request else { return }
                selectionTask = Task {
                    do {
                        let payload = try await host.photoSelectionPayload(names)
                        guard !Task.isCancelled, self.live?.host === host, self.sendingSelection == request else { return }
                        self.connection?.send(LinkFrame(.photoSelection(prototype: prototype, request: request), payload: payload))
                    } catch {
                        if !Task.isCancelled { self.notice = "The selected photos could not be sent to the Mac." }
                    }
                }
            }
            host.onMotion = { [weak self] angles in self?.sendMotion(prototype: prototype, angles) }
            host.onInput = { [weak self, weak host] event in
                guard let host else { return }
                self?.sendInput(prototype: prototype, event, screen: host.screenSize)
            }
            live = Live(id: update.prototype, name: update.name, revision: update.revision, host: host)
        }
        received?(update, package)
        connection.send(.applied(prototype: update.prototype, revision: update.revision))
    }

    /// When the tilt was last sent, so the Mac gets it at most thirty times a second.
    private var motionSent: TimeInterval = -.infinity
    /// Trailing motion reading held during a throttle window so the final angle is not lost.
    private var pendingMotion: (prototype: String, angles: (pitch: Double, roll: Double, yaw: Double), now: TimeInterval)?
    private var motionFlushTask: Task<Void, Never>?
    var motionSleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// How often the tilt goes to the Mac: the 3D iPhone there springs between readings.
    static let motionInterval: TimeInterval = 1 / 30

    private func cancelPendingMotion() {
        motionFlushTask?.cancel()
        motionFlushTask = nil
        pendingMotion = nil
    }

    private func flushPendingMotion(due: TimeInterval) {
        motionFlushTask = nil
        guard let pending = pendingMotion else { return }
        pendingMotion = nil
        guard greeted, let connection, live?.id == pending.prototype else { return }
        // Never move motionSent backwards past the latest queued sample's timestamp.
        motionSent = max(due, pending.now)
        connection.send(.motion(.init(
            prototype: pending.prototype,
            angles: .init(pitch: pending.angles.pitch, roll: pending.angles.roll, yaw: pending.angles.yaw)
        )))
    }

    /// The live prototype's tilt, for the Mac's Viewer; nil, that it stopped, always goes.
    func sendMotion(prototype: String, _ angles: (pitch: Double, roll: Double, yaw: Double)?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // The stop goes even once the prototype is no longer the live one: its sensors stop
        // after it was closed or replaced.
        guard greeted, let connection, angles == nil || live?.id == prototype else { return }
        if let angles {
            let elapsed = now - motionSent
            guard elapsed >= Self.motionInterval else {
                pendingMotion = (prototype, angles, now)
                if motionFlushTask == nil {
                    let due = motionSent + Self.motionInterval
                    let delay = max(0, Self.motionInterval - elapsed)
                    motionFlushTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        try? await self.motionSleep(.seconds(delay))
                        guard !Task.isCancelled else { return }
                        self.flushPendingMotion(due: due)
                    }
                }
                return
            }
            cancelPendingMotion()
            motionSent = now
        } else {
            if pendingMotion?.prototype == prototype { cancelPendingMotion() }
            if live?.id == prototype { motionSent = -.infinity }
        }
        connection.send(.motion(.init(
            prototype: prototype,
            angles: angles.map { .init(pitch: $0.pitch, roll: $0.roll, yaw: $0.yaw) }
        )))
    }

    /// A touch or key on the live prototype, mirrored to the Mac's Viewer.
    func sendInput(prototype: String, _ event: InputEvent, screen: CGSize) {
        // What ends goes even once the prototype is no longer the live one: its screen
        // lets go of its fingers and keys after it was replaced.
        let ends: Bool
        switch event {
        case .touchEnded, .touchUp, .touchCancelled, .keyUp: ends = true
        default: ends = false
        }
        guard greeted, let connection, ends || live?.id == prototype,
              let input = Self.linkInput(event, prototype: prototype, screen: screen) else { return }
        connection.send(.input(input))
    }

    /// An input event as the link carries it; nil for one a phone does not make (a
    /// trackpad's pinch, a pointer's hover).
    static func linkInput(_ event: InputEvent, prototype: String, screen: CGSize) -> LinkMessage.Input? {
        func input(_ kind: LinkMessage.Input.Kind, id: Int? = nil, _ point: Point2? = nil, text: String? = nil) -> LinkMessage.Input {
            .init(prototype: prototype, kind: kind, id: id, x: point?.x, y: point?.y, text: text, width: screen.width, height: screen.height)
        }
        switch event {
        case let .touchBegan(id, point): return input(.touchBegan, id: id, point)
        case let .touchChanged(id, point): return input(.touchChanged, id: id, point)
        case let .touchEnded(id, point): return input(.touchEnded, id: id, point)
        case let .touchCancelled(id): return input(.touchCancelled, id: id)
        case let .touchDown(point): return input(.touchBegan, id: 0, point)
        case let .touchMoved(point): return input(.touchChanged, id: 0, point)
        case let .touchUp(point): return input(.touchEnded, id: 0, point)
        case let .keyDown(key): return input(.keyDown, text: key)
        case let .keyUp(key): return input(.keyUp, text: key)
        case let .text(text): return input(.text, text: text)
        case .deleteBackward: return input(.deleteBackward)
        case .submit: return input(.submit)
        case .pinchBegan, .pinchChanged, .pinchEnded, .hover: return nil
        }
    }

    /// Called with every update that was shown; the library keeps those meant to be kept.
    public var received: ((LinkMessage.Update, DocumentPackage) -> Void)?

    /// The name of the prototype `host` runs when it is the live one: it follows a rename
    /// on the Mac.
    public func liveName(of host: PrototypeHost) -> String? {
        live.flatMap { $0.host === host ? $0.name : nil }
    }

    /// The person closed the live prototype. It comes back with the Mac's next change.
    public func closeLive() {
        live = nil
    }
}
