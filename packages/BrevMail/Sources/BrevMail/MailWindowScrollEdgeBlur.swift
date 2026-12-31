/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

#if os(macOS)
import AppKit
import OSLog
#endif
import BrevDesign
import BrevThemes
import SwiftUI

/// Policy for native iOS 26+ soft scroll-edge blur on core scrolling surfaces.
enum IOSScrollEdgeEffectPolicy {
    /// Uses `.soft` whenever Reduce Transparency is off, and falls back to
    /// `.automatic` while keeping a single structural view identity when on.
    static func usesSoftStyle(reduceTransparency: Bool) -> Bool {
        !reduceTransparency
    }
}

extension View {
    /// Applies the native iOS 26+ soft scroll-edge effect while keeping a
    /// single structural view identity across Reduce Transparency toggles.
    /// No-op on macOS and on iOS < 26.
    @ViewBuilder
    func brevIOSSoftScrollEdge(edges: Edge.Set = .vertical) -> some View {
        #if os(iOS) && compiler(>=6.2)
        modifier(IOSSoftScrollEdgeModifier(edges: edges))
        #else
        self
        #endif
    }

    /// Lets scrolling content reach the window edge beneath a blurred toolbar.
    @ViewBuilder
    func mailToolbarScrollUnder() -> some View {
        #if os(macOS)
        modifier(MailToolbarScrollUnderModifier())
        #else
        self
        #endif
    }

    /// Mounts the scroll edge blur band at the top of one split-view pane.
    ///
    /// Per pane, not once across the whole split view: a single full-width
    /// band backdrop-samples the split divider along with the content, which
    /// blurred away the divider's top `bandHeight` points. Scoped to a pane,
    /// the backdrop samples only that pane's rows and the divider pixel
    /// column between panes stays crisp. No-op off macOS.
    @ViewBuilder
    func brevMailPaneScrollEdgeBlur() -> some View {
        #if os(macOS)
        overlay(alignment: .top) {
            MailWindowScrollEdgeBlur()
                .frame(height: MailScrollEdgeBlurView.bandHeight)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .ignoresSafeArea(edges: .top)
        }
        #else
        self
        #endif
    }
}

extension View {
    /// Reserves space for list controls while allowing rows to scroll beneath them.
    @ViewBuilder
    func mailListHeader(@ViewBuilder content: () -> some View) -> some View {
        #if os(macOS)
        modifier(MailListHeaderModifier(header: content()))
        #else
        VStack(spacing: 0) {
            content()
            self
        }
        #endif
    }
}

#if os(iOS) && compiler(>=6.2)
private struct IOSSoftScrollEdgeModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let edges: Edge.Set

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(
                IOSScrollEdgeEffectPolicy.usesSoftStyle(reduceTransparency: reduceTransparency)
                    ? .soft
                    : .automatic,
                for: edges
            )
        } else {
            content
        }
    }
}
#endif

#if os(macOS)
private struct MailToolbarScrollUnderModifier: ViewModifier {
    private struct ToolbarEdge: Equatable {
        let inset: CGFloat
        let top: CGFloat
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var toolbarHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            // Expand only the top clipping boundary, not the footer or dividers.
            .padding(.top, toolbarHeight)
            .clipped()
            .padding(.top, -toolbarHeight)
            .overlay(alignment: .top) {
                if toolbarHeight > 0 {
                    Group {
                        if reduceTransparency {
                            theme.bgPrimary.color
                        } else {
                            // Blur only: a theme-colored gradient paints the top
                            // toolbar band a different colour from translucent panes
                            // (especially over bright backgrounds) and smudges light
                            // HTML emails scrolling beneath the toolbar.
                            MailWindowScrollEdgeBlur(fade: .bottom)
                        }
                    }
                    .frame(height: toolbarHeight)
                    .offset(y: -toolbarHeight)
                    .allowsHitTesting(false)
                }
            }
            // The position is part of the value. While a column is being built, its inset
            // can rise and fall back in one update, and the way back was lost: the band
            // then stayed over the search field above the list.
            .onGeometryChange(for: ToolbarEdge.self) { proxy in
                ToolbarEdge(inset: max(0, proxy.safeAreaInsets.top), top: proxy.frame(in: .global).minY)
            } action: { edge in
                toolbarHeight = edge.inset
            }
    }
}

