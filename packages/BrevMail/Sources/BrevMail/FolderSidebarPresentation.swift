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
import BrevSettings
import Foundation

struct FolderSidebarStatus: Equatable, Sendable {
    let title: String
    let icon: String
    let subtitle: String
    let actionTitle: String?
}

struct FolderSidebarMailboxHeaderPresentation: Equatable, Sendable {
    let isDisabled: Bool
    let statusMessage: String?
}

enum FolderSidebarPlatform: Equatable, Sendable {
    case iPhone
    case iPad
    case macOS
}

enum FolderSidebarSourceExpansionPolicy {
    private enum CachedExpandedSourceIDs {
        case decoded(Set<MailSourceID>)
        case invalid
    }

    private static let decodeCacheLock = NSLock()
    private nonisolated(unsafe) static var decodeCache: [Data: CachedExpandedSourceIDs] = [:]
    private static let maxDecodeCacheEntries = 16

    /// Decodes persisted expanded source IDs with a bounded raw-`Data` in-memory
    /// cache so repeated sidebar renders never re-run `JSONDecoder` for unchanged bytes.
    static func decodeExpandedSourceIDs(
        from data: Data,
        decode: (Data) -> Set<MailSourceID>? = {
            try? JSONDecoder().decode(Set<MailSourceID>.self, from: $0)
        }
    ) -> Set<MailSourceID>? {
        guard !data.isEmpty else { return nil }
        if let cached = decodeCacheLock.withLock({ decodeCache[data] }) {
            switch cached {
            case .decoded(let ids):
                return ids
            case .invalid:
                return nil
            }
        }
        let decoded = decode(data)
        let entry: CachedExpandedSourceIDs = decoded.map { .decoded($0) } ?? .invalid
        decodeCacheLock.withLock {
            if decodeCache.count >= maxDecodeCacheEntries {
                decodeCache.removeAll(keepingCapacity: true)
            }
            decodeCache[data] = entry
        }
        return decoded
    }

    /// Encodes expanded source IDs and seeds the raw-`Data` decode cache so the
    /// matching `@BrevPreference` loopback hits memory without re-decoding JSON.
    static func encodeExpandedSourceIDs(_ ids: Set<MailSourceID>) -> Data {
        guard let encoded = try? JSONEncoder().encode(ids) else { return Data() }
        decodeCacheLock.withLock {
            if decodeCache.count >= maxDecodeCacheEntries {
                decodeCache.removeAll(keepingCapacity: true)
            }
            decodeCache[encoded] = .decoded(ids)
        }
        return encoded
    }

    /// What to store for the open mailboxes, or nil if the same ones are stored already.
    /// JSON writes them in a different order each time, so this compares the mailboxes and
    /// not the data. Every stored setting updates the whole mail window.
    static func changedData(from stored: Data, to ids: Set<MailSourceID>) -> Data? {
        decodeExpandedSourceIDs(from: stored) == ids ? nil : encodeExpandedSourceIDs(ids)
    }

    static func resetDecodeCacheForTesting() {
        decodeCacheLock.withLock {
            decodeCache.removeAll()
        }
    }

    /// Restores local disclosure choices, including hidden profile members and an empty selection.
    static func restoredExpandedSourceIDs(
        from data: Data, sourceIDs: [MailSourceID], selectedSourceID: MailSourceID?, initiallyCollapsed: Bool = false
    ) -> Set<MailSourceID> {
        if let saved = decodeExpandedSourceIDs(from: data) { return saved }
        if initiallyCollapsed { return [] }
        return initialExpandedSourceIDs(sourceIDs: sourceIDs, selectedSourceID: selectedSourceID)
    }

    static func initialExpandedSourceIDs(
        sourceIDs: [MailSourceID],
        selectedSourceID: MailSourceID?
    ) -> Set<MailSourceID> {
        if let selectedSourceID, sourceIDs.contains(selectedSourceID) {
            return [selectedSourceID]
        }
        guard let firstSourceID = sourceIDs.first else { return [] }
        return [firstSourceID]
    }

    static func expandingSelection(
        _ selectedSourceID: MailSourceID,
        in expandedSourceIDs: Set<MailSourceID>
    ) -> Set<MailSourceID> {
        expandedSourceIDs.union([selectedSourceID])
    }

    static func toggling(
        _ sourceID: MailSourceID,
        in expandedSourceIDs: Set<MailSourceID>
    ) -> Set<MailSourceID> {
        var updated = expandedSourceIDs
        if updated.contains(sourceID) {
            updated.remove(sourceID)
        } else {
            updated.insert(sourceID)
        }
        return updated
    }
}

enum FolderSidebarSmartViewPresentation {
    /// Whether the Smart Views section is open.
    ///
    /// Selecting a smart view reveals the section, but only as a default: it was
    /// an `||`, which meant a selected smart view pinned the section open and the
    /// disclosure control did nothing. `userExpanded` is `nil` until the user
    /// touches that control, and their choice wins from then on — collapsing a
    /// section that contains the selection is ordinary behaviour everywhere else
    /// on the platform.
    static func isExpanded(
        userExpanded: Bool?,
        hasSelectedSmartView: Bool
    ) -> Bool {
        if let userExpanded { return userExpanded }
        return hasSelectedSmartView
    }

    /// The `userExpanded` value that flips whatever is currently on screen.
    static func toggled(
        userExpanded: Bool?,
        hasSelectedSmartView: Bool
    ) -> Bool {
        !isExpanded(
            userExpanded: userExpanded,
            hasSelectedSmartView: hasSelectedSmartView
        )
    }
}

/// VoiceOver copy for the Mailboxes list, kept out of the views so it can be tested.
enum FolderSidebarAccessibility {
    /// "16 unread". `nil` at zero so VoiceOver never announces "0 unread".
    static func unreadValue(count: Int) -> String? {
        count > 0 ? String(localized: "\(count) unread", bundle: .module) : nil
    }

    /// The spoken value of an account header. A collapsed account hides its
    /// folders, so its inbox unread count rides along with the state instead of
    /// being swallowed by the header's label.
    static func accountHeaderValue(isExpanded: Bool, unreadCount: Int) -> String {
        let state = isExpanded
            ? String(localized: "Expanded mailbox", bundle: .module)
            : String(localized: "Collapsed mailbox", bundle: .module)
        guard !isExpanded, let unread = unreadValue(count: unreadCount) else { return state }
        return "\(state), \(unread)"
    }
}

