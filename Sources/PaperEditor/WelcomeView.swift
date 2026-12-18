import AppKit
import Combine
import PaperEngine
import PaperGallery
import PaperModel
import SwiftUI

/// The window Tango opens with, in place of the Open panel a document app shows at launch:
/// an infinite 3D showcase carousel of the gallery prototypes (spec 7.11), a visual Recents
/// browser, quick actions to start or open a file, and—when an AI model is connected—a
/// floating Liquid Glass prompt dock to build or remix a prototype straight from launch.
/// It closes itself once a document is in front. Window > Welcome to Tango (Shift-Command-1)
/// brings it back.
struct WelcomeView: View {
    static let windowID = "welcome"
    /// Kept for compatibility with tests and callers expecting the gallery's featured slice.
    static let featuredCount = 5
    static var featuredItems: [GalleryItem] { Array(Gallery.items.prefix(featuredCount)) }

    enum BrowseMode: String, CaseIterable, Identifiable {
        case all = "All"
        case showcase = "Showcase"
        case patterns = "Patterns"
        case recents = "Recents"
        var id: String { rawValue }

        static let galleryModes: [BrowseMode] = [.all, .showcase, .patterns]

        var isGallery: Bool { self != .recents }

        var items: [GalleryItem] {
            switch self {
            case .all: Gallery.items
            case .showcase: Gallery.items.filter { $0.section == .showcase }
            case .patterns: Gallery.items.filter { $0.section == .patterns }
            case .recents: []
            }
        }

        /// Starts All and Showcase centered on Now Playing so all five Showcase pieces
        /// frame the opening stage immediately.
        var initialPosition: Double {
            switch self {
            case .all, .showcase: Gallery.items.count > 2 ? 2.0 : 0.0
            case .patterns, .recents: 0.0
            }
        }
    }

    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var navNamespace
    @ObserveInjection private var inject

    @AppStorage(AssistantSettings.claudeUsesKeyKey) private var claudeUsesKey = false
    @AppStorage(AssistantSettings.openAIUsesAccountKey) private var openAIUsesAccount = false
    @AppStorage(AssistantSettings.geminiUsesAccountKey) private var geminiUsesAccount = false
    @AppStorage(AssistantSettings.openCodeUsesAccountKey) private var openCodeUsesAccount = false
    private var openCodeUsesKey: Bool { !openCodeUsesAccount }
    /// OpenCode Go's models, what `opencode` listed and Go's catalog, followed so the dock's
    /// menu has them as soon as either is kept.
    @AppStorage(OpenCodeTransport.modelsKey) private var openCodeModelsRaw = ""
    @AppStorage(GoCatalog.catalogKey) private var goCatalogRaw = ""
    @AppStorage(AssistantSettings.localModelsKey) private var localModelsRaw = ""
    @AppStorage(AssistantSettings.localHiddenModelsKey) private var localHiddenRaw = ""
    @AppStorage(AssistantSettings.openRouterModelsKey) private var openRouterRaw = ""

    @State private var browseMode: BrowseMode = .all
    @State private var hoveredMode: BrowseMode?
    @State private var carouselPosition: Double = BrowseMode.all.initialPosition
    @State private var pictures: [String: NSImage] = [:]
    @State private var accents: [String: Color] = [:]

    @State private var recents: [WelcomeRecent] = []
    /// The providers whose program on this Mac was found ready to answer on its account.
    @State private var accountReady: Set<AssistantProvider> = []
    @State private var promptText = ""
    @State private var force3D = false
    @State private var selectedModel: AssistantSession.Model = AssistantSettings.model()
    @State private var remixItem: GalleryItem?
    @FocusState private var isPromptFocused: Bool
    /// The carousel takes the keyboard (Left, Right, Return) while the prompt does not:
    /// `onKeyPress` only hears keys when its view or one inside it has focus.
    @FocusState private var isStageFocused: Bool

