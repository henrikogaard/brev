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
import SwiftUI

enum MailPaneNavigationTitleStyle: Equatable, Sendable {
    case automatic
    case inline
}

struct MailPaneSurfacePolicy: Equatable, Sendable {
    let role: WindowSurfaceRole
    let fillsPane: Bool
    let ignoresTitlebarSafeArea: Bool
    let navigationTitleStyle: MailPaneNavigationTitleStyle
    let navigationBarBackgroundRole: WindowSurfaceRole?

    static let sidebar = MailPaneSurfacePolicy(
        role: .sidebar,
        fillsPane: true,
        ignoresTitlebarSafeArea: true,
        // The Mailboxes screen carries a large title on iOS; macOS ignores this.
        // No opaque navigation bar fill either: with one, iOS draws the large
        // title behind it and the title disappears.
        navigationTitleStyle: .automatic,
        navigationBarBackgroundRole: nil
    )
    static let content = MailPaneSurfacePolicy(
        role: .content,
        fillsPane: true,
        ignoresTitlebarSafeArea: true,
        // The list and reader panes carry no navigation title, so `.automatic`
        // only reserved an empty iOS large-title strip above the toolbar.
        // Inline keeps the top compact (the toolbar sits directly under the
        // status bar).
        navigationTitleStyle: .inline,
        navigationBarBackgroundRole: .content
    )

    /// The message list column. On iOS the bar is left translucent so the iOS 26 scroll-edge
    /// effect works instead of an opaque theme-coloured bar (audit L5); the mailbox is the
    /// bar's navigation title. macOS draws it exactly like `content`. A large title was tried
    /// and is not honoured by the compact split view's content column.
    static let messageList = MailPaneSurfacePolicy(
        role: .content,
        fillsPane: true,
        ignoresTitlebarSafeArea: true,
        navigationTitleStyle: .inline,
        navigationBarBackgroundRole: nil
    )

    var ignoredSafeAreaEdges: Edge.Set {
        ignoresTitlebarSafeArea ? .all : [.horizontal, .bottom]
    }
}

enum MailPanePlatform: Equatable, Sendable {
    case iPad
    case iPhone
    case macOS
}

enum MailPanePlatformPolicy {
    /// Resolves the iOS split-view layout platform from horizontal size class
    /// rather than `userInterfaceIdiom` so regular-width phone scenes (such as
    /// an unfolded iPhone Duo) receive split-view layout metrics while compact
    /// iPad scenes stay compact.
    static func iOSPlatform(isRegularHorizontalSizeClass: Bool) -> MailPanePlatform {
        isRegularHorizontalSizeClass ? .iPad : .iPhone
    }

    static func iOSPlatform(horizontalSizeClass: UserInterfaceSizeClass?) -> MailPanePlatform {
        iOSPlatform(isRegularHorizontalSizeClass: horizontalSizeClass == .regular)
    }
}

struct MailPaneColumnWidth: Equatable, Sendable {
    let minimum: CGFloat
    let ideal: CGFloat
    let maximum: CGFloat
}

enum MailPaneColumnWidthPolicy {
    static let macSidebar = MailPaneColumnWidth(minimum: 180, ideal: 220, maximum: 420)

    static func messageList(platform: MailPanePlatform) -> MailPaneColumnWidth? {
        switch platform {
        case .iPad:
            // 280 pt minimum lets 669 pt unfolded portrait foldables fit list +
            // reader side-by-side (280 + 389 pt) while scaling comfortably to
            // landscape (340 + 611 pt) and full-size iPad screens.
            MailPaneColumnWidth(minimum: 280, ideal: 340, maximum: 460)
        case .iPhone:
            nil
        case .macOS:
            MailPaneColumnWidth(minimum: 260, ideal: 360, maximum: 720)
        }
    }

    /// Bounds for the folder sidebar column.
    ///
    /// These have to reach the split view rather than the hosted content. A
    /// content-side `.frame(minWidth:idealWidth:)` leaves AppKit resolving the
    /// column width against the hosting view on every step of a divider drag,
    /// so the sidebar's own layout lags the divider and the half-resized
    /// content is drawn stretched against the trailing edge.
    static func folderSidebar(platform: MailPanePlatform) -> MailPaneColumnWidth? {
        switch platform {
        case .macOS:
            macSidebar
        case .iPad:
            MailPaneColumnWidth(minimum: 220, ideal: 250, maximum: 360)
        case .iPhone:
            nil
        }
    }

    /// Narrowest the macOS reader may become.
    ///
    /// The window also needs room for AppKit chrome before adding a
    /// fourth column. See MailContextColumnVisibility.needsOverlay.
    static func readerMinimumWidth(platform: MailPanePlatform) -> CGFloat? {
        switch platform {
        case .macOS:
            300
        case .iPad, .iPhone:
            nil
        }
    }

    /// Width budget for the macOS Mail Context inspector column.
    /// Width the AI Sidebar opens at before the user has resized it.
    static let mailContextDefaultWidth: CGFloat = 300

    static func mailContext(platform: MailPanePlatform) -> MailPaneColumnWidth? {
        switch platform {
        case .macOS:
            MailPaneColumnWidth(minimum: 240, ideal: mailContextDefaultWidth, maximum: 420)
        case .iPad, .iPhone:
            nil
        }
    }
}

struct MessageReaderLayout: Equatable, Sendable {
    let maximumContentWidth: CGFloat?
    let usesCardSurface: Bool
    let outerHorizontalPadding: CGFloat
    let outerVerticalPadding: CGFloat
    let contentPadding: CGFloat
    let contentTopPadding: CGFloat
}