enum FolderSidebarSelectionPresentation {
    static let cornerRadius: CGFloat = 10
    static let globalActionOpacity = 0.18
    static let folderOpacity = 0.26
}

struct FolderSidebarLayoutMetrics: Equatable, Sendable {
    /// Horizontal gap between the leading disclosure gutter and the folder icon
    /// on macOS.
    static let macOSDisclosureToIconSpacing: CGFloat = BrevSpacing.xxs

    let sidebarPadding: CGFloat
    let sectionSpacing: CGFloat
    let dividerVerticalPadding: CGFloat
    let profilePickerMinimumHeight: CGFloat
    let sourceHeaderMinimumHeight: CGFloat
    let folderRowMinimumHeight: CGFloat
    let disclosureHitSize: CGFloat
    let iconWidth: CGFloat
    let unreadBadgeMinimumWidth: CGFloat
    let unreadBadgeMinimumHeight: CGFloat
    let sourceHeaderHorizontalPadding: CGFloat
    let sourceHeaderVerticalPadding: CGFloat
    let folderRowBaseLeadingPadding: CGFloat
    let folderRowDepthIndent: CGFloat
    let folderRowTrailingPadding: CGFloat
    let folderRowVerticalPadding: CGFloat

    func folderRowLeadingPadding(depth: Int) -> CGFloat {
        folderRowBaseLeadingPadding + CGFloat(depth) * folderRowDepthIndent
    }

    /// Outer leading rail inside `sidebarPadding` for macOS section headers
    /// (`Favorites`, `Smart Views`, account headings), the multi-profile pill,
    /// and the footer strip.
    var macOSSectionHeaderLeadingInset: CGFloat {
        BrevSpacing.xs
    }

    /// Inward leading rail inside `sidebarPadding` for top-level macOS row
    /// icons (`Favorites`, `Smart Views`, `Assistant`, `Outbox`, `Plugins`, and
    /// depth-0 folders), indented past the leading disclosure chevron gutter.
    var macOSRowLeadingInset: CGFloat {
        folderRowLeadingPadding(depth: 0)
            + disclosureHitSize
            + Self.macOSDisclosureToIconSpacing
    }
}

public struct FolderSidebarVisibilityPreferences: Equatable, Sendable {
    public let showStarred: Bool
    public let showSnoozed: Bool
    public let showScheduled: Bool
    public let showAllMail: Bool
    public let showSpam: Bool
    public let showTrash: Bool
    public let showArchive: Bool
    /// Renders the leading SF-symbol column on sidebar rows. Turning this off
    /// collapses row labels to the icon column for a denser, text-only rail.
    public let showIcons: Bool

    public static let defaults = FolderSidebarVisibilityPreferences(
        showStarred: true,
        showSnoozed: true,
        showScheduled: true,
        showAllMail: false,
        showSpam: true,
        showTrash: true,
        showArchive: true
    )

    public init(
        showStarred: Bool,
        showSnoozed: Bool,
        showScheduled: Bool,
        showAllMail: Bool,
        showSpam: Bool,
        showTrash: Bool,
        showArchive: Bool,
        showIcons: Bool = true
    ) {
        self.showStarred = showStarred
        self.showSnoozed = showSnoozed
        self.showScheduled = showScheduled
        self.showAllMail = showAllMail
        self.showSpam = showSpam
        self.showTrash = showTrash
        self.showArchive = showArchive
        self.showIcons = showIcons
    }

    public func isVisible(_ role: FolderRole) -> Bool {
        switch role {
        case .starred: return showStarred
        case .snoozed: return showSnoozed
        case .scheduled: return showScheduled
        case .allMail: return showAllMail
        case .spam: return showSpam
        case .trash: return showTrash
        case .archive: return showArchive
        default: return true
        }
    }
}

struct FolderSidebarRow: Equatable, Identifiable, Sendable {
    let folder: Folder
    let depth: Int
    let hasChildren: Bool

    var id: Folder.ID { folder.id }
}

struct FolderSidebarContextMenuPresentation: Equatable, Sendable {
    let canCreateSubfolder: Bool
    let canMarkAllAsRead: Bool
    let canSetLocalName: Bool
    let canClearLocalName: Bool
    let canRenameFolder: Bool
    let canDeleteFolder: Bool
    let canFlushFolder: Bool
    let canHideFolder: Bool
    let flushActionTitle: String
}

enum FolderSidebarContextMenuAction: Hashable, Sendable {
    case openInNewWindow
    case newSubfolder
    case collapseAll
    case expandAll
    case markAllAsRead
    case customizeFolder
    case setLocalName
    case clearLocalName
    case hideFromMailboxList
    case renameFolder
    case deleteFolder
    case flushFolder
    case refresh
    case showInProfile
    case accountSettings
    case properties
    case downloadOffline
}

enum FolderSidebarContextMenuRole: Equatable, Sendable {
    case destructive
}

struct FolderSidebarContextMenuActionPresentation: Equatable, Sendable {
    let action: FolderSidebarContextMenuAction
    let title: String
    let symbolName: String
    let isEnabled: Bool
    let role: FolderSidebarContextMenuRole?

    init(
        action: FolderSidebarContextMenuAction,
        title: String,
        symbolName: String,
        isEnabled: Bool = true,
        role: FolderSidebarContextMenuRole? = nil
    ) {
        self.action = action
        self.title = title
        self.symbolName = symbolName
        self.isEnabled = isEnabled
        self.role = role
    }
}

struct FolderSidebarContextMenuSection: Equatable, Sendable {
    let actions: [FolderSidebarContextMenuActionPresentation]
}

struct FolderSidebarDesktopContextMenuPresentation: Equatable, Sendable {
    let sections: [FolderSidebarContextMenuSection]

    func action(_ action: FolderSidebarContextMenuAction) -> FolderSidebarContextMenuActionPresentation? {
        for section in sections {
            if let match = section.actions.first(where: { $0.action == action }) {
                return match
            }
        }
        return nil
    }
}

/// Carries a folder-load failure message together with a flag that
/// tells the UI whether the underlying error was a network failure.
/// This lets the sidebar show gentler copy when the device is offline.
public struct FolderLoadError: Equatable, Sendable {
    public let message: String
    public let isNetworkError: Bool

