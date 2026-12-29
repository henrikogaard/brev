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

import BrevDesign
import BrevThemes
import CoreGraphics
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Orientation of a display division (such as a foldable hinge) inside a container.
enum MailPaneDivisionOrientation: Equatable, Sendable {
    case vertical
    case horizontal
}

/// Normalized division geometry in a container's coordinate space.
struct MailPaneDivisionGeometry: Equatable, Sendable {
    let frame: CGRect
    let orientation: MailPaneDivisionOrientation
    /// Only an inactive horizontal division can show a continuous portrait canvas.
    var drawerWidth: CGFloat?
}

/// Rounded geometry snapshot published by `HingeDivisionRegionObserver`.
struct HingeDivisionObservation: Equatable, Sendable {
    let containerSize: CGSize
    let divisionRect: CGRect?
    var isFlatPortrait = false

    static let empty = HingeDivisionObservation(containerSize: .zero, divisionRect: nil)

    /// Connected organizers and setup must use the same window coordinates.
    var organizerDivision: MailPaneDivisionGeometry? {
        var division = MailPaneHingeLayoutPolicy.normalizedContainerDivision(
            in: containerSize, divisionRect: divisionRect
        )
        if isFlatPortrait {
            division?.drawerWidth = min(420, max(320, (containerSize.width * 0.6).rounded()))
        }
        return division
    }

    /// Keep setup copy and its button in the first pane without assuming a device width.
    var organizerSetupInsets: EdgeInsets {
        var insets = EdgeInsets()
        guard !isFlatPortrait, let division = organizerDivision else { return insets }
        switch division.orientation {
        case .vertical: insets.trailing = containerSize.width - division.frame.minX
        case .horizontal: insets.bottom = containerSize.height - division.frame.minY
        }
        return insets
    }
}

/// Clearances applied to the reader pane so headers, body copy, and inline reply
/// controls never straddle a foldable display hinge (#384).
struct MailPaneReaderHingeInsets: Equatable, Sendable {
    let leading: CGFloat
    let trailing: CGFloat
    /// Vertical range (`minY ... maxY`) occupied by an active horizontal hinge
    /// in the reader pane's coordinate space, when present.
    let horizontalDivisionBand: ClosedRange<CGFloat>?

    static let none = MailPaneReaderHingeInsets(
        leading: 0,
        trailing: 0,
        horizontalDivisionBand: nil
    )
}

/// Split geometry for a stacked top-list / bottom-reader layout across a
/// horizontal display hinge.
struct MailPaneHorizontalHingeSplit: Equatable, Sendable {
    let topPaneHeight: CGFloat
    let hingeGap: CGFloat
}

/// Pure, unit-testable layout policy that aligns Brev's split columns and
/// reader chrome to active display division regions (such as iPhone Duo's
/// physical hinge) without disturbing non-foldable iPad, iPhone, or macOS
/// metrics (#384).
enum MailPaneHingeLayoutPolicy {
    /// Minimum usable pane span retained on either side of a hinge split.
    static let minimumUsableHalfSpan: CGFloat = 240

    /// Classify the fold in the window's safe area. The keyboard changes the
    /// height proposed to the reader, but never moves the physical division.
    static func workspaceObservation(
        windowSafeArea: CGRect, windowDivisionRect: CGRect, isActive: Bool = true
    ) -> HingeDivisionObservation {
        var observation = roundedObservation(
            containerSize: windowSafeArea.size,
            divisionRect: windowDivisionRect.offsetBy(dx: -windowSafeArea.minX, dy: -windowSafeArea.minY)
        )
        guard !isActive, let division = observation.organizerDivision else { return observation }
        if division.orientation == .horizontal {
            observation.isFlatPortrait = true
            return observation
        }

        // On a flat display the crease identifies the two-pane workspace, but
        // doesn't obstruct the reader. Share one divider across all four modes.
        let size = observation.containerSize
        let listWidth = min(400, max(min(320, size.width / 2), floor(size.width * 0.45)))
        return HingeDivisionObservation(
            containerSize: size,
            divisionRect: CGRect(x: listWidth, y: 0, width: 0, height: size.height)
        )
    }

