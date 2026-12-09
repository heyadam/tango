import AppKit
import PaperGallery
import SwiftUI

/// Pure geometry and modular indexing for the infinite 3D gallery carousel.
enum InfiniteCarouselMath {
    struct CardTransform: Equatable {
        let xOffset: CGFloat
        let yOffset: CGFloat
        let scale: CGFloat
        let rotationDegrees: Double
        let opacity: Double
        let zIndex: Double
        let blurRadius: CGFloat
        let isCentered: Bool
    }

    /// Maps any integer slot (positive, zero, or negative) onto `0 ..< count`.
    static func wrappedIndex(_ slot: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let mod = slot % count
        return mod >= 0 ? mod : mod + count
    }

    /// Shortest signed step on a circular track of length `count` from `current` to `target`.
    static func shortestStep(from current: Int, to target: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let forward = wrappedIndex(target - current, count: count)
        let backward = forward - count
        return abs(forward) <= abs(backward) ? forward : backward
    }

    /// The integer slot range visible around a continuous `position`.
    static func visibleSlots(around position: Double, radius: Int = 3) -> ClosedRange<Int> {
        let anchor = Int(position.rounded())
        return (anchor - radius)...(anchor + radius)
    }

    /// Smooth 3D stage transform for a card at signed slot distance `distance` from center.
    static func transform(distance: Double) -> CardTransform {
        let ad = abs(distance)
        let sign = distance < 0 ? -1.0 : 1.0
        let xOffset = CGFloat(sign * 154.0 * pow(ad, 0.81))
        let yOffset = CGFloat(pow(ad, 1.35) * 5.0)
        let scale = CGFloat(max(0.52, 1.0 - 0.148 * ad))
        let rotation = -sign * min(28.0, ad * 14.5)
        let opacity = max(0.0, min(1.0, 1.0 - max(0.0, ad - 0.65) * 0.34))
        let zIndex = 100.0 - ad * 10.0
        let blurRadius = CGFloat(max(0.0, (ad - 1.45) * 1.1))
        return CardTransform(
            xOffset: xOffset,
            yOffset: yOffset,
            scale: scale,
            rotationDegrees: rotation,
            opacity: opacity,
            zIndex: zIndex,
            blurRadius: blurRadius,
            isCentered: ad < 0.35
        )
    }

    /// Snaps a continuous position with an optional velocity-derived impulse.
    static func snappedPosition(from current: Double, velocityDelta: Double = 0) -> Double {
        let clampedImpulse = max(-1.6, min(1.6, velocityDelta))
        return (current + clampedImpulse).rounded()
    }

    /// Finds the topmost visible slot whose card frame contains `point` in stage coordinates.
    static func hitSlot(
        at point: CGPoint,
        in stageSize: CGSize,
        position: Double,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        radius: Int = 3
    ) -> Int? {
        guard stageSize.width > 0, stageSize.height > 0 else { return nil }
        let centerX = stageSize.width / 2
        let centerY = stageSize.height / 2
        let slots = Array(visibleSlots(around: position, radius: radius)).sorted { a, b in
            abs(Double(a) - position) < abs(Double(b) - position)
        }
        for slot in slots {
            let xform = transform(distance: Double(slot) - position)
            guard xform.opacity > 0.05 else { continue }
            let w = cardWidth * xform.scale
            let h = cardHeight * xform.scale
            let rect = CGRect(
                x: centerX + xform.xOffset - w / 2,
                y: centerY + xform.yOffset - h / 2,
                width: w,
                height: h
            )
            if rect.contains(point) { return slot }
        }
        return nil
    }
}

/// Samples a vibrant ambient accent color from a rendered prototype bitmap so the carousel
/// backdrop subtly reflects whichever prototype is front and center.
enum WelcomeColorSampling {
    static func accentColor(from bitmap: NSBitmapImageRep) -> Color {
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        guard width > 0, height > 0 else { return .accentColor }

        let stepsX = min(14, width)
        let stepsY = min(18, height)
        var bestScore = -1.0
        var bestRGB: (r: Double, g: Double, b: Double)?
        var sumR = 0.0, sumG = 0.0, sumB = 0.0, samples = 0.0

        for iy in 0..<stepsY {
            let py = Int(Double(iy + 1) / Double(stepsY + 1) * Double(height))
            for ix in 0..<stepsX {
                let px = Int(Double(ix + 1) / Double(stepsX + 1) * Double(width))
                guard let color = bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { continue }
                let r = Double(color.redComponent)
                let g = Double(color.greenComponent)
                let b = Double(color.blueComponent)
                let a = Double(color.alphaComponent)
                guard a > 0.5 else { continue }

                sumR += r; sumG += g; sumB += b; samples += 1

                let hi = max(r, max(g, b))
                let lo = min(r, min(g, b))
                let delta = hi - lo
                let saturation = hi > 0.001 ? delta / hi : 0
                let brightness = hi

                // Favor saturated, mid-to-bright tones that cast a clean ambient aura.
                let brightScore = 1.0 - abs(brightness - 0.68) * 1.4
                let score = saturation * 1.6 + max(0, brightScore) * 0.5
                if saturation > 0.18, score > bestScore {
                    bestScore = score
                    bestRGB = (r, g, b)
                }
            }
        }

        if let rgb = bestRGB {
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        }
        if samples > 0 {
            return Color(red: sumR / samples, green: sumG / samples, blue: sumB / samples)
        }
        return .accentColor
    }
}