    public init(message: String, isNetworkError: Bool) {
        self.message = message
        self.isNetworkError = isNetworkError
    }
}

/// The account-level "New Folder…" / "New Label…" context-menu item.
struct FolderSidebarAccountCreateAction: Equatable, Sendable {
    let title: String
    let symbolName: String
    /// True when the account's folders are labels (`.foldersAreLabels`).
    let isLabel: Bool
    let isEnabled: Bool
}

/// What goes when a folder is deleted. The question before it says so.
enum FolderDeletion: Equatable {
    /// A label is only a mark. Its messages stay in the account.
    case label
    /// The mail server refuses to delete a folder that still has something in it.
    case emptyFolder
    /// The mail server deletes the folder with everything in it.
    case folderAndMail
    /// Folders on this device go with their subfolders (ADR-0077).
    case localFolders

    init(accountID: BrevAccount.ID, capabilities: BackendExtendedCapabilities) {
        if accountID == LocalMailBackend.accountID {
            self = .localFolders
        } else if capabilities.contains(.foldersAreLabels) {
            self = .label
        } else if capabilities.contains(.deletesOnlyEmptyFolders) {
            self = .emptyFolder
        } else {
            self = .folderAndMail
        }
    }

    /// The consequence, under the question.
    var message: String {
        switch self {
        case .label:
            String(localized: "Only the label goes. Its messages stay in your account.", bundle: .module)
        case .emptyFolder:
            String(
                localized: "The mail server only deletes empty folders. Move or delete what is in it first.",
                bundle: .module
            )
        case .folderAndMail:
            String(
                localized: "The mail in it is deleted from the server for good. This cannot be undone.",
                bundle: .module
            )
        case .localFolders:
            String(
                localized: "All mail and subfolders in it are deleted for good. This cannot be undone.",
                bundle: .module
            )
        }
    }
}

enum FolderSidebarPresentation {
    /// The account-level create item for a server account, chosen from its
    /// capabilities only. Nil for the local account (it has "New Local
    /// Folder…") and for accounts that cannot create folders. A nil
    /// `accountID` is the single selected server account.
    static func accountCreateFolderAction(
        accountID: BrevAccount.ID?,
        capabilities: BackendCapabilities,
        isLabel: Bool,
        isActionBlocked: Bool
    ) -> FolderSidebarAccountCreateAction? {
        guard accountID != LocalMailBackend.accountID, capabilities.contains(.folderCreate) else { return nil }
        return FolderSidebarAccountCreateAction(
            title: isLabel
                ? String(localized: "New Label…", bundle: .module)
                : String(localized: "New Folder…", bundle: .module),
            symbolName: isLabel ? "tag" : "folder.badge.plus",
            isLabel: isLabel,
            isEnabled: !isActionBlocked
        )
    }

    /// Title of the per-folder create item; label accounts say "Nested Label".
    static func subfolderActionTitle(isLabel: Bool) -> String {
        isLabel
            ? String(localized: "New Nested Label…", bundle: .module)
            : String(localized: "New Subfolder…", bundle: .module)
    }

    /// Title of the per-folder create prompt.
    static func subfolderPromptTitle(isLabel: Bool) -> String {
        isLabel
            ? String(localized: "newNestedLabel.action", bundle: .module)
            : String(localized: "newSubfolder.action", bundle: .module)
    }

    /// Title of the account-level create prompt.
    static func newFolderPromptTitle(isLabel: Bool) -> String {
        isLabel
            ? String(localized: "newLabel.action", bundle: .module)
            : String(localized: "newFolder.action", bundle: .module)
    }

    /// Title of the sheet with a folder's icon and colour. Its menu item asks first.
    static func customizeFolderTitle(isLabel: Bool) -> String {
        isLabel
            ? String(localized: "Customize Label", bundle: .module)
            : String(localized: "Customize Folder", bundle: .module)
    }

    /// Title of the rename prompt. Its menu item asks first.
    static func renameFolderTitle(isLabel: Bool) -> String {
        isLabel
            ? String(localized: "Rename Label", bundle: .module)
            : String(localized: "Rename Folder", bundle: .module)
    }

    private static func hideFolderTitle(isLabel: Bool) -> String {
        isLabel
            ? String(localized: "Hide Label", bundle: .module)
            : String(localized: "Hide Folder", bundle: .module)
    }

    private static func deleteFolderTitle(isLabel: Bool) -> String {
        isLabel
            ? String(localized: "Delete Label", bundle: .module)
            : String(localized: "Delete Folder", bundle: .module)
    }

    /// Whether a source exposes the provider-backed label/thread model used by
    /// the native sidebar presentation. The combination deliberately stays
    /// provider-neutral so generic IMAP sources keep their existing chrome.
    static func isProviderNativeLabelSource(capabilities: BackendCapabilities) -> Bool {
        capabilities.contains([.providerAPI, .labels, .serverSideThreading])
    }

    /// Returns per-source visibility without mutating the persisted generic
    /// preference. Provider-native label sources always expose All Mail.
    static func effectiveVisibility(
        capabilities: BackendCapabilities,
        persisted: FolderSidebarVisibilityPreferences
    ) -> FolderSidebarVisibilityPreferences {
        guard isProviderNativeLabelSource(capabilities: capabilities) else {
            return persisted
        }
        return FolderSidebarVisibilityPreferences(
            showStarred: persisted.showStarred,
            showSnoozed: persisted.showSnoozed,
            showScheduled: persisted.showScheduled,
            showAllMail: true,
            showSpam: persisted.showSpam,
            showTrash: persisted.showTrash,
            showArchive: persisted.showArchive,
            showIcons: persisted.showIcons
        )
    }

    static func layoutMetrics(
        for platform: FolderSidebarPlatform,
        density: MailboxListDensity = .comfortable
    ) -> FolderSidebarLayoutMetrics {
        let base: FolderSidebarLayoutMetrics
        switch platform {
        case .iPhone, .iPad:
            base = touchLayoutMetrics
        case .macOS:
            base = macOSLayoutMetrics
        }
        return densityAdjustedLayoutMetrics(base, platform: platform, density: density)
    }

