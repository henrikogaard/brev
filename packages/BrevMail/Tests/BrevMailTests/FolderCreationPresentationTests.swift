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
@testable import BrevMail
import Foundation
import Testing

@Suite("FolderCreationPresentation")
struct FolderCreationPresentationTests {
    @Test("the local account gets no account-level server folder item")
    func localAccountHasNoItem() {
        let item = FolderSidebarPresentation.accountCreateFolderAction(
            accountID: LocalMailBackend.accountID,
            capabilities: [.folderCreate],
            isLabel: false,
            isActionBlocked: false
        )
        #expect(item == nil)
    }

    @Test("accounts without folder creation get no item")
    func noItemWithoutFolderCreate() {
        let item = FolderSidebarPresentation.accountCreateFolderAction(
            accountID: "imap-1",
            capabilities: [.labels],
            isLabel: true,
            isActionBlocked: false
        )
        #expect(item == nil)
    }

    @Test("a folder account offers New Folder")
    func folderAccountOffersNewFolder() {
        let item = FolderSidebarPresentation.accountCreateFolderAction(
            accountID: "imap-1",
            capabilities: [.folderCreate],
            isLabel: false,
            isActionBlocked: false
        )
        #expect(item?.title == "New Folder…")
        #expect(item?.symbolName == "folder.badge.plus")
        #expect(item?.isLabel == false)
        #expect(item?.isEnabled == true)
    }

    @Test("a label account offers New Label")
    func labelAccountOffersNewLabel() {
        let item = FolderSidebarPresentation.accountCreateFolderAction(
            accountID: "gmail-1",
            capabilities: [.folderCreate, .labels],
            isLabel: true,
            isActionBlocked: false
        )
        #expect(item?.title == "New Label…")
        #expect(item?.symbolName == "tag")
        #expect(item?.isLabel == true)
    }

    @Test("the item is disabled while folder actions are blocked")
    func itemDisabledWhileBlocked() {
        let item = FolderSidebarPresentation.accountCreateFolderAction(
            accountID: "imap-1",
            capabilities: [.folderCreate],
            isLabel: false,
            isActionBlocked: true
        )
        #expect(item?.isEnabled == false)
    }

    @Test("label accounts say nested label for the per-folder item")
    func nestedLabelWording() {
        #expect(FolderSidebarPresentation.subfolderActionTitle(isLabel: false) == "New Subfolder…")
        #expect(FolderSidebarPresentation.subfolderActionTitle(isLabel: true) == "New Nested Label…")
        #expect(
            FolderSidebarPresentation.subfolderPromptTitle(isLabel: true)
                != FolderSidebarPresentation.subfolderPromptTitle(isLabel: false)
        )
        #expect(
            FolderSidebarPresentation.newFolderPromptTitle(isLabel: true)
                != FolderSidebarPresentation.newFolderPromptTitle(isLabel: false)
        )
    }

    /// The prompt titles use catalog keys, so their English text needs the compiled catalog.
    @Test(
        "label accounts get label wording in the create prompts",
        .enabled(if: LocalizationCatalogTestSupport.hasCompiledCatalogs)
    )
    func labelPromptWording() {
        #expect(FolderSidebarPresentation.subfolderPromptTitle(isLabel: false) == "New Subfolder")
        #expect(FolderSidebarPresentation.subfolderPromptTitle(isLabel: true) == "New Nested Label")
        #expect(FolderSidebarPresentation.newFolderPromptTitle(isLabel: false) == "New Folder")
        #expect(FolderSidebarPresentation.newFolderPromptTitle(isLabel: true) == "New Label")
    }

    @Test("the desktop context menu retitles New Subfolder for label accounts")
    func desktopMenuUsesNestedLabelTitle() {
        let folder = Folder(id: "Work", name: "Work", role: .custom)
        let menu = FolderSidebarPresentation.desktopContextMenu(
            folder: folder,
            capabilities: [.folderCreate, .labels],
            isLabel: true,
            isActionBlocked: false
        )
        let create = menu.sections.flatMap(\.actions).first { $0.action == .newSubfolder }
        #expect(create?.title == "New Nested Label…")
    }

    @Test("the question before a folder is deleted says what goes with it", arguments: [
        ("gmail-1", [.foldersAreLabels], .label),
        ("jmap-1", [.deletesOnlyEmptyFolders], .emptyFolder),
        ("imap-1", [], .folderAndMail),
        (LocalMailBackend.accountID, [], .localFolders)
    ] as [(BrevAccount.ID, BackendExtendedCapabilities, FolderDeletion)])
    func deletionQuestion(accountID: BrevAccount.ID, capabilities: BackendExtendedCapabilities, deletion: FolderDeletion) {
        #expect(FolderDeletion(accountID: accountID, capabilities: capabilities) == deletion)
        // Only a folder with mail in it is said to take the mail with it.
        let losesMail = deletion == .folderAndMail || deletion == .localFolders
        #expect(deletion.message.contains("cannot be undone") == losesMail)
    }
}