    /// Rounds container dimensions and an optional division rect to half-point
    /// increments so sub-pixel layout jitter cannot cause SwiftUI update loops.
    static func roundedObservation(
        containerSize: CGSize,
        divisionRect: CGRect?
    ) -> HingeDivisionObservation {
        let roundedSize = CGSize(
            width: roundHalfPoint(max(0, containerSize.width)),
            height: roundHalfPoint(max(0, containerSize.height))
        )
        let roundedRect = divisionRect.flatMap { rect -> CGRect? in
            guard !rect.isNull, !rect.isInfinite, rect.width > 0 || rect.height > 0 else {
                return nil
            }
            return CGRect(
                x: roundHalfPoint(rect.origin.x),
                y: roundHalfPoint(rect.origin.y),
                width: roundHalfPoint(max(0, rect.size.width)),
                height: roundHalfPoint(max(0, rect.size.height))
            )
        }
        return HingeDivisionObservation(containerSize: roundedSize, divisionRect: roundedRect)
    }

    /// Selects the dominant active division rect intersecting `containerSize`.
    static func primaryDivisionRect(
        from candidates: [CGRect],
        in containerSize: CGSize
    ) -> CGRect? {
        guard containerSize.width > 0, containerSize.height > 0 else { return nil }
        return candidates
            .compactMap { clampedDivisionRect($0, in: containerSize) }
            .filter { rect in
                let spansVertical = rect.height >= containerSize.height * 0.5
                    && rect.maxX > 0.5 && rect.minX < containerSize.width - 0.5
                let spansHorizontal = rect.width >= containerSize.width * 0.5
                    && rect.maxY > 0.5 && rect.minY < containerSize.height - 0.5
                return spansVertical || spansHorizontal
            }
            .max { lhs, rhs in
                max(lhs.width, lhs.height) < max(rhs.width, rhs.height)
            }
    }

    /// Normalizes a division rect that bisects a root container into two panes.
    static func normalizedContainerDivision(
        in containerSize: CGSize,
        divisionRect: CGRect?
    ) -> MailPaneDivisionGeometry? {
        guard containerSize.width > 0,
              containerSize.height > 0,
              let raw = divisionRect,
              let clamped = clampedDivisionRect(raw, in: containerSize)
        else {
            return nil
        }

        if clamped.height >= clamped.width {
            guard clamped.height >= containerSize.height * 0.5,
                  clamped.minX >= minimumUsableHalfSpan,
                  containerSize.width - clamped.maxX >= minimumUsableHalfSpan
            else {
                return nil
            }
            return MailPaneDivisionGeometry(frame: clamped, orientation: .vertical)
        }

        guard clamped.width >= containerSize.width * 0.5,
              clamped.minY >= minimumUsableHalfSpan,
              containerSize.height - clamped.maxY >= minimumUsableHalfSpan
        else {
            return nil
        }
        return MailPaneDivisionGeometry(frame: clamped, orientation: .horizontal)
    }

    /// Only snap the message-list column to the vertical hinge centerline when
    /// the folder sidebar is not shown alongside it (`.doubleColumn` /
    /// `.automatic`). In `.all` three-column mode, the sidebar (~250 pt) already
    /// occupies the leading side of the container, so sizing the message list to
    /// root `midX` (~475 pt) would push the reader split past X=725 instead of
    /// aligning with the hinge.
    static func snapsMessageListToVerticalHinge(
        splitViewVisibility: NavigationSplitViewVisibility
    ) -> Bool {
        splitViewVisibility != .all
    }

