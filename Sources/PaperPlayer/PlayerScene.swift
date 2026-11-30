#if os(iOS)
import AVFoundation
import Network
import PaperEngine
import PaperGallery
import PaperHost
import PaperLink
import PaperModel
import SwiftUI
import UIKit
import VisionKit

/// The player app: the Mac it is paired with, a list of prototypes, and one playing.
/// `Player/` is an `@main` around it.
public struct PlayerScene: Scene {
    public init() {}

    public var body: some Scene {
        WindowGroup {
            PlayerRoot()
        }
    }
}

/// What is playing: one of the gallery's examples, a kept prototype, or what the Mac sends.
/// One at a time, in one cover, so nothing is presented over something being dismissed.
struct Playing: Identifiable {
    enum Source: Equatable {
        case example, kept, live
    }

    let id: String
    let title: String
    let host: PrototypeHost
    let source: Source
}

struct PlayerRoot: View {
    @State private var store = PlayerStore(
        keys: KeychainLinkKeyStore(), deviceName: UIDevice.current.name, screen: .zero
    )
    @State private var library = PlayerLibrary()
    @State private var playing: Playing?
    @State private var pairs = false
    /// The Mac sent a prototype while the pairing sheet was up: it plays once the sheet is
    /// gone, since UIKit drops a cover presented while a sheet is still being dismissed.
    /// Whether the pairing sheet is on screen, until it has finished going away.
    @State private var sheetUp = false
    @State private var playsAfterPairing = false
    /// Why a file opened from another app could not be played, shown over whatever is up.
    @State private var openProblem: String?
    @Environment(\.scenePhase) private var scenePhase

    /// What plays now. An example or a kept prototype that is replaced or closed is
    /// stopped; the live one is the store's, which stops it when it goes.
    private func show(_ new: Playing?) {
        if let old = playing, old.source != .live, old.host !== new?.host {
            old.host.isOnScreen = false
            old.host.stop()
        }
        playing = new
    }

    /// The title the player's bar shows: the live prototype follows a rename on the Mac.
    private func title(of playing: Playing) -> String {
        playing.source == .live ? store.liveName(of: playing.host) ?? playing.title : playing.title
    }

    private func play(_ item: GalleryItem) {
        show(Playing(id: "example:\(item.id)", title: item.title, host: PrototypeHost(package: item.package()), source: .example))
    }

    private func play(_ entry: PlayerLibrary.Entry) {
        guard let package = library.package(for: entry) else { return }
        show(Playing(id: "kept:\(entry.id)", title: entry.name, host: PrototypeHost(package: package), source: .kept))
    }