private struct MailListHeaderModifier<Header: View>: ViewModifier {
    @Environment(\.brevTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let header: Header

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                header
                    .frame(maxWidth: .infinity)
                    .background {
                        if reduceTransparency {
                            theme.bgPrimary.color
                                .allowsHitTesting(false)
                        } else {
                            MailWindowScrollEdgeBlur(fade: .none)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .mailToolbarScrollUnder()
    }
}

/// A list's heading, with the count the window keeps or, without one, the count the list knows.
struct MailListPaneTitle: View {
    let title: String
    let context: String?
    let count: MailListUnreadCount?
    let fallback: Int?

    var body: some View {
        MailListTitle(title: title, context: context, unreadCount: count == nil ? fallback : count?.value)
    }
}

struct MailListTitle: View {
    @BrevPreference(MailboxViewPreferenceKey.listDensity) private var density = MailboxListDensity.platformDefault
    @Environment(\.brevTheme) private var theme
    let title: String
    let context: String?
    /// The folder's unread count; nil or zero shows none (#306).
    var unreadCount: Int?

    var inToolbar = false

    private var heading: some View {
        let type = MailListTypography(density: density)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                Text(verbatim: title)
                    .brevFont(.title, desktopSize: type.title)
                    .fontWeight(type.isCompact ? .semibold : .bold)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                if let unreadCount, unreadCount > 0 {
                    Text(unreadCount, format: .number)
                        .brevFont(.body, desktopSize: type.titleCount)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize()
                }
            }
            if let context, !context.isEmpty {
                Text(verbatim: context)
                    .brevFont(.callout, desktopSize: type.context)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(MailRootMessageListTitlePolicy.subtitle(context: context, unreadCount: unreadCount) ?? "")
        .accessibilityAddTraits(.isHeader)
    }

    var body: some View {
        if inToolbar {
            heading.frame(maxWidth: 220, alignment: .leading)
        } else {
            heading
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.xs)
        }
    }
}

/// Mail's soft scroll edge: rows dissolve into a progressive blur as they
/// scroll under the toolbar band, instead of being cut off at a hard line.
///
/// Blur only — no material, no wash, no lens, no hover behaviour. The band is
/// a within-window `NSVisualEffectView` reduced to its raw backdrop: the
/// material's tint sublayers are hidden and the backdrop's filter chain is cut
/// down to the gaussian blur alone, so what remains is a blurred copy of
/// exactly the content beneath, at the content's own colours. A gradient
/// alpha mask crossfades that copy into the live content by the bottom of the
/// band, which is luminance-neutral because a blurred copy has the same
/// average brightness as its source. If a future macOS reshapes the
/// material's layer tree, the reduction degrades to hiding the whole strip —
/// never to showing the stock material.
///
/// Approaches that do NOT deliver this, verified on the running build so
/// nobody retries them: Liquid Glass (`glassEffect(.clear)`) blurs but adds
/// the material's lens and sheen, which reads as a brightness gradient over
/// themed panes; the macOS 26.1 titlebar scroll edge effect hover-gates and
/// colour-washes; re-rendering a `cacheDisplay` snapshot through
/// `CIMaskedVariableBlur` cannot match the screen because the snapshot misses
/// the window-server vibrancy under translucent panes; AppKit views injected
/// as siblings into `window.contentView` never composite at all; and SwiftUI
/// `scrollEdgeEffectStyle(.soft)` never engages with this window's chrome.
/// Which edge of the scroll-edge blur band fades smoothly to clear.
enum MailScrollEdgeBlurFade: Equatable {
    /// Full blur at the top, fading smoothly to clear at the bottom (top toolbar band).
    case bottom
    /// Clear at the top, fading smoothly to full blur at the bottom (bottom floating bar).
    case top
    /// Uniform blur across the entire band (sticky headers behind controls).
    case none
}

struct MailWindowScrollEdgeBlur: NSViewRepresentable {
    var fade: MailScrollEdgeBlurFade = .bottom

    func makeNSView(context: Context) -> MailScrollEdgeBlurView {
        let view = MailScrollEdgeBlurView()
        view.setFade(fade)
        return view
    }

    func updateNSView(_ nsView: MailScrollEdgeBlurView, context: Context) {
        nsView.setFade(fade)
    }
}

/// Budget for the self-scheduled reduction retries a single trigger may
/// spend while waiting for the material's layer tree to materialize.
struct MailScrollEdgeBlurRetryState {
    /// Total reduction attempts allowed per trigger, the first one included.
    static let maxAttempts = 5

