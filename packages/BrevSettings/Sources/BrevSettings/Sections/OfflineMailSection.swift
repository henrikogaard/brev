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
import BrevThemes
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// How much mail stays on this device, what search can reach without a
/// connection, and the room it takes.
struct OfflineMailSection: View {
    @Environment(\.settingsSearchTarget) private var searchTarget
    @State private var model: OfflineMailModel
    @State private var isShowingFolders = false
    @State private var showsAdvanced: Bool
    @State private var isConfirmingReset = false

    private let scope: SettingsMailboxScope
    private let mailboxes: [SettingsMailbox]
    @Binding private var selection: MailSourceID?
    private let backgroundIndexing: BackgroundIndexingStatusModel?

    /// Creates the page.
    /// - Parameters:
    ///   - scope: The mailbox whose folders and storage are shown.
    ///   - mailboxes: The mailboxes to choose between.
    ///   - selection: The chosen mailbox, shared with the other pages about one.
    ///   - settingsStore: Where the choices are kept.
    ///   - localBackend: The mail that only exists on this device (ADR-0077).
    ///   - backgroundIndexing: How the download for search is going.
    ///   - showsAdvanced: Opens the page with the storage details in view.
    init(
        scope: SettingsMailboxScope,
        mailboxes: [SettingsMailbox] = [],
        selection: Binding<MailSourceID?> = .constant(nil),
        settingsStore: SettingsPersistenceStore,
        localBackend: LocalMailBackend? = nil,
        backgroundIndexing: BackgroundIndexingStatusModel? = nil,
        showsAdvanced: Bool = false
    ) {
        self.scope = scope
        self.mailboxes = mailboxes
        _selection = selection
        self.backgroundIndexing = backgroundIndexing
        _model = State(initialValue: OfflineMailModel(settingsStore: settingsStore, localBackend: localBackend))
        _showsAdvanced = State(initialValue: showsAdvanced)
    }

    static let title = String(localized: "Offline Mail", bundle: .module)
    static let keepTitle = String(localized: "Messages on this device", bundle: .module)
    static let mailboxTitle = String(localized: "Folders and conversations", bundle: .module)
    static let foldersTitle = String(localized: "Folders", bundle: .module)
    static let relatedTitle = String(localized: "Find related mail automatically", bundle: .module)
    static let attachmentsTitle = String(localized: "Search text in attachments", bundle: .module)
    static let storageTitle = String(localized: "Storage", bundle: .module)
    static let advancedTitle = String(localized: "Advanced", bundle: .module)
    static let downloadTitle = String(localized: "Download All Mail Now", bundle: .module)
    static let resetTitle = String(localized: "Delete and Download Again…", bundle: .module)

    var body: some View {
        SectionScaffold(
            title: Self.title,
            subtitle: String(
                localized: "What stays on this device, so you can read and search without a connection.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                keepGroup
                RecentMailSearchGroup(settingsStore: model.settingsStore, statusModel: backgroundIndexing)
                if scope.account != nil { mailboxGroup }
                if scope.account != nil || model.localFoldersBytes ?? 0 > 0 { storageGroup }
            }
        }
        .task(id: scope.id) { await model.open(scope) }
        .onChange(of: scope.folders) { _, folders in model.list.update(folders: folders) }
        .onReceive(NotificationCenter.default.publisher(for: .brevMailboxSyncSettingsDidChange)) { _ in
            model.reloadChoices()
        }
        .onChange(of: searchTarget, initial: true) { _, target in
            if let target, Self.advancedTitles.contains(target) { showsAdvanced = true }
        }
        .settingsConfirmation(
            resetQuestion,
            message: resetExplanation,
            confirm: String(localized: "Delete and Download", bundle: .module),
            isPresented: $isConfirmingReset
        ) { Task { await model.run(.resetAndRedownload) } }
        #if os(macOS)
            .sheet(isPresented: $isShowingFolders) {
                OfflineFoldersPage(model: model, mailboxName: mailboxName) { isShowingFolders = false }
            }
        #else
            .navigationDestination(isPresented: $isShowingFolders) {
                OfflineFoldersPage(model: model, mailboxName: mailboxName)
            }
        #endif
    }

    // MARK: How much

    private var keepGroup: some View {
        SettingsGroup(title: "", subtitle: "", symbolName: "arrow.down.circle") {
            SettingsRowStack {
                SettingsPickerRow(
                    symbolName: "arrow.down.circle",
                    title: Self.keepTitle,
                    subtitle: model.retention.explanation,
                    selection: Binding(get: { model.retention }, set: { model.setRetention($0) })
                ) {
                    ForEach(OfflineRetentionPolicy.allCases) { Text(verbatim: $0.displayName).tag($0) }
                }
                if let note = model.choiceNote {
                    BrevInlineStatus(
                        message: note.message,
                        tone: note.isProblem ? .warning : .info,
                        onDismiss: { model.dismissChoiceNote() },
                        lineLimit: nil
                    )
                    .settingsStatusPlacement()
                }
            }
        }
    }