    private static func densityAdjustedLayoutMetrics(
        _ base: FolderSidebarLayoutMetrics,
        platform: FolderSidebarPlatform,
        density: MailboxListDensity
    ) -> FolderSidebarLayoutMetrics {
        let folderRowMinimumHeight: CGFloat
        let sourceHeaderMinimumHeight: CGFloat
        let profilePickerMinimumHeight: CGFloat
        let folderRowVerticalPadding: CGFloat
        switch platform {
        case .iPhone, .iPad:
            // The button already owns a 44-point hit region. Do not add another
            // layer of padding around it in the default mobile folder list.
            folderRowMinimumHeight = 44
            sourceHeaderMinimumHeight = max(base.sourceHeaderMinimumHeight, folderRowMinimumHeight)
            profilePickerMinimumHeight = max(44, folderRowMinimumHeight)
            folderRowVerticalPadding = switch density {
            case .compact, .comfortable: 0
            case .spacious: density.sidebarRowVerticalPadding
            }
        case .macOS:
            folderRowMinimumHeight = switch density {
            case .compact: 24
            case .comfortable: 32
            case .spacious: 38
            }
            sourceHeaderMinimumHeight = switch density {
            case .compact: 20
            case .comfortable: 26
            case .spacious: 30
            }
            profilePickerMinimumHeight = switch density {
            case .compact: 28
            case .comfortable: 32
            case .spacious: 38
            }
            folderRowVerticalPadding = density.sidebarRowVerticalPadding
        }

        return FolderSidebarLayoutMetrics(
            sidebarPadding: base.sidebarPadding,
            sectionSpacing: base.sectionSpacing,
            dividerVerticalPadding: base.dividerVerticalPadding,
            profilePickerMinimumHeight: profilePickerMinimumHeight,
            sourceHeaderMinimumHeight: sourceHeaderMinimumHeight,
            folderRowMinimumHeight: folderRowMinimumHeight,
            disclosureHitSize: base.disclosureHitSize,
            iconWidth: base.iconWidth,
            unreadBadgeMinimumWidth: base.unreadBadgeMinimumWidth,
            unreadBadgeMinimumHeight: base.unreadBadgeMinimumHeight,
            sourceHeaderHorizontalPadding: base.sourceHeaderHorizontalPadding,
            sourceHeaderVerticalPadding: max(
                base.sourceHeaderVerticalPadding,
                density.chromeVerticalPadding / 2
            ),
            folderRowBaseLeadingPadding: base.folderRowBaseLeadingPadding,
            folderRowDepthIndent: base.folderRowDepthIndent,
            folderRowTrailingPadding: base.folderRowTrailingPadding,
            folderRowVerticalPadding: folderRowVerticalPadding
        )
    }

    private static let touchLayoutMetrics = FolderSidebarLayoutMetrics(
        sidebarPadding: BrevSpacing.sm,
        sectionSpacing: 0,
        dividerVerticalPadding: BrevSpacing.xs,
        profilePickerMinimumHeight: 44,
        sourceHeaderMinimumHeight: 44,
        folderRowMinimumHeight: 44,
        disclosureHitSize: 44,
        iconWidth: 20,
        unreadBadgeMinimumWidth: 20,
        unreadBadgeMinimumHeight: 18,
        sourceHeaderHorizontalPadding: BrevSpacing.xs,
        sourceHeaderVerticalPadding: BrevSpacing.xs,
        folderRowBaseLeadingPadding: BrevSpacing.xs,
        folderRowDepthIndent: BrevSpacing.md,
        folderRowTrailingPadding: BrevSpacing.sm,
        folderRowVerticalPadding: BrevSpacing.xs
    )

    private static let macOSLayoutMetrics = FolderSidebarLayoutMetrics(
        sidebarPadding: BrevSpacing.sm,
        sectionSpacing: BrevSpacing.lg,
        dividerVerticalPadding: BrevSpacing.xxs,
        profilePickerMinimumHeight: 28,
        sourceHeaderMinimumHeight: 20,
        folderRowMinimumHeight: 24,
        // Leading disclosure gutter keeps every folder icon aligned on one
        // vertical column while retaining a reliable macOS hit target.
        disclosureHitSize: 16,
        iconWidth: 16,
        unreadBadgeMinimumWidth: 18,
        unreadBadgeMinimumHeight: 16,
        sourceHeaderHorizontalPadding: BrevSpacing.sm,
        sourceHeaderVerticalPadding: BrevSpacing.xxs,
        folderRowBaseLeadingPadding: 0,
        // Child icons start under their parent's label by one icon column.
        folderRowDepthIndent: 16,
        folderRowTrailingPadding: BrevSpacing.sm,
        folderRowVerticalPadding: BrevSpacing.xxs
    )

    /// Large title of the Mailboxes screen: "Mailboxes" for the all-mailboxes
    /// profile, otherwise the active profile's name.
    static func navigationTitle(activeProfileID: MailProfile.ID, profiles: [MailProfile]) -> String {
        let selectedID = MailProfileSelectionPolicy.selectedProfileID(activeProfileID, profiles: profiles)
        guard selectedID != MailProfile.allMailboxesID,
              let name = profiles.first(where: { $0.id == selectedID })?.name
        else { return String(localized: "Mailboxes", bundle: .module) }
        return name
    }

    static func mailboxHeader(
        isSwitchingMailbox: Bool,
        isBlocked: Bool
    ) -> FolderSidebarMailboxHeaderPresentation {
        FolderSidebarMailboxHeaderPresentation(
            isDisabled: isSwitchingMailbox || isBlocked,
            statusMessage: mailboxHeaderStatusMessage(
                isSwitchingMailbox: isSwitchingMailbox,
                isBlocked: isBlocked
            )
        )
    }

    private static func mailboxHeaderStatusMessage(
        isSwitchingMailbox: Bool,
        isBlocked: Bool
    ) -> String? {
        if isSwitchingMailbox { return String(localized: "Switching mailbox…", bundle: .module) }
        if isBlocked { return String(localized: "Finishing current action…", bundle: .module) }
        return nil
    }