enum MessageReaderLayoutPolicy {
    static func layout(
        platform: MailPanePlatform,
        density: MailboxListDensity
    ) -> MessageReaderLayout {
        switch platform {
        case .macOS:
            boundedLayout(maximumContentWidth: 760, density: density, usesCardSurface: false)
        case .iPad:
            touchLayout(maximumContentWidth: 760)
        case .iPhone:
            touchLayout(maximumContentWidth: nil)
        }
    }

    /// Puts the subject and the text where a conversation has them, so nothing
    /// moves when the next message isn't in one. See `ThreadConversationView`.
    private static func touchLayout(maximumContentWidth: CGFloat?) -> MessageReaderLayout {
        MessageReaderLayout(
            maximumContentWidth: maximumContentWidth,
            usesCardSurface: false,
            outerHorizontalPadding: 0,
            outerVerticalPadding: 0,
            contentPadding: BrevSpacing.lg,
            contentTopPadding: BrevSpacing.xs
        )
    }

    private static func boundedLayout(
        maximumContentWidth: CGFloat,
        density: MailboxListDensity,
        usesCardSurface: Bool = false
    ) -> MessageReaderLayout {
        let outerPadding = max(BrevSpacing.md, density.metadataSpacing * 2)
        let contentPadding: CGFloat = switch density {
        case .compact: BrevSpacing.lg
        case .comfortable: BrevSpacing.xl
        case .spacious: BrevSpacing.xxl
        }
        return MessageReaderLayout(
            maximumContentWidth: maximumContentWidth,
            usesCardSurface: usesCardSurface,
            outerHorizontalPadding: outerPadding,
            outerVerticalPadding: outerPadding,
            contentPadding: contentPadding,
            contentTopPadding: contentPadding
        )
    }
}

extension View {
    func brevMailPaneSurface(_ policy: MailPaneSurfacePolicy) -> some View {
        modifier(MailPaneSurfaceModifier(policy: policy))
    }

    func brevMailPaneColumnWidth(_ width: MailPaneColumnWidth?) -> some View {
        modifier(MailPaneColumnWidthModifier(width: width))
    }

    /// Stops a split-view column from handing its content's minimum height to AppKit (#407).
    ///
    /// A column's hosting view turns the content's size for a zero proposal
    /// into its minimum-height constraint. Wrapping text held at full height
    /// with `.fixedSize(horizontal: false, vertical: true)` measures one
    /// character per line at that width: the empty reader's hint asked for
    /// about 800 pt in English. In a shorter window the split views under the
    /// AI Sidebar inspector re-ran constraint updates until AppKit stopped the
    /// app at launch. With a zero minimum the column takes whatever height
    /// the window gives it.
    func brevMailPaneFlexibleHeight() -> some View {
        frame(minHeight: 0, maxHeight: .infinity)
    }
}

private struct MailPaneSurfaceModifier: ViewModifier {
    @Environment(\.brevTheme) private var theme

    let policy: MailPaneSurfacePolicy

    func body(content: Content) -> some View {
        pane(content: content)
            .mailPaneNavigationTitleStyle(policy.navigationTitleStyle)
            .mailPaneNavigationBarBackground(policy.navigationBarBackgroundRole, theme: theme)
        #if os(macOS)
            .background(BrevSplitViewColumnTransparencyFixer())
        #endif
    }

    private func pane(content: Content) -> some View {
        ZStack {
            if policy.fillsPane {
                BrevWindowSurfaceBackground(role: policy.role)
                    .ignoresSafeArea(edges: policy.ignoredSafeAreaEdges)
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension View {
    @ViewBuilder
    func mailPaneNavigationTitleStyle(_ style: MailPaneNavigationTitleStyle) -> some View {
        #if os(iOS)
        switch style {
        case .automatic:
            self
        case .inline:
            navigationBarTitleDisplayMode(.inline)
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func mailPaneNavigationBarBackground(_ role: WindowSurfaceRole?, theme: BrevTheme) -> some View {
        #if os(iOS)
        if let role {
            toolbarBackground(mailPaneNavigationBarColor(for: role, theme: theme), for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            self
        }
        #else
        self
        #endif
    }

    private func mailPaneNavigationBarColor(for role: WindowSurfaceRole, theme: BrevTheme) -> Color {
        switch role {
        case .card:
            theme.bgSecondary.color
        case .mainWindow, .sidebar, .content, .messageContent, .settings, .utility:
            theme.bgPrimary.color
        }
    }
}

private struct MailPaneColumnWidthModifier: ViewModifier {
    let width: MailPaneColumnWidth?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let width {
            content.navigationSplitViewColumnWidth(
                min: width.minimum,
                ideal: width.ideal,
                max: width.maximum
            )
        } else {
            content
        }
    }
}

extension View {
    /// Sets the navigation subtitle where the OS supports it (iOS 26); older systems show only
    /// the title.
    @ViewBuilder
    func mailListNavigationSubtitle(_ subtitle: String?) -> some View {
        // `navigationSubtitle` is iOS 26 SDK API; CI still builds with Xcode 16
        // (iOS 18 SDK), where it is marked unavailable on iOS.
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            navigationSubtitle(subtitle ?? "")
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if os(macOS)
struct ReaderEdgeKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Paint over the native split rule without changing its drag target or the pane backgrounds.
struct ReaderSplitHairline: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.layoutDirection) private var direction
    let edge: Anchor<CGRect>

    var body: some View {
        GeometryReader { proxy in
            let reader = proxy[edge]
            let x = direction == .leftToRight ? reader.minX - 1 : proxy.size.width - reader.maxX - 1
            if x > 0 {
                theme.bgPrimary.color
                    .overlay(BrevSeparator.color(for: theme))
                    .frame(width: 1)
                    .offset(x: x)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