/// Infinite 3D horizontal carousel showcasing Tango's gallery prototypes.
struct WelcomeGalleryCarousel: View {
    let items: [GalleryItem]
    @Binding var position: Double
    let pictures: [String: NSImage]
    let accents: [String: Color]
    let autoAdvancePaused: Bool
    let showRemixAction: Bool
    let onOpen: (GalleryItem) -> Void
    let onRemix: (GalleryItem) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var dragStartPosition: Double?
    @State private var dragMoved = false
    @State private var stageSize: CGSize = .zero
    @State private var isHoveringCarousel = false
    @State private var scrollSnapTask: Task<Void, Never>?
    @State private var lastInteraction = Date.distantPast

    /// What restarts the auto-advance loop: a new set of cards, or pausing and resuming.
    private struct AutoAdvance: Equatable {
        let items: [GalleryItem.ID]
        let paused: Bool
    }

    private let cardHeight: CGFloat = 276
    private var cardWidth: CGFloat { cardHeight * (390.0 / 844.0) }

    var activeItem: GalleryItem? {
        guard !items.isEmpty else { return nil }
        let idx = InfiniteCarouselMath.wrappedIndex(Int(position.rounded()), count: items.count)
        return items[idx]
    }

    private var activeAccent: Color {
        guard let item = activeItem else { return .accentColor }
        return accents[item.id] ?? .accentColor
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                ambientBackdrop

                if !items.isEmpty {
                    let slots = InfiniteCarouselMath.visibleSlots(around: position, radius: 3)
                    ZStack {
                        // Prevents window-background dragging from hijacking carousel drags.
                        CarouselInteractionSurface(
                            onScrollDelta: handleTrackpadScroll,
                            onScrollEnded: snapAfterTrackpadScroll
                        )

                        ForEach(Array(slots), id: \.self) { slot in
                            let index = InfiniteCarouselMath.wrappedIndex(slot, count: items.count)
                            let item = items[index]
                            let distance = Double(slot) - position
                            let xform = InfiniteCarouselMath.transform(distance: distance)

                            WelcomeCarouselCard(
                                item: item,
                                picture: pictures[item.id],
                                accent: accents[item.id] ?? .accentColor,
                                width: cardWidth,
                                height: cardHeight,
                                transform: xform,
                                isDragging: dragMoved
                            )
                            .id(slot)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: cardHeight + 34)
                    .contentShape(.rect)
                    .coordinateSpace(name: "welcomeCarouselStage")
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { stageSize = $0 }
                    .highPriorityGesture(dragGesture)
                    .onHover { hovering in
                        isHoveringCarousel = hovering
                    }

                    // Floating Liquid Glass previous / next chevron pills, clear of the outer cards.
                    HStack {
                        carouselArrow(symbol: "chevron.left", help: "Previous example (Left Arrow)") {
                            step(by: -1)
                        }
                        Spacer()
                        carouselArrow(symbol: "chevron.right", help: "Next example (Right Arrow)") {
                            step(by: 1)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .frame(height: cardHeight + 34)

            // Subtle infinite pagination indicator.
            if items.count > 1 {
                HStack(spacing: 5) {
                    let activeIndex = InfiniteCarouselMath.wrappedIndex(Int(position.rounded()), count: items.count)
                    ForEach(0..<items.count, id: \.self) { idx in
                        let isActive = idx == activeIndex
                        Button {
                            jump(to: idx)
                        } label: {
                            Capsule()
                                .fill(isActive ? AnyShapeStyle(activeAccent) : AnyShapeStyle(.primary.opacity(0.18)))
                                .frame(width: isActive ? 18 : 5, height: 5)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(items[idx].title)
                    }
                }
                .padding(.top, 2)
                .animation(.spring(response: 0.34, dampingFraction: 0.8), value: activeItem?.id)
            }

            // Active example title, summary, and actions — strictly centered on the stage axis.
            if let item = activeItem {
                activeMetadata(item)
                    .id(item.id)
                    .transition(.opacity.combined(with: .offset(y: 4)))
                    .animation(.easeOut(duration: 0.22), value: item.id)
                    .padding(.top, 2)
            }
        }
        // Gentle infinite auto-advance when idle, paused immediately on hover, drag, or typing.
        // `autoAdvancePaused` is part of the task's id: the closure keeps the view value it
        // started with, so reading the flag inside the loop would see a stale `false` and
        // advance while the person types (taking focus from the prompt). Pausing cancels it.
        .task(id: AutoAdvance(items: items.map(\.id), paused: autoAdvancePaused)) {
            guard !autoAdvancePaused else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4.8))
                guard !Task.isCancelled else { break }
                let recentlyInteracted = Date().timeIntervalSince(lastInteraction) < 4.0
                guard items.count > 1,
                      !isHoveringCarousel,
                      dragStartPosition == nil,
                      !recentlyInteracted
                else { continue }
                withAnimation(.spring(response: 0.72, dampingFraction: 0.86)) {
                    position = position.rounded() + 1
                }
            }
        }
    }

    private var ambientBackdrop: some View {
        ZStack {
            RadialGradient(
                colors: [
                    activeAccent.opacity(colorScheme == .dark ? 0.30 : 0.18),
                    activeAccent.opacity(colorScheme == .dark ? 0.08 : 0.04),
                    .clear,
                ],
                center: .center,
                startRadius: 16,
                endRadius: 270
            )
            .frame(width: 560, height: 340)
            .blur(radius: 36)
            .offset(y: -4)
            .animation(.easeInOut(duration: 0.55), value: activeItem?.id)
        }
        .allowsHitTesting(false)
    }

    private func activeMetadata(_ item: GalleryItem) -> some View {
        VStack(spacing: 6) {
            Text(item.section.rawValue.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(.tertiary)

            Text(item.title)
                .font(.system(size: 20, weight: .semibold))
                .multilineTextAlignment(.center)

            Text(item.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: 480, minHeight: 34, alignment: .top)

            HStack(spacing: 10) {
                Button {
                    onOpen(item)
                } label: {
                    Label("Open Example", systemImage: "arrow.up.forward.square")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)

                if showRemixAction {
                    Button {
                        onRemix(item)
                    } label: {
                        Label("Remix with AI", systemImage: "sparkles")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .help("Start an AI prompt using \(item.title) as the base")
                }
            }
            .padding(.top, 6)
        }
    }

    private func carouselArrow(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .glassEffect(.regular.interactive(), in: .circle)
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    func step(by delta: Int) {
        lastInteraction = Date()
        withAnimation(.spring(response: 0.44, dampingFraction: 0.82)) {
            position = position.rounded() + Double(delta)
        }
    }

    private func jump(to targetIndex: Int) {
        guard !items.isEmpty else { return }
        lastInteraction = Date()
        let currentSlot = Int(position.rounded())
        let currentIndex = InfiniteCarouselMath.wrappedIndex(currentSlot, count: items.count)
        let delta = InfiniteCarouselMath.shortestStep(from: currentIndex, to: targetIndex, count: items.count)
        withAnimation(.spring(response: 0.46, dampingFraction: 0.82)) {
            position = Double(currentSlot + delta)
        }
    }

    private func handleCardTap(slot: Int, item: GalleryItem, isCentered: Bool) {
        lastInteraction = Date()
        if isCentered {
            onOpen(item)
        } else {
            withAnimation(.spring(response: 0.46, dampingFraction: 0.82)) {
                position = Double(slot)
            }
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("welcomeCarouselStage"))
            .onChanged { value in
                lastInteraction = Date()
                if dragStartPosition == nil {
                    dragStartPosition = position
                    dragMoved = false
                }
                if !dragMoved, hypot(value.translation.width, value.translation.height) >= 4 {
                    dragMoved = true
                }
                guard dragMoved, let start = dragStartPosition else { return }
                let deltaCards = -Double(value.translation.width) / 154.0
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    position = start + deltaCards
                }
            }
            .onEnded { value in
                lastInteraction = Date()
                let start = dragStartPosition ?? position
                let wasDrag = dragMoved
                dragStartPosition = nil
                dragMoved = false

                if wasDrag {
                    let deltaCards = -Double(value.translation.width) / 154.0
                    let predictedExtra = -Double(value.predictedEndTranslation.width - value.translation.width) / 260.0
                    let target = InfiniteCarouselMath.snappedPosition(from: start + deltaCards, velocityDelta: predictedExtra)
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                        position = target
                    }
                } else if !items.isEmpty,
                          let slot = InfiniteCarouselMath.hitSlot(
                              at: value.startLocation,
                              in: stageSize,
                              position: start,
                              cardWidth: cardWidth,
                              cardHeight: cardHeight
                          ) {
                    let index = InfiniteCarouselMath.wrappedIndex(slot, count: items.count)
                    let isCentered = abs(Double(slot) - start) < 0.35
                    handleCardTap(slot: slot, item: items[index], isCentered: isCentered)
                }
            }
    }

    private func handleTrackpadScroll(_ deltaX: CGFloat) {
        lastInteraction = Date()
        scrollSnapTask?.cancel()
        // Natural scrolling: swiping fingers left (negative deltaX) advances forward.
        let cardDelta = -Double(deltaX) / 190.0
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            position += cardDelta
        }
        scrollSnapTask = Task {
            try? await Task.sleep(for: .milliseconds(130))
            guard !Task.isCancelled else { return }
            snapAfterTrackpadScroll()
        }
    }

    private func snapAfterTrackpadScroll() {
        scrollSnapTask?.cancel()
        withAnimation(.spring(response: 0.40, dampingFraction: 0.84)) {
            position = position.rounded()
        }
    }
}

/// One iPhone-framed prototype card in the 3D carousel with hover lift and specular rim.
private struct WelcomeCarouselCard: View {
    let item: GalleryItem
    let picture: NSImage?
    let accent: Color
    let width: CGFloat
    let height: CGFloat
    let transform: InfiniteCarouselMath.CardTransform
    let isDragging: Bool

