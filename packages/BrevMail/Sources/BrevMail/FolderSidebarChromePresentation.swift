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

import BrevAvatars
import BrevBackend
import BrevDesign
import BrevSettings
import BrevThemes
import SwiftUI

/// Resolves calm semantic accent, selection, unread, and account-dot tokens
/// across platforms without literal colors (#398).
///
/// Mono surfaces use the action color for selection even after resolving
/// a system or custom accent. Other palettes supply their own selection.
enum MailAccentHierarchyPolicy {
    private static func usesTintedSelection(_ theme: BrevTheme) -> Bool {
        theme.id == BrevTheme.brevMonoLight.id || theme.id == BrevTheme.brevMonoGrey.id || theme.id == BrevTheme.brevMonoDark.id
    }

    /// Returns `true` when `color` is neutral grey/black/white (channel spread <= 12).
    static func isAchromatic(_ color: BrevColor) -> Bool {
        color.isAchromatic
    }

    /// Semantic accent token: lifts monochrome themes to their `info` token
    /// (Nordic slate/frost blue) and keeps chromatic themes on `accent`.
    static func semanticAccentToken(in theme: BrevTheme) -> BrevColor {
        theme.semanticAccent
    }

    /// Monochrome rows share their tint across the sidebar and message list.
    /// Chromatic themes supply their own focused and inactive fills.
    static func macOSSelectionFill(isFocused: Bool, in theme: BrevTheme, fallback: Color) -> Color {
        if theme.usesLayeredSurfaces {
            return BrevSelectionPalette(theme: theme, isActive: isFocused).background.color
        }
        guard usesTintedSelection(theme) else { return fallback }
        let opacity = theme.mode == .dark ? 0.31 : 0.22
        return theme.semanticAccent.color.opacity(isFocused ? opacity : opacity * 0.68)
    }

    /// iOS/iPadOS sidebar folder icon color: softly muted neutral grey on
    /// monochrome themes (matching Apple Mail's contrast ladder so folder names
    /// lead the visual hierarchy), and subtly softened theme accent on
    /// chromatic themes (#398).
    static func iOSSidebarFolderIconColor(isSelected: Bool = false, in theme: BrevTheme) -> Color {
        if usesTintedSelection(theme) {
            return isSelected ? theme.textPrimary.color : theme.textSecondary.color
        }
        return isSelected ? theme.accent.color : theme.accent.color.opacity(0.70)
    }

    /// Soft muted foreground colour for iOS/iPadOS sidebar section headers
    /// (`Favorites`, `Smart Views`, and per-account headings) so headings sit
    /// calmly behind primary folder names (#398).
    static func iOSSidebarSectionHeaderColor(in theme: BrevTheme) -> Color {
        theme.textSecondary.color
    }

    /// Soft muted foreground colour for iOS/iPadOS sidebar unread counts so
    /// numbers stay subordinate to folder labels and lift gently when selected.
    static func iOSSidebarUnreadCountColor(isSelected: Bool, in theme: BrevTheme) -> Color {
        isSelected ? theme.textPrimary.color : theme.textSecondary.color
    }

    /// Use the same highlight on both sides of the mailbox/list transition.
    static func iOSSidebarSelectionFill(in theme: BrevTheme) -> Color {
        iOSMessageListSelectionFill(in: theme, fallback: theme.selection.color)
    }

    /// Soft tinted selection fill for iOS/iPadOS message list rows, keeping
    /// `BrevSelectionPalette`'s primary text contrast AAA-safe.
    static func iOSMessageListSelectionFill(in theme: BrevTheme, fallback: Color) -> Color {
        if usesTintedSelection(theme) {
            return theme.semanticAccent.color.opacity(theme.mode == .dark ? 0.20 : 0.13)
        }
        return fallback
    }

    /// Unread indicator dot color on iOS/iPadOS message list rows.
    static func iOSUnreadIndicatorColor(in theme: BrevTheme) -> Color {
        semanticAccentToken(in: theme).color
    }
}

/// Which theme token tints a sidebar status symbol or row icon (#306).
/// Status symbols retain semantic tints. Both sidebars share the same
/// category colours for system folders and built-in Smart Views.
enum FolderSidebarIconTint: Equatable, Sendable {
    case accent
    case info
    case warning
    case success
    case danger
    case neutral