    private func play(_ live: PlayerStore.Live) {
        show(Playing(id: "live:\(live.id)", title: live.name, host: live.host, source: .live))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LinkRow(store: store) { pairs = true }
                    if let live = store.live {
                        Button("Play “\(live.name)”", systemImage: "play.fill") { play(live) }
                    }
                } header: {
                    Text("Your Mac")
                } footer: {
                    // Both: a notice from the link does not hide that a prototype could not be kept or read.
                    let notes = [store.notice, library.problem].compactMap { $0 }
                    if !notes.isEmpty { Text(notes.joined(separator: "\n\n")) }
                }
                if !library.entries.isEmpty {
                    Section("On This iPhone") {
                        ForEach(library.entries) { entry in
                            Button {
                                play(entry)
                            } label: {
                                LibraryRow(entry: entry, picture: library.pictures[entry.id])
                            }
                        }
                        .onDelete { offsets in
                            for entry in offsets.map({ library.entries[$0] }) { library.delete(entry) }
                        }
                    }
                }
                ForEach(GalleryItem.Section.allCases, id: \.self) { section in
                    Section(section.rawValue) {
                        // What needs a pointer that hovers is left out: a touch screen has none.
                        ForEach(Gallery.items.filter { $0.section == section && !$0.needsHoveringPointer }) { item in
                            Button {
                                play(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).foregroundStyle(Color.primary)
                                    Text(item.summary).font(.footnote).foregroundStyle(Color.secondary).lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("tango")
        }
        // The window's size, which the Mac is told: it follows the window, not a guess made once.
        .background {
            Color.clear.ignoresSafeArea()
                .onGeometryChange(for: CGSize.self, of: \.size) { store.screen = $0 }
        }
        .sheet(isPresented: $pairs, onDismiss: {
            sheetUp = false
            if playsAfterPairing, let live = store.live { play(live) }
            playsAfterPairing = false
        }) {
            PairingSheet { key in
                store.pair(with: key)
                pairs = false
            }
            .onAppear { sheetUp = true }
        }
        .fullScreenCover(item: Binding(get: { playing }, set: { show($0) })) { playing in
            PlayingScreen(title: title(of: playing), host: playing.host, isActive: scenePhase == .active) { show(nil) }
                .task { await tapIfAsked(playing) }
                .alert("Could Not Open", isPresented: problemShown(overCover: true), presenting: openProblem) { _ in
                    Button("OK") {}
                } message: { Text($0) }
        }
        .alert("Could Not Open", isPresented: problemShown(overCover: false), presenting: openProblem) { _ in
            Button("OK") {}
        } message: { Text($0) }
        // Watching a prototype follow the Mac is not touching the phone: it stays awake while
        // anything plays. Kept here, not on the cover's content, which is made again (and
        // disappears after the next one appears) when one prototype replaces another.
        .onChange(of: playing != nil, initial: true) { _, plays in
            UIApplication.shared.isIdleTimerDisabled = plays
        }
        // Another prototype from the Mac comes up over whatever is playing. An edit to the
        // one already sent does not: closed, it stays closed, and its row brings it back.
        .onChange(of: store.live?.id) { _, id in
            if let live = store.live {
                // Also while the sheet is still going away after the code was entered: a cover
                // asked for during that is dropped by UIKit.
                if pairs || sheetUp {
                    playsAfterPairing = true
                    pairs = false
                } else {
                    play(live)
                }
            } else if playing?.source == .live {
                show(nil)
            }
        }
        // A .tango file from Files or AirDrop is kept, and played.
        .onOpenURL { url in
            if let entry = library.add(fileAt: url) {
                play(entry)
            } else {
                openProblem = library.problem ?? "“\(url.deletingPathExtension().lastPathComponent)” could not be read."
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.resumeSearching() } else { keepWhatWaits() }
        }
        .task {
            store.received = { [library] update, package in library.received(update, package) }
            // `-example <gallery id>` opens that example at once, for pictures taken with `simctl`.
            if let item = UserDefaults.standard.string(forKey: "example").flatMap(Gallery.item) { play(item) }
            // `-linkkey <text of the code>` pairs without a camera, for the simulator.
            if let text = UserDefaults.standard.string(forKey: "linkkey"), let key = LinkKey(text: text) {
                store.pair(with: key)
            }
            // `-linkhost 127.0.0.1:47900` connects straight to `papertool link`, with no search.
            if let place = UserDefaults.standard.string(forKey: "linkhost")?.split(separator: ":"), place.count == 2,
               let port = NWEndpoint.Port(String(place[1])) {
                store.connect(to: .hostPort(host: NWEndpoint.Host(String(place[0])), port: port), name: "papertool")
            } else if UserDefaults.standard.string(forKey: "linkhost") == nil {
                store.startSearching()
            }
        }
    }

    /// Whether the open problem shows here: over the cover while one is up, else over the list.
    private func problemShown(overCover: Bool) -> Binding<Bool> {
        Binding(
            get: { openProblem != nil && (playing != nil) == overCover },
            set: { if !$0 { openProblem = nil } }
        )
    }

    /// Leaving the foreground writes what waits at once, and asks iOS for the time to
    /// finish: a suspended app's write would otherwise stop halfway.
    private func keepWhatWaits() {
        let task = BackgroundTask(name: "Keep prototypes")
        library.flush()
        Task { [library] in
            await library.written()
            task.end()
        }
    }

    /// `-tap x,y` taps an example a second after it opens: `simctl` can send no touch.
    private func tapIfAsked(_ playing: Playing) async {
        let parts = (UserDefaults.standard.string(forKey: "tap") ?? "").split(separator: ",").compactMap { Double($0) }
        guard playing.source == .example, parts.count == 2 else { return }
        let point = Point2(x: parts[0], y: parts[1])
        try? await Task.sleep(for: .seconds(1))
        playing.host.send(.touchBegan(id: 0, point))
        try? await Task.sleep(for: .milliseconds(60))
        playing.host.send(.touchEnded(id: 0, point))
    }
}

/// Time iOS gives to finish something after the app leaves the foreground, ended once
/// whichever comes first: the work, or iOS running out of patience.
@MainActor
final class BackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

struct LibraryRow: View {
    let entry: PlayerLibrary.Entry
    /// Decoded once by the library, never read from disk here.
    let picture: CGImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill()
                } else {
                    Color(.secondarySystemFill)
                }
            }
            .frame(width: 44, height: 96)
            .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).foregroundStyle(Color.primary)
                Text(entry.saved, format: .relative(presentation: .named)).font(.footnote).foregroundStyle(Color.secondary)
            }
        }
    }
}

/// Where the link to the Mac stands, and the way to pair.
struct LinkRow: View {
    let store: PlayerStore
    let pair: () -> Void

    var body: some View {
        switch store.link {
        case .unpaired:
            Button("Pair with a Mac", systemImage: "qrcode.viewfinder", action: pair)
        case .searching:
            Label("Looking for your Mac…", systemImage: "wifi")
            Text("Turn on Play on iPhone in tango on the Mac, from the toolbar.").font(.footnote).foregroundStyle(.secondary)
            Button("Scan Another Code", systemImage: "qrcode.viewfinder", action: pair)
        case let .connecting(name):
            Label("Connecting to \(name)…", systemImage: "wifi")
        case let .connected(name):
            Label("Connected to \(name)", systemImage: "checkmark.circle.fill")
            Text("The prototype in tango's front window plays here.").font(.footnote).foregroundStyle(.secondary)
            Button("Forget This Mac", role: .destructive) { store.unpair() }
        }
    }
}

