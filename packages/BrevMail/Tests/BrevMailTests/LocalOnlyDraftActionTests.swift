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

/// A draft whose upload failed is listed in Drafts, but this device has the only copy.
/// Deleting it is permanent, and it cannot be moved or archived.
@Suite("Drafts that exist only on this device")
@MainActor
struct LocalOnlyDraftActionTests {
    private nonisolated static let account = BrevAccount(id: "a", displayName: "A", emailAddress: "me@example.org")
    private nonisolated static let source = MailSourceID(accountID: "a", mailboxID: "a")
    private nonisolated static let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
    private nonisolated static let drafts = Folder(id: "Drafts", name: "Drafts", role: .drafts)
    private nonisolated static let archive = Folder(id: "Archive", name: "Archive", role: .archive)
    private nonisolated static let trash = Folder(id: "Trash", name: "Trash", role: .trash)
    private nonisolated static let spam = Folder(id: "Spam", name: "Spam", role: .spam)
    private nonisolated static let folders = [inbox, drafts, archive, trash, spam]

    private nonisolated static func header(_ id: String, in folder: Folder = drafts, onlyHere: Bool = false) -> MessageHeader {
        var header = MessageHeader(
            id: id, threadID: id, folderID: folder.id, from: Correspondent(name: "Me", email: "me@example.org"),
            subject: "Subject \(id)", snippet: "", date: Date(timeIntervalSince1970: 1_718_000_100)
        )
        header.isOnlyOnThisDevice = onlyHere
        return header
    }

    private nonisolated static let localDraft = header("9C1F-new", onlyHere: true)
    private nonisolated static let serverDraft = header("Drafts:12")

    private static func menu(for header: MessageHeader, reader: Bool) -> MessageContextMenuPresentation {
        if reader {
            return MessageCommandPresentation.readerMenu(
                for: header, isSnoozed: false, isDone: false, canArchive: true, canMove: true, canCopyToFolder: true,
                canFileLocally: true, junkActionTitle: "Report Junk", canBlockSender: false, canDelete: true,
                extendedCapabilities: .messageCopy
            )
        }
        return MessageCommandPresentation.contextMenu(
            for: header, isSelected: false, isPinned: false, isSnoozed: false, isDone: false, canOpenInNewWindow: false,
            canArchive: true, canMove: true, canCopyToFolder: true, canFileLocally: true, junkActionTitle: "Report Junk",
            canBlockSender: false, canDelete: true, extendedCapabilities: .messageCopy
        )
    }

    @Test("menus disable every action that needs a server copy and keep Delete", arguments: [false, true])
    func menusDisableFiling(reader: Bool) {
        let local = Self.menu(for: Self.localDraft, reader: reader)
        let server = Self.menu(for: Self.serverDraft, reader: reader)
        for action: MessageContextMenuAction in [.archive, .move, .copyToFolder, .moveToLocalFolder, .setJunk] {
            #expect(local.action(action)?.isEnabled == false, "\(action)")
            #expect(server.action(action)?.isEnabled == true, "\(action)")
        }
        #expect(local.action(.delete)?.isEnabled == true)
    }

    @Test("the Message menu disables Archive, Move and Junk and keeps Delete")
    func messageMenuDisablesFiling() {
        func state(_ header: MessageHeader) -> MailMessageCommandState {
            MailMessageCommandStatePolicy.state(
                selectedHeader: header, folders: Self.folders, backendCapabilities: .junkAPI,
                messageActionsAvailable: true, composePresentationAvailable: true
            )
        }
        let local = state(Self.localDraft)
        #expect(!local.canArchive)
        #expect(!local.canMove)
        #expect(!local.canSetJunk)
        #expect(local.canDelete)
        let server = state(Self.serverDraft)
        #expect(server.canArchive && server.canMove && server.canSetJunk)
    }