    /// Neutral SF Symbol colour for macOS sidebar rows that have no category
    /// colour (custom folders, smart views, saved searches): soft muted
    /// secondary at rest and lifted to primary when selected.
    static func macOSRowColor(isSelected: Bool, in theme: BrevTheme) -> Color {
        isSelected ? theme.textPrimary.color : theme.textSecondary.color
    }

    /// Sidebar icon colour for a mailbox type (#405): the type's
    /// category colour in every state, so a mailbox keeps its colour while
    /// selected. Custom folders keep the neutral tint, which leaves the
    /// coloured rows as the ones you navigate by.
    static func folderColor(for role: FolderRole?, isSelected: Bool, in theme: BrevTheme) -> Color {
        guard let role, let category = MailIdentityColorPolicy.category(for: role) else {
            return macOSRowColor(isSelected: isSelected, in: theme)
        }
        return theme.categoryColor(category).color
    }

    /// Sidebar icon colour for a Smart View: built-in views take their
    /// semantic category colour (matching mailbox roles and passing 3:1 across
    /// every theme), while custom saved searches keep the neutral tint.
    static func smartViewColor(for smartViewID: String, isSelected: Bool, in theme: BrevTheme) -> Color {
        guard let category = MailIdentityColorPolicy.smartViewCategory(for: smartViewID) else {
            return macOSRowColor(isSelected: isSelected, in: theme)
        }
        return theme.categoryColor(category).color
    }

    /// Semantic accent-tinted SF Symbol colour for iOS/iPadOS sidebar rows,
    /// lifting monochrome themes to their Nordic `info` accent while keeping
    /// chromatic themes on `theme.accent` (#398).
    static func iOSRowColor(isSelected: Bool = false, in theme: BrevTheme) -> Color {
        MailAccentHierarchyPolicy.iOSSidebarFolderIconColor(isSelected: isSelected, in: theme)
    }

    /// The resolved theme colour.
    func color(in theme: BrevTheme) -> Color {
        switch self {
        case .accent: theme.accent.color
        case .info: theme.info.color
        case .warning: theme.warning.color
        case .success: theme.success.color
        case .danger: theme.danger.color
        case .neutral: theme.textSecondary.color
        }
    }
}

/// Presentation rules for the calm, borderless iOS/iPadOS folder sidebar
/// (#394, #398): native `.sidebar` list with visible primary-account folders,
/// inline Favorites edit, and soft rounded selection pills.
enum FolderSidebarIOSPresentation {
    enum ListStyle: Equatable, Sendable {
        case sidebar
        case insetGrouped
    }

    static let listStyle: ListStyle = .sidebar
    static let showsRowSeparators = false
    static let showsRowCardBackground = false
    static let showsSelectionAccentBar = false
    static let startsPrimaryAccountExpanded = true
    static let startsSubfoldersCollapsed = true
    static let showsTopBarEditButton = false
    static let showsInlineFavoritesEditButton = true
    static let selectionCornerRadius: CGFloat = FolderSidebarSelectionPresentation.cornerRadius
    static let selectionHorizontalInset: CGFloat = BrevSpacing.sm
    static let selectionVerticalInset: CGFloat = BrevSpacing.xxs
    /// Outer leading rail shared by Favorites, Smart Views, and per-account
    /// section headers on iOS/iPadOS (Apple Mail two-rail hierarchy, #398).
    static let sectionHeaderLeadingInset: CGFloat = BrevSpacing.lg
    /// Inner leading rail for folder/favorite rows indented cleanly beneath
    /// their section header (#398).
    static let folderRowLeadingInset: CGFloat = sectionHeaderLeadingInset + BrevSpacing.sm
    /// Vertical gap between groups. Row and disclosure sizes come from
    /// the same touch metrics as the rest of the sidebar.
    static let sectionSpacing: CGFloat = BrevSpacing.xs

    /// Leaf destinations never show a trailing navigation chevron; disclosure
    /// chevrons appear only on expandable parent folders and collapsible
    /// account/Smart Views rows.
    static func showsTrailingNavigationChevron(hasChildren _: Bool) -> Bool {
        false
    }