    private var aiStatus: WelcomeAIStatus {
        // Read so the status is worked out again when OpenCode Go's lists change.
        _ = (openCodeModelsRaw, goCatalogRaw)
        return WelcomeAIStatus.resolve(
            hasKey: { AIKeys.shared.hasKey(account: $0) },
            usesAccount: usesAccount,
            accountReady: accountReady,
            localModels: AssistantSettings.shownLocalModels(listed: localModelsRaw, hidden: localHiddenRaw),
            openRouterModels: AssistantSettings.catalog(in: openRouterRaw).map(\.id),
            rememberedModel: AssistantSettings.model()
        )
    }

    /// Whether a provider answers through its program signed in on this Mac, as Settings is
    /// set now (`AssistantSettings.usesAccount`, followed live).
    private func usesAccount(_ provider: AssistantProvider) -> Bool {
        switch provider {
        case .claude: !claudeUsesKey
        case .openAI: openAIUsesAccount
        case .gemini: geminiUsesAccount
        case .openCode: !openCodeUsesKey
        case .openRouter, .local: false
        }
    }

    /// The providers on an account, whose programs are probed (again whenever this changes).
    private var accountProviders: Set<AssistantProvider> {
        Set(AssistantProvider.allCases.filter(usesAccount))
    }

    /// Asks the program of each provider on an account whether it can answer, all at once,
    /// showing each as it is found ready. A provider no longer on an account goes at once; one
    /// still on it keeps what it was found until its program answers again.
    private func probeAccounts(_ providers: Set<AssistantProvider>) async {
        accountReady.formIntersection(providers)
        syncSelectedModel()
        await WelcomeAIStatus.probeAccounts(providers) { provider, ready in
            // A run the settings have moved on from says nothing (it is cancelled, too).
            guard accountProviders.contains(provider) else { return }
            if ready { accountReady.insert(provider) } else { accountReady.remove(provider) }
            syncSelectedModel()
        }
    }