    @Test("selecting a draft that exists only here updates the Message menu state")
    func navigationSummaryFollowsTheFlag() {
        let navigation = MailNavigationState(
            selectedSourceID: Self.source, selectedFolderID: Self.drafts.id, selectedMessageID: Self.serverDraft.id,
            currentFolderHeaders: [Self.serverDraft, Self.localDraft]
        )
        let summary = navigation.selectedHeaderCommandSummary
        navigation.selectedMessageID = Self.localDraft.id
        #expect(navigation.selectedHeader == Self.localDraft)
        #expect(navigation.selectedHeaderCommandSummary != summary)
    }

    #if os(macOS)
    @Test("the native toolbar disables Archive and Move and keeps Delete")
    func nativeToolbarDisablesFiling() {
        var state = BrevMailNativeToolbarState(
            selectedHeader: Self.serverDraft, hasSelectedFolder: true, canArchive: true, canMove: true
        )
        #expect(state.isEnabled(.archive) && state.isEnabled(.move))
        state.selectedHeader = Self.localDraft
        #expect(!state.isEnabled(.archive))
        #expect(!state.isEnabled(.move))
        #expect(state.isEnabled(.delete))
    }
    #endif

    @Test("deleting drafts that exist only here names the reason instead of Trash")
    func confirmationForLocalDrafts() {
        let two = MailDeleteConfirmation(
            headers: [Self.localDraft, Self.header("7B2A-new", onlyHere: true)], folders: Self.folders
        )
        #expect(two.permanent == 2)
        #expect(two.message == "Permanently delete 2 drafts? They exist only on this device and will not be moved to Trash.")
        #expect(MailDeleteConfirmation(headers: [Self.localDraft], folders: Self.folders).message
            == LocalizationCatalogTestSupport.english(
                "Permanently delete 1 draft? It exists only on this device and will not be moved to Trash.",
                uncompiled: "Permanently delete 1 drafts? They exist only on this device and will not be moved to Trash."
            ))
    }

    @Test("a mixed selection says how many messages are deleted permanently")
    func confirmationForMixedSelections() {
        func message(local: Int, trashed: Int, moved: Int) -> String {
            MailDeleteConfirmation(
                headers: (0 ..< local).map { Self.header("local-\($0)", onlyHere: true) }
                    + (0 ..< trashed).map { Self.header("Trash:\($0)", in: Self.trash) }
                    + (0 ..< moved).map { Self.header("Drafts:\($0)") },
                folders: Self.folders
            ).message
        }
        #expect(message(local: 2, trashed: 0, moved: 3)
            == "2 drafts exist only on this device and will be deleted permanently. 3 messages will be moved to Trash.")
        #expect(message(local: 2, trashed: 3, moved: 0) == "5 messages will be deleted permanently. "
            + "2 of them are drafts that exist only on this device. This cannot be undone.")
        #expect(message(local: 2, trashed: 3, moved: 4) == "5 messages will be deleted permanently. "
            + "2 of them are drafts that exist only on this device. This cannot be undone. "
            + "4 messages will be moved to Trash.")
        #expect(message(local: 0, trashed: 2, moved: 3)
            == "2 messages will be deleted permanently. This cannot be undone. 3 messages will be moved to Trash.")
        #expect(message(local: 0, trashed: 2, moved: 0)
            == "Permanently delete 2 messages? They are already in Trash, so this cannot be undone.")
    }

    @Test("a selection from two accounts uses each account's own folders")
    func confirmationAcrossAccounts() {
        var confirmation = MailDeleteConfirmation()
        confirmation.add(Self.serverDraft, from: Self.drafts.id, folders: Self.folders)
        confirmation.add(Self.serverDraft, from: Self.drafts.id, folders: [Self.drafts])
        confirmation.add(Self.header("Trash:1", in: Self.trash), from: Self.trash.id, folders: Self.folders)
        #expect(confirmation.permanent == 2)
        #expect(confirmation.message == "2 messages will be deleted permanently. This cannot be undone. "
            + LocalizationCatalogTestSupport.english(
                "1 message will be moved to Trash.", uncompiled: "1 messages will be moved to Trash."
            ))
    }

    @Test("a selection with a draft that exists only here cannot be moved or archived")
    func filingMessage() {
        #expect(MailFilingPolicy.blockedMessage(for: [Self.serverDraft]) == nil)
        #expect(MailFilingPolicy.blockedMessage(for: [Self.serverDraft, Self.localDraft])
            == LocalizationCatalogTestSupport.english(
                "1 draft exists only on this device. Open it and save it to the server before you move or archive it.",
                uncompiled: "1 drafts exist only on this device. "
                    + "Open them and save them to the server before you move or archive them."
            ))
        for command: DetachedMessageCommand in [.archive, .move, .copyToFolder, .moveToLocalFolder, .setJunk] {
            #expect(command.needsServerCopy, "\(command)")
        }
        #expect(!DetachedMessageCommand.delete.needsServerCopy)
    }

    @Test("a reader window asks before it deletes the only copy, although the account has Trash")
    func readerRequiresConfirmation() {
        let section = MailSourceSection(
            id: Self.source, account: Self.account,
            mailbox: Mailbox(id: "a", email: "me@example.org", displayName: "A", isPrimary: true), folders: Self.folders
        )
        let navigation = MailNavigationState()
        func asks(_ header: MessageHeader) -> Bool {
            ReaderCommandSourceHandoff.requiresPermanentDeleteConfirmation(
                .init(command: .delete, header: header, sourceID: Self.source), navigation: navigation, sections: [section]
            )
        }
        #expect(asks(Self.localDraft))
        #expect(!asks(Self.serverDraft))
    }

    @Test("a unified row for the only copy cannot be dropped on a folder")
    func unifiedDragIsRejected() {
        func route(_ header: MessageHeader) -> MessageDropRoute? {
            let item = UnifiedInboxItem(
                sourceID: Self.source, folder: Self.drafts, header: header, sourceTitle: "", sourceSubtitle: "",
                archiveFolder: Self.archive
            )
            return MessageDropRoutingPolicy.route(
                [item.dragRepresentation], destinationSourceID: Self.source, selectedSourceID: Self.source
            )
        }
        #expect(route(Self.localDraft) == nil)
        #expect(route(Self.serverDraft) != nil)
    }

    @Test("automatic rules leave the only copy of a draft alone")
    func rulesSkipLocalDrafts() {
        let rule = ServerRule(
            id: "rule", name: "Tidy", isEnabled: true, conditions: [.isUnread], actions: [.moveToFolder(id: Self.trash.id)]
        )
        for mode: LocalRulesExecutionMode in [.automatic, .manualSafe, .manualForced] {
            let plan = LocalRulesRuntime.plan(
                rules: [rule], headers: [Self.localDraft, Self.serverDraft], folders: Self.folders, capabilities: [],
                archiveFolderID: Self.archive.id, trashFolderID: Self.trash.id, mode: mode
            )
            #expect(plan.moveBatches.flatMap(\.messageIDs) == [Self.serverDraft.id])
            #expect(plan.executionResult.headers.contains(Self.localDraft))
        }
    }

    @Test("the assistant's delete says how many drafts exist only on this device")
    func assistantDeleteNamesLocalDrafts() throws {
        func prompt(_ headers: [MessageHeader]) throws -> String {
            guard case .planned(let plan) = MailboxActionAgentPlanner().plan(
                request: "delete all mails from sender me@example.org", headers: headers,
                folders: Self.folders, focusedFolder: nil
            ) else { throw MailBackendError.notFound(id: "plan") }
            #expect(plan.deleteOutcome.permanent == headers.filter(\.isOnlyOnThisDevice).count)
            #expect(MailboxActionAgentReviewPresentation.review(for: plan).warningMessage
                .map(plan.confirmationChallenge.prompt.hasSuffix) == true)
            return plan.confirmationChallenge.prompt
        }
        let other = Self.header("7B2A-new", onlyHere: true)
        #expect(try prompt([Self.localDraft, other]) == "Permanently delete 2 messages from me@example.org? "
            + "2 drafts exist only on this device and will be deleted permanently.")
        #expect(try prompt([Self.localDraft, other, Self.serverDraft, Self.header("Drafts:13")])
            == "Delete 4 messages from me@example.org? 2 drafts exist only on this device and will be deleted permanently. "
            + "2 messages will be moved to Trash.")
    }

    @Test("the assistant refuses to move or archive drafts that exist only on this device")
    func assistantFilingIsBlocked() throws {
        func plan(_ request: String, _ headers: [MessageHeader]) throws -> MailboxActionAgentPlan {
            guard case .planned(let plan) = MailboxActionAgentPlanner().plan(
                request: request, headers: headers, folders: Self.folders, focusedFolder: nil
            ) else { throw MailBackendError.notFound(id: "plan") }
            return plan
        }
        let mixed = [Self.localDraft, Self.header("7B2A-new", onlyHere: true), Self.serverDraft]
        for request in ["archive all mails from sender me@example.org", "move all mails from sender me@example.org to Spam"] {
            let blocked = try plan(request, mixed)
            #expect(blocked.filingBlockedMessage == "2 drafts exist only on this device. "
                + "Open them and save them to the server before you move or archive them.")
            #expect(MailboxActionAgentReviewPresentation.review(for: blocked).warningMessage == blocked.filingBlockedMessage)
            #expect(try plan(request, [Self.serverDraft]).filingBlockedMessage == nil)
        }
        #expect(try plan("mark all mails from sender me@example.org as read", mixed).filingBlockedMessage == nil)
    }

    @Test("the assistant's cleanup never moves the only copy of a draft to Trash")
    func assistantCleanupSkipsLocalDrafts() async throws {
        let backend = MockBackend(
            account: Self.account, capabilities: [], folders: Self.folders,
            messagesByFolder: [Self.drafts.id: [Self.localDraft, Self.serverDraft]]
        )
        let runtime = MailboxToolRuntime(
            backendsProvider: { [backend] }, memoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        )
        for mode: MailboxToolCleanupMode in [.moveToTrash, .archive, .moveToSpam] {
            let plan = try await runtime.planCleanup(
                accountID: Self.account.id, senderEmail: "me@example.org", mode: mode, scope: .builtInAssistant()
            )
            #expect(plan.messageIDs == [Self.serverDraft.id])
        }
    }

    @Test("a draft restored by Undo still counts as the only copy")
    func undoKeepsTheFlag() async {
        let navigation = MailNavigationState(
            selectedSourceID: Self.source, selectedFolderID: Self.drafts.id, selectedMessageID: Self.localDraft.id,
            currentFolderHeaders: [Self.localDraft, Self.serverDraft]
        )
        let queue = UndoQueue(timeout: 60)
        let lease = queue.beginMutation(navigation: navigation)
        navigation.removeHeaders(ids: [Self.localDraft.id])
        queue.registerMoves([MailMoveUndo(sourceID: Self.source, originalFolder: Self.drafts) {
            [Self.localDraft.id: Self.localDraft.id]
        }], description: "Deleted", lease: lease)
        queue.endMutation(lease)
        #expect(await queue.undo()?.value == true)
        #expect(navigation.selectedHeader?.id == Self.localDraft.id)
        #expect(navigation.selectedHeader?.isOnlyOnThisDevice == true)
    }

    @Test("Undo is offered only when it covers the drafts and the server mail in one delete")
    func undoCoversTheWholeCommand() {
        let queue = UndoQueue(timeout: 60)
        let localOnly = MailMoveUndo(sourceID: Self.source, originalFolder: Self.drafts) { [:] }
        queue.registerMoves([localOnly], description: "Deleted")
        #expect(queue.canUndo)
        queue.registerMoves([localOnly, nil], description: "Deleted")
        #expect(!queue.canUndo)
    }
}