    /// Expandable parent folders render an interactive disclosure chevron.
    static func showsExpandableDisclosureControl(hasChildren: Bool) -> Bool {
        hasChildren
    }
}

/// How the macOS sidebar column renders its backing surface inside
/// `NavigationSplitView`.
enum FolderSidebarSurfaceStyle: Equatable, Sendable {
    /// Let macOS 26 `NavigationSplitView` provide its native floating Liquid
    /// Glass sidebar column, optionally tinted by a themed overlay opacity
    /// (`0` = pure native glass, `1` = opaque `theme.bgSecondary.color`).
    case nativeFloatingGlass(overlayOpacity: Double)
    /// Render the legacy themed pane surface (`BrevWindowSurfaceBackground`).
    /// Used on macOS < 26, when Reduce Transparency is enabled, or when the
    /// user explicitly chooses Off (`.solid`) or a legacy vibrancy mode.
    case themedSurface
}

/// Decides whether the macOS sidebar lets macOS 26's native floating Liquid
/// Glass chrome shine cleanly or falls back to the themed surface.
enum FolderSidebarSurfacePolicy {
    static func style(
        isMacOS26OrLater: Bool,
        reduceTransparency: Bool,
        hasSavedMode: Bool,
        preferences: WindowAppearancePreferences,
        hasSavedSidebarOpacity: Bool = false
    ) -> FolderSidebarSurfaceStyle {
        guard isMacOS26OrLater, !reduceTransparency else {
            return .themedSurface
        }
        // Temper automatic glass with the same canvas as the message list.
        // Explicit glass and user-selected opacity still take precedence.
        if !hasSavedMode {
            let overlayOpacity = hasSavedSidebarOpacity
                ? clampedOverlayOpacity(preferences.sidebarOpacity)
                : 0.85
            return .nativeFloatingGlass(overlayOpacity: overlayOpacity)
        }
        switch preferences.mode {
        case .solid, .subtle, .frosted:
            // Explicit Off (`.solid`) restores the solid themed fill, and
            // `.subtle`/`.frosted` honor BrevWindowSurfaceBackground + slider.
            return .themedSurface
        case .glass:
            guard preferences.scope.applies(to: .sidebar) else {
                return .themedSurface
            }
            let overlayOpacity = hasSavedSidebarOpacity
                ? clampedOverlayOpacity(preferences.sidebarOpacity)
                : 0
            return .nativeFloatingGlass(overlayOpacity: overlayOpacity)
        }
    }

    /// Uses native macOS 26 soft scroll-edge chrome instead of the legacy
    /// manual top blur overlay when translucent native floating glass is active.
    static func usesSoftScrollEdgeEffect(
        isMacOS26OrLater: Bool,
        reduceTransparency: Bool,
        hasSavedMode: Bool = false,
        preferences: WindowAppearancePreferences = .defaults,
        hasSavedSidebarOpacity: Bool = false
    ) -> Bool {
        switch style(
            isMacOS26OrLater: isMacOS26OrLater,
            reduceTransparency: reduceTransparency,
            hasSavedMode: hasSavedMode,
            preferences: preferences,
            hasSavedSidebarOpacity: hasSavedSidebarOpacity
        ) {
        case .nativeFloatingGlass(let overlayOpacity):
            return overlayOpacity < 1
        case .themedSurface:
            return false
        }
    }

    private static func clampedOverlayOpacity(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}

/// Controls when the macOS sidebar shows the top profile switcher bar.
/// Single-profile (or All Mailboxes only) sessions omit the top banner so
/// Favorites sit cleanly at the top edge like Apple Mail, while profile
/// management stays reachable via section context menus and Settings.
enum FolderSidebarProfileSwitcherPolicy {
    static func showsTopBar(profileCount: Int) -> Bool {
        profileCount > 1
    }
}

/// Visual styling for macOS sidebar section headers, unread counts, and
/// selection pills harmonized with the iOS/iPadOS sidebar contrast ladder (#398).
enum FolderSidebarSectionHeaderStyle {
    /// Headers stay legible over both solid and translucent sidebars.
    static func titleColor(in theme: BrevTheme) -> Color {
        theme.textSecondary.color
    }