    private var filteredItems: [GalleryItem] { browseMode.items }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 24)
                .padding(.top, 10)
                .padding(.bottom, 10)

            ZStack {
                if browseMode.isGallery {
                    galleryStage
                        .transition(.opacity)
                } else {
                    recentsStage
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: browseMode.isGallery)

            if aiStatus.isAvailable {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(.separator.opacity(0.5))
                        .frame(height: 1)

                    WelcomePromptDock(
                        status: aiStatus,
                        prompt: $promptText,
                        force3D: $force3D,
                        selectedModel: $selectedModel,
                        remixItem: $remixItem,
                        isFocused: $isPromptFocused,
                        onSubmit: submitPrompt
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 32)
                    .padding(.top, 22)
                    .padding(.bottom, 20)
                }
                .background(.primary.opacity(0.03))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: 1000, height: aiStatus.isAvailable ? 700 : 578)
        .animation(.snappy(duration: 0.28), value: aiStatus.isAvailable)
        .onAppear {
            reload()
            syncSelectedModel()
            // Keep the prompt bar calm on launch: the gallery owns the keyboard.
            DispatchQueue.main.async {
                isPromptFocused = false
                isStageFocused = true
            }
        }
        .task(id: accountProviders) {
            await probeAccounts(accountProviders)
        }
        // On a key, OpenCode Go's menu is its catalog, which needs no key to fetch.
        .task(id: openCodeUsesKey) {
            guard openCodeUsesKey, AIKeys.shared.hasKey(account: AIKeys.openCode), AccountProbes.replacement == nil else { return }
            await GoCatalog.refresh()
        }
        // The cards in sight first, again whenever the carousel moves: the rest wait until
        // they come near, so launch does not render every example on the main actor at once.
        .task(id: ThumbnailWindow(mode: browseMode, center: carouselPosition.rounded())) {
            guard browseMode.isGallery else { return }
            await preloadGalleryThumbnails()
        }
        .onChange(of: aiStatus) { _, _ in
            syncSelectedModel()
        }
        // Recents change while the window is away (a document opened from the Finder).
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification))) { note in
            guard let window = note.object as? NSWindow else { return }
            if window.windowController?.document != nil {
                // A document is in front: this window has done its job.
                dismissWindow(id: Self.windowID)
            } else if window.identifier?.rawValue.hasPrefix(Self.windowID) == true {
                reload()
            }
        }
        .enableInjection()
    }

    // MARK: Top Bar

    private var topBar: some View {
        ZStack {
            // Single unified Liquid Glass pill switcher locked to the window's center axis.
            unifiedNavPill

            HStack(spacing: 14) {
                HStack(spacing: 10) {
                    WelcomeMark()
                        .frame(width: 26, height: 26)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("tango")
                            .font(.system(size: 18, weight: .bold))
                        Text(Self.version)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        newPrototype()
                    } label: {
                        Label("New", systemImage: "plus")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .keyboardShortcut("n", modifiers: .command)
                    .help("Start a new blank iPhone prototype (⌘N)")

                    Button {
                        NSDocumentController.shared.openDocument(nil)
                    } label: {
                        Label("Open…", systemImage: "folder")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .keyboardShortcut("o", modifiers: .command)
                    .help("Open an existing prototype on this Mac (⌘O)")

                    Button {
                        openWindow(id: GalleryView.windowID)
                        dismissWindow(id: Self.windowID)
                    } label: {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.regular)
                    .help("Browse all examples in the full grid (⇧⌘N)")
                }
            }
        }
    }

    private var unifiedNavPill: some View {
        HStack(spacing: 2) {
            ForEach(BrowseMode.galleryModes) { mode in
                navSegment(mode)
            }

            Rectangle()
                .fill(.primary.opacity(0.14))
                .frame(width: 1, height: 14)
                .padding(.horizontal, 4)

            navSegment(.recents)
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
        .overlay(
            Capsule()
                .strokeBorder(.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.75)
        )
    }

    private func navSegment(_ mode: BrowseMode) -> some View {
        let active = browseMode == mode
        let hovered = hoveredMode == mode
        return Button {
            guard browseMode != mode else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                browseMode = mode
                if mode.isGallery {
                    carouselPosition = mode.initialPosition
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(mode.rawValue)
                    .font(.callout.weight(active ? .semibold : .medium))
                if mode == .recents, !recents.isEmpty {
                    Text("\(recents.count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(.primary.opacity(active ? 0.14 : 0.09), in: .capsule)
                }
            }
            .foregroundStyle(active || hovered ? .primary : .secondary)
            .padding(.horizontal, 13)
            .padding(.vertical, 5.5)
            .background {
                if active {
                    Capsule()
                        .fill(colorScheme == .dark ? .white.opacity(0.14) : .white.opacity(0.82))
                        .overlay(
                            Capsule()
                                .strokeBorder(.white.opacity(colorScheme == .dark ? 0.16 : 0.7), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 4, y: 1)
                        .matchedGeometryEffect(id: "welcomeNavPill", in: navNamespace)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { over in
            hoveredMode = over ? mode : (hoveredMode == mode ? nil : hoveredMode)
        }
    }

    // MARK: Gallery Stage

    private var galleryStage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 14)

            WelcomeGalleryCarousel(
                items: filteredItems,
                position: $carouselPosition,
                pictures: pictures,
                accents: accents,
                autoAdvancePaused: !appearsActive || isPromptFocused || !promptText.isEmpty,
                showRemixAction: aiStatus.isAvailable,
                onOpen: openExample,
                onRemix: startRemix
            )
            .focusable()
            .focusEffectDisabled()
            .focused($isStageFocused)
            // Keyboard navigation for the carousel when not typing in the prompt field.
            .onKeyPress(.leftArrow) {
                guard !isPromptFocused else { return .ignored }
                withAnimation(.spring(response: 0.44, dampingFraction: 0.82)) {
                    carouselPosition = carouselPosition.rounded() - 1
                }
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !isPromptFocused else { return .ignored }
                withAnimation(.spring(response: 0.44, dampingFraction: 0.82)) {
                    carouselPosition = carouselPosition.rounded() + 1
                }
                return .handled
            }
            .onKeyPress(.return) {
                guard !isPromptFocused, !filteredItems.isEmpty else { return .ignored }
                let idx = InfiniteCarouselMath.wrappedIndex(Int(carouselPosition.rounded()), count: filteredItems.count)
                openExample(filteredItems[idx])
                return .handled
            }
            // Dragging or clicking the carousel hands the keyboard back to it from the prompt.
            // (Auto-advance never runs while the prompt has focus, so this is always the person.)
            .onChange(of: carouselPosition.rounded()) { _, _ in
                if isPromptFocused { isPromptFocused = false }
                isStageFocused = true
            }

            Spacer(minLength: 22)
        }
    }

    // MARK: Recents Stage

    private var recentsStage: some View {
        Group {
            if recents.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(.tertiary)
                    VStack(spacing: 4) {
                        Text("No Recent Prototypes")
                            .font(.title3.weight(.semibold))
                        Text("Prototypes you save or open on this Mac will show up here.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Button("New Prototype") { newPrototype() }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                        Button("Explore Gallery") {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                browseMode = .all
                                carouselPosition = BrowseMode.all.initialPosition
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 156, maximum: 184), spacing: 20, alignment: .top)],
                            alignment: .leading,
                            spacing: 22
                        ) {
                            ForEach(recents, id: \.url) { recent in
                                WelcomeRecentCard(recent: recent) {
                                    open(.recent(recent))
                                } onShowInFinder: {
                                    NSWorkspace.shared.activateFileViewerSelecting([recent.url])
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 16)
                    }

                    HStack {
                        Text("\(recents.count) recent \(recents.count == 1 ? "prototype" : "prototypes")")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button("Clear Recents") {
                            NSDocumentController.shared.clearRecentDocuments(nil)
                            reload()
                        }
                        .buttonStyle(.link)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: Actions

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
    }

    private func reload() {
        recents = WelcomeRecent.list(NSDocumentController.shared.recentDocumentURLs)
    }

    private func syncSelectedModel() {
        // Run after each probe too: Antigravity's refreshes the models agy lists.
        let validated = aiStatus.validated(selectedModel)
        if validated != selectedModel { selectedModel = validated }
    }

    private func newPrototype() {
        NSDocumentController.shared.newDocument(nil)
        dismissWindow(id: Self.windowID)
    }

    private func openExample(_ item: GalleryItem) {
        GalleryView.open(item)
        dismissWindow(id: Self.windowID)
    }

    private func startRemix(_ item: GalleryItem) {
        withAnimation(.snappy(duration: 0.2)) {
            remixItem = item
        }
        isPromptFocused = true
    }

    private func submitPrompt() {
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, aiStatus.isAvailable else { return }
        AssistantSettings.remember(selectedModel)
        WelcomePromptLaunch.shared.enqueue(prompt: trimmed, model: selectedModel, force3D: force3D)
        force3D = false
        let base = remixItem
        promptText = ""
        remixItem = nil
        if let base {
            GalleryView.open(base)
        } else {
            NSDocumentController.shared.newDocument(nil)
        }
        dismissWindow(id: Self.windowID)
    }

    private func open(_ entry: WelcomeEntry) {
        switch entry {
        case .recent(let recent):
            NSDocumentController.shared.openDocument(withContentsOf: recent.url, display: true) { document, _, error in
                if let error { NSApp.presentError(error) }
                if document != nil { dismissWindow(id: Self.windowID) } else { reload() }
            }
        case .example(let item):
            openExample(item)
        }
    }

    /// Renders the cards the carousel shows (the center, then outward to its three a side);
    /// the rest are rendered as the carousel brings them near.
    private func preloadGalleryThumbnails() async {
        let items = filteredItems
        guard !items.isEmpty else { return }
        let center = InfiniteCarouselMath.wrappedIndex(Int(carouselPosition.rounded()), count: items.count)
        var ordered: [GalleryItem] = []
        var seen: Set<String> = []
        let offsets = [0, 1, -1, 2, -2, 3, -3]
        for offset in offsets {
            let item = items[InfiniteCarouselMath.wrappedIndex(center + offset, count: items.count)]
            if seen.insert(item.id).inserted { ordered.append(item) }
        }
        for item in ordered {
            guard !Task.isCancelled else { break }
            if pictures[item.id] != nil, accents[item.id] != nil { continue }
            if let result = await WelcomeThumbnails.shared.rendered(for: .example(item)) {
                pictures[item.id] = result.image
                accents[item.id] = result.accent
            }
        }
    }
}

/// Which cards the thumbnails are rendered around: the mode shown and the slot in the middle.
private struct ThumbnailWindow: Hashable {
    let mode: WelcomeView.BrowseMode
    let center: Double
}

// MARK: - Model

/// A prototype opened lately, as the Recents grid shows it.
struct WelcomeRecent: Hashable {
    let url: URL
    let name: String
    /// Where it is, with the home folder as "~".
    let folder: String
    let modified: Date?

    /// The recent documents that are Tango files and still there, newest first as the
    /// document controller keeps them.
    static func list(
        _ urls: [URL], home: String = NSHomeDirectory(), exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        modified: (URL) -> Date? = { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
    ) -> [WelcomeRecent] {
        var seen: Set<String> = []
        return urls.compactMap { url in
            let url = url.standardizedFileURL
            guard url.pathExtension == DocumentPackage.fileExtension, exists(url), seen.insert(url.path).inserted else { return nil }
            // Copies the gallery opened live in a temporary folder; they are not anyone's work.
            if url.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path) { return nil }
            return WelcomeRecent(
                url: url, name: url.deletingPathExtension().lastPathComponent,
                folder: abbreviated(url.deletingLastPathComponent().path, home: home), modified: modified(url)
            )
        }
    }

    static func abbreviated(_ path: String, home: String) -> String {
        guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}

enum WelcomeEntry: Identifiable, Hashable {
    case recent(WelcomeRecent)
    case example(GalleryItem)

    var id: String {
        switch self {
        case .recent(let recent): "file:" + recent.url.path
        case .example(let item): "example:" + item.id
        }
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Pieces

/// A visual card for a recent prototype in the Welcome window's Recents tab.
private struct WelcomeRecentCard: View {
    let recent: WelcomeRecent
    let onOpen: () -> Void
    let onShowInFinder: () -> Void

    @State private var picture: NSImage?
    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    if let picture {
                        Image(nsImage: picture)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(.quaternary)
                    }
                }
                .frame(height: 186)
                .frame(maxWidth: .infinity)
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(hovering ? Color.accentColor.opacity(0.6) : .primary.opacity(0.12), lineWidth: hovering ? 1.5 : 0.75)
                )
                .shadow(color: .black.opacity(hovering ? 0.20 : 0.10), radius: hovering ? 12 : 6, y: hovering ? 6 : 3)
                .scaleEffect(hovering ? 1.02 : 1.0)

                VStack(alignment: .leading, spacing: 2) {
                    Text(recent.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { hovering = over }
        }
        .contextMenu {
            Button("Open", action: onOpen)
            Button("Show in Finder", action: onShowInFinder)
        }
        .help(recent.url.path)
        .task(id: recent.url.path) {
            picture = await WelcomeThumbnails.shared.picture(for: .recent(recent))
        }
    }

    private var subtitle: String {
        if let date = recent.modified {
            "\(recent.folder) · \(date.formatted(.relative(presentation: .named)))"
        } else {
            recent.folder
        }
    }
}

/// The app's mark: a tile with three patches cabled together.
struct WelcomeMark: View {
    /// The app's own icon, as the system draws it (rounded, with its margin and shadow), when there is one:
    /// `papertool` and tests run with no app bundle, and get the drawn mark instead.
    static var appIcon: NSImage? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") == nil ? nil : NSApp.applicationIconImage
    }

    var body: some View {
        if let icon = Self.appIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                // The icon carries the system's margin (about a tenth each side), so it is drawn larger than the mark.
                .scaleEffect(1.22)
                .accessibilityHidden(true)
        } else {
            drawn
        }
    }

    private var drawn: some View {
        GeometryReader { proxy in
            let side = proxy.size.width
            ZStack {
                RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(red: 1.0, green: 0.42, blue: 0.36), Color(red: 0.86, green: 0.18, blue: 0.47)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                    .strokeBorder(.white.opacity(0.25), lineWidth: 1)
                Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                    .font(.system(size: side * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            }
            .shadow(color: Color(red: 0.86, green: 0.18, blue: 0.47).opacity(0.35), radius: 14, y: 6)
        }
        .accessibilityHidden(true)
    }
}

/// Pictures of first screens and their sampled ambient accent colors, made once each,
/// one at a time so the window stays responsive.
@MainActor final class WelcomeThumbnails {
    struct Entry {
        let image: NSImage
        let accent: Color
    }

    static let shared = WelcomeThumbnails()
    private var cache: [String: Entry] = [:]
    static let mostPictures = 200

    func picture(for entry: WelcomeEntry) async -> NSImage? {
        await rendered(for: entry)?.image
    }

    #if DEBUG
    /// Pre-renders the visible cards of the default Welcome carousel so offscreen previews
    /// capture real thumbnails and ambient accent bleed deterministically on the first pass.
    func prewarmWelcomeCarousel() async {
        let items = WelcomeView.BrowseMode.all.items
        guard !items.isEmpty else { return }
        let center = InfiniteCarouselMath.wrappedIndex(Int(WelcomeView.BrowseMode.all.initialPosition.rounded()), count: items.count)
        var seen: Set<String> = []
        for offset in [0, 1, -1, 2, -2, 3, -3] {
            let item = items[InfiniteCarouselMath.wrappedIndex(center + offset, count: items.count)]
            if seen.insert(item.id).inserted {
                _ = await rendered(for: .example(item))
            }
        }
    }
    #endif

    func rendered(for entry: WelcomeEntry) async -> Entry? {
        let key: String
        switch entry {
        case .recent(let recent): key = entry.id + "@" + String(recent.modified?.timeIntervalSince1970 ?? 0)
        case .example: key = entry.id
        }
        if let cached = cache[key] { return cached }
        await Task.yield()
        let package: DocumentPackage
        switch entry {
        case .recent(let recent):
            // Read off the main thread: a package with movies in it is large.
            let url = recent.url
            guard let read = await Task.detached(priority: .utility, operation: { try? DocumentPackage(contentsOf: url) }).value
            else { return nil }
            package = read
        case .example(let item):
            // A missing example gets no picture; opening it says why.
            guard let read = try? item.load() else { return nil }
            package = read
        }
        guard let bitmap = ViewerSnapshot.bitmap(
            of: package.document, assets: package.assets,
            registry: ExtensionStore.shared.registry(carrying: package.carried)
        ) else { return nil }
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        let accent = WelcomeColorSampling.accentColor(from: bitmap)
        let rendered = Entry(image: image, accent: accent)
        // A file saved again has a new picture; the old ones for it go.
        let prefix = entry.id + "@"
        if key.hasPrefix(prefix) { cache = cache.filter { !$0.key.hasPrefix(prefix) } }
        if cache.count >= Self.mostPictures { cache.removeAll() }
        cache[key] = rendered
        return rendered
    }
}