    /// Resolves the message-list split-view column width, snapping to an active
    /// vertical hinge on unfolded regular-width foldables in two-column layouts
    /// while keeping three-column (`.all`), iPad, compact iPhone, and macOS
    /// bounds unchanged.
    static func messageListColumnWidth(
        platform: MailPanePlatform,
        containerSize: CGSize,
        divisionRect: CGRect?,
        splitViewVisibility: NavigationSplitViewVisibility = .doubleColumn
    ) -> MailPaneColumnWidth? {
        guard let base = MailPaneColumnWidthPolicy.messageList(platform: platform) else {
            return nil
        }
        guard platform == .iPad,
              snapsMessageListToVerticalHinge(splitViewVisibility: splitViewVisibility)
        else { return base }
        guard let division = normalizedContainerDivision(in: containerSize, divisionRect: divisionRect),
              division.orientation == .vertical else {
            // A narrow regular-width scene still needs room for the reader and reply controls.
            let available = containerSize.width
            guard available > 0, available < base.ideal + 420 else { return base }
            let maximum = max(base.minimum, available - 360)
            return MailPaneColumnWidth(
                minimum: base.minimum,
                ideal: max(base.minimum, available - 420),
                maximum: maximum
            )
        }

        // Align the split divider directly to the vertical hinge centerline so
        // the message list fills the leading display half and the reader starts
        // on the trailing half without straddling the hinge.
        let idealSplitX = floor(division.frame.midX)
        let minimum = max(base.minimum, floor(division.frame.minX))
        let ideal = max(minimum, idealSplitX)
        let maximum = max(ideal, ceil(division.frame.maxX))
        return MailPaneColumnWidth(minimum: minimum, ideal: ideal, maximum: maximum)
    }

    /// Trailing clearance inside the message-list pane when its split divider
    /// sits on a vertical hinge centerline so trailing timestamps/controls stay
    /// left of `divisionRect.minX`.
    static func messageListTrailingClearance(
        containerSize: CGSize,
        divisionRect: CGRect?,
        splitViewVisibility: NavigationSplitViewVisibility = .doubleColumn
    ) -> CGFloat {
        guard snapsMessageListToVerticalHinge(splitViewVisibility: splitViewVisibility),
              let division = normalizedContainerDivision(in: containerSize, divisionRect: divisionRect),
              division.orientation == .vertical
        else {
            return 0
        }
        let halfBand = max(0, ceil(division.frame.midX - division.frame.minX))
        return min(halfBand, 40)
    }

    /// Preferred supplementary-column fraction (`0.0 ... 0.5`) for UIKit's
    /// `UISplitViewController` when tiling list + reader across a vertical hinge.
    static func splitViewSupplementaryFraction(
        containerSize: CGSize,
        divisionRect: CGRect?,
        splitViewVisibility: NavigationSplitViewVisibility = .doubleColumn
    ) -> CGFloat? {
        guard snapsMessageListToVerticalHinge(splitViewVisibility: splitViewVisibility),
              let division = normalizedContainerDivision(in: containerSize, divisionRect: divisionRect),
              division.orientation == .vertical,
              containerSize.width > 0
        else {
            return nil
        }
        return min(0.5, max(0.3, division.frame.midX / containerSize.width))
    }

    /// Computes leading/trailing padding and any intersecting horizontal hinge
    /// band for the reader pane in the reader pane's own coordinate space.
    static func readerInsets(
        readerSize: CGSize,
        localDivisionRect: CGRect?
    ) -> MailPaneReaderHingeInsets {
        guard readerSize.width > 0,
              readerSize.height > 0,
              let raw = localDivisionRect,
              let clamped = clampedDivisionRect(raw, in: readerSize)
        else {
            return .none
        }

        if clamped.height >= clamped.width {
            guard clamped.height >= readerSize.height * 0.5,
                  clamped.maxX > 0.5,
                  clamped.minX < readerSize.width - 0.5
            else {
                return .none
            }

            let maxSafeInset = max(0, readerSize.width - minimumUsableHalfSpan)
            let leadingSpan = clamped.minX
            let trailingSpan = readerSize.width - clamped.maxX
            if leadingSpan <= trailingSpan {
                let leading = min(ceil(clamped.maxX), maxSafeInset)
                return MailPaneReaderHingeInsets(
                    leading: leading,
                    trailing: 0,
                    horizontalDivisionBand: nil
                )
            }
            let trailing = min(ceil(readerSize.width - clamped.minX), maxSafeInset)
            return MailPaneReaderHingeInsets(
                leading: 0,
                trailing: trailing,
                horizontalDivisionBand: nil
            )
        }

        guard clamped.width >= readerSize.width * 0.5,
              clamped.maxY > 0.5,
              clamped.minY < readerSize.height - 0.5
        else {
            return .none
        }
        return MailPaneReaderHingeInsets(
            leading: 0,
            trailing: 0,
            horizontalDivisionBand: clamped.minY ... clamped.maxY
        )
    }

