#if os(iOS)
import AVFoundation
import Network
import PaperEngine
import PaperGallery
import PaperHost
import PaperLink
import PaperModel
import PaperRender
import SwiftUI
import UIKit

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
    /// Designing from the phone (experimental): whether the chat is up over the live
    /// prototype, and whether the sheet that asks for a new one is.
    @State private var designs = false
    @State private var startsNew = false
    /// When the live prototype went away with its chat up. One that arrives right after is
    /// the same window under another id (the document was saved on the Mac), and opens
    /// with the chat again.
    @State private var chatClosedAt: Date?
    /// Why a file opened from another app could not be played, shown over whatever is up.
    @State private var openProblem: String?
    /// A shared prototype a `tango://open?url=…` link asks to download, waiting for the
    /// person to say yes: it comes from a web page, and a prototype can make requests.
    @State private var askedLink: URL?
    /// A shared prototype being downloaded.
    @State private var downloading: URL?
    @Environment(\.scenePhase) private var scenePhase

    /// What plays now. An example or a kept prototype that is replaced or closed is
    /// stopped; the live one is the store's, which stops it when it goes.
    private func show(_ new: Playing?) {
        if let old = playing, old.source != .live, old.host !== new?.host {
            old.host.isOnScreen = false
            old.host.stop()
        }
        playing = new
        // The chat is the live prototype's: it goes with it.
        if new?.source != .live { designs = false }
    }

    /// The title the player's bar shows: the live prototype follows a rename on the Mac.
    private func title(of playing: Playing) -> String {
        playing.source == .live ? store.liveName(of: playing.host) ?? playing.title : playing.title
    }

    private func play(_ item: GalleryItem) {
        do {
            show(Playing(id: "example:\(item.id)", title: item.title, host: PrototypeHost(package: try item.load(), loadsModelsInBackground: true), source: .example))
        } catch {
            openProblem = error.localizedDescription
        }
    }

    private func play(_ entry: PlayerLibrary.Entry) {
        guard let package = library.package(for: entry) else { return }
        // A shared one (a `.tangoz`, from a link or a file) may not reach this device's network.
        let host = PrototypeHost(package: package, reachesLocalNetwork: entry.reachesLocalNetwork, loadsModelsInBackground: true)
        show(Playing(id: "kept:\(entry.id)", title: entry.name, host: host, source: .kept))
    }

    private func play(_ live: PlayerStore.Live) {
        show(Playing(id: "live:\(live.id)", title: live.name, host: live.host, source: .live))
    }

    /// Another prototype came from the Mac. The one this phone asked for opens with its chat.
    private func playArrived(_ live: PlayerStore.Live) {
        play(live)
        let resumes = chatClosedAt.map { Date().timeIntervalSince($0) < 3 } ?? false
        chatClosedAt = nil
        if store.design.takeNewPrototype(live.id) || resumes { designs = true }
    }

    /// The live prototype's id on the link when `playing` is it: what its chat is asked under.
    private func liveID(of playing: Playing) -> String? {
        store.live.flatMap { $0.host === playing.host ? $0.id : nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LinkRow(store: store) { pairs = true }
                    if let live = store.live {
                        LivePrototypeCard(
                            live: live,
                            picture: library.pictures[live.id],
                            canDesign: store.design.availability == .ready,
                            chat: store.design.chat(for: live.id),
                            onPlay: { play(live) },
                            onDesign: {
                                play(live)
                                designs = true
                            }
                        )
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    }
                    if store.design.availability == .ready {
                        if store.design.isStartingNew {
                            HStack(spacing: 12) {
                                ProgressView()
                                    .frame(width: 32, height: 32)
                                Text("Starting a prototype on your Mac…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Button {
                                startsNew = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "plus.bubble")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .frame(width: 32, height: 32)
                                        .background(.tint.opacity(0.14), in: .rect(cornerRadius: 8, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("New Prototype from a Prompt…")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(Color.primary)
                                        Text("Build something new on your Mac")
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color(.tertiaryLabel))
                                }
                            }
                        }
                    }
                    if let notice = store.notice {
                        HomeProblemRow(text: notice, dismiss: nil)
                    }
                    if let problem = library.problem {
                        HomeProblemRow(text: problem, dismiss: nil)
                    }
                    if let problem = store.design.problem {
                        HomeProblemRow(text: problem) {
                            store.design.clearProblem()
                        }
                    }
                } header: {
                    Text("Your Mac")
                } footer: {
                    Text(PlayingScreen.howToClose)
                }
                if !library.entries.isEmpty {
                    Section("On This iPhone") {
                        ForEach(library.entries) { entry in
                            Button {
                                play(entry)
                            } label: {
                                LibraryRow(
                                    entry: entry,
                                    picture: library.pictures[entry.id],
                                    isLive: store.live?.id == entry.id
                                )
                            }
                            .contextMenu {
                                Button("Play", systemImage: "play.fill") { play(entry) }
                                Button("Delete", systemImage: "trash", role: .destructive) { library.delete(entry) }
                            }
                        }
                        .onDelete { offsets in
                            for entry in offsets.map({ library.entries[$0] }) { library.delete(entry) }
                        }
                    }
                }
                ForEach(GalleryItem.Section.allCases, id: \.self) { section in
                    Section(section.rawValue) {
                        ForEach(Gallery.items.filter { $0.section == section }) { item in
                            Button {
                                play(item)
                            } label: {
                                GalleryRow(item: item)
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
        .sheet(isPresented: $pairs, onDismiss: sheetGone) {
            PairingSheet { key in
                store.pair(with: key)
                pairs = false
            }
            .onAppear { sheetUp = true }
        }
        .sheet(isPresented: $startsNew, onDismiss: sheetGone) {
            NewPrototypeSheet(design: store.design)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .onAppear { sheetUp = true }
        }
        .fullScreenCover(item: Binding(get: { playing }, set: { show($0) })) { playing in
            PlayingScreen(
                title: title(of: playing), host: playing.host, isActive: scenePhase == .active,
                design: playing.source == .live ? store.design : nil, prototype: liveID(of: playing), designs: $designs
            ) { show(nil) }
                .task { await tapIfAsked(playing) }
                .alert("Could Not Open", isPresented: problemShown(overCover: true), presenting: openProblem) { _ in
                    Button("OK") {}
                } message: { Text($0) }
                .modifier(AsksToOpen(link: askedLink, isPresented: linkAsked(overCover: true)) { link in Task { await download(link) } })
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
                if pairs || startsNew || sheetUp {
                    playsAfterPairing = true
                    pairs = false
                    startsNew = false
                } else {
                    playArrived(live)
                }
            } else if playing?.source == .live {
                chatClosedAt = designs ? Date() : nil
                show(nil)
            }
        }
        .modifier(AsksToOpen(link: askedLink, isPresented: linkAsked(overCover: false)) { link in Task { await download(link) } })
        .overlay {
            if downloading != nil {
                ProgressView("Downloading…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        // The Mac named the new prototype after it had already arrived: its chat opens now.
        .onChange(of: store.design.newPrototype) { _, id in
            guard let id, let live = store.live, live.id == id, !(pairs || startsNew || sheetUp),
                  store.design.takeNewPrototype(id) else { return }
            play(live)
            designs = true
        }
        // A .tango or .tangoz file from Files or AirDrop is kept, and played; a shared page's
        // tango://open link is asked about first.
        .onOpenURL { url in
            if url.scheme?.lowercased() == "tango" {
                if let link = SharedPrototype.link(from: url) {
                    if downloading == nil { askedLink = link }
                } else {
                    openProblem = "This link does not lead to a prototype tango can open. Shared prototypes open from https links to sites on the web only."
                }
                return
            }
            // Read and checked off the main thread; it plays once kept.
            Task {
                if let entry = await library.add(fileAt: url) {
                    play(entry)
                } else {
                    openProblem = library.problem ?? "“\(url.deletingPathExtension().lastPathComponent)” could not be read."
                }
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
            await designIfAsked()
        }
    }

    /// A sheet of the list's has finished going away: what the Mac sent meanwhile plays now.
    private func sheetGone() {
        sheetUp = false
        if playsAfterPairing, let live = store.live { playArrived(live) }
        playsAfterPairing = false
    }

    /// Designing with no finger, for the simulator, where `simctl` can send no touch:
    /// `-design "<prompt>"` asks the Mac for a new prototype, `-designsend "<text>"` sends
    /// the live prototype's chat a message, `-designopen 1` only opens that chat,
    /// `-designhome 1` returns to the home list after connecting, and `-designnew 1` opens
    /// the New Prototype sheet. `-designpicture test` attaches a picture drawn here.
    private func designIfAsked() async {
        let defaults = UserDefaults.standard
        let prompt = defaults.string(forKey: "design"), message = defaults.string(forKey: "designsend")
        let openChat = defaults.bool(forKey: "designopen")
        let openHome = defaults.bool(forKey: "designhome")
        let openNew = defaults.bool(forKey: "designnew")
        guard prompt != nil || message != nil || openChat || openHome || openNew else { return }
        let photo = defaults.string(forKey: "designpicture") == "test" ? DesignTestCard.make() : nil
        func wait(until done: () -> Bool) async -> Bool {
            for _ in 0..<600 where !done() { try? await Task.sleep(for: .milliseconds(100)) }
            return done()
        }
        guard await wait(until: { store.design.availability == .ready }) else { return }
        if let prompt {
            store.design.newPrototype(prompt, picture: photo)
            return
        }
        if openHome || openNew {
            _ = await wait(until: { store.live != nil })
            try? await Task.sleep(for: .milliseconds(250))
            show(nil)
            if openNew {
                try? await Task.sleep(for: .milliseconds(350))
                startsNew = true
            }
            return
        }
        guard await wait(until: { store.live != nil && playing?.source == .live }), let live = store.live else { return }
        designs = true
        if let message { store.design.send(message, picture: photo, to: live.id) }
    }

    /// Whether the question about a shared link shows here: over the cover while one is up,
    /// else over the list.
    private func linkAsked(overCover: Bool) -> Binding<Bool> {
        Binding(
            get: { askedLink != nil && downloading == nil && (playing != nil) == overCover },
            set: { if !$0 { askedLink = nil } }
        )
    }

    /// Downloads the shared prototype the person agreed to open, keeps it and plays it. What
    /// was playing closes, so the download shows, and the new one comes up when it is kept.
    private func download(_ link: URL) async {
        askedLink = nil
        show(nil)
        downloading = link
        let entry = await library.add(downloadingFrom: link)
        downloading = nil
        if let entry {
            play(entry)
        } else if let problem = library.problem {
            openProblem = problem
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

/// Asks before a shared prototype is downloaded from the web: the person sees where it
/// comes from, and that it can make requests, before anything is fetched or run. It may
/// not reach this device's network, and a download from another host than this one is refused.
struct AsksToOpen: ViewModifier {
    let link: URL?
    let isPresented: Binding<Bool>
    let open: (URL) -> Void

    static let message = "It can make network requests. Only open prototypes from people you trust."

    func body(content: Content) -> some View {
        content.alert(
            "Open a prototype from \(link?.host(percentEncoded: false) ?? "the web")?",
            isPresented: isPresented,
            presenting: link
        ) { link in
            Button("Open") { open(link) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(Self.message)
        }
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

/// Hero card for the prototype currently live from the Mac: framed preview thumbnail,
/// live status, and instant side-by-side Play and Design with AI actions.
private struct LivePrototypeCard: View {
    let live: PlayerStore.Live
    let picture: CGImage?
    let canDesign: Bool
    let chat: DesignChat?
    let onPlay: () -> Void
    let onDesign: () -> Void

    private var statusText: String {
        if chat?.question != nil { return "Question waiting for your answer" }
        if chat?.isWorking == true {
            return chat?.status.isEmpty == false ? chat!.status : "Assistant is working…"
        }
        return canDesign ? "Synced live · Ready to design" : "Synced live with your Mac"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Button(action: onPlay) {
                Group {
                    if let picture {
                        Image(decorative: picture, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            Color(.tertiarySystemFill)
                            Image(systemName: "iphone")
                                .font(.title3)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .frame(width: 54, height: 112)
                .background(Color(.tertiarySystemFill))
                .clipShape(.rect(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Play \(live.name)")

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(.green)
                            .frame(width: 7, height: 7)
                        Text("LIVE ON MAC")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.green)
                            .tracking(0.4)
                    }
                    Text(live.name)
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if chat?.isWorking == true, chat?.question == nil {
                            ProgressView().controlSize(.mini)
                        }
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(chat?.question != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary))
                            .lineLimit(1)
                    }
                }

                HStack(spacing: 8) {
                    Button(action: onPlay) {
                        Label("Play", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(canDesign ? Color.primary : Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: canDesign ? nil : .infinity)
                            .background(
                                canDesign ? AnyShapeStyle(Color(.tertiarySystemFill)) : AnyShapeStyle(.tint),
                                in: .capsule
                            )
                    }
                    .buttonStyle(.borderless)

                    if canDesign {
                        Button(action: onDesign) {
                            Label(
                                chat?.question != nil ? "Answer" : "Design",
                                systemImage: chat?.question != nil ? "questionmark.bubble.fill" : "sparkles"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(.tint, in: .capsule)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct LibraryRow: View {
    let entry: PlayerLibrary.Entry
    /// Decoded once by the library, never read from disk here.
    let picture: CGImage?
    var isLive = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let picture {
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color(.tertiarySystemFill)
                        Image(systemName: "iphone")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(width: 44, height: 94)
            .background(Color(.tertiarySystemFill))
            .clipShape(.rect(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    if isLive {
                        Text("Live")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: .capsule)
                    }
                }
                Text(entry.saved, format: .relative(presentation: .named))
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .padding(.vertical, 2)
    }
}

/// Inline warning row in the Home list for link, library, or assistant notices.
private struct HomeProblemRow: View {
    let text: String
    let dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let dismiss {
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }
}

/// A bundled gallery example row with a curated semantic SF Symbol badge.
private struct GalleryRow: View {
    let item: GalleryItem

    private var accent: Color {
        switch DesignModeHelpers.galleryTone(for: item.id) {
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .orange: .orange
        case .cyan: .cyan
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: DesignModeHelpers.gallerySymbol(for: item.id))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 36, height: 36)
                .background(accent.opacity(0.14), in: .rect(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.primary)
                Text(item.summary)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .padding(.vertical, 2)
    }
}

/// Where the link to the Mac stands, and the way to pair or manage the pairing.
struct LinkRow: View {
    let store: PlayerStore
    let pair: () -> Void
    @State private var confirmsForget = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch store.link {
            case .unpaired:
                Button(action: pair) {
                    HStack(spacing: 12) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.tint, in: .rect(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pair with a Mac")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.primary)
                            Text("Mirror prototypes and design with AI live.")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    .padding(.vertical, 2)
                }
            case .searching:
                statusRow(
                    title: "Looking for your Mac…",
                    subtitle: "Turn on Play on iPhone in tango’s toolbar on your Mac.",
                    icon: {
                        Image(systemName: "wifi")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.tint)
                            .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                            .frame(width: 32, height: 32)
                            .background(.tint.opacity(0.14), in: .rect(cornerRadius: 8, style: .continuous))
                    }
                )
            case let .connecting(name):
                statusRow(
                    title: "Connecting to \(name)…",
                    subtitle: "Establishing encrypted link",
                    icon: {
                        ProgressView()
                            .frame(width: 32, height: 32)
                            .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8, style: .continuous))
                    }
                )
            case let .connected(name):
                statusRow(
                    title: "Connected to \(name)",
                    subtitle: store.design.availability == .ready
                        ? "Live mirroring and AI design ready"
                        : "Turn on Design from iPhone on your Mac to use AI here.",
                    icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.green)
                            .frame(width: 32, height: 32)
                            .background(Color.green.opacity(0.14), in: .rect(cornerRadius: 8, style: .continuous))
                    }
                )
            }
        }
        .confirmationDialog("Forget This Mac?", isPresented: $confirmsForget, titleVisibility: .visible) {
            Button("Forget This Mac", role: .destructive) { store.unpair() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will need to scan the QR code in tango on your Mac to pair again.")
        }
    }

    private func statusRow<Icon: View>(title: String, subtitle: String, @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 12) {
            icon()
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Menu {
                Button("Scan Another Code", systemImage: "qrcode.viewfinder", action: pair)
                Divider()
                Button("Forget This Mac", systemImage: "trash", role: .destructive) {
                    confirmsForget = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mac Connection Options")
        }
        .padding(.vertical, 2)
    }
}

/// Scans the code a Mac shows. Where there is no camera to scan with, or when the person
/// prefers pasting, its text can be pasted directly.
struct PairingSheet: View {
    let paired: (LinkKey) -> Void
    @State private var text = ""
    /// Whether the camera may be used; nil until the person has answered.
    @State private var camera: Bool?
    /// Why the scanner stopped, when it did: the code's text can be pasted instead.
    @State private var scanProblem: String?
    /// Manual paste escape hatch even when the camera is available.
    @State private var manualEntry = false
    /// A code was taken: one seen again before the sheet closes is not paired twice.
    @State private var pairedOnce = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var showsScanner: Bool { camera == true && scanProblem == nil && !manualEntry }

    var body: some View {
        NavigationStack {
            Group {
                if showsScanner {
                    CodeScanner(found: { found in
                        guard !pairedOnce, let key = LinkKey(text: found) else { return }
                        pairedOnce = true
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        paired(key)
                    }, failed: { scanProblem = $0 })
                    .ignoresSafeArea(edges: .bottom)
                    .overlay {
                        ScannerVignette()
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottom) {
                        Text("In tango on your Mac, click the iPhone button in the toolbar and point the camera at the QR code.")
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
                            .padding()
                    }
                } else if camera == nil {
                    ProgressView()
                } else {
                    Form {
                        if camera == false {
                            Section {
                                Button("Allow the Camera in Settings", systemImage: "camera") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                                }
                            }
                        }
                        Section {
                            TextField("tango-link:…", text: $text)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("Paste from Clipboard", systemImage: "doc.on.clipboard") {
                                if let pasted = UIPasteboard.general.string {
                                    text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            Button("Pair") { if let key = LinkKey(text: text) { paired(key) } }
                                .disabled(LinkKey(text: text) == nil)
                        } footer: {
                            Text(manualEntry
                                ? "Paste the tango-link code from your Mac."
                                : scanProblem.map { "\($0) Paste the text of the code here." }
                                ?? "tango may not use the camera, so it cannot scan the code. Allow the camera in Settings, or paste the text of the code here.")
                        }
                    }
                }
            }
            // The scanner cannot start until the person has been asked about the camera.
            .task { camera = await CameraAccess.ask() }
            .navigationTitle("Pair with a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if camera == true, scanProblem == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(manualEntry ? "Scan" : "Paste Code") {
                            manualEntry.toggle()
                        }
                    }
                }
            }
        }
    }
}

/// Dimmed camera overlay with a rounded viewfinder cutout framing the QR scan area.
private struct ScannerVignette: View {
    private let windowSize: CGFloat = 236
    private let cornerRadius: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let rect = CGRect(
                x: (proxy.size.width - windowSize) / 2,
                y: (proxy.size.height - windowSize) / 2 - 24,
                width: windowSize,
                height: windowSize
            )
            ZStack {
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: proxy.size))
                    path.addRoundedRect(in: rect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: .continuous)
                }
                .fill(.black.opacity(0.42), style: FillStyle(eoFill: true))

                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.85), lineWidth: 2.5)
                    .frame(width: windowSize, height: windowSize)
                    .position(x: rect.midX, y: rect.midY)
                    .shadow(color: .black.opacity(0.35), radius: 10)
            }
        }
        .ignoresSafeArea()
    }
}

/// A prototype filling the phone. Every touch is the prototype's; three fingers held down
/// bring up the player's own bar.
struct PlayingScreen: View {
    let title: String
    let host: PrototypeHost
    /// Whether the app is in front: off, the prototype pauses.
    let isActive: Bool
    /// The chat with the Mac's assistant, for the live prototype (experimental); nil for
    /// one that is not the Mac's.
    var design: PlayerDesign?
    /// The live prototype's id on the link.
    var prototype: String?
    /// Whether that chat is up. The list owns it: it opens the chat with a new prototype.
    var designs: Binding<Bool> = .constant(false)
    let close: () -> Void
    /// The menu was asked for with the chat up: it comes once the chat has gone, since a
    /// view that presents a sheet presents nothing else.
    @State private var menuAfterChat = false
    /// Counted up when the chat goes, so the prototype takes the keys back from its field.
    @State private var keyClaim = 0
    @State private var chatHeight = UserDefaults.standard.bool(forKey: "designpeek")
        ? DesignSheet.peekDetent : DesignSheet.splitDetent
    /// Brief confirmation pill when an assistant turn finishes editing while the sheet is closed.
    @State private var showsUpdatedToast = false
    /// The undoable changes entry id before the current turn started, so non-editing turns
    /// (plain answers, failures, stopped runs) never trigger "Prototype updated".
    @State private var undoBeforeTurn: String?
    @State private var toastTask: Task<Void, Never>?
    /// Whether the hint that says how to leave is showing.
    @State private var showsHint = false
    @State private var showsDebugMenu = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var showsMenu = UserDefaults.standard.string(forKey: "sceneDebug") == "menu"
    @State private var showsGPUTiming = UserDefaults.standard.bool(forKey: "showSceneTiming")
    @State private var debugMode = SceneDebugMode(rawValue: UserDefaults.standard.string(forKey: "sceneDebug") ?? "") ?? .normal
    #else
    @State private var showsMenu = false
    @State private var showsGPUTiming = false
    @State private var debugMode = SceneDebugMode.normal
    #endif
    /// How many times the person has brought up the menu: after a few, they know the way out.
    @AppStorage("menuGestureUses") private var menuGestureUses = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The way out, said where the hint is not: the list's footer.
    #if targetEnvironment(simulator)
    static let howToClose = "To close a prototype, shake: Device > Shake, or Control-Command-Z."
    /// What brings up the menu, as the hint says it.
    static let menuGesture = "Shake (⌃⌘Z)"
    #else
    static let howToClose = "To close a prototype, hold three fingers on the screen."
    static let menuGesture = "Hold three fingers"
    #endif
    /// Uses of the gesture after which the hint is no longer shown.
    static let learnedAfter = 2

    private var canDesign: Bool { design?.availability == .ready && prototype != nil }
    private var liveChat: DesignChat? {
        guard let design, let prototype else { return nil }
        return design.chat(for: prototype)
    }

    var body: some View {
        PlayerSurface(host: host, isActive: isActive, keyClaim: keyClaim) {
            menuGestureUses += 1
            withAnimation(.smooth) { showsHint = false }
            // With the chat up (it lets touches through to the prototype), the chat goes
            // first and the menu follows it.
            if designs.wrappedValue {
                menuAfterChat = true
                designs.wrappedValue = false
            } else {
                showsMenu = true
            }
        }
            .id(ObjectIdentifier(host))
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                if showsGPUTiming || debugMode != .normal {
                    PlayerDiagnostics(host: host, mode: debugMode, timing: showsGPUTiming)
                        .id(ObjectIdentifier(host))
                }
            }
            // In the middle, over a dim: a prototype's own bars are at the top and the
            // bottom, and the hint is the player speaking, not the design.
            .overlay {
                if showsHint {
                    ZStack {
                        Color.black.opacity(0.3).ignoresSafeArea()
                        MenuHint(canDesign: canDesign)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            // When the design sheet is closed while the assistant is actively working or
            // asking a question, a subtle floating glass pill lets the person jump back in.
            // When an edit finishes while closed, a brief confirmation toast offers one-tap Undo.
            .overlay(alignment: .bottom) {
                if DesignModeHelpers.shouldShowActivePill(isSheetOpen: designs.wrappedValue, chat: liveChat),
                   let liveChat {
                    DesignActivePill(chat: liveChat) {
                        openDesignSheet()
                    }
                    .padding(.bottom, 18)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else if showsUpdatedToast, !designs.wrappedValue, let design, let prototype {
                    DesignUpdatedPill(
                        canUndo: liveChat?.undo != nil && liveChat?.isWorking == false,
                        open: {
                            dismissUpdatedToast()
                            openDesignSheet()
                        },
                        undo: {
                            dismissUpdatedToast()
                            design.undo(prototype)
                        }
                    )
                    .padding(.bottom, 18)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: DesignModeHelpers.shouldShowActivePill(isSheetOpen: designs.wrappedValue, chat: liveChat))
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: showsUpdatedToast)
            // Dismiss overlays immediately when the design sheet opens.
            .onChange(of: designs.wrappedValue) { _, isOpen in
                if isOpen {
                    if showsHint { withAnimation(.smooth) { showsHint = false } }
                    dismissUpdatedToast()
                }
            }
            // Show a brief confirmation pill only when a completed turn produced a new
            // undoable change while the person is playing full-screen with the sheet closed.
            .onChange(of: liveChat?.isWorking, initial: true) { wasWorking, isWorking in
                if isWorking == true, wasWorking != true {
                    undoBeforeTurn = liveChat?.undo
                    return
                }
                guard DesignModeHelpers.shouldShowUpdatedToast(
                    wasWorking: wasWorking == true,
                    isWorking: isWorking == true,
                    isSheetOpen: designs.wrappedValue,
                    hasQuestion: liveChat?.question != nil,
                    previousUndo: undoBeforeTurn,
                    currentUndo: liveChat?.undo
                ) else { return }
                undoBeforeTurn = liveChat?.undo
                toastTask?.cancel()
                showsUpdatedToast = true
                toastTask = Task {
                    try? await Task.sleep(for: .seconds(3.5))
                    guard !Task.isCancelled else { return }
                    showsUpdatedToast = false
                }
            }
            .onChange(of: liveChat?.chat) { _, _ in
                undoBeforeTurn = liveChat?.undo
                dismissUpdatedToast()
            }
            .onDisappear { toastTask?.cancel() }
            // Each prototype that opens says it once, a moment after it appears, and the
            // hint goes by itself: it never takes a touch from the prototype. Never shown
            // over an open design sheet or in `-example` captures.
            .task(id: ObjectIdentifier(host)) {
                let isExample = UserDefaults.standard.string(forKey: "example") != nil
                guard DesignModeHelpers.shouldShowMenuHint(
                    isDesignSheetOpen: designs.wrappedValue, showsMenu: showsMenu,
                    menuGestureUses: menuGestureUses, learnedAfter: Self.learnedAfter, isExampleLaunch: isExample
                ) else { return }
                try? await Task.sleep(for: .seconds(0.8))
                guard !Task.isCancelled, DesignModeHelpers.shouldShowMenuHint(
                    isDesignSheetOpen: designs.wrappedValue, showsMenu: showsMenu,
                    menuGestureUses: menuGestureUses, learnedAfter: Self.learnedAfter, isExampleLaunch: isExample
                ) else { return }
                withAnimation(.smooth) { showsHint = true }
                try? await Task.sleep(for: .seconds(3))
                withAnimation(.smooth) { showsHint = false }
            }
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            // The prototype's own swipe from an edge comes before the system's.
            .defersSystemGestures(on: .all)
            .confirmationDialog(title, isPresented: $showsMenu, titleVisibility: .visible) {
                if canDesign {
                    Button("Design…") { openDesignSheet() }
                }
                Button(showsGPUTiming ? "Hide GPU Timing" : "Show GPU Timing") { showsGPUTiming.toggle() }
                Button("3D Debug Views…") { showsDebugMenu = true }
                if debugMode != .normal {
                    Button("Normal Rendering") { debugMode = .normal }
                }
                Button("Restart") { host.restart() }
                Button("Close") { close() }
                Button("Keep Playing", role: .cancel) {}
            }
            .confirmationDialog("3D Debug Views", isPresented: $showsDebugMenu, titleVisibility: .visible) {
                ForEach(SceneDebugMode.allCases) { mode in
                    Button(mode.title) { debugMode = mode }
                }
            }
            // Split by default, with a compact peek detent for full-screen interaction and
            // a large detent for reading and answering questions.
            .sheet(isPresented: designs, onDismiss: {
                keyClaim += 1
                if menuAfterChat { menuAfterChat = false; showsMenu = true }
            }) {
                if let design, let prototype {
                    DesignSheet(
                        design: design,
                        prototype: prototype,
                        title: title,
                        detent: $chatHeight,
                        onRestart: { host.restart() },
                        onClosePrototype: close
                    )
                    .presentationDetents(DesignSheet.detents, selection: $chatHeight)
                    .presentationBackgroundInteraction(.enabled(upThrough: DesignSheet.splitDetent))
                    .presentationDragIndicator(.visible)
                }
            }
    }

    private func openDesignSheet() {
        if chatHeight == DesignSheet.peekDetent {
            chatHeight = DesignSheet.splitDetent
        }
        designs.wrappedValue = true
    }

    private func dismissUpdatedToast() {
        toastTask?.cancel()
        toastTask = nil
        showsUpdatedToast = false
    }
}

/// A card in the middle of a prototype that says how to leave it. Dark glass, whatever
/// the prototype is: it has to read over any picture.
struct MenuHint: View {
    var canDesign = false

    var body: some View {
        VStack(spacing: 12) {
            #if targetEnvironment(simulator)
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.system(size: 44, weight: .medium))
            #else
            ThreeFingers()
            #endif
            VStack(spacing: 4) {
                Text(PlayingScreen.menuGesture)
                    .font(.title3.weight(.semibold))
                Text(canDesign ? "to design, restart, or close" : "to restart or close")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
        .glassEffect(.regular.tint(.black.opacity(0.45)), in: .rect(cornerRadius: 28))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlayingScreen.howToClose)
    }
}

/// Three fingertips held on the glass, as the gesture is: a hand would show five. Each
/// one's ring swells and fades, slowly, to say hold rather than tap.
private struct ThreeFingers: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(0..<3, id: \.self) { index in
                fingertip
                    // A hand's middle finger is the longest.
                    .offset(y: index == 1 ? -6 : 0)
            }
        }
        .padding(.top, 6)
        .frame(height: 50)
    }

    private var fingertip: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .stroke(.white.opacity(0.6), lineWidth: 2)
                    .frame(width: 22, height: 22)
                    .phaseAnimator([false, true]) { ring, swollen in
                        ring.scaleEffect(swollen ? 1.9 : 1).opacity(swollen ? 0 : 1)
                    } animation: { swollen in
                        swollen ? .easeOut(duration: 1.2) : .linear(duration: 0)
                    }
            }
            Circle().fill(.white).frame(width: 22, height: 22)
        }
    }
}

private struct PlayerDiagnostics: View {
    let host: PrototypeHost
    let mode: SceneDebugMode
    let timing: Bool
    @State private var report: SceneDiagnosticsReport?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if timing {
                Text(report?.compactText ?? "Waiting for a frame…")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
            if mode != .normal {
                Text(mode.title).bold()
                Text(report?.mode == mode ? report?.unavailable.first ?? mode.legend : mode.legend)
            }
        }
        .font(.caption)
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal)
        .allowsHitTesting(false)
        .onChange(of: mode, initial: true) { _, mode in host.sceneDebugMode = mode }
        .onAppear { host.showSceneDiagnostics { report = $0 } }
        .onDisappear {
            host.showSceneDiagnostics(nil)
            host.sceneDebugMode = .normal
        }
    }
}
#endif