    static func unreadCountColor(isSelected: Bool, in theme: BrevTheme) -> Color {
        isSelected ? theme.textPrimary.color : theme.textSecondary.color
    }

    /// Preserve custom selection tokens, with a softer semantic tint for monochrome themes.
    static func macOSSelectionFill(isFocused: Bool, in theme: BrevTheme) -> Color {
        MailAccentHierarchyPolicy.macOSSelectionFill(
            isFocused: isFocused, in: theme,
            fallback: isFocused ? theme.selection.color : theme.selection.color.opacity(0.68)
        )
    }
}

/// Controls hover- and focus-revealed accessories on macOS sidebar section
/// headers so resting headers stay quiet while keeping pointer, keyboard Tab,
/// and VoiceOver access visible and usable.
enum FolderSidebarSectionHeaderActionVisibility {
    /// Trailing opacity for header actions (`•••`, `+`).
    static func trailingActionOpacity(isHovered: Bool, isFocused: Bool = false) -> Double {
        (isHovered || isFocused) ? 1 : 0
    }

    /// Disclosure chevron opacity for collapsible macOS section headers
    /// (`Smart Views` and account sections): subtly visible when collapsed so
    /// a collapsed section does not look empty, and hover/focus-revealed when
    /// already expanded.
    static func accountDisclosureChevronOpacity(
        isHovered: Bool,
        isFocused: Bool = false,
        isExpanded: Bool = true
    ) -> Double {
        if isHovered || isFocused {
            return 1
        }
        return isExpanded ? 0 : 0.72
    }

    /// Disclosure chevron opacity for the macOS `Smart Views` section header:
    /// stays subtly visible (`0.52`) when expanded so users can discover
    /// collapsing Smart Views without hovering first, lifting to `0.72` when
    /// collapsed and `1.0` on hover or keyboard focus.
    static func smartViewsDisclosureChevronOpacity(
        isHovered: Bool,
        isFocused: Bool = false,
        isExpanded: Bool = true
    ) -> Double {
        if isHovered || isFocused {
            return 1
        }
        return isExpanded ? 0.52 : 0.72
    }
}

/// Decides when the macOS Favorites section should render.
///
/// With a single account and uncustomized default Favorites (`All Inboxes` only),
/// hiding the section avoids showing a redundant shortcut directly above that
/// account's own Inbox. Multi-account workspaces, customized Favorites, and an
/// active All Inboxes selection always keep the section visible.
enum FolderSidebarDesktopFavoritesPolicy {
    static func showsSection(
        sourceCount: Int,
        favorites: MailboxFavorites,
        visibleFavorites: [MailboxFavorite],
        isUnifiedInboxSelected: Bool
    ) -> Bool {
        guard sourceCount > 0, !visibleFavorites.isEmpty else { return false }
        if sourceCount > 1 || isUnifiedInboxSelected {
            return true
        }
        let isDefaultAllInboxesOnly = favorites.added.isEmpty
            && favorites.hidden.isEmpty
            && favorites.order.isEmpty
            && visibleFavorites.map(\.id) == [.allInboxes]
        return !isDefaultAllInboxesOnly
    }
}

/// Resolves the callback for "Account Settings…" context menu actions,
/// preferring the Accounts-pane-targeted handler when wired.
enum FolderSidebarAccountSettingsAction {
    static func resolve(
        onOpenAccountSettings: (() -> Void)?,
        footerOpenSettings: (() -> Void)?,
        fallbackOpenSettings: (() -> Void)?
    ) -> (() -> Void)? {
        onOpenAccountSettings ?? footerOpenSettings ?? fallbackOpenSettings
    }
}

/// The one-line sync state in the sidebar footer (#306).
enum FolderSidebarSyncStatus: Equatable, Sendable {
    case offline
    case needsAttention
    case syncing(completed: Int, total: Int)
    /// More mail has come than fits in one go, and it is on its way.
    case gettingMail
    case checking
    case upToDate