    /// Resolves top/bottom heights for the stacked reading pane when a
    /// horizontal hinge bisects the container.
    static func bottomStackSplit(
        containerSize: CGSize,
        divisionRect: CGRect?
    ) -> MailPaneHorizontalHingeSplit? {
        guard let division = normalizedContainerDivision(in: containerSize, divisionRect: divisionRect),
              division.orientation == .horizontal
        else {
            return nil
        }
        return MailPaneHorizontalHingeSplit(
            topPaneHeight: floor(division.frame.minY),
            hingeGap: ceil(division.frame.height)
        )
    }

    /// Computes the frame of a bottom-anchored quick-reply bar within the reader
    /// pane and checks whether it stays clear of a horizontal hinge band.
    static func bottomAnchoredQuickReplyFrame(
        in readerSize: CGSize,
        barHeight: CGFloat,
        bottomSafeArea: CGFloat
    ) -> CGRect {
        let clampedHeight = max(0, barHeight)
        let originY = max(0, readerSize.height - max(0, bottomSafeArea) - clampedHeight)
        return CGRect(x: 0, y: originY, width: max(0, readerSize.width), height: clampedHeight)
    }

    /// Returns `true` when `frame` does not intersect `horizontalDivisionBand`.
    static func clearsHorizontalHinge(
        _ frame: CGRect,
        band: ClosedRange<CGFloat>?
    ) -> Bool {
        guard let band else { return true }
        return frame.maxY <= band.lowerBound || frame.minY >= band.upperBound
    }

    /// Manual clamp that preserves 0-width or 0-height hairline division rects
    /// (unlike `CGRect.intersection`, which collapses zero-area rects to `.null`).
    private static func clampedDivisionRect(
        _ raw: CGRect,
        in containerSize: CGSize
    ) -> CGRect? {
        guard !raw.isNull,
              !raw.isInfinite,
              raw.width > 0 || raw.height > 0,
              raw.maxX >= 0,
              raw.minX <= containerSize.width,
              raw.maxY >= 0,
              raw.minY <= containerSize.height
        else {
            return nil
        }
        let minX = max(0, min(raw.minX, containerSize.width))
        let maxX = max(0, min(raw.maxX, containerSize.width))
        let minY = max(0, min(raw.minY, containerSize.height))
        let maxY = max(0, min(raw.maxY, containerSize.height))
        let clamped = CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
        guard clamped.width > 0 || clamped.height > 0 else { return nil }
        return clamped
    }

    private static func roundHalfPoint(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }
}

private struct MailPaneReaderHingeInsetsKey: EnvironmentKey {
    static let defaultValue: MailPaneReaderHingeInsets = .none
}

extension EnvironmentValues {
    /// The unfolded workspace already shows the selected conversation on its other half.
    @Entry var mailListHasUnfoldedReader = false

    /// Hinge clearance insets for the active reader pane.
    var mailPaneReaderHingeInsets: MailPaneReaderHingeInsets {
        get { self[MailPaneReaderHingeInsetsKey.self] }
        set { self[MailPaneReaderHingeInsetsKey.self] = newValue }
    }
}