    static func contextMenu(
        folder: Folder,
        capabilities: BackendCapabilities,
        isActionBlocked: Bool,
        hasSourceIdentity: Bool = false,
        hasLocalAlias: Bool = false
    ) -> FolderSidebarContextMenuPresentation {
        let canCreateSubfolder = capabilities.contains(.folderCreate) && !isActionBlocked
        let canMarkAllAsRead = folder.unreadCount > 0 && !isActionBlocked
        let canSetLocalName = hasSourceIdentity && !isActionBlocked
        let canClearLocalName = hasLocalAlias && !isActionBlocked
        let canRenameFolder = folder.role == .custom
            && capabilities.contains(.folderRename)
            && !isActionBlocked
        let canDeleteFolder = folder.role == .custom
            && capabilities.contains(.folderDelete)
            && !isActionBlocked
        let canFlushFolder = (folder.role == .trash || folder.role == .spam)
            && capabilities.contains(.folderFlush)
            && !isActionBlocked
        let canHideFolder = hasSourceIdentity && !isActionBlocked

        return FolderSidebarContextMenuPresentation(
            canCreateSubfolder: canCreateSubfolder,
            canMarkAllAsRead: canMarkAllAsRead,
            canSetLocalName: canSetLocalName,
            canClearLocalName: canClearLocalName,
            canRenameFolder: canRenameFolder,
            canDeleteFolder: canDeleteFolder,
            canFlushFolder: canFlushFolder,
            canHideFolder: canHideFolder,
            flushActionTitle: flushFolderTitle(for: folder)
        )
    }

    static func desktopContextMenu(
        folder: Folder,
        capabilities: BackendCapabilities,
        isLabel: Bool = false,
        isActionBlocked: Bool,
        hasSourceIdentity: Bool = false,
        hasLocalAlias: Bool = false,
        hasChildren: Bool = false,
        isExpanded: Bool = true,
        canExpandAll: Bool = false,
        canCollapseAll: Bool = false,
        canShowInProfile: Bool = false,
        canOpenAccountSettings: Bool = false,
        canShowProperties: Bool = false
    ) -> FolderSidebarDesktopContextMenuPresentation {
        // Dead capability inputs `canOpenInNewWindow` / `canDownloadOffline`
        // were removed: no renderer ever consumed them, so a caller could
        // have produced inert menu entries (the honesty problem the UI/UX
        // consistency pass removed). Reintroduce an action only alongside a
        // real `FolderSidebar` handler.
        //
        // What this folder can do at all. An action that never applies to it is
        // left out, as in every other context menu. While other work runs, the
        // actions stay in place and are dimmed.
        let possible = contextMenu(
            folder: folder,
            capabilities: capabilities,
            isActionBlocked: false,
            hasSourceIdentity: hasSourceIdentity,
            hasLocalAlias: hasLocalAlias
        )
        var sections: [FolderSidebarContextMenuSection] = []
        func item(
            _ action: FolderSidebarContextMenuAction,
            _ title: String,
            symbolName: String,
            if isPossible: Bool,
            role: FolderSidebarContextMenuRole? = nil
        ) -> FolderSidebarContextMenuActionPresentation? {
            guard isPossible else { return nil }
            return FolderSidebarContextMenuActionPresentation(
                action: action, title: title, symbolName: symbolName, isEnabled: !isActionBlocked, role: role
            )
        }
        func append(_ items: FolderSidebarContextMenuActionPresentation?...) {
            appendSection(&sections, actions: items.compactMap { $0 })
        }
        append(
            item(
                .newSubfolder, subfolderActionTitle(isLabel: isLabel),
                symbolName: "folder.badge.plus", if: possible.canCreateSubfolder
            )
        )
        let disclosureAction: FolderSidebarContextMenuActionPresentation? = if hasChildren && isExpanded && canCollapseAll {
            .init(
                action: .collapseAll,
                title: String(localized: "Collapse All", bundle: .module),
                symbolName: "rectangle.compress.vertical"
            )
        } else if hasChildren && !isExpanded && canExpandAll {
            .init(
                action: .expandAll,
                title: String(localized: "Expand All", bundle: .module),
                symbolName: "rectangle.expand.vertical"
            )
        } else {
            nil
        }
        append(disclosureAction)
        append(
            item(
                .markAllAsRead, String(localized: "Mark All as Read", bundle: .module),
                symbolName: "envelope.open", if: possible.canMarkAllAsRead
            )
        )
        append(
            item(
                .customizeFolder, customizeFolderTitle(isLabel: isLabel).askingFirst,
                symbolName: "paintpalette", if: possible.canSetLocalName
            ),
            item(
                .setLocalName, String(localized: "Set Local Name…", bundle: .module),
                symbolName: "textformat", if: possible.canSetLocalName
            ),
            item(
                .clearLocalName, String(localized: "Clear Local Name", bundle: .module),
                symbolName: "textformat.alt", if: possible.canClearLocalName
            ),
            item(
                .hideFromMailboxList, hideFolderTitle(isLabel: isLabel),
                symbolName: "eye.slash", if: possible.canHideFolder
            )
        )
        append(
            item(
                .renameFolder, renameFolderTitle(isLabel: isLabel).askingFirst,
                symbolName: "pencil", if: possible.canRenameFolder
            ),
            item(
                .deleteFolder, deleteFolderTitle(isLabel: isLabel).askingFirst,
                symbolName: "trash", if: possible.canDeleteFolder, role: .destructive
            ),
            item(
                .flushFolder, possible.flushActionTitle,
                symbolName: "trash.slash", if: possible.canFlushFolder, role: .destructive
            )
        )
        appendSection(
            &sections,
            actions: [
                .init(
                    action: .refresh,
                    title: String(localized: "Refresh", bundle: .module),
                    symbolName: "arrow.clockwise",
                    isEnabled: !isActionBlocked
                )
            ]
        )
        var accountActions: [FolderSidebarContextMenuActionPresentation] = []
        if canShowInProfile {
            accountActions.append(.init(
                action: .showInProfile,
                title: String(localized: "Show in Profile…", bundle: .module),
                symbolName: "rectangle.stack.person.crop"
            ))
        }
        if canOpenAccountSettings {
            accountActions.append(.init(
                action: .accountSettings,
                title: String(localized: "Account Settings…", bundle: .module),
                symbolName: "gearshape"
            ))
        }
        if canShowProperties {
            accountActions.append(.init(
                action: .properties,
                title: String(localized: "Properties…", bundle: .module),
                symbolName: "info.circle"
            ))
        }
        // NOTE: account-level "Download for Offline" is intentionally NOT offered
        // — there is no renderer for it in FolderSidebar (it would be an inert
        // menu item, the honesty problem #262 removed). Re-add here only once a
        // real handler exists.
        appendSection(&sections, actions: accountActions)
        return FolderSidebarDesktopContextMenuPresentation(sections: sections)
    }