    /// Picks the most important state: being offline beats a sync problem,
    /// and a sync problem beats any sync work, so a rejected sign-in is never
    /// reported as "Up to date".
    init(
        isOnline: Bool,
        isRefreshing: Bool,
        progress: (completed: Int, total: Int)?,
        health: SyncHealthState? = nil
    ) {
        // The account's own health counts too: a server that can't be
        // reached reports `.offline` while the network path is fine.
        if !isOnline || health == .offline {
            self = .offline
        } else if let health, [.authenticationRequired, .providerError, .degraded].contains(health) {
            self = .needsAttention
        } else if let progress, progress.total > 0, progress.completed < progress.total {
            self = .syncing(completed: progress.completed, total: progress.total)
        } else if health == .syncing {
            self = .gettingMail
        } else if isRefreshing {
            self = .checking
        } else {
            self = .upToDate
        }
    }

    /// Short text under the footer name.
    var title: String {
        switch self {
        case .offline:
            String(localized: "Offline", bundle: .module)
        case .needsAttention:
            String(localized: "Needs attention", bundle: .module)
        case .syncing(let completed, let total):
            String(localized: "Syncing \(completed) of \(total)", bundle: .module)
        case .gettingMail:
            String(localized: "Getting mail…", bundle: .module)
        case .checking:
            String(localized: "Checking for mail…", bundle: .module)
        case .upToDate:
            String(localized: "Up to date", bundle: .module)
        }
    }

    /// The small leading status symbol.
    var symbolName: String {
        switch self {
        case .offline: "wifi.slash"
        case .needsAttention: "exclamationmark.triangle.fill"
        case .syncing, .gettingMail, .checking: "arrow.triangle.2.circlepath"
        case .upToDate: "circle.fill"
        }
    }

    /// The theme token for the status symbol.
    var tint: FolderSidebarIconTint {
        switch self {
        case .offline, .needsAttention: .warning
        case .syncing, .gettingMail, .checking: .neutral
        case .upToDate: .success
        }
    }
}

/// Who the sidebar footer names: the first account's display name, or its
/// address when the name is blank.
struct FolderSidebarFooterIdentity: Equatable, Sendable {
    let name: String
    let initials: String

    init(name: String, initials: String) {
        self.name = name
        self.initials = initials
    }

    /// Nil when there is no account to show.
    init?(accounts: [BrevAccount]) {
        guard let account = accounts.first else { return nil }
        let displayName = account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        name = displayName.isEmpty ? account.emailAddress : displayName
        initials = InitialsAvatar.initials(displayName: displayName, email: account.emailAddress)
    }
}

/// Everything the macOS sidebar footer needs; nil hides the footer.
struct FolderSidebarFooter {
    let identity: FolderSidebarFooterIdentity?
    let status: FolderSidebarSyncStatus
    var retryNotice: ImportProgressBannerPresentation?
    var retryAvailableAt: Date?
    var accountName: String?
    var onRetry: (() -> Void)?
    let onOpenSettings: (() -> Void)?
}

#if os(macOS)
extension View {
    /// Indicate the focused pane without shifting list content or swallowing clicks.
    func mailPaneFocus(_ focused: Bool, hasSelection: Bool) -> some View {
        focusEffectDisabled().overlay {
            MailPaneFocusOutline(focused: focused, hasSelection: hasSelection)
        }
    }

    /// The same outline for a message list. The outline reads whether a
    /// message is selected in its own body: read in the list's body, the
    /// selection made every arrow-key step rebuild the whole list (#269).
    func mailPaneFocus(_ focused: Bool, navigation: MailNavigationState) -> some View {
        focusEffectDisabled().overlay {
            MailPaneSelectionFocusOutline(focused: focused, navigation: navigation)
        }
    }

    /// Applies the macOS sidebar backing surface: lets macOS 26's native
    /// floating Liquid Glass column shine cleanly unless Reduce Transparency
    /// or macOS < 26 requires the themed surface fallback.
    func brevMacSidebarPaneSurface() -> some View {
        modifier(MacSidebarPaneSurfaceModifier())
    }