    // MARK: One mailbox

    private var mailboxName: String {
        let mailbox = mailboxes.first { $0.id == scope.sourceID }?.mailbox
        guard let name = mailbox?.displayName, !name.isEmpty else { return scope.account?.emailAddress ?? "" }
        return name
    }

    private var mailboxGroup: some View {
        SettingsGroup(title: Self.mailboxTitle, subtitle: "", symbolName: "folder") {
            SettingsRowStack {
                if mailboxes.count > 1 {
                    SettingsPickerRow(
                        symbolName: "tray",
                        title: String(localized: "Mailbox", bundle: .module),
                        subtitle: "",
                        selection: $selection
                    ) {
                        ForEach(mailboxes) { Text(verbatim: $0.menuTitle(among: mailboxes)).tag(Optional($0.id)) }
                    }
                }
                SettingsPageRow(symbolName: "folder", title: Self.foldersTitle, value: changedFolders) {
                    isShowingFolders = true
                }
                .id(Self.foldersTitle)
                SettingsToggleRow(
                    symbolName: "bubble.left.and.bubble.right",
                    title: Self.relatedTitle,
                    subtitle: String(
                        localized: "Asks the server for the rest of a conversation when you open it, also in folders that aren’t on this device.",
                        bundle: .module
                    ),
                    isOn: Binding(get: { model.findsRelatedMail }, set: { model.setFindsRelatedMail($0) }),
                    isEnabled: scope.account != nil,
                    alwaysExplains: true
                )
                if model.supportsAttachmentSearch {
                    SettingsToggleRow(
                        symbolName: "doc.text.magnifyingglass",
                        title: Self.attachmentsTitle,
                        subtitle: String(
                            localized: "Reads attachments that are already on this device. Nothing is sent anywhere.",
                            bundle: .module
                        ),
                        isOn: Binding(get: { model.searchesAttachments }, set: { model.setSearchesAttachments($0) }),
                        alwaysExplains: true
                    )
                }
            }
        }
    }

    private var changedFolders: String? {
        let count = model.changedFolderCount
        return count == 0 ? nil : String(localized: "\(count) changed", bundle: .module)
    }

    // MARK: Storage