    static func displayName(
        for folder: Folder,
        sourceID: MailSourceID?,
        aliasPreferences: FolderAliasPreferences,
        capabilities: BackendCapabilities = []
    ) -> String {
        if isProviderNativeLabelSource(capabilities: capabilities)
            && (folder.role == .starred || isProviderImportantFolder(folder)) {
            // Gmail names its system labels by their raw IDs ("STARRED").
            if folder.name.caseInsensitiveCompare(folder.id) == .orderedSame {
                return folder.role == .starred
                    ? String(localized: "Starred", bundle: .module)
                    : String(localized: "Important", bundle: .module)
            }
            return folder.name
        }
        return FolderAliasPreferencesPolicy.displayName(
            for: folder,
            sourceID: sourceID,
            preferences: aliasPreferences
        )
    }

    private static func isProviderImportantFolder(_ folder: Folder) -> Bool {
        guard folder.role == .custom else { return false }
        return folder.id.caseInsensitiveCompare("IMPORTANT") == .orderedSame
            || folder.name.caseInsensitiveCompare("Important") == .orderedSame
    }

    private static func flushFolderTitle(for folder: Folder) -> String {
        folder.role == .spam
            ? String(localized: "folder.emptySpam.action", defaultValue: "Empty Spam…", bundle: .module)
            : String(localized: "folder.emptyTrash.action", defaultValue: "Empty Trash…", bundle: .module)
    }

    private static func appendSection(
        _ sections: inout [FolderSidebarContextMenuSection],
        actions: [FolderSidebarContextMenuActionPresentation]
    ) {
        guard !actions.isEmpty else { return }
        sections.append(FolderSidebarContextMenuSection(actions: actions))
    }

    static func status(
        folders: [Folder],
        loadError: FolderLoadError?,
        isOffline: Bool = false
    ) -> FolderSidebarStatus? {
        if let loadError {
            let trimmedError = loadErrorMessage(loadError.message)
            if folders.isEmpty {
                return FolderSidebarStatus(
                    title: String(localized: "couldntLoadFolders.plain", bundle: .module),
                    icon: "exclamationmark.triangle",
                    subtitle: trimmedError,
                    actionTitle: String(localized: "Try Again", bundle: .module)
                )
            }
            if loadError.isNetworkError && isOffline {
                return FolderSidebarStatus(
                    title: String(localized: "Offline", bundle: .module),
                    icon: "wifi.slash",
                    subtitle: String(localized: "Showing saved folders", bundle: .module),
                    actionTitle: String(localized: "Try Again", bundle: .module)
                )
            }
            return FolderSidebarStatus(
                title: String(localized: "Folders may be out of date", bundle: .module),
                icon: "wifi.slash",
                subtitle: String(localized: "Showing saved folders while Brev tries again. \(trimmedError)", bundle: .module),
                actionTitle: String(localized: "Try Again", bundle: .module)
            )
        }
        if folders.isEmpty {
            return FolderSidebarStatus(
                title: String(localized: "Setting up your Inbox", bundle: .module),
                icon: "arrow.triangle.2.circlepath",
                subtitle: String(
                    localized: "Brev is checking this account for folders. Your mail will appear here when the first sync finishes.",
                    bundle: .module
                ),
                actionTitle: String(localized: "Check Again", bundle: .module)
            )
        }
        return nil
    }

    static func visibleRows(
        folders: [Folder],
        visibility: FolderSidebarVisibilityPreferences = .defaults,
        collapsedFolderIDs: Set<Folder.ID> = []
    ) -> [FolderSidebarRow] {
        let visibleFolders = visibleFolders(
            folders,
            visibility: visibility
        )

        var uniqueVisibleFolders: [Folder] = []
        uniqueVisibleFolders.reserveCapacity(visibleFolders.count)
        var foldersByID: [Folder.ID: Folder] = [:]
        for folder in visibleFolders where foldersByID[folder.id] == nil {
            foldersByID[folder.id] = folder
            uniqueVisibleFolders.append(folder)
        }

        var childrenByParentID: [Folder.ID: [Folder]] = [:]
        for folder in uniqueVisibleFolders {
            guard let parentID = folder.parentID,
                  parentID != folder.id,
                  foldersByID[parentID] != nil
            else {
                continue
            }
            childrenByParentID[parentID, default: []].append(folder)
        }

        var rows: [FolderSidebarRow] = []
        var processedFolderIDs: Set<Folder.ID> = []

        func markDescendantsProcessed(
            of folder: Folder,
            ancestors: Set<Folder.ID>
        ) {
            var nextAncestors = ancestors
            nextAncestors.insert(folder.id)
            for child in childrenByParentID[folder.id] ?? [] {
                guard !processedFolderIDs.contains(child.id),
                      !nextAncestors.contains(child.id)
                else {
                    continue
                }
                processedFolderIDs.insert(child.id)
                markDescendantsProcessed(of: child, ancestors: nextAncestors)
            }
        }

        func normalizedFolder(_ folder: Folder, depth: Int) -> Folder {
            guard depth > 0,
                  folder.role == .custom,
                  let parentID = folder.parentID,
                  let parent = foldersByID[parentID]
            else {
                return folder
            }
            let prefix = parent.name + "/"
            guard folder.name.hasPrefix(prefix), folder.name.count > prefix.count else {
                return folder
            }
            return Folder(
                id: folder.id,
                name: String(folder.name.dropFirst(prefix.count)),
                role: folder.role,
                parentID: folder.parentID,
                unreadCount: folder.unreadCount,
                totalCount: folder.totalCount
            )
        }

        func appendRows(
            from folder: Folder,
            depth: Int,
            ancestors: Set<Folder.ID>
        ) {
            guard !processedFolderIDs.contains(folder.id),
                  !ancestors.contains(folder.id)
            else {
                return
            }

            var nextAncestors = ancestors
            nextAncestors.insert(folder.id)
            let appendableChildren = (childrenByParentID[folder.id] ?? []).filter { child in
                !processedFolderIDs.contains(child.id) && !nextAncestors.contains(child.id)
            }
            rows.append(FolderSidebarRow(
                folder: normalizedFolder(folder, depth: depth),
                depth: depth,
                hasChildren: !appendableChildren.isEmpty
            ))
            processedFolderIDs.insert(folder.id)

            guard !collapsedFolderIDs.contains(folder.id) else {
                markDescendantsProcessed(of: folder, ancestors: ancestors)
                return
            }

            for child in appendableChildren {
                appendRows(from: child, depth: depth + 1, ancestors: nextAncestors)
            }
        }

        let roots = uniqueVisibleFolders.filter { folder in
            guard let parentID = folder.parentID else { return true }
            return foldersByID[parentID] == nil
        }

        for root in roots {
            appendRows(from: root, depth: 0, ancestors: [])
        }

        for folder in uniqueVisibleFolders where !processedFolderIDs.contains(folder.id) {
            appendRows(from: folder, depth: 0, ancestors: [])
        }

        return rows
    }