    private var attemptsMade = 0

    /// Records a failed attempt; returns whether another retry is allowed.
    mutating func noteAttemptFailed() -> Bool {
        attemptsMade += 1
        return attemptsMade < Self.maxAttempts
    }

    mutating func reset() {
        attemptsMade = 0
    }
}

/// The blurred band: a tint-stripped within-window backdrop under a gradient
/// alpha mask.
final class MailScrollEdgeBlurView: NSView {
    /// Height of the band content visibly scrolls under.
    static let bandHeight: CGFloat = 52
    /// Fraction of the band, from the anchored edge, at full strength before the fade.
    private static let fadeStart: CGFloat = 0.35
    /// Gaussian radius. Small on purpose: a large radius drags distant bright
    /// rows into the band, which reads as a glow.
    private static let blurRadius: CGFloat = 10

    private let effectView = NSVisualEffectView()
    private var fade: MailScrollEdgeBlurFade = .bottom

    func setFade(_ newFade: MailScrollEdgeBlurFade) {
        guard fade != newFade else { return }
        fade = newFade
        effectView.maskImage = Self.maskImage(for: newFade)
    }

    func setFadesAtBottom(_ fades: Bool) {
        setFade(fades ? .bottom : .none)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Stay hidden until the stock material's tint sublayers are stripped so
        // an unreduced `.fullScreenUI` band never flashes dark on mount.
        isHidden = true

        effectView.blendingMode = .withinWindow
        effectView.material = .fullScreenUI
        effectView.state = .active
        effectView.autoresizingMask = [.width, .height]
        effectView.frame = bounds
        addSubview(effectView)

        // A CALayer mask on an ancestor of a backdrop layer is ignored, so
        // the fade goes through the effect view's own maskImage, which the
        // material machinery applies to the backdrop itself. The image is
        // resizable with fixed cap insets so AppKit does not re-request it on
        // every resize.
        effectView.maskImage = Self.maskImage(for: fade)
    }

    /// A 1pt-wide gradient strip: opaque from the top through `fadeStart`,
    /// fading to clear at the bottom of the band.
    private static let cachedBottomFadeMaskImage: NSImage = {
        let size = NSSize(width: 1, height: bandHeight)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let gradient = NSGradient(
                colorsAndLocations:
                (.black, 0),
                (.black, fadeStart),
                (.black.withAlphaComponent(0), 1)
            ) else { return false }
            gradient.draw(in: rect, angle: 90)
            return true
        }
        image.resizingMode = .stretch
        return image
    }()