@Suite("MessageLabelCreation")
struct MessageLabelCreationTests {
    private let sourceID = MailSourceID(accountID: "gmail-1", mailboxID: "gmail-1")

    @Test("blank names are rejected without calling the provider")
    func blankNameIsRejected() async throws {
        let catalog = RecordingLabelCatalog()
        let name = try await MessageLabelCreation.createTopLevelLabel(
            named: "  \n ",
            sourceID: sourceID,
            catalog: catalog
        )
        #expect(name == nil)
        #expect(catalog.created.isEmpty)
    }

    @Test("a trimmed top-level label is created and its name is returned")
    func createsTopLevelLabel() async throws {
        let catalog = RecordingLabelCatalog()
        let name = try await MessageLabelCreation.createTopLevelLabel(
            named: "  Receipts ",
            sourceID: sourceID,
            catalog: catalog
        )
        #expect(name == "Receipts")
        #expect(catalog.created.count == 1)
        #expect(catalog.created.first?.name == "Receipts")
        #expect(catalog.created.first?.parentID == nil)
        #expect(catalog.created.first?.sourceID == sourceID)
    }

    @Test("provider errors propagate")
    func errorsPropagate() async {
        let catalog = RecordingLabelCatalog(error: MailBackendError.notSupported([.labels]))
        await #expect(throws: MailBackendError.self) {
            _ = try await MessageLabelCreation.createTopLevelLabel(
                named: "X",
                sourceID: sourceID,
                catalog: catalog
            )
        }
    }

    @Test("the Labels menu shows with existing labels or when creation is offered")
    func menuVisibility() {
        #expect(MessageLabelPresentation.showsLabelMenu(candidateCount: 2, canCreate: false))
        #expect(MessageLabelPresentation.showsLabelMenu(candidateCount: 0, canCreate: true))
        #expect(!MessageLabelPresentation.showsLabelMenu(candidateCount: 0, canCreate: false))
    }
}

private final class RecordingLabelCatalog: ProviderLabelCatalogManaging, @unchecked Sendable {
    struct Call: Equatable {
        let name: String
        let parentID: String?
        let sourceID: MailSourceID
    }

    private let error: (any Error)?
    private(set) var created: [Call] = []

    init(error: (any Error)? = nil) {
        self.error = error
    }

    func labelCatalog(for sourceID: MailSourceID) async throws -> [ProviderLabel] { [] }

    func createLabel(name: String, parentID: String?, sourceID: MailSourceID) async throws -> ProviderLabel {
        if let error { throw error }
        created.append(Call(name: name, parentID: parentID, sourceID: sourceID))
        return ProviderLabel(id: "Label_1", name: name, parentID: parentID)
    }

    func renameLabel(id: String, name: String, sourceID: MailSourceID) async throws -> ProviderLabel {
        ProviderLabel(id: id, name: name)
    }

    func deleteLabel(id: String, sourceID: MailSourceID) async throws {}

    func updateLabel(
        id: String,
        visibility: ProviderLabelVisibility?,
        color: ProviderLabelColor?,
        sourceID: MailSourceID
    ) async throws -> ProviderLabel {
        ProviderLabel(id: id, name: id)
    }
}
