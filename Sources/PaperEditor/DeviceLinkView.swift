import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import PaperLink
import PaperModel
import SwiftUI

/// Hands the window's prototype to `DeviceLink` whenever it changes, as
/// `ViewerWindowBridge` hands it to the Viewer. Only the front window sends.
struct DeviceLinkBridge: View {
    let store: DocumentStore
    let name: String
    let fileURL: URL?
    @Bindable var link: DeviceLink
    /// The window's Viewer, which turns its 3D iPhone as the phone is tilted.
    var session: ViewerSession?
    /// The window's chats, which a phone that designs is shown and asks.
    var chats: AssistantChats?
    /// For a document not saved yet: one id while its window is open. The window's own,
    /// so it can say which prototype a phone's new one is.
    let untitled: String

    /// The same for a file every time it is opened, so a phone keeps one copy of it.
    private var prototype: String {
        guard let fileURL else { return untitled }
        return SHA256.hash(data: Data(fileURL.standardizedFileURL.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// What a change to is worth sending. While the link is off or no phone is there it
    /// is one constant, so an edit costs no comparison of documents.
    private struct Trigger: Equatable {
        var document: PaperModel.Document?
        var assets: [String: Data] = [:]
        var restartToken = 0
        var startScreen: LayerID?
        var extensions: Set<String> = []
        var name = ""
        var isFront = false
        /// The id it is sent under, which a file moved or saved elsewhere changes.
        var prototype = ""
    }

    private var trigger: Trigger {
        // The window that was in front last, also while another app is: an agent building
        // from a terminal is seen on the phone as it works.
        guard link.isEnabled, !link.phones.isEmpty, OpenDocuments.shared.front?.store === store else { return Trigger() }
        return Trigger(
            document: store.runtimeDocument, assets: store.assets, restartToken: store.restartToken,
            startScreen: store.previewScreen, extensions: Set(store.usedExtensionIDs), name: name, isFront: true,
            prototype: prototype
        )
    }

    var body: some View {
        Color.clear
            .onChange(of: trigger, initial: true) { _, trigger in
                guard let document = trigger.document else { return }
                var package = store.package
                package.document = document
                link.publish(.init(
                    prototype: prototype, name: name, package: package, restartToken: trigger.restartToken,
                    startScreen: trigger.startScreen, keeps: store.scope == nil
                ))
            }
            // In a view of its own: read here, the tilt would rebuild `trigger`, and compare
            // the document, thirty times a second.
            .background(PhoneTiltFollower(link: link, session: session, prototype: prototype))
            .background {
                if let chats { PhoneDesignFollower(link: link, store: store, chats: chats, prototype: prototype) }
            }
            .onChange(of: prototype, initial: true) { old, new in
                if old != new {
                    link.playPhotoSheet(for: old, with: nil)
                    link.releaseInput(for: old)
                    link.playInput(for: old, with: nil)
                }
                store.sendPhotoSheet = { [weak link] event in link?.mirrorPhotoSheet(event, prototype: new) }
                store.sendPhotoSelection = { [weak link] request, names, host in
                    link?.sendPhotoSelection(request, names: names, prototype: new, host: host)
                }
                link.playPhotoSheet(for: new, host: { [weak session] in session?.controller?.photoSelectionHost }) { [weak session] event in session?.controller?.receivePhotoSheet(event) }
                link.playInput(for: new) { [weak session] event, screen in
                    session?.controller?.playPhoneInput(event, onScreenOf: screen)
                }
            }
            .onDisappear {
                session?.controller?.followPhone(nil)
                link.releaseInput(for: prototype)
                link.playInput(for: prototype, with: nil)
                link.withdraw(prototype: prototype)
                link.playPhotoSheet(for: prototype, with: nil)
                store.sendPhotoSelection = nil
                store.sendPhotoSheet = nil
            }
    }
}

/// Turns the window's Viewer as a paired phone playing its prototype is tilted.
private struct PhoneTiltFollower: View {
    let link: DeviceLink
    let session: ViewerSession?
    let prototype: String

    var body: some View {
        Color.clear
            .onChange(of: link.phoneMotion, initial: true) { _, motion in
                let angles = motion?.prototype == prototype ? motion?.angles : nil
                session?.controller?.followPhone(angles.map {
                    DeviceServices.orbit(pitch: $0.pitch, roll: $0.roll, yaw: $0.yaw)
                })
            }
    }
}

/// Shows paired phones this window's chat and does what they ask of it, while Design from
/// iPhone is on, a phone that can design is connected and this is the window being sent.
/// In a view of its own, as the tilt is: none of this is the prototype's to compare.
private struct PhoneDesignFollower: View {
    let link: DeviceLink
    let store: DocumentStore
    let chats: AssistantChats
    let prototype: String
    @State private var relay: PhoneDesignRelay?

    private struct Trigger: Equatable {
        var isOn: Bool
        var prototype: String
    }

    private var trigger: Trigger {
        Trigger(
            isOn: link.isEnabled && link.allowsDesign && link.phones.contains(where: \.designs)
                && OpenDocuments.shared.front?.store === store,
            prototype: prototype
        )
    }

    var body: some View {
        Color.clear
            .onChange(of: trigger, initial: true) { old, new in
                if !new.isOn || old.prototype != new.prototype { stop(old.prototype) }
                if new.isOn { start(new.prototype) }
            }
            .onDisappear { stop(prototype) }
    }

    private func start(_ prototype: String) {
        guard relay == nil else { return }
        let made = PhoneDesignRelay(chats: chats, prototype: prototype) { [weak link] in link?.publish(chat: $0) }
        relay = made
        link.design(for: prototype) { [weak made] request, picture, phone in
            guard let made else { return "That prototype is no longer open on the Mac." }
            return made.handle(request, picture: picture, from: phone)
        }
        made.start()
    }

    private func stop(_ prototype: String) {
        guard let relay else { return }
        relay.stop()
        self.relay = nil
        link.design(for: prototype, with: nil)
    }
}

/// The toolbar's button: whether a phone is connected, and the popover that pairs one.
struct DeviceLinkButton: View {
    @Bindable var link: DeviceLink
    @State private var shows = false

    private var isConnected: Bool { !link.phones.isEmpty }

    var body: some View {
        Button {
            shows.toggle()
        } label: {
            Label("Send to iPhone", systemImage: isConnected ? "iphone.radiowaves.left.and.right" : "iphone.and.arrow.forward")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isConnected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .help(isConnected ? "Playing on \(link.phones.map(\.name).joined(separator: ", "))" : "Play the prototype on an iPhone")
        .popover(isPresented: $shows, arrowEdge: .bottom) {
            DeviceLinkPanel(link: link).frame(width: 300).padding(16)
        }
    }
}

/// Turning the link on, the code a phone scans, and the phones that are connected.
struct DeviceLinkPanel: View {
    @Bindable var link: DeviceLink

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Play on iPhone", isOn: $link.isEnabled)
                .toggleStyle(.switch)
            Text("The prototype in the front window plays in the tango app on a paired iPhone nearby, and follows every change you make.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if link.isEnabled {
                if case let .failed(reason) = link.state {
                    Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if case .waiting = link.state {
                    Label("Waiting for the local network. If macOS asks, allow tango to find devices on it (System Settings > Privacy & Security > Local Network).", systemImage: "hourglass")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let problem = link.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(link.phones) { phone in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(phone.name, systemImage: "iphone")
                        if let notice = phone.notice {
                            Text(notice).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Divider()
                Toggle("Design from iPhone", isOn: $link.allowsDesign)
                    .toggleStyle(.switch)
                Text("Experimental. A paired iPhone can ask the assistant to change the prototype in the front window, or to start a new one. It uses the assistant as you do on this Mac, with your account.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                if let key = link.key, let code = Self.code(for: key.text) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(decorative: code, scale: 1)
                            .interpolation(.none).resizable().frame(width: 120, height: 120)
                            .padding(6).background(.white, in: .rect(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 8) {
                            Text("To pair an iPhone, open tango on it and scan this code.")
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                            Button("New Code") { link.newKey() }
                                .help("Make another code. Every iPhone has to scan the new one.")
                        }
                    }
                }
            }
        }
    }

    /// A QR code holding `text`, one pixel per module.
    static func code(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