    /// A 1pt-wide gradient strip: clear at the top, fading to opaque at the
    /// bottom of the band for floating bottom docks.
    private static let cachedTopFadeMaskImage: NSImage = {
        let size = NSSize(width: 1, height: bandHeight)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let gradient = NSGradient(
                colorsAndLocations:
                (.black.withAlphaComponent(0), 0),
                (.black, 1 - fadeStart),
                (.black, 1)
            ) else { return false }
            gradient.draw(in: rect, angle: 90)
            return true
        }
        image.resizingMode = .stretch
        return image
    }()

    private static func maskImage(for fade: MailScrollEdgeBlurFade) -> NSImage? {
        switch fade {
        case .bottom: cachedBottomFadeMaskImage
        case .top: cachedTopFadeMaskImage
        case .none: nil
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Purely decorative — clicks belong to the content underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hasReducedBackdrop = false
        reducedRootLayer = nil
        reducedBackdropLayer = nil
        scheduleReduction()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // Appearance changes rebuild the material's layers; re-reduce.
        hasReducedBackdrop = false
        reducedRootLayer = nil
        reducedBackdropLayer = nil
        scheduleReduction()
    }

    override func layout() {
        super.layout()
        // Avoid re-walking the CALayer tree and mutating filters on every layout
        // pass once the backdrop is already reduced, while still detecting if
        // AppKit replaces or resets the descendant backdrop layer on resize.
        let backdropIntact = reducedBackdropLayer?.superlayer != nil
            && (reducedBackdropLayer?.filters?.count ?? 0) == 1
        if !hasReducedBackdrop || reducedRootLayer !== effectView.layer || !backdropIntact {
            scheduleReduction()
        }
    }

    private static let logger = Logger(
        subsystem: "eu.brevmail.brev",
        category: "ScrollEdgeBlur"
    )
    /// Delay between self-scheduled reduction retries while the material's
    /// layer tree is still building.
    private static let retryDelay: DispatchTimeInterval = .milliseconds(100)

    private var retryState = MailScrollEdgeBlurRetryState()
    private var hasLoggedActiveOutcome = false
    private var hasReducedBackdrop = false
    private weak var reducedRootLayer: CALayer?
    private weak var reducedBackdropLayer: CALayer?
    private var isReductionScheduled = false

    /// The material builds its layer tree lazily, after it joins a window, so
    /// reduction runs on the next turn, coalesced per trigger.
    private func scheduleReduction() {
        guard window != nil else { return }
        retryState.reset()
        guard !isReductionScheduled else { return }
        isReductionScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isReductionScheduled = false
            reduceToBareBackdrop()
        }
    }

    /// Hides every part of the material except its backdrop, and cuts the
    /// backdrop's filters down to the gaussian blur at the design radius.
    /// The layer names here are Core Animation internals; if they ever stop
    /// matching, the strip hides itself rather than show the stock material.
    ///
    /// A missing backdrop is retried on a short ladder before giving up:
    /// under optimized builds the material can materialize its layers after
    /// the first post-join turn, and without an external trigger a one-shot
    /// check would hide the band permanently. Exhausting the ladder logs the
    /// fail-closed outcome so a silent visual regression stays diagnosable.
    private func reduceToBareBackdrop() {
        guard window != nil else { return }
        guard let root = effectView.layer else {
            failReductionAttempt(reason: "effect view has no layer")
            return
        }
        var foundBackdrop = false
        var activeBackdropLayer: CALayer?
        Self.walk(root) { layer in
            let isBackdrop = String(describing: type(of: layer)).contains("Backdrop")
            if isBackdrop {
                foundBackdrop = true
                if let filters = layer.filters {
                    let gaussian = filters.filter {
                        String(describing: $0).contains("gaussianBlur")
                    }
                    if gaussian.isEmpty {
                        foundBackdrop = false
                    } else {
                        layer.filters = gaussian
                        layer.setValue(
                            Self.blurRadius,
                            forKeyPath: "filters.gaussianBlur.inputRadius"
                        )
                        activeBackdropLayer = layer
                    }
                } else {
                    activeBackdropLayer = layer
                }
            } else if (layer.sublayers ?? []).isEmpty, layer !== root {
                layer.isHidden = true
            }
            return !isBackdrop
        }
        if foundBackdrop {
            retryState.reset()
            hasReducedBackdrop = true
            reducedRootLayer = root
            reducedBackdropLayer = activeBackdropLayer
            isHidden = false
            // One notice per band instance: reading "active" (or the
            // fail-closed error) from the unified log is the only way to
            // tell a working band from a never-mounted one on a release
            // install, where nothing else records that this decorative
            // strip resolved.
            if !hasLoggedActiveOutcome {
                hasLoggedActiveOutcome = true
                // Captured outside the log macro's autoclosure: the release
                // compiler requires explicit self there, and SwiftFormat
                // strips the explicit self right back out.
                let paneWidth = bounds.width
                Self.logger.notice(
                    "Scroll edge blur active in \(paneWidth, format: .fixed(precision: 0), privacy: .public)pt pane"
                )
            }
        } else {
            failReductionAttempt(reason: "no backdrop layer with a gaussian blur filter")
        }
    }

    /// Fail closed for this attempt, retry while the ladder has budget, and
    /// log once when it runs out.
    private func failReductionAttempt(reason: StaticString) {
        isHidden = true
        if retryState.noteAttemptFailed() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in
                self?.reduceToBareBackdrop()
            }
        } else {
            Self.logger.error(
                "Scroll edge blur disabled after \(MailScrollEdgeBlurRetryState.maxAttempts) attempts: \(reason)"
            )
        }
    }

    /// Depth-first walk; the closure returns whether to descend further.
    private static func walk(_ layer: CALayer, _ visit: (CALayer) -> Bool) {
        guard visit(layer) else { return }
        for sub in layer.sublayers ?? [] {
            walk(sub, visit)
        }
    }
}
#endif