#if os(iOS)
/// The portrait list gets the full drawer width for its account and unread count.
struct MailDrawerHeading: View {
    @Environment(\.brevTheme) private var theme
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: title)
                .font(.largeTitle.bold())
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
            if let subtitle {
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.vertical, BrevSpacing.sm)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

enum MailPaneEditor {
    case search
    case reply
}

extension EnvironmentValues {
    @Entry var unfoldedMailEditor: Binding<MailPaneEditor?>?
    @Entry var isBehindWorkspaceDrawer = false
    @Entry var isStackedMailReader = false
    @Entry var isSideBySideMailReader = false
    /// What the bar around the open message already offers, so the ••• menu leaves it out.
    /// A message in its own window has no such bar.
    @Entry var readerBarActions: Set<MessageContextMenuAction> = []
}

/// Preserve both navigation stacks as the hinge rotates. When folding during
/// editing, show just the active stack until the user leaves the field.
struct MailHingePanes<Mailbox: View, Reader: View>: View {
    let division: MailPaneDivisionGeometry?
    @Binding var editor: MailPaneEditor?
    @Binding var showsDrawer: Bool
    @Environment(\.brevTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @ViewBuilder let mailbox: () -> Mailbox
    @ViewBuilder let reader: () -> Reader

    private var layout: AnyLayout {
        if division?.drawerWidth != nil { return AnyLayout(ZStackLayout(alignment: .leading)) }
        return switch division?.orientation {
        case .vertical: AnyLayout(HStackLayout(spacing: 0))
        case .horizontal: AnyLayout(VStackLayout(spacing: 0))
        case nil: AnyLayout(ZStackLayout())
        }
    }

    var body: some View {
        let drawer = division?.drawerWidth
        let presented = drawer != nil && showsDrawer
        let stacked = division?.orientation == .horizontal && drawer == nil
        // Either keyboard can leave only 105 pt below a portrait hinge.
        // Reserve that space for the message and draft, including while searching.
        let compactReaderChrome = stacked && editor != nil
        let hidesList = drawer != nil ? !showsDrawer : division == nil && editor == .reply
        let hidesReader = division == nil && editor == .search
        layout {
            mailbox()
                .environment(\.isBehindWorkspaceDrawer, hidesList)
                .transformPreference(WorkspaceSearchPresented.self) { if hidesList { $0 = false } }
                .frame(
                    width: drawer ?? division.flatMap { stacked ? nil : floor($0.frame.midX) },
                    height: division.flatMap { stacked ? floor($0.frame.minY) : nil }
                )
                .background {
                    if drawer != nil { BrevWindowSurfaceBackground(role: .content).ignoresSafeArea() }
                }
                .overlay(alignment: .trailing) {
                    // On its own a divider lies flat. In a stack it stands along the edge.
                    if drawer != nil { HStack(spacing: 0) { Divider() }.ignoresSafeArea() }
                }
                .offset(x: hidesList ? (drawer ?? 0) * (direction == .rightToLeft ? 1 : -1) : 0)
                .zIndex(drawer == nil ? 0 : 1)
                .opacity(hidesList ? 0 : 1)
                .allowsHitTesting(!hidesList)
                .accessibilityHidden(hidesList)
            Divider()
                .padding(.bottom, stacked ? division?.frame.height ?? 0 : 0)
                .opacity(division == nil || drawer != nil ? 0 : 1)
            NavigationStack {
                reader()
                    .environment(\.isBehindWorkspaceDrawer, presented)
                    .environment(\.isStackedMailReader, stacked)
                    .environment(\.isSideBySideMailReader, division?.orientation == .vertical)
                    .safeAreaPadding(.top, stacked && !compactReaderChrome ? BrevSpacing.sm : 0)
                    .toolbar {
                        if drawer != nil {
                            ToolbarItem(placement: .topBarLeading) {
                                Button {
                                    showsDrawer = true
                                } label: {
                                    Label(String(localized: "Show Sidebar", bundle: .module), systemImage: "sidebar.left")
                                }
                                .brevBarButton()
                            }
                        }
                    }
                    .toolbar(compactReaderChrome ? .hidden : .automatic, for: .navigationBar)
                    .toolbarBackground(stacked ? .visible : .automatic, for: .navigationBar)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.keyboard, edges: editor == .search ? .bottom : [])
            .opacity(hidesReader ? 0 : 1)
            .allowsHitTesting(!hidesReader && !presented)
            .accessibilityHidden(hidesReader || presented)
            .overlay {
                if presented {
                    Button {
                        showsDrawer = false
                    } label: {
                        theme.bgPrimary.color.opacity(0.55).ignoresSafeArea()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Hide Sidebar", bundle: .module))
                    .keyboardShortcut(.cancelAction)
                }
            }
        }
        .animation(reduceMotion || drawer == nil ? nil : .snappy(duration: 0.24), value: showsDrawer)
        .ignoresSafeArea(.keyboard, edges: stacked && editor == .search ? .bottom : [])
        .environment(\.unfoldedMailEditor, $editor)
    }
}

/// Lightweight non-interactive `UIViewRepresentable` that observes the active
/// `.division` reserved region (iOS 27.1+ foldable hinge) in its host view's
/// coordinate space and publishes only when rounded geometry changes.
///
/// When `syncsSplitViewTiling` is `true` (set on a view inside the
/// `NavigationSplitView`), an active vertical hinge switches the enclosing
/// `UISplitViewController` to `.tile` so the 50/50 hinge-aligned message list
/// sits side-by-side beside the reader instead of collapsing into `.overlay`.
struct HingeDivisionRegionObserver: UIViewRepresentable {
    var syncsSplitViewTiling = false
    var splitViewVisibility: NavigationSplitViewVisibility = .doubleColumn
    let onChange: (HingeDivisionObservation) -> Void

    func makeUIView(context _: Context) -> HingeDivisionObserverView {
        let view = HingeDivisionObserverView()
        view.syncsSplitViewTiling = syncsSplitViewTiling
        view.splitViewVisibility = splitViewVisibility
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: HingeDivisionObserverView, context _: Context) {
        uiView.syncsSplitViewTiling = syncsSplitViewTiling
        uiView.splitViewVisibility = splitViewVisibility
        uiView.onChange = onChange
        uiView.publishIfChanged()
    }

    final class HingeDivisionObserverView: UIView {
        var syncsSplitViewTiling = false
        var splitViewVisibility: NavigationSplitViewVisibility = .doubleColumn
        var onChange: ((HingeDivisionObservation) -> Void)?
        // Keep the source local to the observer so a simulated fold follows
        // the same safe-area conversion and publication path as a device.
        typealias WindowDivision = (frame: CGRect, isActive: Bool)
        var windowDivisionProvider: @MainActor (UIWindow) -> WindowDivision? = HingeDivisionObserverView.windowDivision
        private var lastPublished: HingeDivisionObservation?
        private var didOverrideSplitBehavior = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isAccessibilityElement = false
            accessibilityElementsHidden = true
            registerForTraitChanges(
                [UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]
            ) { (self: HingeDivisionObserverView, _) in
                self.publishIfChanged()
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            lastPublished = nil
            publishIfChanged()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            publishIfChanged()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            publishIfChanged()
        }

        func publishIfChanged() {
            guard let window, bounds.width > 0, bounds.height > 0 else { return }
            let observation: HingeDivisionObservation
            if !syncsSplitViewTiling, let division = windowDivisionProvider(window) {
                observation = MailPaneHingeLayoutPolicy.workspaceObservation(
                    windowSafeArea: window.safeAreaLayoutGuide.layoutFrame,
                    windowDivisionRect: division.frame, isActive: division.isActive
                )
            } else {
                // Measure the window for the iPad rail. A keyboard-shortened
                // portrait viewport is still portrait. The reader stays local.
                let useWindow = !syncsSplitViewTiling && traitCollection.userInterfaceIdiom == .pad
                observation = MailPaneHingeLayoutPolicy.roundedObservation(
                    containerSize: useWindow ? window.bounds.size : bounds.size, divisionRect: activeDivisionRect()
                )
            }
            if syncsSplitViewTiling {
                applySplitViewTilingIfNeeded()
            }
            guard observation != lastPublished else { return }
            lastPublished = observation
            // During a section change SwiftUI can attach the new observer before
            // removing the old one. A detached view must never clear its successor's fold.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, lastPublished == observation else { return }
                onChange?(observation)
            }
        }

        /// Keeps `UISplitViewController` in side-by-side `.tile` behavior when a
        /// vertical hinge bisects the window so a 50%-wide message list splits
        /// cleanly beside the reader instead of switching to `.overlay`. Never
        /// mutates `UISplitViewController` on non-foldable iPad or iPhone scenes.
        private func applySplitViewTilingIfNeeded() {
            guard let splitVC = enclosingSplitViewController(),
                  let window
            else {
                return
            }
            let windowSize = window.bounds.size
            let windowDivision = windowDivisionProvider(window).flatMap { $0.isActive ? $0.frame : nil }
            if splitVC.displayMode != .twoBesideSecondary,
               let fraction = MailPaneHingeLayoutPolicy.splitViewSupplementaryFraction(
                   containerSize: windowSize,
                   divisionRect: windowDivision,
                   splitViewVisibility: splitViewVisibility
               ) {
                didOverrideSplitBehavior = true
                if splitVC.preferredSplitBehavior != .tile {
                    splitVC.preferredSplitBehavior = .tile
                }
                if abs(splitVC.preferredSupplementaryColumnWidthFraction - fraction) > 0.005 {
                    splitVC.preferredSupplementaryColumnWidthFraction = fraction
                }
                if let maxWidth = windowDivision.map({ ceil($0.maxX) }),
                   splitVC.maximumSupplementaryColumnWidth != maxWidth {
                    splitVC.maximumSupplementaryColumnWidth = maxWidth
                }
            } else if didOverrideSplitBehavior {
                didOverrideSplitBehavior = false
                splitVC.preferredSplitBehavior = .automatic
                splitVC.preferredSupplementaryColumnWidthFraction = UISplitViewController.automaticDimension
                splitVC.maximumSupplementaryColumnWidth = UISplitViewController.automaticDimension
            }
        }

        private func enclosingSplitViewController() -> UISplitViewController? {
            var responder: UIResponder? = next
            while let current = responder {
                if let splitVC = current as? UISplitViewController {
                    return splitVC
                }
                responder = current.next
            }
            return nil
        }

        private static func windowDivision(in window: UIWindow) -> WindowDivision? {
            #if compiler(>=6.4)
            if #available(iOS 27.1, *) {
                let regions = window.reservedRegions(kind: .division, options: .includeInactive)
                let preferred = regions.filter(\.isActive)
                let frames = (preferred.isEmpty ? regions : preferred).map(\.frame)
                guard let frame = MailPaneHingeLayoutPolicy.primaryDivisionRect(
                    from: frames, in: window.bounds.size
                ) else { return nil }
                return (frame, !preferred.isEmpty)
            }
            #endif
            return nil
        }

        private func activeDivisionRect() -> CGRect? {
            #if compiler(>=6.4)
            if #available(iOS 27.1, *) {
                // Only an active hinge can occlude the local reader. In particular
                // the flat landscape reader intentionally crosses the crease.
                let localFrames = reservedRegions(kind: .division).map(\.frame)
                if let primary = MailPaneHingeLayoutPolicy.primaryDivisionRect(
                    from: localFrames,
                    in: bounds.size
                ) {
                    return primary
                }
                if let window {
                    let windowFrames = window.reservedRegions(kind: .division)
                        .map { convert($0.frame, from: window) }
                    return MailPaneHingeLayoutPolicy.primaryDivisionRect(
                        from: windowFrames,
                        in: bounds.size
                    )
                }
            }
            #endif
            return nil
        }
    }
}
#endif