    @State private var isHovering = false

    private var cornerRadius: CGFloat { 22 }
    private var lifted: Bool { !isDragging && isHovering && transform.isCentered }

    var body: some View {
        ZStack {
            Group {
                if let picture {
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(.quaternary)
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            // Subtle specular top-left rim sheen for a crisp glass-bezel finish.
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(transform.isCentered ? 0.55 : 0.25),
                                .white.opacity(0.08),
                                .black.opacity(0.18),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: transform.isCentered ? 1.25 : 0.85
                    )
            }
            .shadow(
                color: .black.opacity(transform.isCentered ? 0.30 : 0.16),
                radius: transform.isCentered ? (lifted ? 26 : 20) : 10,
                y: transform.isCentered ? (lifted ? 14 : 11) : 6
            )
            .shadow(
                color: transform.isCentered ? accent.opacity(lifted ? 0.32 : 0.18) : .clear,
                radius: 22,
                y: 4
            )
        }
        .contentShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .scaleEffect(transform.scale * (lifted ? 1.03 : 1.0))
        .rotation3DEffect(
            .degrees(transform.rotationDegrees),
            axis: (x: 0, y: 1, z: 0),
            perspective: 0.52
        )
        .offset(x: transform.xOffset, y: transform.yOffset + (lifted ? -4 : 0))
        .opacity(transform.opacity)
        .blur(radius: transform.blurRadius)
        .zIndex(transform.zIndex)
        .onHover { hovering in
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                isHovering = hovering
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(item.title). \(item.summary)")
        .accessibilityAddTraits(.isButton)
        .help(transform.isCentered ? "Click to open a copy of \(item.title), or drag to browse" : "Click to center \(item.title), or drag to browse")
    }
}

/// Keeps AppKit from moving the window when dragging inside the carousel stage, and
/// captures horizontal two-finger trackpad scroll gestures over the stage.
private struct CarouselInteractionSurface: NSViewRepresentable {
    let onScrollDelta: (CGFloat) -> Void
    let onScrollEnded: () -> Void