    static func visibleFolders(
        _ folders: [Folder],
        visibility: FolderSidebarVisibilityPreferences
    ) -> [Folder] {
        var hiddenFolderIDs: Set<Folder.ID> = []
        for folder in folders where !visibility.isVisible(folder.role) {
            hiddenFolderIDs.insert(folder.id)
        }

        var didHide = true
        while didHide {
            didHide = false
            for folder in folders where !hiddenFolderIDs.contains(folder.id) {
                guard let parentID = folder.parentID,
                      hiddenFolderIDs.contains(parentID)
                else {
                    continue
                }
                hiddenFolderIDs.insert(folder.id)
                didHide = true
            }
        }

        return folders.filter { !hiddenFolderIDs.contains($0.id) }
    }

    static func loadErrorInfo(for error: any Error) -> FolderLoadError {
        let isNetwork = error is MailBackendError
            && (error as? MailBackendError)?.isNetwork == true
        let message = loadErrorMessage(error.localizedDescription)
        return FolderLoadError(message: message, isNetworkError: isNetwork)
    }

    static func loadErrorMessage(for error: any Error) -> String {
        loadErrorMessage(error.localizedDescription)
    }

    private static func loadErrorMessage(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Couldn't load folders.", bundle: .module) : trimmed
    }
}

/// Persisted per-source folder disclosure state.
///
/// When `usesDefaultCollapsed` is `true` (the macOS default when no user
/// disclosure preference exists yet), nested subfolders start collapsed until
/// explicitly expanded. Legacy persisted payloads that omitted
/// `usesDefaultCollapsed` decode with `usesDefaultCollapsed == false` so
/// existing preferences remain intact.
struct FolderDisclosureState: Codable, Equatable, Sendable {
    var bySource: [MailSourceID: Set<Folder.ID>] = [:]
    var withoutSource: Set<Folder.ID> = []
    var expandedBySource: [MailSourceID: Set<Folder.ID>] = [:]
    var expandedWithoutSource: Set<Folder.ID> = []
    var usesDefaultCollapsed = false

    enum CodingKeys: String, CodingKey {
        case bySource
        case withoutSource
        case expandedBySource
        case expandedWithoutSource
        case usesDefaultCollapsed
    }

    init(
        bySource: [MailSourceID: Set<Folder.ID>] = [:],
        withoutSource: Set<Folder.ID> = [],
        expandedBySource: [MailSourceID: Set<Folder.ID>] = [:],
        expandedWithoutSource: Set<Folder.ID> = [],
        usesDefaultCollapsed: Bool = false
    ) {
        self.bySource = bySource
        self.withoutSource = withoutSource
        self.expandedBySource = expandedBySource
        self.expandedWithoutSource = expandedWithoutSource
        self.usesDefaultCollapsed = usesDefaultCollapsed
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bySource = try container.decodeIfPresent([MailSourceID: Set<Folder.ID>].self, forKey: .bySource) ?? [:]
        withoutSource = try container.decodeIfPresent(Set<Folder.ID>.self, forKey: .withoutSource) ?? []
        expandedBySource = try container.decodeIfPresent([MailSourceID: Set<Folder.ID>].self, forKey: .expandedBySource) ?? [:]
        expandedWithoutSource = try container.decodeIfPresent(Set<Folder.ID>.self, forKey: .expandedWithoutSource) ?? []
        usesDefaultCollapsed = try container.decodeIfPresent(Bool.self, forKey: .usesDefaultCollapsed) ?? false
    }

    private enum CachedDisclosureState {
        case decoded(FolderDisclosureState)
        case invalid
    }

    private static let decodeCacheLock = NSLock()
    private nonisolated(unsafe) static var decodeCache: [Data: CachedDisclosureState] = [:]
    private static let maxDecodeCacheEntries = 16

    /// Loads persisted disclosure state, falling back to `defaultCollapsed`
    /// when no user preference has been saved yet. Uses a bounded raw-`Data`
    /// decode cache so unchanged persisted bytes never re-run `JSONDecoder`.
    static func load(
        from data: Data,
        defaultCollapsed: Bool,
        decode: (Data) -> FolderDisclosureState? = {
            try? JSONDecoder().decode(FolderDisclosureState.self, from: $0)
        }
    ) -> FolderDisclosureState {
        guard !data.isEmpty else {
            return FolderDisclosureState(usesDefaultCollapsed: defaultCollapsed)
        }
        if let cached = decodeCacheLock.withLock({ decodeCache[data] }) {
            switch cached {
            case .decoded(let state):
                return state
            case .invalid:
                return FolderDisclosureState(usesDefaultCollapsed: defaultCollapsed)
            }
        }
        let decoded = decode(data)
        let entry: CachedDisclosureState = decoded.map { .decoded($0) } ?? .invalid
        decodeCacheLock.withLock {
            if decodeCache.count >= maxDecodeCacheEntries {
                decodeCache.removeAll(keepingCapacity: true)
            }
            decodeCache[data] = entry
        }
        return decoded ?? FolderDisclosureState(usesDefaultCollapsed: defaultCollapsed)
    }

    /// Encodes disclosure state and seeds the raw-`Data` decode cache so the
    /// matching `@BrevPreference` loopback avoids redundant JSON decoding.
    static func encode(_ state: FolderDisclosureState) -> Data {
        guard let encoded = try? JSONEncoder().encode(state) else { return Data() }
        decodeCacheLock.withLock {
            if decodeCache.count >= maxDecodeCacheEntries {
                decodeCache.removeAll(keepingCapacity: true)
            }
            decodeCache[encoded] = .decoded(state)
        }
        return encoded
    }