/// Scans the code a Mac shows. Where there is no camera to scan with, its text can be pasted.
struct PairingSheet: View {
    let paired: (LinkKey) -> Void
    @State private var text = ""
    /// Whether the camera may be used; nil until the person has answered.
    @State private var camera: Bool?
    /// Why the scanner stopped, when it did: the code's text can be pasted instead.
    @State private var scanProblem: String?
    /// A code was taken: one seen again before the sheet closes is not paired twice.
    @State private var pairedOnce = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported, camera == true, DataScannerViewController.isAvailable, scanProblem == nil {
                    CodeScanner(found: { found in
                        guard !pairedOnce, let key = LinkKey(text: found) else { return }
                        pairedOnce = true
                        paired(key)
                    }, failed: { scanProblem = $0 })
                    .ignoresSafeArea(edges: .bottom)
                    .overlay(alignment: .bottom) {
                        Text("In tango on the Mac, click the iPhone button in the toolbar and point the camera at the code.")
                            .font(.callout).multilineTextAlignment(.center).padding()
                            .background(.regularMaterial, in: .rect(cornerRadius: 16)).padding()
                    }
                } else if DataScannerViewController.isSupported, camera == nil {
                    ProgressView()
                } else {
                    Form {
                        Section {
                            TextField("tango-link:…", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Pair") { if let key = LinkKey(text: text) { paired(key) } }
                                .disabled(LinkKey(text: text) == nil)
                        } footer: {
                            Text(scanProblem.map { "\($0) Paste the text of the code here." } ?? (!DataScannerViewController.isSupported
                                ? "This device cannot scan a code. Paste the text of the code instead."
                                : camera == true
                                ? "The camera cannot scan right now. Paste the text of the code here."
                                : "tango may not use the camera, so it cannot scan the code. Allow the camera in Settings, or paste the text of the code here."))
                        }
                    }
                }
            }
            // The scanner cannot start until the person has been asked about the camera.
            .task {
                guard DataScannerViewController.isSupported else { return }
                camera = await AVCaptureDevice.requestAccess(for: .video)
            }
            .navigationTitle("Pair with a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// The camera, looking for a QR code. Each code is reported once, however many frames it
/// stays in view; a camera that stops or never starts says why through `failed`.
struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    let failed: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return ScannerController(scanner: scanner, failed: failed)
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {
        context.coordinator.found = found
        context.coordinator.failed = failed
        controller.failed = failed
    }

    static func dismantleUIViewController(_ controller: ScannerController, coordinator: Coordinator) {
        controller.scanner.stopScanning()
        controller.scanner.delegate = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found, failed: failed) }

    /// Holds the scanner and starts it once it is on screen: started while SwiftUI is still
    /// making it, before it is presented, the camera may not come up.
    final class ScannerController: UIViewController {
        let scanner: DataScannerViewController
        var failed: (String) -> Void

        init(scanner: DataScannerViewController, failed: @escaping (String) -> Void) {
            self.scanner = scanner
            self.failed = failed
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidLoad() {
            super.viewDidLoad()
            addChild(scanner)
            scanner.view.frame = view.bounds
            scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scanner.view)
            scanner.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !scanner.isScanning else { return }
            do {
                try scanner.startScanning()
            } catch {
                failed(Coordinator.words(for: error))
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            scanner.stopScanning()
        }
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void
        var failed: (String) -> Void
        /// Codes already reported: the camera sees one again on every frame it moves.
        private var reported: Set<String> = []

        init(found: @escaping (String) -> Void, failed: @escaping (String) -> Void) {
            self.found = found
            self.failed = failed
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case let .barcode(code) in addedItems {
                guard let text = code.payloadStringValue, reported.insert(text).inserted else { continue }
                found(text)
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            failed(Self.words(for: error))
        }

        static func words(for error: any Error) -> String {
            switch error as? DataScannerViewController.ScanningUnavailable {
            case .cameraRestricted: "tango may not use the camera, so it cannot scan the code."
            case .unsupported: "This device cannot scan a code."
            default: "The camera stopped: \(error.localizedDescription)"
            }
        }
    }
}

/// A prototype filling the phone. Every touch is the prototype's; three fingers held down
/// bring up the player's own bar.
struct PlayingScreen: View {
    let title: String
    let host: PrototypeHost
    /// Whether the app is in front: off, the prototype pauses.
    let isActive: Bool
    let close: () -> Void
    @State private var showsMenu = false

    var body: some View {
        PlayerSurface(host: host, isActive: isActive) { showsMenu = true }
            .id(ObjectIdentifier(host))
            .ignoresSafeArea()
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            // The prototype's own swipe from an edge comes before the system's.
            .defersSystemGestures(on: .all)
            .confirmationDialog(title, isPresented: $showsMenu, titleVisibility: .visible) {
                Button("Restart") { host.restart() }
                Button("Close") { close() }
                Button("Keep Playing", role: .cancel) {}
            }
    }
}
#endif