    private final class NonMovableView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onScrollDelta: onScrollDelta, onScrollEnded: onScrollEnded)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NonMovableView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onScrollDelta = onScrollDelta
        context.coordinator.onScrollEnded = onScrollEnded
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor final class Coordinator {
        var onScrollDelta: (CGFloat) -> Void
        var onScrollEnded: () -> Void
        private weak var view: NSView?
        private var monitor: Any?

        init(onScrollDelta: @escaping (CGFloat) -> Void, onScrollEnded: @escaping () -> Void) {
            self.onScrollDelta = onScrollDelta
            self.onScrollEnded = onScrollEnded
        }

        func attach(to view: NSView) {
            self.view = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let view = self.view, let window = view.window, event.window === window else {
                    return event
                }
                let point = view.convert(event.locationInWindow, from: nil)
                guard view.bounds.contains(point) else { return event }
                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY
                // Only handle primarily horizontal swipes or Shift-scroll.
                let horizontal = abs(dx) >= abs(dy) && abs(dx) > 0.25
                if horizontal {
                    let scaled = event.hasPreciseScrollingDeltas ? dx : dx * 18
                    self.onScrollDelta(scaled)
                    if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended {
                        self.onScrollEnded()
                    }
                    return nil
                }
                if event.phase == .ended || event.momentumPhase == .ended {
                    self.onScrollEnded()
                }
                return event
            }
        }

        func detach() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        isolated deinit {
            detach()
        }
    }
}