    /// Applies the legacy top scroll-edge blur overlay only when native
    /// macOS 26 soft scroll-edge chrome is unavailable or disabled.
    func brevMacSidebarScrollEdgeChrome() -> some View {
        modifier(MacSidebarScrollEdgeChromeModifier())
    }
}

private struct MacSidebarPaneSurfaceModifier: ViewModifier {
    @Environment(\.brevTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @BrevPreference(WindowAppearancePreferenceKey.mode) private var savedModeRaw: String?
    @BrevPreference(WindowAppearancePreferenceKey.scope) private var scopeRaw = WindowTranslucencyScope.mainWindow.rawValue
    @BrevPreference(WindowAppearancePreferenceKey.surfaceOpacity)
    private var surfaceOpacity = WindowAppearancePreferences.defaultSurfaceOpacity
    @BrevPreference(WindowAppearancePreferenceKey.sidebarOpacity) private var savedSidebarOpacity: Double?

    private var preferences: WindowAppearancePreferences {
        WindowAppearancePreferences(
            mode: savedModeRaw.flatMap(WindowTranslucencyMode.init(rawValue:)) ?? .solid,
            scope: WindowTranslucencyScope(rawValue: scopeRaw) ?? .mainWindow,
            surfaceOpacity: surfaceOpacity,
            sidebarOpacity: savedSidebarOpacity
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            switch FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: true,
                reduceTransparency: reduceTransparency,
                hasSavedMode: savedModeRaw != nil,
                preferences: preferences,
                hasSavedSidebarOpacity: savedSidebarOpacity != nil
            ) {
            case .nativeFloatingGlass(let overlayOpacity):
                ZStack {
                    if overlayOpacity > 0 {
                        theme.bgPrimary.color
                            .opacity(overlayOpacity)
                            .ignoresSafeArea()
                    }
                    content
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .themedSurface:
                content.brevMailPaneSurface(.sidebar)
            }
        } else {
            content.brevMailPaneSurface(.sidebar)
        }
        #else
        content.brevMailPaneSurface(.sidebar)
        #endif
    }
}

private struct MacSidebarScrollEdgeChromeModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @BrevPreference(WindowAppearancePreferenceKey.mode) private var savedModeRaw: String?
    @BrevPreference(WindowAppearancePreferenceKey.scope) private var scopeRaw = WindowTranslucencyScope.mainWindow.rawValue
    @BrevPreference(WindowAppearancePreferenceKey.surfaceOpacity)
    private var surfaceOpacity = WindowAppearancePreferences.defaultSurfaceOpacity
    @BrevPreference(WindowAppearancePreferenceKey.sidebarOpacity) private var savedSidebarOpacity: Double?

    private var preferences: WindowAppearancePreferences {
        WindowAppearancePreferences(
            mode: savedModeRaw.flatMap(WindowTranslucencyMode.init(rawValue:)) ?? .solid,
            scope: WindowTranslucencyScope(rawValue: scopeRaw) ?? .mainWindow,
            surfaceOpacity: surfaceOpacity,
            sidebarOpacity: savedSidebarOpacity
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *),
           FolderSidebarSurfacePolicy.usesSoftScrollEdgeEffect(
               isMacOS26OrLater: true,
               reduceTransparency: reduceTransparency,
               hasSavedMode: savedModeRaw != nil,
               preferences: preferences,
               hasSavedSidebarOpacity: savedSidebarOpacity != nil
           ) {
            content
        } else {
            content.brevMailPaneScrollEdgeBlur()
        }
        #else
        content.brevMailPaneScrollEdgeBlur()
        #endif
    }
}
#endif

#if os(macOS)
private struct MailPaneSelectionFocusOutline: View {
    let focused: Bool
    let navigation: MailNavigationState

    var body: some View {
        MailPaneFocusOutline(focused: focused, hasSelection: navigation.hasSelectedMessage)
    }
}

private struct MailPaneFocusOutline: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.controlActiveState) private var active
    @Environment(\.colorSchemeContrast) private var contrast
    let focused: Bool
    let hasSelection: Bool

    var body: some View {
        if focused, active != .inactive, contrast == .increased || !hasSelection {
            RoundedRectangle(cornerRadius: BrevRadius.sm)
                .strokeBorder(theme.semanticAccent.color, lineWidth: contrast == .increased ? 3 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
#endif
