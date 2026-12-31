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

import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevThemes
import Foundation
import Testing

@Suite("Folder sidebar chrome presentation")
struct FolderSidebarChromePresentationTests {
    @Test("macOS row icons use secondary at rest and primary when selected across light and dark themes")
    func macOSRowIconColors() {
        for theme in [BrevTheme.brevMonoDark, .brevMonoGrey, .brevMonoLight] {
            #expect(
                FolderSidebarIconTint.macOSRowColor(isSelected: false, in: theme)
                    == theme.textSecondary.color
            )
            #expect(
                FolderSidebarIconTint.macOSRowColor(isSelected: true, in: theme)
                    == theme.textPrimary.color
            )
        }
    }

    @Test("Folder and Smart View identities survive selection across themes")
    func mailboxIdentityColors() {
        for theme in [BrevTheme.brevMonoDark, .brevMonoLight, .brevForest, .brevSlate] {
            for selected in [false, true] {
                #expect(FolderSidebarIconTint.folderColor(for: .drafts, isSelected: selected, in: theme)
                    == theme.categoryColor(.teal).color)
                #expect(FolderSidebarIconTint.smartViewColor(for: "flagged", isSelected: selected, in: theme)
                    == theme.categoryColor(.yellow).color)
                #expect(FolderSidebarIconTint.folderColor(for: .custom, isSelected: selected, in: theme)
                    == (selected ? theme.textPrimary.color : theme.textSecondary.color))
            }
        }
    }

    @Test("iOS sidebar keeps its headers and counts secondary and shares selection with the message list")
    func iOSRowIconColors() {
        for theme in [BrevTheme.brevMonoDark, .brevMonoGrey, .brevMonoLight] {
            #expect(MailAccentHierarchyPolicy.isAchromatic(theme.accent))
            #expect(MailAccentHierarchyPolicy.semanticAccentToken(in: theme) == theme.info)
            #expect(FolderSidebarIconTint.iOSRowColor(in: theme) == theme.textSecondary.color)
            #expect(FolderSidebarIconTint.iOSRowColor(isSelected: true, in: theme) == theme.textPrimary.color)
            #expect(
                MailAccentHierarchyPolicy.iOSSidebarSectionHeaderColor(in: theme)
                    == theme.textSecondary.color
            )
            #expect(
                MailAccentHierarchyPolicy.iOSSidebarUnreadCountColor(isSelected: false, in: theme)
                    == theme.textSecondary.color
            )
            #expect(
                MailAccentHierarchyPolicy.iOSSidebarUnreadCountColor(isSelected: true, in: theme)
                    == theme.textPrimary.color
            )
            #expect(MailAccentHierarchyPolicy.iOSSidebarSelectionFill(in: theme) == theme.info.color
                .opacity(theme.mode == .dark ? 0.20 : 0.13))
            #expect(MailAccentHierarchyPolicy.iOSUnreadIndicatorColor(in: theme) == theme.info.color)
            #expect(
                MailAccentHierarchyPolicy.iOSMessageListSelectionFill(in: theme, fallback: theme.selection.color)
                    == theme.info.color.opacity(theme.mode == .dark ? 0.20 : 0.13)
            )
        }
        for theme in [BrevTheme.brevPaper, .brevForest, .brevSlate] {
            #expect(!MailAccentHierarchyPolicy.isAchromatic(theme.accent))
            #expect(MailAccentHierarchyPolicy.semanticAccentToken(in: theme) == theme.accent)
            #expect(FolderSidebarIconTint.iOSRowColor(in: theme) == theme.accent.color.opacity(0.70))
            #expect(FolderSidebarIconTint.iOSRowColor(isSelected: true, in: theme) == theme.accent.color)
            #expect(MailAccentHierarchyPolicy.iOSUnreadIndicatorColor(in: theme) == theme.accent.color)
            #expect(MailAccentHierarchyPolicy.iOSSidebarSelectionFill(in: theme) == theme.selection.color)
            #expect(
                MailAccentHierarchyPolicy.iOSMessageListSelectionFill(in: theme, fallback: theme.selection.color)
                    == theme.selection.color
            )
        }
    }

    @Test("iOS sidebar uses borderless sidebar style, two-rail Apple Mail indent, and inline Favorites edit")
    func iOSSidebarPresentationRules() {
        #expect(FolderSidebarIOSPresentation.listStyle == .sidebar)
        #expect(!FolderSidebarIOSPresentation.showsRowSeparators)
        #expect(!FolderSidebarIOSPresentation.showsRowCardBackground)
        #expect(!FolderSidebarIOSPresentation.showsSelectionAccentBar)
        #expect(FolderSidebarIOSPresentation.startsPrimaryAccountExpanded)
        #expect(FolderSidebarIOSPresentation.startsSubfoldersCollapsed)
        #expect(!FolderSidebarIOSPresentation.showsTopBarEditButton)
        #expect(FolderSidebarIOSPresentation.showsInlineFavoritesEditButton)
        #expect(FolderSidebarIOSPresentation.selectionCornerRadius == FolderSidebarSelectionPresentation.cornerRadius)
        #expect(FolderSidebarIOSPresentation.selectionHorizontalInset == BrevSpacing.sm)
        #expect(FolderSidebarIOSPresentation.selectionVerticalInset == BrevSpacing.xxs)
        #expect(FolderSidebarIOSPresentation.sectionHeaderLeadingInset == BrevSpacing.lg)
        #expect(
            FolderSidebarIOSPresentation.folderRowLeadingInset
                > FolderSidebarIOSPresentation.sectionHeaderLeadingInset
        )
        for platform in [FolderSidebarPlatform.iPhone, .iPad] {
            let metrics = FolderSidebarPresentation.layoutMetrics(for: platform)
            #expect(metrics.folderRowMinimumHeight >= 44)
            #expect(metrics.sourceHeaderMinimumHeight >= 44)
            #expect(metrics.disclosureHitSize >= 44)
        }
        #expect(FolderSidebarIOSPresentation.sectionSpacing == BrevSpacing.xs)
        #expect(!FolderSidebarIOSPresentation.showsTrailingNavigationChevron(hasChildren: false))
        #expect(!FolderSidebarIOSPresentation.showsTrailingNavigationChevron(hasChildren: true))
        #expect(!FolderSidebarIOSPresentation.showsExpandableDisclosureControl(hasChildren: false))
        #expect(FolderSidebarIOSPresentation.showsExpandableDisclosureControl(hasChildren: true))
    }

    @Test("macOS sidebar uses legible counts, themed selections and desktop spacing")
    func macOSSectionHeaderTitleColors() {
        for theme in [BrevTheme.brevMonoDark, .brevMonoGrey, .brevMonoLight] {
            #expect(
                FolderSidebarSectionHeaderStyle.titleColor(in: theme)
                    == theme.textSecondary.color
            )
            #expect(
                FolderSidebarSectionHeaderStyle.unreadCountColor(isSelected: false, in: theme)
                    == theme.textSecondary.color
            )
            #expect(
                FolderSidebarSectionHeaderStyle.unreadCountColor(isSelected: true, in: theme)
                    == theme.textPrimary.color
            )
            let opacity = theme.mode == .dark ? 0.31 : 0.22
            #expect(
                FolderSidebarSectionHeaderStyle.macOSSelectionFill(isFocused: true, in: theme)
                    == theme.info.color.opacity(opacity)
            )
            #expect(
                FolderSidebarSectionHeaderStyle.macOSSelectionFill(isFocused: false, in: theme)
                    == theme.info.color.opacity(opacity * 0.68)
            )
        }
        for theme in [BrevTheme.brevPaper, .brevForest, .brevSlate] {
            #expect(
                FolderSidebarSectionHeaderStyle.macOSSelectionFill(isFocused: true, in: theme)
                    == theme.selection.color
            )
            #expect(
                FolderSidebarSectionHeaderStyle.macOSSelectionFill(isFocused: false, in: theme)
                    == theme.selection.color.opacity(0.68)
            )
        }
        let macMetrics = FolderSidebarPresentation.layoutMetrics(for: .macOS)
        #expect(macMetrics.folderRowMinimumHeight == 32)
        #expect(macMetrics.sourceHeaderMinimumHeight == 26)
        #expect(macMetrics.sectionSpacing == BrevSpacing.lg)

        let account = BrevAccount.preview
        let mailbox = Mailbox(id: "primary", email: account.emailAddress, displayName: account.displayName)
        let sourceID = MailSourceID(accountID: account.id, mailboxID: mailbox.id)
        let candidates = MailboxFavorite.candidates(sections: [
            MailSourceSection(id: sourceID, account: account, mailbox: mailbox, folders: [
                Folder(id: "inbox", name: "Inbox", role: .inbox),
                Folder(id: "drafts", name: "Drafts", role: .drafts),
                Folder(id: "sent", name: "Sent", role: .sent),
            ]),
        ])
        let draftsFavorite = candidates.first { $0.id == .folder(SourceFolderID(sourceID: sourceID, folderID: "drafts")) }
        #expect(draftsFavorite?.symbol == "doc.text")
    }

    @Test("macOS 26 sidebar honors default glass, explicit Off, sidebar opacity endpoints, and Reduce Transparency")
    func surfacePolicy() {
        // Out-of-the-box macOS 26 (no explicit mode saved yet) tints floating glass with the canvas.
        #expect(
            FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: false,
                preferences: .defaults,
                hasSavedSidebarOpacity: false
            ) == .nativeFloatingGlass(overlayOpacity: 0.85)
        )
        #expect(
            FolderSidebarSurfacePolicy.usesSoftScrollEdgeEffect(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: false,
                preferences: .defaults,
                hasSavedSidebarOpacity: false
            )
        )

        // Explicit Off (.solid) restores the solid themed surface.
        let explicitSolid = WindowAppearancePreferences(mode: .solid, scope: .mainWindow)
        #expect(
            FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: true,
                preferences: explicitSolid
            ) == .themedSurface
        )
        #expect(
            !FolderSidebarSurfacePolicy.usesSoftScrollEdgeEffect(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: true,
                preferences: explicitSolid
            )
        )

        // Explicit legacy vibrancy modes (.subtle, .frosted) delegate to BrevWindowSurfaceBackground + slider.
        for legacyMode in [WindowTranslucencyMode.subtle, .frosted] {
            let prefs = WindowAppearancePreferences(mode: legacyMode, scope: .sidebarOnly, sidebarOpacity: 1.0)
            #expect(
                FolderSidebarSurfacePolicy.style(
                    isMacOS26OrLater: true,
                    reduceTransparency: false,
                    hasSavedMode: true,
                    preferences: prefs,
                    hasSavedSidebarOpacity: true
                ) == .themedSurface
            )
        }

        // Explicit .glass without a custom sidebar opacity keeps pure native Liquid Glass.
        let glassDefault = WindowAppearancePreferences(mode: .glass, scope: .sidebarOnly)
        #expect(
            FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: true,
                preferences: glassDefault,
                hasSavedSidebarOpacity: false
            ) == .nativeFloatingGlass(overlayOpacity: 0)
        )

        // Explicit .glass with sidebarOpacity slider endpoints (min translucent vs 100% opaque).
        let glassMin = WindowAppearancePreferences(mode: .glass, scope: .sidebarOnly, sidebarOpacity: 0.0)
        #expect(
            FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: true,
                preferences: glassMin,
                hasSavedSidebarOpacity: true
            ) == .nativeFloatingGlass(overlayOpacity: WindowAppearancePreferences.sidebarOpacityRange.lowerBound)
        )
        let glassOpaque = WindowAppearancePreferences(mode: .glass, scope: .sidebarOnly, sidebarOpacity: 1.0)
        #expect(
            FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: true,
                preferences: glassOpaque,
                hasSavedSidebarOpacity: true
            ) == .nativeFloatingGlass(overlayOpacity: 1.0)
        )
        #expect(
            !FolderSidebarSurfacePolicy.usesSoftScrollEdgeEffect(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: true,
                preferences: glassOpaque,
                hasSavedSidebarOpacity: true
            )
        )

        // Reduce Transparency and macOS < 26 always fall back to the themed surface.
        #expect(
            FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: true,
                reduceTransparency: true,
                hasSavedMode: false,
                preferences: glassDefault
            ) == .themedSurface
        )
        #expect(
            FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: false,
                reduceTransparency: false,
                hasSavedMode: false,
                preferences: glassDefault
            ) == .themedSurface
        )
    }

    @Test("persisted Appearance reset restores macOS 26 native glass while explicit Off stays solid")
    func persistedResetRestoresNativeGlassWhileExplicitOffStaysSolid() throws {
        let suiteName = "FolderSidebarChromePresentationTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        func resolvedStyle() -> FolderSidebarSurfaceStyle {
            FolderSidebarSurfacePolicy.style(
                isMacOS26OrLater: true,
                reduceTransparency: false,
                hasSavedMode: defaults.string(forKey: WindowAppearancePreferenceKey.mode) != nil,
                preferences: WindowAppearancePreferences.load(from: defaults),
                hasSavedSidebarOpacity: defaults.object(forKey: WindowAppearancePreferenceKey.sidebarOpacity) != nil
            )
        }

        // Fresh defaults -> automatic native floating Liquid Glass.
        #expect(resolvedStyle() == .nativeFloatingGlass(overlayOpacity: 0.85))

        // Explicit Off saves `.solid` -> themed opaque sidebar.
        WindowAppearancePreferences(mode: .solid, scope: .mainWindow).save(to: defaults)
        #expect(resolvedStyle() == .themedSurface)

        // Appearance reset clears override keys -> returns to automatic native Liquid Glass.
        WindowAppearancePreferences.reset(in: defaults)
        #expect(WindowAppearancePreferences.load(from: defaults) == .defaults)
        #expect(resolvedStyle() == .nativeFloatingGlass(overlayOpacity: 0.85))
    }

    @Test("macOS top profile switcher hides for single-profile workspaces and shows for multi-profile")
    func profileSwitcherVisibility() {
        #expect(!FolderSidebarProfileSwitcherPolicy.showsTopBar(profileCount: 0))
        #expect(!FolderSidebarProfileSwitcherPolicy.showsTopBar(profileCount: 1))
        #expect(FolderSidebarProfileSwitcherPolicy.showsTopBar(profileCount: 2))
        #expect(FolderSidebarProfileSwitcherPolicy.showsTopBar(profileCount: 5))
    }

    @Test("section header actions and Smart Views / account chevrons stay quiet at rest and reveal on hover or focus")
    func sectionHeaderHoverAndFocusVisibility() {
        #expect(FolderSidebarSectionHeaderActionVisibility.trailingActionOpacity(isHovered: false, isFocused: false) == 0)
        #expect(FolderSidebarSectionHeaderActionVisibility.trailingActionOpacity(isHovered: true, isFocused: false) == 1)
        #expect(FolderSidebarSectionHeaderActionVisibility.trailingActionOpacity(isHovered: false, isFocused: true) == 1)
        #expect(FolderSidebarSectionHeaderActionVisibility
            .accountDisclosureChevronOpacity(isHovered: false, isFocused: false) == 0)
        #expect(FolderSidebarSectionHeaderActionVisibility
            .accountDisclosureChevronOpacity(isHovered: true, isFocused: false) == 1)
        #expect(FolderSidebarSectionHeaderActionVisibility
            .accountDisclosureChevronOpacity(isHovered: false, isFocused: true) == 1)
        #expect(FolderSidebarSectionHeaderActionVisibility
            .accountDisclosureChevronOpacity(isHovered: false, isFocused: false, isExpanded: false) > 0)
        // Smart Views stays subtly discoverable even while expanded.
        let smartExpanded = FolderSidebarSectionHeaderActionVisibility
            .smartViewsDisclosureChevronOpacity(isHovered: false, isFocused: false, isExpanded: true)
        let smartCollapsed = FolderSidebarSectionHeaderActionVisibility
            .smartViewsDisclosureChevronOpacity(isHovered: false, isFocused: false, isExpanded: false)
        #expect(smartExpanded > 0 && smartExpanded < smartCollapsed)
        #expect(FolderSidebarSectionHeaderActionVisibility
            .smartViewsDisclosureChevronOpacity(isHovered: true, isFocused: false, isExpanded: true) == 1)
    }

    @Test("desktop Favorites auto-hides redundant single-account All Inboxes unless customized or active")
    func desktopFavoritesSingleAccountPolicy() {
        let allInboxes = MailboxFavorite(
            id: .allInboxes,
            title: "All Inboxes",
            subtitle: nil,
            symbol: "tray.2",
            role: .inbox,
            count: 3,
            countDescription: "3 unread",
            isDefault: true
        )
        let drafts = MailboxFavorite(
            id: .folder(SourceFolderID(
                sourceID: MailSourceID(accountID: "acct", mailboxID: "primary"),
                folderID: "drafts"
            )),
            title: "Drafts",
            subtitle: "Work",
            symbol: "doc.text",
            role: .drafts,
            count: 1,
            countDescription: "1 drafts",
            isDefault: false
        )
        let defaults = MailboxFavorites(data: Data())

        // Single account with uncustomized All Inboxes hides the redundant section.
        #expect(!FolderSidebarDesktopFavoritesPolicy.showsSection(
            sourceCount: 1,
            favorites: defaults,
            visibleFavorites: [allInboxes],
            isUnifiedInboxSelected: false
        ))
        // Multi-account workspaces always show Favorites.
        #expect(FolderSidebarDesktopFavoritesPolicy.showsSection(
            sourceCount: 2,
            favorites: defaults,
            visibleFavorites: [allInboxes],
            isUnifiedInboxSelected: false
        ))
        // Active All Inboxes selection keeps the section visible even with one account.
        #expect(FolderSidebarDesktopFavoritesPolicy.showsSection(
            sourceCount: 1,
            favorites: defaults,
            visibleFavorites: [allInboxes],
            isUnifiedInboxSelected: true
        ))
        // Customized Favorites stay visible even with one account.
        var customized = MailboxFavorites(data: Data())
        customized.setVisible(true, id: drafts.id)
        #expect(FolderSidebarDesktopFavoritesPolicy.showsSection(
            sourceCount: 1,
            favorites: customized,
            visibleFavorites: [allInboxes, drafts],
            isUnifiedInboxSelected: false
        ))
    }

    @Test("account header Account Settings action prefers dedicated Accounts-pane callback and falls back cleanly")
    func accountSettingsActionResolution() {
        var invoked: [String] = []
        let dedicated = FolderSidebarAccountSettingsAction.resolve(
            onOpenAccountSettings: { invoked.append("accounts") },
            footerOpenSettings: { invoked.append("footer") },
            fallbackOpenSettings: { invoked.append("fallback") }
        )
        dedicated?()
        #expect(invoked == ["accounts"])

        let footerFallback = FolderSidebarAccountSettingsAction.resolve(
            onOpenAccountSettings: nil,
            footerOpenSettings: { invoked.append("footer") },
            fallbackOpenSettings: { invoked.append("fallback") }
        )
        footerFallback?()
        #expect(invoked == ["accounts", "footer"])

        let genericFallback = FolderSidebarAccountSettingsAction.resolve(
            onOpenAccountSettings: nil,
            footerOpenSettings: nil,
            fallbackOpenSettings: { invoked.append("fallback") }
        )
        genericFallback?()
        #expect(invoked == ["accounts", "footer", "fallback"])
    }

    @Test("footer status says offline before anything else")
    func offlineWins() {
        let status = FolderSidebarSyncStatus(isOnline: false, isRefreshing: true, progress: (1, 4))
        #expect(status == .offline)
        #expect(status.symbolName == "wifi.slash")
    }

    @Test("footer status shows sync progress, then a refresh, then up to date")
    func syncingStates() {
        #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: true, progress: (2, 5))
            == .syncing(completed: 2, total: 5))
        #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: true, progress: nil) == .checking)
        #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: false, progress: nil) == .upToDate)
        // A finished or empty progress report is not "syncing".
        #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: false, progress: (5, 5)) == .upToDate)
        #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: false, progress: (0, 0)) == .upToDate)
    }

    @Test("a sign-in or provider problem is never shown as up to date")
    func healthProblemsNeedAttention() {
        for state in [SyncHealthState.authenticationRequired, .providerError, .degraded] {
            #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: false, progress: nil, health: state)
                == .needsAttention)
            #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: true, progress: (1, 3), health: state)
                == .needsAttention)
        }
        // Offline still comes first, and healthy or busy states change nothing.
        #expect(FolderSidebarSyncStatus(isOnline: false, isRefreshing: false, progress: nil,
                                        health: .authenticationRequired) == .offline)
        // A server that can't be reached is offline even when the network is up.
        #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: false, progress: nil, health: .offline)
            == .offline)
        for state in [SyncHealthState.healthy, .indexing] {
            #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: false, progress: nil, health: state)
                == .upToDate)
        }
        #expect(FolderSidebarSyncStatus.needsAttention.tint == .warning)
    }

    @Test("an account that is catching up is never shown as up to date")
    func catchingUp() {
        for isRefreshing in [true, false] {
            #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: isRefreshing, progress: nil, health: .syncing)
                == .gettingMail)
        }
        // A count says more, and no network explains more.
        #expect(FolderSidebarSyncStatus(isOnline: true, isRefreshing: true, progress: (1, 3), health: .syncing)
            == .syncing(completed: 1, total: 3))
        #expect(FolderSidebarSyncStatus(isOnline: false, isRefreshing: true, progress: nil, health: .syncing) == .offline)
        #expect(FolderSidebarSyncStatus.gettingMail.tint == .neutral)
        #expect(FolderSidebarSyncStatus.gettingMail.title != FolderSidebarSyncStatus.upToDate.title)
    }

    @Test("footer identity uses the first account's name, else its address")
    func footerIdentity() {
        let named = BrevAccount(id: "a", displayName: "Alex Chen", emailAddress: "alex@example.org")
        let unnamed = BrevAccount(id: "b", displayName: " ", emailAddress: "me@example.org")
        #expect(FolderSidebarFooterIdentity(accounts: [named, unnamed])
            == FolderSidebarFooterIdentity(name: "Alex Chen", initials: "AC"))
        #expect(FolderSidebarFooterIdentity(accounts: [unnamed])
            == FolderSidebarFooterIdentity(name: "me@example.org", initials: "M"))
        #expect(FolderSidebarFooterIdentity(accounts: []) == nil)
    }
}