    static func resetDecodeCacheForTesting() {
        decodeCacheLock.withLock {
            decodeCache.removeAll()
        }
    }

    /// Returns every folder ID in `folders` that owns at least one child folder.
    static func collapsibleFolderIDs(in folders: [Folder]) -> Set<Folder.ID> {
        let parentIDs = Set(folders.compactMap(\.parentID))
        return Set(folders.map(\.id).filter { parentIDs.contains($0) })
    }

    /// Returns all ancestor folder IDs above `folderID` in `folders`,
    /// stopping safely on missing parents or parent cycles.
    static func ancestorFolderIDs(
        of folderID: Folder.ID,
        in folders: [Folder]
    ) -> Set<Folder.ID> {
        var parentByID: [Folder.ID: Folder.ID] = [:]
        for folder in folders where parentByID[folder.id] == nil {
            if let parentID = folder.parentID {
                parentByID[folder.id] = parentID
            }
        }
        var ancestors: Set<Folder.ID> = []
        var current = parentByID[folderID]
        while let parentID = current, parentID != folderID, ancestors.insert(parentID).inserted {
            current = parentByID[parentID]
        }
        return ancestors
    }

    /// Whether external folder navigation should auto-reveal collapsed
    /// ancestors on the given platform. macOS defaults nested folders to
    /// collapsed, whereas iOS/iPadOS defaults branches to expanded and
    /// preserves manual collapses across external navigation.
    static func revealsAncestorsOnExternalNavigation(isMacOS: Bool) -> Bool {
        isMacOS
    }

    /// Expands collapsed ancestors for external folder navigation only on
    /// platforms where nested branches default to collapsed (`isMacOS == true`).
    /// Returns `true` when state changed.
    @discardableResult
    mutating func revealAncestorsForExternalNavigation(
        of folderID: Folder.ID,
        sourceID: MailSourceID?,
        folders: [Folder],
        isMacOS: Bool
    ) -> Bool {
        guard Self.revealsAncestorsOnExternalNavigation(isMacOS: isMacOS) else {
            return false
        }
        return revealAncestors(of: folderID, sourceID: sourceID, folders: folders)
    }

    /// Expands only the collapsed ancestors of `folderID` within `sourceID` so
    /// an externally navigated folder (from All Attachments, search, or
    /// Assistant) becomes visible in the sidebar and reachable by arrow keys
    /// without expanding sibling branches. Returns `true` when state changed.
    @discardableResult
    mutating func revealAncestors(
        of folderID: Folder.ID,
        sourceID: MailSourceID?,
        folders: [Folder]
    ) -> Bool {
        let ancestors = Self.ancestorFolderIDs(of: folderID, in: folders)
        guard !ancestors.isEmpty else { return false }

        let before = self
        if usesDefaultCollapsed {
            if let sourceID {
                expandedBySource[sourceID, default: []].formUnion(ancestors)
            } else {
                expandedWithoutSource.formUnion(ancestors)
            }
        } else if let sourceID {
            if var collapsed = bySource[sourceID] {
                collapsed.subtract(ancestors)
                if collapsed.isEmpty {
                    bySource.removeValue(forKey: sourceID)
                } else {
                    bySource[sourceID] = collapsed
                }
            }
        } else {
            withoutSource.subtract(ancestors)
        }
        return self != before
    }

    /// Resolves the set of collapsed folder IDs for `sourceID` against `folders`.
    func collapsedFolderIDs(
        for sourceID: MailSourceID?,
        folders: [Folder]
    ) -> Set<Folder.ID> {
        if usesDefaultCollapsed {
            let collapsible = Self.collapsibleFolderIDs(in: folders)
            let expanded = sourceID.map { expandedBySource[$0] ?? [] } ?? expandedWithoutSource
            return collapsible.subtracting(expanded)
        }
        return sourceID.map { bySource[$0] ?? [] } ?? withoutSource
    }

    /// Whether `folderID` is currently expanded in `sourceID`.
    func isExpanded(
        _ folderID: Folder.ID,
        sourceID: MailSourceID?,
        folders: [Folder]
    ) -> Bool {
        !collapsedFolderIDs(for: sourceID, folders: folders).contains(folderID)
    }

    /// Toggles disclosure for `folderID` within `sourceID`.
    mutating func toggle(_ folderID: Folder.ID, sourceID: MailSourceID?) {
        if usesDefaultCollapsed {
            if let sourceID {
                var ids = expandedBySource[sourceID] ?? []
                if ids.remove(folderID) == nil {
                    ids.insert(folderID)
                }
                if ids.isEmpty {
                    expandedBySource.removeValue(forKey: sourceID)
                } else {
                    expandedBySource[sourceID] = ids
                }
            } else if expandedWithoutSource.remove(folderID) == nil {
                expandedWithoutSource.insert(folderID)
            }
            return
        }

        if let sourceID {
            var ids = bySource[sourceID] ?? []
            if ids.remove(folderID) == nil {
                ids.insert(folderID)
            }
            if ids.isEmpty {
                bySource.removeValue(forKey: sourceID)
            } else {
                bySource[sourceID] = ids
            }
        } else if withoutSource.remove(folderID) == nil {
            withoutSource.insert(folderID)
        }
    }

    /// Expands or collapses every collapsible folder in `sourceID`.
    mutating func setAllExpanded(
        _ expanded: Bool,
        sourceID: MailSourceID?,
        folders: [Folder]
    ) {
        let collapsible = Self.collapsibleFolderIDs(in: folders)
        if usesDefaultCollapsed {
            if let sourceID {
                if expanded {
                    expandedBySource[sourceID] = collapsible
                } else {
                    expandedBySource.removeValue(forKey: sourceID)
                }
            } else if expanded {
                expandedWithoutSource = collapsible
            } else {
                expandedWithoutSource.removeAll()
            }
            return
        }

        if let sourceID {
            if expanded {
                bySource.removeValue(forKey: sourceID)
            } else {
                bySource[sourceID] = collapsible
            }
        } else if expanded {
            withoutSource.removeAll()
        } else {
            withoutSource = collapsible
        }
    }
}