    private var storageGroup: some View {
        SettingsGroup(title: Self.storageTitle, subtitle: "", symbolName: "internaldrive") {
            SettingsRowStack {
                if let account = scope.account {
                    SettingsValueRow(
                        symbolName: "internaldrive",
                        title: String(localized: "Mail from \(account.emailAddress)", bundle: .module),
                        value: model.totalBytes.map(MailStorageInfo.formattedSize) ?? Self.measuring
                    ) {
                        #if os(macOS)
                        if let folder = MailStorageInfo.accountDirectory(accountID: account.id) {
                            SettingsButton(String(localized: "Show in Finder", bundle: .module)) {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                        }
                        #endif
                    }
                }
                if let bytes = model.localFoldersBytes, bytes > 0 {
                    SettingsValueRow(
                        symbolName: "externaldrive",
                        title: String(localized: "Local folders", bundle: .module),
                        subtitle: String(localized: "Only on this device. Brev never removes this mail.", bundle: .module),
                        value: MailStorageInfo.formattedSize(bytes)
                    )
                }
                if scope.account != nil {
                    SettingsDisclosureRow(
                        symbolName: "gearshape", title: Self.advancedTitle, isExpanded: $showsAdvanced
                    )
                    if showsAdvanced { advancedRows }
                }
            }
        }
    }

    private static let measuring = String(localized: "Measuring…", bundle: .module)

    /// What settings search finds behind Advanced.
    private static let advancedTitles: Set<String> = [
        downloadTitle, resetTitle,
        MailStoragePart.messages.title, MailStoragePart.drafts.title, MailStoragePart.waiting.title,
        MailStoragePart.searchIndex.title, MailStoragePart.attachmentText.title,
    ]

    @ViewBuilder
    private var advancedRows: some View {
        ForEach(parts, id: \.part) { item in
            SettingsValueRow(
                symbolName: item.part.symbolName,
                title: item.part.title,
                subtitle: item.part == .searchIndex ? searchIndexNote : "",
                value: item.bytes.map(MailStorageInfo.formattedSize) ?? Self.measuring
            ) {
                if item.part == .attachmentText {
                    SettingsOverflowMenu(
                        label: String(localized: "Actions for \(item.part.title)", bundle: .module)
                    ) {
                        Button(String(localized: "Read Again", bundle: .module), systemImage: "arrow.clockwise") {
                            Task { await model.changeAttachmentIndex(rebuilding: true) }
                        }
                        Button(String(localized: "Delete", bundle: .module), systemImage: "trash", role: .destructive) {
                            Task { await model.changeAttachmentIndex(rebuilding: false) }
                        }
                    }
                    .disabled(model.isChangingAttachmentIndex)
                }
            }
        }
        if let status {
            BrevInlineStatus(
                message: status.message,
                tone: status.isProblem ? .danger : .info,
                onDismiss: model.activeAction == nil ? { model.dismissActionNote() } : nil,
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
        SettingsButtonRow {
            SettingsButton(Self.downloadTitle) { Task { await model.run(.downloadAllMail) } }
                .id(Self.downloadTitle)
            SettingsButton(Self.resetTitle, style: .destructive) { isConfirmingReset = true }
                .id(Self.resetTitle)
        }
        .disabled(!model.canRunActions)
    }

    /// The parts that take up room, or that are still measured.
    private var parts: [(part: MailStoragePart, bytes: Int64?)] {
        let breakdown = model.breakdown
        let index = model.health?.localSearchIndexMetrics
        var parts: [(MailStoragePart, Int64?)] = [
            (.messages, breakdown?.cacheBytes),
            (.drafts, breakdown?.draftStagingBytes),
            (.waiting, breakdown?.offlineMetadataBytes),
        ]
        if let index { parts.append((.searchIndex, index.databaseBytes)) }
        if model.supportsAttachmentSearch {
            parts.append((.attachmentText, model.attachmentIndexBytes.map(Int64.init)))
        }
        return parts.filter { $0.1 != 0 }
    }

    private var searchIndexNote: String {
        guard let count = model.health?.localSearchIndexMetrics?.indexedHeaderCount else { return "" }
        return String(localized: "Search finds \(count) messages.", bundle: .module)
    }

    /// The running download, or how the last one went.
    private var status: OfflineMailModel.Note? {
        if model.activeAction != nil || model.health?.state == .indexing {
            return OfflineMailModel.Note(message: MailDownloadProgress.text(for: model.health))
        }
        if let note = model.actionNote { return note }
        guard case .failed(let message) = model.health?.indexStatus else { return nil }
        return OfflineMailModel.Note(
            message: String(localized: "Search on this device stopped: \(message)", bundle: .module), isProblem: true
        )
    }

    private var resetQuestion: String {
        String(localized: "Delete the mail on this device and download it again?", bundle: .module)
    }

    private var resetExplanation: String {
        let size = model.totalBytes.map(MailStorageInfo.formattedSize)
            ?? String(localized: "All stored mail", bundle: .module)
        return String(
            localized: "\(size) is deleted, with drafts and changes that haven’t reached the server. Mail on the server, your accounts and your settings stay as they are.",
            bundle: .module
        )
    }
}

/// What the room on this device goes to.
enum MailStoragePart: CaseIterable {
    case messages
    case drafts
    case waiting
    case searchIndex
    case attachmentText

    var title: String {
        switch self {
        case .messages: String(localized: "Messages and attachments", bundle: .module)
        case .drafts: String(localized: "Drafts being written", bundle: .module)
        case .waiting: String(localized: "Changes not yet on the server", bundle: .module)
        case .searchIndex: String(localized: "Search index", bundle: .module)
        case .attachmentText: String(localized: "Text from attachments", bundle: .module)
        }
    }

    var symbolName: String {
        switch self {
        case .messages: "envelope"
        case .drafts: "square.and.pencil"
        case .waiting: "arrow.up.circle"
        case .searchIndex: "magnifyingglass"
        case .attachmentText: "paperclip"
        }
    }
}

/// A running download in one line.
enum MailDownloadProgress {
    static func text(for health: AccountSyncHealth?) -> String {
        if let folders = health?.searchIndexProgress, folders.totalFolderCount > 0 {
            return String(
                localized: "Downloading: \(folders.completedFolderCount) of \(folders.totalFolderCount) folders, \(folders.indexedMessageCount) messages.",
                bundle: .module
            )
        }
        if case .rebuilding(let progress?) = health?.indexStatus {
            return String(localized: "Downloading: \(Int((progress * 100).rounded())) percent.", bundle: .module)
        }
        return String(localized: "Downloading…", bundle: .module)
    }
}

extension OfflineRetentionPolicy {
    /// What a choice means for the messages that are not kept.
    var explanation: String {
        switch self {
        case .keepAll:
            String(localized: "Every message opens without a connection.", bundle: .module)
        case .headersOnly:
            String(localized: "You see the list without a connection. Messages open when you are online.", bundle: .module)
        default:
            String(localized: "Older messages stay in the list and open when you are online.", bundle: .module)
        }
    }
}

extension SettingsMailbox {
    /// The name in a menu. The address is only used when names are missing or alike.
    func menuTitle(among mailboxes: [SettingsMailbox]) -> String {
        let name = mailbox.displayName
        let isAmbiguous = name.isEmpty || mailboxes.filter { $0.mailbox.displayName == name }.count > 1
        return isAmbiguous ? mailbox.email : name
    }
}
