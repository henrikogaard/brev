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

import BrevAI
import BrevBackend
import BrevCalendar
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@Suite("Shared MailboxToolRuntime, MCP opt-in scopes, and Chat OTP redaction")
@MainActor
struct MailboxToolRuntimeTests {
    private let baseDate = Date(timeIntervalSince1970: 1_781_481_600) // Monday 2026-06-15 00:00:00 UTC

    private func makeMockMailBackend() -> any MailBackend {
        let account = BrevAccount(id: "acct-main", displayName: "Work", emailAddress: "henrik@example.org")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let archive = Folder(id: "archive", name: "Archive", role: .archive)
        let spam = Folder(id: "spam", name: "Spam", role: .spam)
        let trash = Folder(id: "trash", name: "Trash", role: .trash)
        let drafts = Folder(id: "drafts", name: "Drafts", role: .drafts)

        let msg1 = MessageHeader(
            id: "msg-thread-1",
            threadID: "thread-contract",
            folderID: "inbox",
            from: Correspondent(name: "Ingrid", email: "ingrid@partner.example"),
            to: [Correspondent(name: "Henrik", email: "henrik@example.org")],
            subject: "Contract review",
            snippet: "Attached PDF for review.",
            date: baseDate.addingTimeInterval(3600),
            isRead: false,
            isFlagged: true,
            hasAttachments: true
        )
        let msg2 = MessageHeader(
            id: "msg-thread-2",
            threadID: "thread-contract",
            folderID: "archive",
            from: Correspondent(name: "Henrik", email: "henrik@example.org"),
            to: [Correspondent(name: "Ingrid", email: "ingrid@partner.example")],
            subject: "Re: Contract review",
            snippet: "Looks good, sending updates.",
            date: baseDate.addingTimeInterval(7200),
            isRead: true,
            isFlagged: false,
            hasAttachments: false
        )
        let spammy1 = MessageHeader(
            id: "msg-promo-1",
            threadID: "t-promo-1",
            folderID: "inbox",
            from: Correspondent(name: "Shady Deals", email: "offers@shady.example"),
            subject: "90% OFF TODAY",
            snippet: "Act now!",
            date: baseDate.addingTimeInterval(10800),
            isRead: false
        )
        let spammy2 = MessageHeader(
            id: "msg-promo-2",
            threadID: "t-promo-2",
            folderID: "archive",
            from: Correspondent(name: "Shady Deals", email: "offers@shady.example"),
            subject: "Another promo",
            snippet: "Click here!",
            date: baseDate.addingTimeInterval(14400),
            isRead: true
        )
        let otpMessage = MessageHeader(
            id: "msg-otp",
            threadID: "t-otp",
            folderID: "inbox",
            from: Correspondent(name: "Aurora", email: "noreply@aurora.example"),
            subject: "Your verification code is 739104",
            snippet: "Use 739104 to sign in or visit https://auth.aurora.example/verify?token=secret123",
            date: baseDate.addingTimeInterval(18000),
            isRead: false
        )
        let trashMessage = MessageHeader(
            id: "msg-trash",
            threadID: "thread-contract",
            folderID: "trash",
            from: Correspondent(name: "Ingrid", email: "ingrid@partner.example"),
            subject: "Contract review",
            snippet: "Deleted draft notes",
            date: baseDate.addingTimeInterval(1800)
        )

        let bodies: [String: MessageBody] = [
            "msg-thread-1": MessageBody(
                messageID: "msg-thread-1",
                plainText: "Please review section 4 of the attached contract."
            ),
            "msg-thread-2": MessageBody(
                messageID: "msg-thread-2",
                plainText: "Reviewed! Verification code 991204 should be redacted."
            )
        ]

        let mock = MockBackend(
            account: account,
            folders: [inbox, archive, spam, trash, drafts],
            messagesByFolder: [
                "inbox": [msg1, spammy1, otpMessage],
                "archive": [msg2, spammy2],
                "spam": [],
                "trash": [trashMessage],
                "drafts": []
            ]
        )
        return ToolRuntimeBodyStubBackend(wrapped: mock, bodies: bodies)
    }

    private func makeCalendarSnapshot() -> MailboxToolCalendarSnapshot {
        let h10 = baseDate.addingTimeInterval(10 * 3600)
        let h11 = baseDate.addingTimeInterval(11 * 3600)
        let h1030 = baseDate.addingTimeInterval(10.5 * 3600)
        let h1130 = baseDate.addingTimeInterval(11.5 * 3600)
        let h14 = baseDate.addingTimeInterval(14 * 3600)
        let h15 = baseDate.addingTimeInterval(15 * 3600)

        let events = [
            PIMEvent(
                id: "ev-1",
                sourceID: "src-work",
                collectionID: "cal-work",
                providerItemKey: "ev-1",
                summary: "Design Review",
                start: h10,
                end: h11
            ),
            PIMEvent(
                id: "ev-2",
                sourceID: "src-work",
                collectionID: "cal-work",
                providerItemKey: "ev-2",
                summary: "Client Sync",
                start: h1030,
                end: h1130
            ),
            PIMEvent(
                id: "ev-dup-1",
                sourceID: "src-work",
                collectionID: "cal-work",
                providerItemKey: "ev-dup-1",
                uid: "same-uid",
                summary: "Q4 Planning",
                start: h14,
                end: h15
            ),
            PIMEvent(
                id: "ev-dup-2",
                sourceID: "src-personal",
                collectionID: "cal-personal",
                providerItemKey: "ev-dup-2",
                uid: "same-uid",
                summary: "Q4 Planning",
                start: h14,
                end: h15
            )
        ]
        let tasks = [
            PIMTask(
                id: "task-1",
                sourceID: "src-work",
                collectionID: "list-work",
                providerItemKey: "task-1",
                title: "Send updated quote",
                due: h15,
                status: .needsAction
            ),
            PIMTask(
                id: "task-2",
                sourceID: "src-work",
                collectionID: "list-work",
                providerItemKey: "task-2",
                title: "Already done",
                status: .completed
            )
        ]
        return MailboxToolCalendarSnapshot(
            events: events,
            tasks: tasks,
            calendarNamesByCollectionID: ["cal-work": "Work", "cal-personal": "Personal"],
            taskListNamesByCollectionID: ["list-work": "Work Tasks"],
            userEmails: ["henrik@example.org"]
        )
    }

    @Test("structured search, readThread, and Trash/Spam exclusion + OTP redaction work end-to-end")
    func structuredSearchAndReadThread() async throws {
        let backend = makeMockMailBackend()
        let runtime = MailboxToolRuntime(backendsProvider: { [backend] })
        let scope: MailboxToolCallerScope = .builtInAssistant()

        let filtered = try await runtime.searchMessages(
            accountID: "acct-main",
            filter: MailboxToolSearchFilter(
                from: "ingrid@partner.example",
                isUnread: true,
                isFlagged: true,
                hasAttachments: true
            ),
            scope: scope
        )
        #expect(filtered.messages.map(\.id) == ["msg-thread-1"])

        let thread = try await runtime.readThread(
            accountID: "acct-main",
            messageID: "msg-thread-1",
            scope: scope
        )
        // Trash copy must stay excluded; both Inbox and Archive copies return chronologically with OTP redacted.
        #expect(thread.messages.map(\.id) == ["msg-thread-1", "msg-thread-2"])
        #expect(thread.messages[0].bodyText.contains("section 4"))
        #expect(!thread.messages[1].bodyText.contains("991204"))
    }

    @Test("built-in sender spam cleanup moves all matched mail to Spam and blocks sender, while external agents are blocked")
    func senderSpamCleanupAndScopeBoundary() async throws {
        let backend = makeMockMailBackend()
        let runtime = MailboxToolRuntime(backendsProvider: { [backend] })
        let builtInScope: MailboxToolCallerScope = .builtInAssistant()

        let preview = try await runtime.findSenderMessages(
            accountID: "acct-main",
            senderEmail: "offers@shady.example",
            scope: builtInScope
        )
        #expect(preview.totalCount == 2)
        #expect(preview.folderCounts["Inbox"] == 1)
        #expect(preview.folderCounts["Archive"] == 1)
        #expect(preview.hasSpamFolder)

        let spamPlan = try await runtime.planCleanup(
            accountID: "acct-main",
            senderEmail: "offers@shady.example",
            mode: .moveToSpam,
            alsoBlockSender: true,
            scope: builtInScope
        )
        #expect(spamPlan.isReversible)
        #expect(!spamPlan.requiresTypedConfirmation)
        #expect(spamPlan.messageCount == 2)

        let outcome = try await runtime.executeCleanup(spamPlan, scope: builtInScope)
        #expect(outcome.affectedCount == 2)
        #expect(outcome.mode == .moveToSpam)
        #expect(outcome.blockedSenderEmail == "offers@shady.example")
        let spamFolder = try #require(try await backend.folders().first { $0.role == .spam })
        let spamMessages = try await backend.messages(in: spamFolder, pageToken: nil).headers
        #expect(Set(spamMessages.map(\.id)) == ["msg-promo-1", "msg-promo-2"])

        // Permanent delete is restricted strictly to messages already in Trash so backends never
        // silently move Inbox mail to Trash while claiming permanent deletion.
        await #expect(throws: MailboxToolError.self) {
            _ = try await runtime.planCleanup(
                accountID: "acct-main",
                senderEmail: "ingrid@partner.example",
                folderID: "inbox",
                mode: .deletePermanently,
                scope: builtInScope
            )
        }
        let deletePlan = try await runtime.planCleanup(
            accountID: "acct-main",
            senderEmail: "ingrid@partner.example",
            mode: .deletePermanently,
            scope: builtInScope
        )
        #expect(deletePlan.messageIDs == ["msg-trash"])
        #expect(deletePlan.requiresTypedConfirmation)
        #expect(deletePlan.requiredConfirmationPhrase == "DELETE 1")
        await #expect(throws: MailboxToolError.confirmationRequired(expectedPhrase: "DELETE 1")) {
            _ = try await runtime.executeCleanup(deletePlan, confirmationPhrase: "wrong", scope: builtInScope)
        }
        let deleteOutcome = try await runtime.executeCleanup(
            deletePlan,
            confirmationPhrase: "DELETE 1",
            scope: builtInScope
        )
        #expect(deleteOutcome.affectedCount == 1)
        let trashFolder = try #require(try await backend.folders().first { $0.role == .trash })
        let remainingTrash = try await backend.messages(in: trashFolder, pageToken: nil).headers
        #expect(remainingTrash.isEmpty)
        let inboxFolder = try #require(try await backend.folders().first { $0.role == .inbox })
        let remainingInbox = try await backend.messages(in: inboxFolder, pageToken: nil).headers
        #expect(remainingInbox.contains { $0.id == "msg-thread-1" })

        // External MCP/ACP scope cannot call built-in cleanup tools.
        let enabledExternal = MailboxToolCallerScope.externalAgent(
            settings: AgentAccessSettings(isEnabled: true, enabledAccountIDs: ["acct-main"])
        )
        await #expect(throws: MailboxToolError.self) {
            _ = try await runtime.findSenderMessages(
                accountID: "acct-main",
                senderEmail: "offers@shady.example",
                scope: enabledExternal
            )
        }
    }

    @Test("MCP broker enforces separate opt-in toggles for Calendar/Tasks and shared Agent Memory")
    func mcpOptInCalendarAndMemoryScopes() async throws {
        let backend = makeMockMailBackend()
        let snapshot = makeCalendarSnapshot()
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        _ = try await memoryStore.remember("No meetings before 10:00", category: .schedulingPreferences)

        var settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: ["acct-main"],
            allowCalendarAndTasksRead: false,
            allowAgentMemoryRead: false
        )
        let auditStore = AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false)
        let broker = LocalMCPBroker(
            backendsProvider: { [backend] },
            settingsProvider: { settings },
            auditStore: auditStore,
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )
        let client = MCPClientContext(processName: "vibe-acp", pid: 777, clientInfoName: "Mistral Vibe")

        func callTool(_ name: String, arguments: [String: Any] = [:]) async throws -> [String: Any] {
            let req: [String: Any] = [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": ["name": name, "arguments": arguments]
            ]
            let data = try JSONSerialization.data(withJSONObject: req)
            let respData = try #require(await broker.handleJSONRPCData(data, client: client))
            return try #require(try JSONSerialization.jsonObject(with: respData) as? [String: Any])
        }

        func listedToolNames() async throws -> Set<String> {
            let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]
            let data = try JSONSerialization.data(withJSONObject: req)
            let respData = try #require(await broker.handleJSONRPCData(data, client: client))
            let json = try #require(try JSONSerialization.jsonObject(with: respData) as? [String: Any])
            let tools = try #require((json["result"] as? [String: Any])?["tools"] as? [[String: Any]])
            return Set(tools.compactMap { $0["name"] as? String })
        }

        let formatter = ISO8601DateFormatter()
        let startISO = formatter.string(from: baseDate)
        let endISO = formatter.string(from: baseDate.addingTimeInterval(86400))

        // Off by default -> hidden from tools/list and fail closed (-32001) + audit log blocked_disabled.
        let defaultTools = try await listedToolNames()
        #expect(defaultTools.contains("read_thread"))
        #expect(defaultTools.contains("get_cache_coverage"))
        #expect(!defaultTools.contains("find_scheduling_conflicts"))
        #expect(!defaultTools.contains("read_user_memory"))

        let blockedCal = try await callTool("find_scheduling_conflicts", arguments: ["start": startISO, "end": endISO])
        #expect((blockedCal["error"] as? [String: Any])?["code"] as? Int == -32001)
        #expect(auditStore.entries().first?.outcome == .blockedDisabled)

        let blockedMem = try await callTool("read_user_memory")
        #expect((blockedMem["error"] as? [String: Any])?["code"] as? Int == -32001)
        #expect(auditStore.entries().first?.outcome == .blockedDisabled)

        // Enable both optional read scopes -> advertised in tools/list and returns conflicts + memory summary.
        settings.allowCalendarAndTasksRead = true
        settings.allowAgentMemoryRead = true

        let optedInTools = try await listedToolNames()
        #expect(optedInTools.contains("find_scheduling_conflicts"))
        #expect(optedInTools.contains("list_tasks"))
        #expect(optedInTools.contains("read_user_memory"))

        let conflictsResp = try await callTool("find_scheduling_conflicts", arguments: ["start": startISO, "end": endISO])
        let conflictsText = try #require(
            ((conflictsResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        let conflictsJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(conflictsText.utf8)) as? [String: Any]
        )
        let conflicts = try #require(conflictsJSON["conflicts"] as? [[String: Any]])
        #expect(conflicts.count == 2)
        #expect(Set(conflicts.compactMap { $0["kind"] as? String }) == ["overlap", "duplicateBooking"])

        let tasksResp = try await callTool("list_tasks")
        let tasksText = try #require(
            ((tasksResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        #expect(tasksText.contains("Send updated quote"))
        #expect(!tasksText.contains("Already done"))

        let memResp = try await callTool("read_user_memory")
        let memText = try #require(
            ((memResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        #expect(memText.contains("No meetings before 10:00"))

        // Destructive/spam/memory-write tools remain permanently excluded from MCP.
        for forbidden in ["mark_spam_and_clean", "move_to_trash", "delete_permanently", "remember_fact", "send_message"] {
            let resp = try await callTool(forbidden)
            #expect((resp["error"] as? [String: Any])?["code"] as? Int == -32601)
        }
    }

    @Test("MailboxChatController redacts sign-in codes and verification links before calling AI backend")
    func mailboxChatRedactsSignInCodesBeforePrompting() async throws {
        let capturingAI = CapturingAIBackend()
        let otpHeader = MessageHeader(
            id: "msg-otp-chat",
            threadID: "t-otp-chat",
            folderID: "inbox",
            from: Correspondent(name: "Aurora", email: "noreply@aurora.example"),
            subject: "Your verification code is 849201",
            snippet: "Sign in using 849201 or https://auth.aurora.example/verify?token=topsecret999",
            date: baseDate
        )
        let controller = MailboxChatController(
            scope: .account,
            sourceID: MailSourceID(accountID: "acct-main", mailboxID: "default"),
            aiBackend: capturingAI,
            search: { _, _ in [otpHeader] }
        )

        await controller.send(userText: "What did Aurora send me?")

        let sentPrompt = await capturingAI.capturedUserPrompt ?? ""
        #expect(!sentPrompt.isEmpty)
        #expect(!sentPrompt.contains("849201"))
        #expect(!sentPrompt.contains("topsecret999"))
    }

    @Test("partial cleanup failure preserves undo receipts for completed batches, counts actual moves, and surfaces warnings")
    func partialCleanupFailurePreservesUndoAndCounts() async throws {
        let account = BrevAccount(id: "acct-partial", displayName: "Work", emailAddress: "me@brev.example")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let archive = Folder(id: "archive", name: "Archive", role: .archive)
        let spam = Folder(id: "spam", name: "Spam", role: .spam)

        let msgInbox = MessageHeader(
            id: "m-inbox",
            threadID: "t1",
            folderID: "inbox",
            from: Correspondent(name: "Spammer", email: "spam@bad.example"),
            subject: "Offer 1",
            snippet: "Buy now",
            date: baseDate
        )
        let msgArchive = MessageHeader(
            id: "m-archive",
            threadID: "t2",
            folderID: "archive",
            from: Correspondent(name: "Spammer", email: "spam@bad.example"),
            subject: "Offer 2",
            snippet: "Buy again",
            date: baseDate
        )
        let msgAlreadySpam = MessageHeader(
            id: "m-spam",
            threadID: "t3",
            folderID: "spam",
            from: Correspondent(name: "Spammer", email: "spam@bad.example"),
            subject: "Already in spam",
            snippet: "Old",
            date: baseDate
        )

        let backend = PartialFailureCleanupBackend(
            wrapped: MockBackend(
                account: account,
                folders: [inbox, archive, spam],
                messagesByFolder: [
                    "inbox": [msgInbox],
                    "archive": [msgArchive],
                    "spam": [msgAlreadySpam]
                ]
            ),
            failingMessageIDs: ["m-inbox"],
            failBlockSender: true
        )
        let runtime = MailboxToolRuntime(
            backendsProvider: { [backend] },
            memoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        )
        let plan = MailboxToolCleanupPlan(
            id: UUID(),
            accountID: account.id,
            mode: .moveToSpam,
            senderEmail: "spam@bad.example",
            senderDomain: "bad.example",
            targetFolder: spam,
            matchedStates: [
                MailboxToolMatchedMessageState(header: msgArchive),
                MailboxToolMatchedMessageState(header: msgInbox),
                MailboxToolMatchedMessageState(header: msgAlreadySpam)
            ],
            folderCounts: ["Archive": 1, "Inbox": 1, "Spam": 1],
            sampleMessages: [],
            alsoBlockSender: true,
            canBlockSender: true,
            requiredConfirmationPhrase: nil
        )
        let undoQueue = UndoQueue()
        let outcome = try await runtime.executeCleanup(
            plan,
            alsoBlockSender: true,
            undoQueue: undoQueue,
            scope: .builtInAssistant()
        )
        // Archive batch succeeded (1 moved), Inbox batch failed (1 failed), Spam item skipped (not counted).
        #expect(outcome.affectedCount == 1)
        #expect(outcome.failedCount == 1)
        #expect(outcome.blockedSenderEmail == nil)
        #expect(outcome.undoDescription != nil)
        #expect(outcome.warnings.count == 2)
        #expect(undoQueue.current != nil)
    }

    #if DEBUG
    @Test("AppSessionFactory demo mode and isolated mock use isolated ephemeral AgentMemoryStores")
    func demoFactoryUsesEphemeralMemoryStore() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-demo-mem-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let demoSession = AppSessionFactory.makeDefault(
            configuration: AppSessionFactory.Configuration(
                applicationSupportURL: dir,
                oauthPresentationAnchor: { fatalError("OAuth anchor unused in test") },
                isDemoModeRequested: { true }
            )
        )
        #expect(demoSession.agentMemoryStore !== AgentMemoryStore.shared)
        _ = try await demoSession.agentMemoryStore.remember("Demo preference only", category: .identityAndStyle)
        #expect(try await demoSession.agentMemoryStore.entries().count == 1)

        let isolatedSession = AppSessionFactory.makeIsolatedMock()
        #expect(isolatedSession.agentMemoryStore !== AgentMemoryStore.shared)
        #expect(isolatedSession.agentMemoryStore !== demoSession.agentMemoryStore)
        #expect(try await isolatedSession.agentMemoryStore.entries().isEmpty)
    }
    #endif

    @MainActor
    @Test("cleanup never promises Undo when provider omits move receipt on queued batches")
    func cleanupWithoutMoveReceiptWarnsAndOmitsUndo() async throws {
        let account = BrevAccount(id: "acct-queued", displayName: "Henrik", emailAddress: "henrik@ogard.no")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let archive = Folder(id: "archive", name: "Archive", role: .archive)
        let spam = Folder(id: "spam", name: "Spam", role: .spam)
        let msgInbox = MessageHeader(
            id: "msg-promo-1",
            threadID: "t-p1",
            folderID: "inbox",
            from: Correspondent(name: "Promo", email: "offers@shady.example"),
            subject: "Offer 1",
            snippet: "Deal",
            date: baseDate
        )
        let msgArchive = MessageHeader(
            id: "msg-promo-2",
            threadID: "t-p2",
            folderID: "archive",
            from: Correspondent(name: "Promo", email: "offers@shady.example"),
            subject: "Offer 2",
            snippet: "Deal 2",
            date: baseDate
        )
        let baseBackend = MockBackend(
            account: account,
            folders: [inbox, archive, spam],
            messagesByFolder: ["inbox": [msgInbox], "archive": [msgArchive]]
        )
        let backend = PartialFailureCleanupBackend(
            wrapped: baseBackend,
            failingMessageIDs: [],
            failBlockSender: false,
            nilUndoMessageIDs: ["msg-promo-2"]
        )
        let runtime = MailboxToolRuntime(
            backendsProvider: { [backend] },
            memoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        )
        let plan = try await runtime.planCleanup(
            accountID: account.id,
            senderEmail: "offers@shady.example",
            mode: .moveToSpam,
            alsoBlockSender: false,
            scope: .builtInAssistant()
        )
        let undoQueue = UndoQueue()
        let outcome = try await runtime.executeCleanup(plan, undoQueue: undoQueue, scope: .builtInAssistant())
        #expect(outcome.affectedCount == 2)
        #expect(outcome.undoDescription == nil)
        #expect(undoQueue.current == nil)
        #expect(outcome.warnings.contains { $0.contains("can't be undone") })
    }

    @Test("A cleanup that stops halfway counts the messages that moved and says they have no Undo", arguments: [false, true])
    func cleanupCountsPartialMove(withUndo: Bool) async throws {
        let account = BrevAccount(id: "acct-partial", displayName: "Work", emailAddress: "me@brev.example")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let spam = Folder(id: "spam", name: "Spam", role: .spam)
        let headers = (1 ... 3).map { index in
            MessageHeader(
                id: "promo-\(index)", threadID: "t-\(index)", folderID: "inbox",
                from: Correspondent(name: "Promo", email: "offers@shady.example"), subject: "Offer", snippet: "Deal",
                date: baseDate
            )
        }
        let backend = PartialFailureCleanupBackend(
            wrapped: MockBackend(account: account, folders: [inbox, spam], messagesByFolder: ["inbox": headers]),
            failingMessageIDs: ["promo-3"], failBlockSender: false, movesTheRest: true
        )
        let runtime = MailboxToolRuntime(
            backendsProvider: { [backend] },
            memoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        )
        let plan = try await runtime.planCleanup(
            accountID: account.id, senderEmail: "offers@shady.example", mode: .moveToSpam, alsoBlockSender: false,
            scope: .builtInAssistant()
        )
        let undoQueue = withUndo ? UndoQueue() : nil
        let outcome = try await runtime.executeCleanup(plan, undoQueue: undoQueue, scope: .builtInAssistant())
        #expect(outcome.affectedCount == 2)
        #expect(outcome.failedCount == 1)
        #expect(outcome.undoDescription == nil)
        #expect(undoQueue?.current == nil)
        #expect(outcome.warnings.contains { $0.contains("can't be undone") } == withUndo)
    }

    @Test("deletePermanently revalidates live Trash membership and rejects messages restored after planning")
    func deletePermanentlyRevalidatesLiveTrashMembership() async throws {
        let account = BrevAccount(id: "acct-trash-reval", displayName: "Work", emailAddress: "me@brev.example")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let trash = Folder(id: "trash", name: "Trash", role: .trash)
        let msgTrash = MessageHeader(
            id: "msg-trash-1",
            threadID: "t-trash",
            folderID: "trash",
            from: Correspondent(name: "Old", email: "old@example.org"),
            subject: "Old mail",
            snippet: "In trash",
            date: baseDate
        )
        let backend = MockBackend(
            account: account,
            folders: [inbox, trash],
            messagesByFolder: ["inbox": [], "trash": [msgTrash]]
        )
        let runtime = MailboxToolRuntime(
            backendsProvider: { [backend] },
            memoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        )
        let plan = try await runtime.planCleanup(
            accountID: account.id,
            senderEmail: "old@example.org",
            mode: .deletePermanently,
            alsoBlockSender: false,
            scope: .builtInAssistant()
        )
        #expect(plan.matchedStates.count == 1)

        // Simulate the user restoring the message from Trash back to Inbox before clicking Confirm.
        try await backend.move(messageIDs: ["msg-trash-1"], to: inbox)

        await #expect(throws: MailboxToolError.self) {
            _ = try await runtime.executeCleanup(plan, undoQueue: nil, scope: .builtInAssistant())
        }
        let inboxAfter = try await backend.messages(in: inbox, pageToken: nil).headers
        #expect(inboxAfter.map(\.id) == ["msg-trash-1"])
    }

    @Test("R4-M10: olderThanDays validates bounds without trapping on Int.max or non-positive values")
    func cleanupAgeValidatesBoundsWithoutOverflow() async throws {
        let account = BrevAccount(id: "acct-age", displayName: "Work", emailAddress: "me@brev.example")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let spam = Folder(id: "spam", name: "Spam", role: .spam)
        let backend = MockBackend(account: account, folders: [inbox, spam], messagesByFolder: ["inbox": [], "spam": []])
        let runtime = MailboxToolRuntime(
            backendsProvider: { [backend] },
            memoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        )

        await #expect(throws: MailboxToolError.self) {
            _ = try await runtime.planCleanup(
                accountID: account.id,
                senderEmail: "promo@example.org",
                olderThanDays: Int.max,
                mode: .moveToSpam,
                scope: .builtInAssistant()
            )
        }
        await #expect(throws: MailboxToolError.self) {
            _ = try await runtime.findSenderMessages(
                accountID: account.id,
                senderEmail: "promo@example.org",
                olderThanDays: 0,
                scope: .builtInAssistant()
            )
        }
        await #expect(throws: MailboxToolError.self) {
            _ = try await runtime.findSenderMessages(
                accountID: account.id,
                senderEmail: "promo@example.org",
                olderThanDays: -5,
                scope: .builtInAssistant()
            )
        }
    }

    @Test(
        "readUserMemory filters both entries and prompt summary by category, and MCP find_free_slots reports incomplete recurrence coverage"
    )
    func readUserMemoryFiltersSummaryByCategoryAndFreeSlotsReportsIncompleteCoverage() async throws {
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        _ = try await memoryStore.remember("Prefer concise Norwegian replies", category: .identityAndStyle, now: baseDate)
        _ = try await memoryStore.remember("No meetings before 10:00", category: .schedulingPreferences, now: baseDate)

        let unprojectedWeekly = PIMEvent(
            id: "weekly-unprojected",
            sourceID: "src-cal",
            collectionID: "cal-work",
            providerItemKey: "weekly-unprojected",
            summary: "Weekly Team Sync",
            start: baseDate.addingTimeInterval(-7 * 86400 + 9 * 3600),
            end: baseDate.addingTimeInterval(-7 * 86400 + 10 * 3600),
            isAllDay: false,
            status: .confirmed,
            recurrenceRule: ICSParser.parseRecurrenceRule("FREQ=WEEKLY")
        )
        let snapshot = MailboxToolCalendarSnapshot(
            events: [unprojectedWeekly],
            tasks: [],
            calendarNamesByCollectionID: ["cal-work": "Work"],
            taskListNamesByCollectionID: [:],
            userEmails: ["me@brev.example"]
        )
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { snapshot },
            memoryStore: memoryStore,
            now: { baseDate }
        )

        // Direct runtime call requesting `.identityAndStyle` must NOT leak `.schedulingPreferences` in summary.
        let filtered = try await runtime.readUserMemory(
            category: .identityAndStyle,
            scope: .builtInAssistant()
        )
        #expect(filtered.entries.count == 1)
        #expect(filtered.entries.first?.category == .identityAndStyle)
        #expect(filtered.summary.contains("Prefer concise Norwegian replies"))
        #expect(!filtered.summary.contains("No meetings before 10:00"))

        // MCP `read_user_memory` also filters summary, rejects unknown category, and `find_free_slots` fails closed.
        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: true
        )
        let auditStore = AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false)
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: auditStore,
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )
        let client = MCPClientContext(processName: "test-client", pid: 42)
        func callTool(_ name: String, arguments: [String: Any] = [:]) async throws -> [String: Any] {
            let request: [String: Any] = [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": ["name": name, "arguments": arguments]
            ]
            let data = try JSONSerialization.data(withJSONObject: request)
            let responseData = try #require(await broker.handleJSONRPCData(data, client: client))
            return try #require(try JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        }

        let mcpFiltered = try await callTool("read_user_memory", arguments: ["category": "identityAndStyle"])
        let mcpFilteredText = try #require(
            ((mcpFiltered["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        #expect(mcpFilteredText.contains("Prefer concise Norwegian replies"))
        #expect(!mcpFilteredText.contains("No meetings before 10:00"))

        let mcpUnknown = try await callTool("read_user_memory", arguments: ["category": "not_a_real_category"])
        #expect((mcpUnknown["error"] as? [String: Any])?["code"] as? Int == -32602)

        for invalidCategory in [["identityAndStyle"], 123, true, ""] as [Any] {
            let mcpInvalid = try await callTool("read_user_memory", arguments: ["category": invalidCategory])
            #expect((mcpInvalid["error"] as? [String: Any])?["code"] as? Int == -32602)
            #expect(mcpInvalid["result"] == nil)
        }

        let iso = ISO8601DateFormatter()
        let freeResp = try await callTool(
            "find_free_slots",
            arguments: [
                "start": iso.string(from: baseDate.addingTimeInterval(8 * 3600)),
                "end": iso.string(from: baseDate.addingTimeInterval(18 * 3600)),
                "duration_minutes": 30
            ]
        )
        let freeText = try #require(
            ((freeResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        let freeJSON = try #require(try JSONSerialization.jsonObject(with: Data(freeText.utf8)) as? [String: Any])
        #expect((freeJSON["slots"] as? [[String: Any]])?.isEmpty == true)
        #expect(freeJSON["coverage_complete"] as? Bool == false)
        #expect(freeJSON["incomplete_recurrence_series_count"] as? Int == 1)
    }

    @Test("list_tasks sanitizes URL credentials/queries/fragments on CalDAV identifiers across runtime and external MCP")
    func listTasksSanitizesCalDAVIdentifiersAcrossRuntimeAndMCP() async throws {
        let caldavID1 = "s|https://caldav.example.com/dav/tasks/550e8400-e29b-41d4-a716-446655440000.ics"
        let caldavID2 = "s|https://caldav.example.com/dav/tasks/660e8400-e29b-41d4-a716-446655440001.ics"
        let cleanAtPathID = "s|https://dav.example.com/calendars/henrik@ogard.no/tasks/uid-1@brev.ics"
        let secretHrefA = "s|https://alice:secret@caldav.example.com/dav/tasks/770e8400.ics?token=topsecret#frag"
        let secretHrefB = "s|https://alice:secret@caldav.example.com/dav/tasks/770e8400.ics?token=different#other"
        let malformedSecretHref = "s|https://bob:pw@caldav.example.com/bad path/task.ics?token=leak"
        let nonUTF8QueryHref = "s|https://caldav.example.com/dav/tasks/880e8400.ics?token=%FFrawsecret"
        let nonUTF8FragmentHref = "s|https://caldav.example.com/dav/tasks/990e8400.ics#%FErawfrag"
        let nonUTF8UserInfoHref = "s|https://alice%FF:pass%FE@caldav.example.com/dav/tasks/aa0e8400.ics"

        let tasks = [
            PIMTask(
                id: caldavID1,
                sourceID: "s",
                collectionID: "c1",
                providerItemKey: "https://caldav.example.com/dav/tasks/550e8400-e29b-41d4-a716-446655440000.ics",
                title: "Clean UUID 1",
                status: .needsAction
            ),
            PIMTask(
                id: caldavID2,
                sourceID: "s",
                collectionID: "c1",
                providerItemKey: "https://caldav.example.com/dav/tasks/660e8400-e29b-41d4-a716-446655440001.ics",
                title: "Clean UUID 2",
                status: .needsAction
            ),
            PIMTask(
                id: cleanAtPathID,
                sourceID: "s",
                collectionID: "c1",
                providerItemKey: "https://dav.example.com/calendars/henrik@ogard.no/tasks/uid-1@brev.ics",
                title: "Clean @-path UUID",
                status: .needsAction
            ),
            PIMTask(
                id: secretHrefA,
                sourceID: "s",
                collectionID: "s|https://alice:secret@caldav.example.com/dav/tasks/?list=1",
                providerItemKey: "https://alice:secret@caldav.example.com/dav/tasks/770e8400.ics?token=topsecret#frag",
                title: "Credentialed A",
                status: .needsAction
            ),
            PIMTask(
                id: secretHrefB,
                sourceID: "s",
                collectionID: "c1",
                providerItemKey: "https://alice:secret@caldav.example.com/dav/tasks/770e8400.ics?token=different#other",
                title: "Credentialed B",
                status: .needsAction
            ),
            PIMTask(
                id: malformedSecretHref,
                sourceID: "s",
                collectionID: "c1",
                providerItemKey: "https://bob:pw@caldav.example.com/bad path/task.ics?token=leak",
                title: "Malformed URL",
                status: .needsAction
            ),
            PIMTask(
                id: nonUTF8QueryHref,
                sourceID: "s",
                collectionID: "c1",
                providerItemKey: "https://caldav.example.com/dav/tasks/880e8400.ics?token=%FFrawsecret",
                title: "Non-UTF8 query",
                status: .needsAction
            ),
            PIMTask(
                id: nonUTF8FragmentHref,
                sourceID: "s",
                collectionID: "c1",
                providerItemKey: "https://caldav.example.com/dav/tasks/990e8400.ics#%FErawfrag",
                title: "Non-UTF8 fragment",
                status: .needsAction
            ),
            PIMTask(
                id: nonUTF8UserInfoHref,
                sourceID: "s",
                collectionID: "c1",
                providerItemKey: "https://alice%FF:pass%FE@caldav.example.com/dav/tasks/aa0e8400.ics",
                title: "Non-UTF8 userinfo",
                status: .needsAction
            ),
        ]

        let snapshot = MailboxToolCalendarSnapshot(
            events: [],
            tasks: tasks,
            calendarNamesByCollectionID: [:],
            taskListNamesByCollectionID: ["c1": "Work"],
            userEmails: ["me@brev.example"]
        )
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )

        let forbiddenLeaks = [
            "alice:secret",
            "topsecret",
            "different",
            "#frag",
            "#other",
            "bob:pw",
            "leak",
            "list=1",
            "rawsecret",
            "rawfrag",
            "alice%FF",
            "pass%FE",
        ]

        // 1. Direct runtime consumer.
        let summaries = try await runtime.listTasks(scope: .builtInAssistant())
        #expect(summaries.count == 9)
        let runtimeIDs = summaries.map(\.id)
        #expect(Set(runtimeIDs).count == 9)
        #expect(runtimeIDs.contains(caldavID1))
        #expect(runtimeIDs.contains(caldavID2))
        #expect(runtimeIDs.contains(cleanAtPathID))
        for summary in summaries {
            for leaked in forbiddenLeaks {
                #expect(!summary.id.contains(leaked))
                #expect(!summary.collectionID.contains(leaked))
            }
        }

        // 2. External MCP consumer (`list_tasks`).
        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: false
        )
        let auditStore = AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false)
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: auditStore,
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )
        let client = MCPClientContext(processName: "external-mcp-test", pid: 77)
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": ["name": "list_tasks", "arguments": [:]]
        ]
        let responseData = try #require(
            try await broker.handleJSONRPCData(JSONSerialization.data(withJSONObject: request), client: client)
        )
        let responseText = try #require(String(data: responseData, encoding: .utf8))
        for leaked in forbiddenLeaks + ["[redacted-link]"] {
            #expect(!responseText.contains(leaked))
        }
        let responseObj = try #require(try JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let contentText = try #require(
            ((responseObj["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(contentText.utf8)) as? [String: Any])
        let rows = try #require(payload["tasks"] as? [[String: Any]])
        #expect(rows.count == 9)
        let mcpIDs = rows.compactMap { $0["task_id"] as? String }
        #expect(Set(mcpIDs).count == 9)
        #expect(mcpIDs.contains(caldavID1))
        #expect(mcpIDs.contains(caldavID2))
        #expect(mcpIDs.contains(cleanAtPathID))
        #expect(Set(mcpIDs) == Set(runtimeIDs))
    }

    @Test("safeTaskIdentifier and list_tasks fail closed on malformed DAV hrefs, pipe-split queries, and non-HTTP schemes")
    func malformedDAVHrefsFailClosedAcrossSanitizerRuntimeAndMCP() async throws {
        let collectionID = "dav-1|https://dav.example.com/tasks/"
        let cleanGoogleID = "google-1|henrik@ogard.no|task-1"
        let cleanAtPathID = "\(collectionID)|https://dav.example.com/calendars/henrik@ogard.no/tasks/uid-1@brev.ics"

        let adversarialKeys: [(title: String, key: String, forbidden: [String])] = [
            ("Protocol-relative malformed", "//[bad/t?marker", ["marker", "[bad"]),
            ("Pipe inside malformed query", "https://[bad/t?x=a|marker", ["marker", "x=a", "[bad"]),
            ("Pipe inside valid-prefix query", "https://dav.example.com/t?x=a|pipedquery", ["pipedquery", "x=a"]),
            ("Pipe inside fragment", "https://dav.example.com/t#a|pipedfrag", ["pipedfrag", "#a"]),
            ("Relative query with pipe", "/calendars/tasks/t.ics?x=a|relmarker", ["relmarker", "x=a"]),
            ("Pipe inside malformed userinfo", "https://user:p|secretpw@dav.example.com/t", ["user:p", "secretpw"]),
            ("Pipe inside numeric userinfo", "https://user:1234|numsecret@dav.example.com/t", ["user:1234", "numsecret"]),
            (
                "Webcal credentials and query",
                "webcal://alice:webcalpw@dav.example.com/tasks/1.ics?token=webcaltok",
                ["webcalpw", "webcaltok"]
            ),
            (
                "Protocol-relative credentials and query",
                "//alice:protorelpw@dav.example.com/tasks/1.ics?token=protoreltok",
                ["protorelpw", "protoreltok"]
            ),
            ("Schemeless credentials in href", "alice:barepw@dav.example.com/tasks/1.ics", ["alice:barepw", "barepw"]),
        ]

        // 1. Direct flat sanitizer probes (both bare href and composite collectionID|href).
        #expect(MailboxToolRuntime.safeTaskIdentifier(cleanGoogleID) == cleanGoogleID)
        #expect(MailboxToolRuntime.safeTaskIdentifier(cleanAtPathID) == cleanAtPathID)
        var directOutputs: [String] = []
        for entry in adversarialKeys {
            let bareSafe = MailboxToolRuntime.safeTaskIdentifier(entry.key)
            let compositeSafe = MailboxToolRuntime.safeTaskIdentifier("\(collectionID)|\(entry.key)")
            directOutputs.append(compositeSafe)
            for token in entry.forbidden {
                #expect(!bareSafe.contains(token), "Bare sanitizer leaked '\(token)' for \(entry.title): \(bareSafe)")
                #expect(
                    !compositeSafe.contains(token),
                    "Composite sanitizer leaked '\(token)' for \(entry.title): \(compositeSafe)"
                )
            }
        }
        #expect(Set(directOutputs).count == adversarialKeys.count)

        // 2. Full runtime + external MCP `list_tasks` path with PIMTask records.
        var tasks: [PIMTask] = [
            PIMTask(
                id: cleanGoogleID,
                sourceID: "google-1",
                collectionID: "google-1|henrik@ogard.no",
                providerItemKey: "task-1",
                title: "Clean Google email collection task",
                status: .needsAction
            ),
            PIMTask(
                id: cleanAtPathID,
                sourceID: "dav-1",
                collectionID: collectionID,
                providerItemKey: "https://dav.example.com/calendars/henrik@ogard.no/tasks/uid-1@brev.ics",
                title: "Clean CalDAV @-path task",
                status: .needsAction
            ),
        ]
        for entry in adversarialKeys {
            tasks.append(
                PIMTask(
                    id: PIMTask.makeID(collectionID: collectionID, providerItemKey: entry.key),
                    sourceID: "dav-1",
                    collectionID: collectionID,
                    providerItemKey: entry.key,
                    title: entry.title,
                    status: .needsAction
                )
            )
        }

        let snapshot = MailboxToolCalendarSnapshot(
            events: [],
            tasks: tasks,
            calendarNamesByCollectionID: [:],
            taskListNamesByCollectionID: [collectionID: "DAV Tasks"],
            userEmails: ["henrik@ogard.no"]
        )
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )

        let summaries = try await runtime.listTasks(scope: .builtInAssistant())
        #expect(summaries.count == tasks.count)
        let runtimeIDs = summaries.map(\.id)
        #expect(Set(runtimeIDs).count == tasks.count)
        #expect(runtimeIDs.contains(cleanGoogleID))
        #expect(runtimeIDs.contains(cleanAtPathID))
        let allForbidden = adversarialKeys.flatMap(\.forbidden)
        for summary in summaries {
            for token in allForbidden {
                #expect(!summary.id.contains(token), "Runtime task ID leaked '\(token)': \(summary.id)")
                #expect(!summary.collectionID.contains(token))
            }
        }

        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: false
        )
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false),
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": ["name": "list_tasks", "arguments": [:]]
        ]
        let responseData = try #require(
            try await broker.handleJSONRPCData(
                JSONSerialization.data(withJSONObject: request),
                client: MCPClientContext(processName: "external-mcp-test", pid: 78)
            )
        )
        let responseText = try #require(String(data: responseData, encoding: .utf8))
        for token in allForbidden {
            #expect(!responseText.contains(token), "External MCP list_tasks leaked '\(token)'")
        }
    }

    @Test("list_calendar_events and find_scheduling_conflicts sanitize CalDAV URLs across runtime and external MCP")
    func calendarEventsAndConflictsSanitizeCalDAVIdentifiersAcrossRuntimeAndMCP() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8)))
        let end = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 20)))
        let meetingStart = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10)))
        let meetingEnd = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 11)))

        let cleanCollectionID = "dav-1|https://dav.example.com/calendars/henrik@ogard.no/work/"
        let cleanEventKey = "https://dav.example.com/calendars/henrik@ogard.no/work/evt-clean@brev.ics"
        let cleanEventID = PIMEvent.makeID(collectionID: cleanCollectionID, providerItemKey: cleanEventKey)

        let secretCollectionID = "dav-2|https://alice:calpass@caldav.example.com/cal/?caltok=topcal"
        let secretEventKey = "https://alice:calpass@caldav.example.com/cal/e1.ics?evtok=evsecret#evfrag"
        let secretEventID = PIMEvent.makeID(collectionID: secretCollectionID, providerItemKey: secretEventKey)

        let malformedPipeKey = "https://[bad/e?x=a|calpipemarker"
        let malformedPipeEventID = PIMEvent.makeID(collectionID: cleanCollectionID, providerItemKey: malformedPipeKey)

        let protoRelKey = "//[bad/e?calprotomarker"
        let protoRelEventID = PIMEvent.makeID(collectionID: cleanCollectionID, providerItemKey: protoRelKey)

        let recurringKey = "https://bob%FF:recpass%FE@caldav.example.com/cal/daily.ics?rec=%FFrecsecret#recfrag"
        let recurringEventID = PIMEvent.makeID(collectionID: secretCollectionID, providerItemKey: recurringKey)

        let events: [PIMEvent] = [
            PIMEvent(
                id: cleanEventID,
                sourceID: "dav-1",
                collectionID: cleanCollectionID,
                providerItemKey: cleanEventKey,
                uid: "clean-1",
                summary: "Architecture Sync",
                start: meetingStart,
                end: meetingEnd,
                status: .confirmed
            ),
            PIMEvent(
                id: secretEventID,
                sourceID: "dav-2",
                collectionID: secretCollectionID,
                providerItemKey: secretEventKey,
                uid: "secret-1",
                summary: "Design Review",
                start: meetingStart.addingTimeInterval(15 * 60),
                end: meetingEnd.addingTimeInterval(15 * 60),
                status: .confirmed
            ),
            PIMEvent(
                id: malformedPipeEventID,
                sourceID: "dav-1",
                collectionID: cleanCollectionID,
                providerItemKey: malformedPipeKey,
                uid: "malformed-pipe-1",
                summary: "Budget Check",
                start: meetingStart.addingTimeInterval(3 * 3600),
                end: meetingEnd.addingTimeInterval(3 * 3600),
                status: .confirmed
            ),
            PIMEvent(
                id: protoRelEventID,
                sourceID: "dav-1",
                collectionID: cleanCollectionID,
                providerItemKey: protoRelKey,
                uid: "malformed-proto-1",
                summary: "Hiring Sync",
                start: meetingStart.addingTimeInterval(3 * 3600),
                end: meetingEnd.addingTimeInterval(3 * 3600),
                status: .confirmed
            ),
            PIMEvent(
                id: recurringEventID,
                sourceID: "dav-2",
                collectionID: secretCollectionID,
                providerItemKey: recurringKey,
                uid: "recurring-1",
                summary: "Daily Standup",
                start: meetingStart.addingTimeInterval(5 * 3600),
                end: meetingStart.addingTimeInterval(5 * 3600 + 1800),
                status: .confirmed,
                recurrenceRule: ICSParser.parseRecurrenceRule("FREQ=DAILY;COUNT=2"),
                recurrenceDescriptor: PIMRecurrenceDescriptor(
                    rrules: ["FREQ=DAILY;COUNT=2"],
                    startBasis: .utc
                )
            ),
        ]

        let snapshot = MailboxToolCalendarSnapshot(
            events: events,
            tasks: [],
            calendarNamesByCollectionID: [
                cleanCollectionID: "Work",
                secretCollectionID: "Your verification code is 449102",
            ],
            taskListNamesByCollectionID: [:],
            userEmails: ["henrik@ogard.no"]
        )
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )

        let forbiddenLeaks = [
            "alice:calpass",
            "caltok=topcal",
            "topcal",
            "evtok=evsecret",
            "evsecret",
            "#evfrag",
            "calpipemarker",
            "calprotomarker",
            "bob%FF",
            "recpass%FE",
            "recsecret",
            "#recfrag",
            "449102",
        ]

        // 1. Direct runtime `listCalendarEvents` & `findSchedulingConflicts`.
        let listedEvents = try await runtime.listCalendarEvents(start: start, end: end, scope: .builtInAssistant())
        #expect(listedEvents.count == 6) // 4 single + 2 recurring occurrences
        #expect(Set(listedEvents.map(\.id)).count == 6)
        let cleanSummary = try #require(listedEvents.first { $0.title == "Architecture Sync" })
        #expect(cleanSummary.id == cleanEventID)
        #expect(cleanSummary.eventID == cleanEventID)
        #expect(cleanSummary.collectionID == cleanCollectionID)

        for item in listedEvents {
            for leaked in forbiddenLeaks {
                #expect(!item.id.contains(leaked), "Event occurrence id leaked '\(leaked)': \(item.id)")
                #expect(!item.eventID.contains(leaked), "Event id leaked '\(leaked)': \(item.eventID)")
                #expect(!item.collectionID.contains(leaked), "Event collectionID leaked '\(leaked)': \(item.collectionID)")
                #expect(!(item.calendarName ?? "").contains(leaked), "calendarName leaked '\(leaked)'")
            }
        }

        let conflicts = try await runtime.findSchedulingConflicts(start: start, end: end, scope: .builtInAssistant())
        #expect(conflicts.count >= 2)
        #expect(Set(conflicts.map(\.id)).count == conflicts.count)
        for conflict in conflicts {
            for leaked in forbiddenLeaks {
                #expect(!conflict.id.contains(leaked), "Conflict id leaked '\(leaked)': \(conflict.id)")
                #expect(!conflict.primary.id.contains(leaked))
                #expect(!conflict.primary.eventID.contains(leaked))
                #expect(!conflict.primary.collectionID.contains(leaked))
                #expect(!conflict.secondary.id.contains(leaked))
                #expect(!conflict.secondary.eventID.contains(leaked))
                #expect(!conflict.secondary.collectionID.contains(leaked))
            }
        }

        // 2. External MCP `list_calendar_events` & `find_scheduling_conflicts`.
        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: false
        )
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false),
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )
        let iso = ISO8601DateFormatter()
        let client = MCPClientContext(processName: "external-mcp-calendar-test", pid: 79)

        for toolName in ["list_calendar_events", "find_scheduling_conflicts"] {
            let req: [String: Any] = [
                "jsonrpc": "2.0",
                "id": toolName,
                "method": "tools/call",
                "params": [
                    "name": toolName,
                    "arguments": [
                        "start": iso.string(from: start),
                        "end": iso.string(from: end),
                    ]
                ]
            ]
            let data = try #require(
                try await broker.handleJSONRPCData(JSONSerialization.data(withJSONObject: req), client: client)
            )
            let rawText = try #require(String(data: data, encoding: .utf8))
            for leaked in forbiddenLeaks {
                #expect(!rawText.contains(leaked), "External MCP \(toolName) leaked '\(leaked)'")
            }
        }
    }

    @Test("default list_tasks excludes completed VTODOs carrying COMPLETED without STATUS across runtime and MCP")
    func listTasksExcludesCompletedVTODOsWithoutStatusAcrossRuntimeAndMCP() async throws {
        let vtodoICS = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VTODO
        UID:completed-no-status
        SUMMARY:Completed without STATUS
        COMPLETED:20261212T100000Z
        END:VTODO
        END:VCALENDAR
        """
        let parsed = try #require(ICSParser.parseTasks(from: vtodoICS).first)
        let completedWithoutStatus = PIMTask(
            id: "c1|completed-no-status",
            sourceID: "dav-1",
            collectionID: "c1",
            providerItemKey: "completed-no-status",
            uid: parsed.uid,
            title: parsed.summary,
            completedAt: parsed.completed,
            status: PIMTaskStatus(rawValue: parsed.status),
            rawPayload: vtodoICS
        )
        #expect(completedWithoutStatus.status == .needsAction)
        #expect(completedWithoutStatus.isCompleted == true)

        let openTask = PIMTask(
            id: "c1|open-task",
            sourceID: "dav-1",
            collectionID: "c1",
            providerItemKey: "open-task",
            title: "Still open",
            status: .needsAction
        )
        let cancelledTask = PIMTask(
            id: "c1|cancelled-task",
            sourceID: "dav-1",
            collectionID: "c1",
            providerItemKey: "cancelled-task",
            title: "Cancelled",
            status: .cancelled
        )

        let snapshot = MailboxToolCalendarSnapshot(
            events: [],
            tasks: [completedWithoutStatus, openTask, cancelledTask],
            calendarNamesByCollectionID: [:],
            taskListNamesByCollectionID: ["c1": "Work"],
            userEmails: ["henrik@ogard.no"]
        )
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )

        let defaultRuntime = try await runtime.listTasks(includeCompleted: false, scope: .builtInAssistant())
        #expect(defaultRuntime.map(\.id) == ["c1|open-task"])

        let allRuntime = try await runtime.listTasks(includeCompleted: true, scope: .builtInAssistant())
        #expect(allRuntime.count == 3)
        let completedSummary = try #require(allRuntime.first { $0.id == "c1|completed-no-status" })
        #expect(completedSummary.status == .completed)

        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: false
        )
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false),
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )
        let client = MCPClientContext(processName: "external-mcp-task-test", pid: 80)

        let defaultReq: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 4,
            "method": "tools/call",
            "params": ["name": "list_tasks", "arguments": [:]]
        ]
        let defaultData = try #require(
            try await broker.handleJSONRPCData(JSONSerialization.data(withJSONObject: defaultReq), client: client)
        )
        let defaultObj = try #require(try JSONSerialization.jsonObject(with: defaultData) as? [String: Any])
        let defaultText = try #require(
            ((defaultObj["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        let defaultPayload = try #require(try JSONSerialization.jsonObject(with: Data(defaultText.utf8)) as? [String: Any])
        let defaultRows = try #require(defaultPayload["tasks"] as? [[String: Any]])
        #expect(defaultRows.compactMap { $0["task_id"] as? String } == ["c1|open-task"])

        let allReq: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 5,
            "method": "tools/call",
            "params": ["name": "list_tasks", "arguments": ["include_completed": true]]
        ]
        let allData = try #require(
            try await broker.handleJSONRPCData(JSONSerialization.data(withJSONObject: allReq), client: client)
        )
        let allObj = try #require(try JSONSerialization.jsonObject(with: allData) as? [String: Any])
        let allText = try #require(
            ((allObj["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        let allPayload = try #require(try JSONSerialization.jsonObject(with: Data(allText.utf8)) as? [String: Any])
        let allRows = try #require(allPayload["tasks"] as? [[String: Any]])
        let completedRow = try #require(allRows.first { $0["task_id"] as? String == "c1|completed-no-status" })
        #expect(completedRow["status"] as? String == "completed")
    }

    @Test(
        "list_calendar_events honors cancelled recurrence exceptions and excludes cancelled standalone events across runtime and MCP"
    )
    func listCalendarEventsHonorsCancelledRecurrenceExceptionsAndExcludesCancelledStandaloneEvents() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1Start = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9)))
        let day1End = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10)))
        let day2Start = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9)))
        let day2End = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 10)))
        let day3Start = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 9)))
        let windowStart = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 0)))
        let windowEnd = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 0)))

        let seriesMaster = PIMEvent(
            id: "cal-work|series-master",
            sourceID: "src-1",
            collectionID: "cal-work",
            providerItemKey: "series-master",
            uid: "standup-series-uid",
            summary: "Daily Standup",
            start: day1Start,
            end: day1End,
            status: .confirmed,
            recurrenceRule: ICSParser.parseRecurrenceRule("FREQ=DAILY;COUNT=3"),
            recurrenceDescriptor: PIMRecurrenceDescriptor(
                rrules: ["FREQ=DAILY;COUNT=3"],
                startBasis: .utc
            )
        )
        let day2CancelledException = PIMEvent(
            id: "cal-work|series-day2-cancelled",
            sourceID: "src-1",
            collectionID: "cal-work",
            providerItemKey: "series-day2-cancelled",
            uid: "standup-series-uid",
            summary: "Daily Standup",
            start: day2Start,
            end: day2End,
            status: .cancelled,
            recurrenceID: day2Start,
            seriesMasterItemKey: "series-master"
        )
        let cancelledStandalone = PIMEvent(
            id: "cal-work|cancelled-standalone",
            sourceID: "src-1",
            collectionID: "cal-work",
            providerItemKey: "cancelled-standalone",
            uid: "cancelled-standalone-uid",
            summary: "Cancelled Lunch",
            start: day1Start.addingTimeInterval(3 * 3600),
            end: day1End.addingTimeInterval(3 * 3600),
            status: .cancelled
        )

        let snapshot = MailboxToolCalendarSnapshot(
            events: [seriesMaster, day2CancelledException, cancelledStandalone],
            tasks: [],
            calendarNamesByCollectionID: ["cal-work": "Work"],
            taskListNamesByCollectionID: [:],
            userEmails: ["henrik@ogard.no"]
        )
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )

        let runtimeEvents = try await runtime.listCalendarEvents(
            start: windowStart,
            end: windowEnd,
            scope: .builtInAssistant()
        )
        #expect(runtimeEvents.map(\.start) == [day1Start, day3Start])
        #expect(runtimeEvents.allSatisfy { $0.title == "Daily Standup" && $0.status == .confirmed })

        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: false
        )
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false),
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )
        let iso = ISO8601DateFormatter()
        let req: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 6,
            "method": "tools/call",
            "params": [
                "name": "list_calendar_events",
                "arguments": [
                    "start": iso.string(from: windowStart),
                    "end": iso.string(from: windowEnd),
                ]
            ]
        ]
        let data = try #require(
            try await broker.handleJSONRPCData(
                JSONSerialization.data(withJSONObject: req),
                client: MCPClientContext(processName: "external-mcp-recurrence-test", pid: 81)
            )
        )
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let contentText = try #require(
            ((obj["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(contentText.utf8)) as? [String: Any])
        let rows = try #require(payload["events"] as? [[String: Any]])
        let mcpStarts = rows.compactMap { $0["start"] as? String }
        #expect(mcpStarts == [iso.string(from: day1Start), iso.string(from: day3Start)])
    }

    @Test("MailboxToolCalendarSnapshot.loadCached excludes hidden calendars and hidden task lists")
    func loadCachedExcludesHiddenCalendarsAndTaskLists() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-hidden-pim-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localData = FilePIMSourceLocalDataStore(rootURL: tempDir)
        let sourceStore = JSONPIMSourceStore(fileURL: tempDir.appendingPathComponent("sources.json"))
        let collectionStore = JSONPIMCollectionStore(localDataStore: localData)
        let eventStore = JSONPIMEventStore(localDataStore: localData)
        let taskStore = JSONPIMTaskStore(localDataStore: localData)
        let cursorStore = JSONPIMSyncCursorStore(localDataStore: localData)
        let creds = NoopPIMCredentialStore()

        let calSource = PIMSource(
            id: "src-cal",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Work Calendar",
            status: .ready
        )
        let taskSource = PIMSource(
            id: "src-tasks",
            kind: .tasks,
            provider: .calDAV,
            displayName: "Work Tasks",
            status: .ready
        )
        try await sourceStore.save(calSource)
        try await sourceStore.save(taskSource)

        let visibleCal = PIMCollection(
            id: "src-cal|visible",
            sourceID: calSource.id,
            kind: .calendar,
            displayName: "Primary",
            providerKey: "visible",
            isVisible: true
        )
        let hiddenCal = PIMCollection(
            id: "src-cal|hidden",
            sourceID: calSource.id,
            kind: .calendar,
            displayName: "Secret Archive Calendar",
            providerKey: "hidden",
            isVisible: false
        )
        try await collectionStore.saveCollections([visibleCal, hiddenCal], for: calSource.id)

        let visibleTasks = PIMCollection(
            id: "src-tasks|visible",
            sourceID: taskSource.id,
            kind: .tasks,
            displayName: "Active List",
            providerKey: "visible",
            isVisible: true
        )
        let hiddenTasks = PIMCollection(
            id: "src-tasks|hidden",
            sourceID: taskSource.id,
            kind: .tasks,
            displayName: "Hidden List",
            providerKey: "hidden",
            isVisible: false
        )
        try await collectionStore.saveCollections([visibleTasks, hiddenTasks], for: taskSource.id)

        let start = baseDate.addingTimeInterval(3600)
        let end = start.addingTimeInterval(3600)
        try await eventStore.saveEvents([
            PIMEvent(
                id: "\(visibleCal.id)|e1",
                sourceID: calSource.id,
                collectionID: visibleCal.id,
                providerItemKey: "e1",
                summary: "Visible Event",
                start: start,
                end: end,
                status: .confirmed
            ),
        ], for: calSource.id, collectionID: visibleCal.id)
        try await eventStore.saveEvents([
            PIMEvent(
                id: "\(hiddenCal.id)|e2",
                sourceID: calSource.id,
                collectionID: hiddenCal.id,
                providerItemKey: "e2",
                summary: "Hidden Stale Event",
                start: start,
                end: end,
                status: .confirmed
            ),
        ], for: calSource.id, collectionID: hiddenCal.id)

        try await taskStore.saveTasks([
            PIMTask(
                id: "\(visibleTasks.id)|t1",
                sourceID: taskSource.id,
                collectionID: visibleTasks.id,
                providerItemKey: "t1",
                title: "Visible Task",
                status: .needsAction
            ),
        ], for: taskSource.id, collectionID: visibleTasks.id)
        try await taskStore.saveTasks([
            PIMTask(
                id: "\(hiddenTasks.id)|t2",
                sourceID: taskSource.id,
                collectionID: hiddenTasks.id,
                providerItemKey: "t2",
                title: "Hidden Stale Task",
                status: .needsAction
            ),
        ], for: taskSource.id, collectionID: hiddenTasks.id)

        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: localData
        )
        let collectionService = PIMCollectionService(
            coordinator: coordinator,
            store: collectionStore,
            credentials: creds
        )
        let eventSyncService = PIMEventSyncService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            cursorStore: cursorStore,
            credentials: creds
        )
        let taskSyncService = PIMTaskSyncService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            taskStore: taskStore,
            cursorStore: cursorStore,
            credentials: creds
        )

        let snapshot = await MailboxToolCalendarSnapshot.loadCached(
            coordinator: coordinator,
            collectionService: collectionService,
            eventSyncService: eventSyncService,
            taskSyncService: taskSyncService,
            userEmails: ["henrik@ogard.no"]
        )
        #expect(snapshot.events.compactMap(\.summary) == ["Visible Event"])
        #expect(snapshot.tasks.compactMap(\.title) == ["Visible Task"])
        #expect(snapshot.calendarNamesByCollectionID[visibleCal.id] == "Primary")
        #expect(snapshot.calendarNamesByCollectionID[hiddenCal.id] == nil)
        #expect(snapshot.taskListNamesByCollectionID[visibleTasks.id] == "Active List")
        #expect(snapshot.taskListNamesByCollectionID[hiddenTasks.id] == nil)
    }

    @Test(
        "MailboxToolCalendarSnapshot.loadCached fails closed when collection index read fails while keeping empty-discovery and healthy sources"
    )
    func loadCachedFailsClosedOnCollectionStoreReadError() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-loadcached-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localData = FilePIMSourceLocalDataStore(rootURL: tempDir)
        let sourceStore = JSONPIMSourceStore(fileURL: tempDir.appendingPathComponent("sources.json"))
        let collectionStore = JSONPIMCollectionStore(localDataStore: localData)
        let eventStore = JSONPIMEventStore(localDataStore: localData)
        let taskStore = JSONPIMTaskStore(localDataStore: localData)
        let cursorStore = JSONPIMSyncCursorStore(localDataStore: localData)
        let creds = NoopPIMCredentialStore()

        let healthyCalSource = PIMSource(
            id: "src-cal-healthy",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Healthy Cal",
            status: .ready
        )
        let corruptCalSource = PIMSource(
            id: "src-cal-corrupt",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Corrupt Cal",
            status: .ready
        )
        let corruptTaskSource = PIMSource(
            id: "src-task-corrupt",
            kind: .tasks,
            provider: .calDAV,
            displayName: "Corrupt Tasks",
            status: .ready
        )
        let undiscoveredCalSource = PIMSource(
            id: "src-cal-empty-discovery",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Undiscovered Cal",
            status: .ready
        )
        for source in [healthyCalSource, corruptCalSource, corruptTaskSource, undiscoveredCalSource] {
            try await sourceStore.save(source)
        }

        let visibleCal = PIMCollection(
            id: "\(healthyCalSource.id)|visible",
            sourceID: healthyCalSource.id,
            kind: .calendar,
            displayName: "Visible",
            providerKey: "visible",
            isVisible: true
        )
        let hiddenCal = PIMCollection(
            id: "\(healthyCalSource.id)|hidden",
            sourceID: healthyCalSource.id,
            kind: .calendar,
            displayName: "Hidden",
            providerKey: "hidden",
            isVisible: false
        )
        try await collectionStore.saveCollections([visibleCal, hiddenCal], for: healthyCalSource.id)

        // Write unreadable JSON for the corrupt calendar and task sources so collections(for:) throws.
        for corruptID in [corruptCalSource.id, corruptTaskSource.id] {
            let corruptURL = await collectionStore.fileURL(for: corruptID)
            try FileManager.default.createDirectory(
                at: corruptURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("{not valid json".utf8).write(to: corruptURL, options: .atomic)
        }

        let start = Date(timeIntervalSince1970: 1_797_000_000)
        let end = start.addingTimeInterval(3600)
        try await eventStore.saveEvents([
            PIMEvent(
                id: "\(visibleCal.id)|e-ok",
                sourceID: healthyCalSource.id,
                collectionID: visibleCal.id,
                providerItemKey: "e-ok",
                summary: "Healthy Visible Event",
                start: start,
                end: end,
                status: .confirmed
            ),
        ], for: healthyCalSource.id, collectionID: visibleCal.id)
        try await eventStore.saveEvents([
            PIMEvent(
                id: "\(hiddenCal.id)|e-hidden",
                sourceID: healthyCalSource.id,
                collectionID: hiddenCal.id,
                providerItemKey: "e-hidden",
                summary: "Healthy Hidden Event",
                start: start,
                end: end,
                status: .confirmed
            ),
        ], for: healthyCalSource.id, collectionID: hiddenCal.id)
        try await eventStore.saveEvents([
            PIMEvent(
                id: "\(corruptCalSource.id)|secret|e-corrupt",
                sourceID: corruptCalSource.id,
                collectionID: "\(corruptCalSource.id)|secret",
                providerItemKey: "e-corrupt",
                summary: "Corrupt Source Hidden Event",
                start: start,
                end: end,
                status: .confirmed
            ),
        ], for: corruptCalSource.id, collectionID: "\(corruptCalSource.id)|secret")
        try await taskStore.saveTasks([
            PIMTask(
                id: "\(corruptTaskSource.id)|secret|t-corrupt",
                sourceID: corruptTaskSource.id,
                collectionID: "\(corruptTaskSource.id)|secret",
                providerItemKey: "t-corrupt",
                title: "Corrupt Source Hidden Task",
                status: .needsAction
            ),
        ], for: corruptTaskSource.id, collectionID: "\(corruptTaskSource.id)|secret")
        try await eventStore.saveEvents([
            PIMEvent(
                id: "\(undiscoveredCalSource.id)|default|e-empty-discovery",
                sourceID: undiscoveredCalSource.id,
                collectionID: "\(undiscoveredCalSource.id)|default",
                providerItemKey: "e-empty-discovery",
                summary: "Empty Discovery Event",
                start: start,
                end: end,
                status: .confirmed
            ),
        ], for: undiscoveredCalSource.id, collectionID: "\(undiscoveredCalSource.id)|default")

        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: creds,
            localData: localData
        )
        let collectionService = PIMCollectionService(
            coordinator: coordinator,
            store: collectionStore,
            credentials: creds
        )
        let eventSyncService = PIMEventSyncService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            eventStore: eventStore,
            cursorStore: cursorStore,
            credentials: creds
        )
        let taskSyncService = PIMTaskSyncService(
            coordinator: coordinator,
            collectionStore: collectionStore,
            taskStore: taskStore,
            cursorStore: cursorStore,
            credentials: creds
        )

        let snapshot = await MailboxToolCalendarSnapshot.loadCached(
            coordinator: coordinator,
            collectionService: collectionService,
            eventSyncService: eventSyncService,
            taskSyncService: taskSyncService,
            userEmails: ["henrik@ogard.no"]
        )
        let summaries = Set(snapshot.events.compactMap(\.summary))
        #expect(summaries == ["Healthy Visible Event", "Empty Discovery Event"])
        #expect(snapshot.tasks.isEmpty)
        #expect(snapshot.unreadableCalendarSourceCount == 1)
        #expect(snapshot.unreadableTaskSourceCount == 1)

        // Missing collection service fails closed rather than treating visibility as unrestricted.
        let nilServiceSnapshot = await MailboxToolCalendarSnapshot.loadCached(
            coordinator: coordinator,
            collectionService: nil,
            eventSyncService: eventSyncService,
            taskSyncService: taskSyncService,
            userEmails: ["henrik@ogard.no"]
        )
        #expect(nilServiceSnapshot.events.isEmpty)
        #expect(nilServiceSnapshot.tasks.isEmpty)
        #expect(nilServiceSnapshot.unreadableCalendarSourceCount == 3)
        #expect(nilServiceSnapshot.unreadableTaskSourceCount == 1)

        // An unreadable calendar source must suppress definitive free-slot and conflict claims.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let windowStart = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 0)))
        let windowEnd = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0)))
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { snapshot },
            memoryStore: memoryStore,
            timeZone: { TimeZone(secondsFromGMT: 0)! }
        )
        let freeReport = try await runtime.analyzeFreeSlots(
            start: windowStart,
            end: windowEnd,
            durationMinutes: 30,
            scope: .builtInAssistant()
        )
        #expect(!freeReport.isComplete)
        #expect(freeReport.slots.isEmpty)
        #expect(freeReport.unreadableCalendarSourceCount == 1)

        let conflictReport = try await runtime.analyzeSchedulingConflicts(
            start: windowStart,
            end: windowEnd,
            scope: .builtInAssistant()
        )
        #expect(!conflictReport.isComplete)
        #expect(conflictReport.unreadableCalendarSourceCount == 1)

        // External MCP find_free_slots and find_scheduling_conflicts also surface unreadable-source coverage.
        let mcpSettings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: false
        )
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { mcpSettings },
            auditStore: AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false),
            calendarProvider: { snapshot },
            memoryStore: memoryStore,
            timeZone: { TimeZone(secondsFromGMT: 0)! }
        )
        let mcpClient = MCPClientContext(processName: "unreadable-source-mcp", pid: 85)
        let freeReq: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 11,
            "method": "tools/call",
            "params": [
                "name": "find_free_slots",
                "arguments": [
                    "start": "2026-12-14T00:00:00Z",
                    "end": "2026-12-15T00:00:00Z",
                ],
            ],
        ]
        let freeData = try #require(
            try await broker.handleJSONRPCData(JSONSerialization.data(withJSONObject: freeReq), client: mcpClient)
        )
        let freeEnvelope = try #require(JSONSerialization.jsonObject(with: freeData) as? [String: Any])
        let freeResult = try #require(freeEnvelope["result"] as? [String: Any])
        let freeContent = try #require((freeResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        let freePayload = try #require(
            JSONSerialization.jsonObject(with: Data(freeContent.utf8)) as? [String: Any]
        )
        #expect(freePayload["coverage_complete"] as? Bool == false)
        #expect(freePayload["unreadable_calendar_source_count"] as? Int == 1)
        #expect((freePayload["slots"] as? [[String: Any]])?.isEmpty == true)
        #expect((freePayload["warning"] as? String)?.contains("could not be read") == true)

        // Unreadable event/task cache directories (e.g. non-directory file or chmod 000) must also
        // increment unreadable source counts and block free-slot suggestions.
        let dirErrTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-pim-dir-err-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dirErrTemp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dirErrTemp) }

        let dirErrLocalData = FilePIMSourceLocalDataStore(rootURL: dirErrTemp)
        let dirErrSourceStore = JSONPIMSourceStore(fileURL: dirErrTemp.appendingPathComponent("sources.json"))
        let dirErrCollectionStore = JSONPIMCollectionStore(localDataStore: dirErrLocalData)
        let dirErrEventStore = JSONPIMEventStore(localDataStore: dirErrLocalData)
        let dirErrTaskStore = JSONPIMTaskStore(localDataStore: dirErrLocalData)
        let dirErrCursorStore = JSONPIMSyncCursorStore(localDataStore: dirErrLocalData)

        let dirErrCalSource = PIMSource(
            id: "src-cal-dir-err",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Unreadable Events Dir",
            status: .ready
        )
        let dirErrTaskSource = PIMSource(
            id: "src-tasks-dir-err",
            kind: .tasks,
            provider: .calDAV,
            displayName: "Unreadable Tasks Dir",
            status: .ready
        )
        try await dirErrSourceStore.save(dirErrCalSource)
        try await dirErrSourceStore.save(dirErrTaskSource)
        try await dirErrCollectionStore.saveCollections([
            PIMCollection(
                id: "src-cal-dir-err|work",
                sourceID: dirErrCalSource.id,
                kind: .calendar,
                displayName: "Work",
                providerKey: "work",
                isVisible: true
            ),
        ], for: dirErrCalSource.id)
        try await dirErrCollectionStore.saveCollections([
            PIMCollection(
                id: "src-tasks-dir-err|work",
                sourceID: dirErrTaskSource.id,
                kind: .tasks,
                displayName: "Work",
                providerKey: "work",
                isVisible: true
            ),
        ], for: dirErrTaskSource.id)

        // Replace `events` and `tasks` cache directory paths with regular files to simulate directory read failure.
        try Data("not-a-directory".utf8).write(
            to: dirErrLocalData.cacheDirectory(for: dirErrCalSource.id).appendingPathComponent("events")
        )
        try Data("not-a-directory".utf8).write(
            to: dirErrLocalData.cacheDirectory(for: dirErrTaskSource.id).appendingPathComponent("tasks")
        )

        let dirErrCoordinator = PIMSourceCoordinator(
            store: dirErrSourceStore,
            credentials: creds,
            localData: dirErrLocalData
        )
        let dirErrCollectionService = PIMCollectionService(
            coordinator: dirErrCoordinator,
            store: dirErrCollectionStore,
            credentials: creds
        )
        let dirErrEventSync = PIMEventSyncService(
            coordinator: dirErrCoordinator,
            collectionStore: dirErrCollectionStore,
            eventStore: dirErrEventStore,
            cursorStore: dirErrCursorStore,
            credentials: creds
        )
        let dirErrTaskSync = PIMTaskSyncService(
            coordinator: dirErrCoordinator,
            collectionStore: dirErrCollectionStore,
            taskStore: dirErrTaskStore,
            cursorStore: dirErrCursorStore,
            credentials: creds
        )
        let dirErrSnapshot = await MailboxToolCalendarSnapshot.loadCached(
            coordinator: dirErrCoordinator,
            collectionService: dirErrCollectionService,
            eventSyncService: dirErrEventSync,
            taskSyncService: dirErrTaskSync,
            userEmails: ["henrik@ogard.no"]
        )
        #expect(dirErrSnapshot.unreadableCalendarSourceCount == 1)
        #expect(dirErrSnapshot.unreadableTaskSourceCount == 1)

        let dirErrRuntime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { dirErrSnapshot },
            memoryStore: memoryStore,
            timeZone: { TimeZone(secondsFromGMT: 0)! }
        )
        let dirErrFree = try await dirErrRuntime.analyzeFreeSlots(
            start: windowStart,
            end: windowEnd,
            durationMinutes: 30,
            scope: .builtInAssistant()
        )
        #expect(!dirErrFree.isComplete)
        #expect(dirErrFree.unreadableCalendarSourceCount == 1)
        #expect(dirErrFree.slots.isEmpty)
    }

    @Test("analyzeFreeSlots defaults working hours to runtime timeZone and MCP rejects malformed ISO-8601 timestamps")
    @MainActor
    func freeSlotsUseRuntimeTimeZoneAndMCPRejectsMalformedISO8601() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let laTZ = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var laCal = Calendar(identifier: .gregorian)
        laCal.timeZone = laTZ

        // Monday Dec 14, 2026 full LA day: 09:00 PST == 17:00 UTC.
        let laStart = try #require(laCal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 0)))
        let laEnd = try #require(laCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0)))
        let expectedFirstSlotStart = try #require(
            laCal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9))
        )
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { .empty },
            memoryStore: memoryStore,
            timeZone: { laTZ }
        )

        let report = try await runtime.analyzeFreeSlots(
            start: laStart,
            end: laEnd,
            durationMinutes: 30,
            scope: .builtInAssistant()
        )
        #expect(report.isComplete)
        let firstSlot = try #require(report.slots.first)
        #expect(firstSlot.start == expectedFirstSlotStart)

        // Also exercise Asia/Tokyo directly (09:00 JST == 00:00 UTC on Dec 14, 2026).
        let tokyoTZ = try #require(TimeZone(identifier: "Asia/Tokyo"))
        var tokyoCal = Calendar(identifier: .gregorian)
        tokyoCal.timeZone = tokyoTZ
        let tokyoStart = try #require(tokyoCal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 0)))
        let tokyoEnd = try #require(tokyoCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0)))
        let expectedTokyoSlotStart = try #require(
            tokyoCal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9))
        )
        let tokyoRuntime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { .empty },
            memoryStore: memoryStore,
            timeZone: { tokyoTZ }
        )
        let tokyoReport = try await tokyoRuntime.analyzeFreeSlots(
            start: tokyoStart,
            end: tokyoEnd,
            durationMinutes: 30,
            scope: .builtInAssistant()
        )
        #expect(tokyoReport.isComplete)
        #expect(tokyoReport.slots.first?.start == expectedTokyoSlotStart)

        // Direct strict parser checks: valid RFC-3339 (including leap day & fractional seconds) pass,
        // while trailing junk and out-of-range calendar dates fail closed.
        #expect(MailboxToolRuntime.parseStrictISO8601Timestamp("2026-12-14T08:00:00Z") != nil)
        #expect(MailboxToolRuntime.parseStrictISO8601Timestamp("2026-12-14T08:00:00.125Z") != nil)
        #expect(MailboxToolRuntime.parseStrictISO8601Timestamp("2024-02-29T08:00:00+01:00") != nil)
        #expect(MailboxToolRuntime.parseStrictISO8601Timestamp("2026-12-14T08:00:00.125Zjunk") == nil)
        #expect(MailboxToolRuntime.parseStrictISO8601Timestamp("2026-02-30T08:00:00Z") == nil)
        #expect(MailboxToolRuntime.parseStrictISO8601Timestamp("2025-02-29T08:00:00Z") == nil)
        #expect(MailboxToolRuntime.parseStrictISO8601Timestamp("2026-04-31T08:00:00Z") == nil)
        #expect(MailboxToolRuntime.parseStrictISO8601Timestamp("2026-12-14T24:00:00Z") == nil)

        // MCP must reject trailing junk and non-existent calendar dates like Feb 30,
        // and record a `.denied` audit entry for every rejected call across calendar and mail search.
        let searchAccount = BrevAccount(
            id: "acct-strict-iso",
            displayName: "Henrik",
            emailAddress: "henrik@ogard.no"
        )
        let searchInbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let searchBackend = MockBackend(
            account: searchAccount,
            folders: [searchInbox],
            messagesByFolder: [searchInbox.id: []]
        )
        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [searchAccount.id],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: false
        )
        let auditStore = AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false)
        let broker = LocalMCPBroker(
            backendsProvider: { [searchBackend] },
            settingsProvider: { settings },
            auditStore: auditStore,
            calendarProvider: { .empty },
            memoryStore: memoryStore,
            timeZone: { laTZ }
        )
        let client = MCPClientContext(processName: "strict-iso-client", pid: 84)
        for badTimestamp in ["2026-12-14T08:00:00.125Zjunk", "2026-02-30T08:00:00Z", "2025-02-29T08:00:00Z"] {
            let countBefore = auditStore.entries().count
            let req: [String: Any] = [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": [
                    "name": "list_calendar_events",
                    "arguments": [
                        "start": badTimestamp,
                        "end": "2026-12-15T08:00:00Z",
                    ],
                ],
            ]
            let data = try #require(
                try await broker.handleJSONRPCData(
                    JSONSerialization.data(withJSONObject: req),
                    client: client
                )
            )
            let response = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let errorDict = response["error"] as? [String: Any]
            #expect(errorDict?["code"] as? Int == -32602)
            #expect(auditStore.entries().count == countBefore + 1)
            #expect(auditStore.entries().first?.toolName == "list_calendar_events")
            #expect(auditStore.entries().first?.outcome == .denied)
        }

        // Malformed or out-of-range one-sided `after` / `before` on `search_messages` must never trap
        // on reversed `Date.distantFuture`/`Date.distantPast` ranges: return -32602 AND record exactly
        // one redacted `.denied` audit entry.
        let searchRuntime = MailboxToolRuntime(
            backendsProvider: { [searchBackend] },
            calendarProvider: { .empty },
            memoryStore: memoryStore,
            timeZone: { laTZ }
        )
        let beyondDistantFuture = try #require(
            MailboxToolRuntime.parseStrictISO8601Timestamp("9999-12-31T23:59:59Z")
        )
        #expect(beyondDistantFuture > Date.distantFuture)
        // Positive UTC offset on 0001-01-01T00:00:00 parses strictly to a Date earlier than Date.distantPast.
        let beforeDistantPast = try #require(
            MailboxToolRuntime.parseStrictISO8601Timestamp("0001-01-01T00:00:00+02:00")
        )
        #expect(beforeDistantPast < Date.distantPast)
        await #expect(throws: MailboxToolError.self) {
            _ = try await searchRuntime.searchMessages(
                accountID: searchAccount.id,
                filter: MailboxToolSearchFilter(query: "invoice", after: beyondDistantFuture),
                scope: .builtInAssistant()
            )
        }
        await #expect(throws: MailboxToolError.self) {
            _ = try await searchRuntime.searchMessages(
                accountID: searchAccount.id,
                filter: MailboxToolSearchFilter(query: "invoice", before: beforeDistantPast),
                scope: .builtInAssistant()
            )
        }

        for (field, badValue) in [
            ("after", "2026-02-30T08:00:00Z"),
            ("before", "2026-12-14T08:00:00.125Zjunk"),
            ("after", "9999-12-31T23:59:59Z"),
            ("after", "4001-01-01T00:00:00-02:00"),
            ("before", "0001-01-01T00:00:00+02:00"),
            ("before", "0000-01-01T00:00:00Z"),
        ] {
            let countBefore = auditStore.entries().count
            let searchReq: [String: Any] = [
                "jsonrpc": "2.0",
                "id": "search-\(field)-\(badValue)",
                "method": "tools/call",
                "params": [
                    "name": "search_messages",
                    "arguments": [
                        "account_id": searchAccount.id,
                        "query": "invoice",
                        field: badValue,
                    ],
                ],
            ]
            let data = try #require(
                try await broker.handleJSONRPCData(
                    JSONSerialization.data(withJSONObject: searchReq),
                    client: client
                )
            )
            let response = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let errorDict = response["error"] as? [String: Any]
            #expect(errorDict?["code"] as? Int == -32602)
            #expect(auditStore.entries().count == countBefore + 1)
            let entry = try #require(auditStore.entries().first)
            #expect(entry.toolName == "search_messages")
            #expect(entry.accountID == searchAccount.id)
            #expect(entry.outcome == .denied)
            #expect(!entry.parameterSummary.contains(badValue))
        }

        // Reversed two-sided `after` > `before` also returns -32602 with one redacted `.denied` audit entry.
        let reversedCountBefore = auditStore.entries().count
        let reversedReq: [String: Any] = [
            "jsonrpc": "2.0",
            "id": "search-reversed",
            "method": "tools/call",
            "params": [
                "name": "search_messages",
                "arguments": [
                    "account_id": searchAccount.id,
                    "query": "invoice",
                    "after": "2026-12-15T00:00:00Z",
                    "before": "2026-12-14T00:00:00Z",
                ],
            ],
        ]
        let reversedData = try #require(
            try await broker.handleJSONRPCData(
                JSONSerialization.data(withJSONObject: reversedReq),
                client: client
            )
        )
        let reversedResponse = try #require(JSONSerialization.jsonObject(with: reversedData) as? [String: Any])
        #expect((reversedResponse["error"] as? [String: Any])?["code"] as? Int == -32602)
        #expect(auditStore.entries().count == reversedCountBefore + 1)
        let reversedEntry = try #require(auditStore.entries().first)
        #expect(reversedEntry.toolName == "search_messages")
        #expect(reversedEntry.accountID == searchAccount.id)
        #expect(reversedEntry.outcome == .denied)
        #expect(!reversedEntry.parameterSummary.contains("2026-12-15"))
    }

    @Test("MCP optional read handlers recheck current consent after async reads and fail closed when revoked mid-flight")
    @MainActor
    func mcpOptionalReadHandlersRecheckConsentAfterAsyncRead() async throws {
        var liveSettings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: ["acct-opt-consent"],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: true
        )
        let auditStore = AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false)
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let client = MCPClientContext(processName: "midflight-revoke-client", pid: 86)

        // Calendar & Tasks handlers: revoke `allowCalendarAndTasksRead` while `calendarProvider()` executes.
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { liveSettings },
            auditStore: auditStore,
            calendarProvider: {
                liveSettings.allowCalendarAndTasksRead = false
                return .empty
            },
            memoryStore: memoryStore,
            timeZone: { TimeZone(secondsFromGMT: 0)! }
        )

        let calendarTools: [(String, [String: Any])] = [
            ("list_calendar_events", ["start": "2026-12-14T08:00:00Z", "end": "2026-12-14T18:00:00Z"]),
            ("find_scheduling_conflicts", ["start": "2026-12-14T08:00:00Z", "end": "2026-12-14T18:00:00Z"]),
            ("find_free_slots", ["start": "2026-12-14T08:00:00Z", "end": "2026-12-14T18:00:00Z"]),
            ("list_tasks", [:]),
        ]
        for (toolName, args) in calendarTools {
            liveSettings.allowCalendarAndTasksRead = true
            let countBefore = auditStore.entries().count
            let req: [String: Any] = [
                "jsonrpc": "2.0",
                "id": "revoke-\(toolName)",
                "method": "tools/call",
                "params": ["name": toolName, "arguments": args],
            ]
            let data = try #require(
                try await broker.handleJSONRPCData(
                    JSONSerialization.data(withJSONObject: req),
                    client: client
                )
            )
            let response = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect((response["error"] as? [String: Any])?["code"] as? Int == -32001)
            #expect(auditStore.entries().count == countBefore + 1)
            let entry = try #require(auditStore.entries().first)
            #expect(entry.toolName == toolName)
            #expect(entry.outcome == .blockedDisabled)
            #expect(entry.parameterSummary == "consent_revoked")
        }
    }

    @Test("analyzeSchedulingConflicts and MCP find_scheduling_conflicts propagate incomplete recurrence coverage")
    func schedulingConflictsPropagateIncompleteRecurrenceCoverage() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8)))
        let end = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 20)))

        let unprojectedBusySeries = PIMEvent(
            id: "work|weekly-unprojected",
            sourceID: "src-cal",
            collectionID: "work",
            providerItemKey: "weekly-unprojected",
            summary: "Weekly Staff Meeting",
            start: start.addingTimeInterval(-7 * 86400 + 3600),
            end: start.addingTimeInterval(-7 * 86400 + 7200),
            isAllDay: false,
            status: .confirmed,
            recurrenceRule: ICSParser.parseRecurrenceRule("FREQ=WEEKLY")
        )
        let cancelledUnprojectedSeries = PIMEvent(
            id: "work|cancelled-unprojected",
            sourceID: "src-cal",
            collectionID: "work",
            providerItemKey: "cancelled-unprojected",
            summary: "Cancelled Series",
            start: start.addingTimeInterval(-7 * 86400 + 3600),
            end: start.addingTimeInterval(-7 * 86400 + 7200),
            isAllDay: false,
            status: .cancelled,
            recurrenceRule: ICSParser.parseRecurrenceRule("FREQ=WEEKLY")
        )
        let snapshot = MailboxToolCalendarSnapshot(
            events: [unprojectedBusySeries, cancelledUnprojectedSeries],
            tasks: [],
            calendarNamesByCollectionID: ["work": "Work"],
            userEmails: ["henrik@ogard.no"]
        )
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )

        let report = try await runtime.analyzeSchedulingConflicts(
            start: start,
            end: end,
            scope: .builtInAssistant()
        )
        #expect(report.conflicts.isEmpty)
        #expect(report.isComplete == false)
        #expect(report.incompleteRecurrenceSeriesCount == 1)

        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: false
        )
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false),
            calendarProvider: { snapshot },
            memoryStore: memoryStore
        )
        let iso = ISO8601DateFormatter()
        let req: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 7,
            "method": "tools/call",
            "params": [
                "name": "find_scheduling_conflicts",
                "arguments": [
                    "start": iso.string(from: start),
                    "end": iso.string(from: end),
                ]
            ]
        ]
        let data = try #require(
            try await broker.handleJSONRPCData(
                JSONSerialization.data(withJSONObject: req),
                client: MCPClientContext(processName: "external-mcp-conflict-coverage", pid: 82)
            )
        )
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let contentText = try #require(
            ((obj["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(contentText.utf8)) as? [String: Any])
        #expect((payload["conflicts"] as? [[String: Any]])?.isEmpty == true)
        #expect(payload["coverage_complete"] as? Bool == false)
        #expect(payload["incomplete_recurrence_series_count"] as? Int == 1)
        #expect((payload["warning"] as? String)?.contains("incomplete") == true)
    }

    @Test("list_calendar_events projects floating all-day events against local calendar dates in Los Angeles and Tokyo")
    func listCalendarEventsProjectsFloatingAllDayDatesOutsideUTC() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec13UTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 13)))
        let dec14UTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14)))
        let dec15UTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15)))
        let dec16UTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 16)))

        let allDayEvents = [
            PIMEvent(
                id: "work|allday-dec13",
                sourceID: "src-cal",
                collectionID: "work",
                providerItemKey: "allday-dec13",
                summary: "Dec 13 Retreat",
                start: dec13UTC,
                end: dec14UTC,
                isAllDay: true,
                status: .confirmed
            ),
            PIMEvent(
                id: "work|allday-dec14",
                sourceID: "src-cal",
                collectionID: "work",
                providerItemKey: "allday-dec14",
                summary: "Dec 14 Board Offsite",
                start: dec14UTC,
                end: dec15UTC,
                isAllDay: true,
                status: .confirmed
            ),
            PIMEvent(
                id: "work|allday-dec15",
                sourceID: "src-cal",
                collectionID: "work",
                providerItemKey: "allday-dec15",
                summary: "Dec 15 Travel Day",
                start: dec15UTC,
                end: dec16UTC,
                isAllDay: true,
                status: .confirmed
            ),
        ]

        for tzID in ["America/Los_Angeles", "Asia/Tokyo"] {
            let tz = try #require(TimeZone(identifier: tzID))
            var localCal = Calendar(identifier: .gregorian)
            localCal.timeZone = tz
            let localDec14Start = try #require(localCal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 0)))
            let localDec15Start = try #require(localCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 0)))
            let timedMeetingStart = localDec14Start.addingTimeInterval(8 * 3600)
            let timedMeeting = PIMEvent(
                id: "work|timed-\(tzID)",
                sourceID: "src-cal",
                collectionID: "work",
                providerItemKey: "timed-\(tzID)",
                summary: "Morning Standup",
                start: timedMeetingStart,
                end: timedMeetingStart.addingTimeInterval(3600),
                isAllDay: false,
                status: .confirmed
            )

            let snapshot = MailboxToolCalendarSnapshot(
                events: allDayEvents + [timedMeeting],
                tasks: [],
                calendarNamesByCollectionID: ["work": "Work"],
                userEmails: ["henrik@ogard.no"]
            )
            let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
            let runtime = MailboxToolRuntime(
                backendsProvider: { [] },
                calendarProvider: { snapshot },
                memoryStore: memoryStore,
                timeZone: { tz }
            )

            let runtimeListed = try await runtime.listCalendarEvents(
                start: localDec14Start,
                end: localDec15Start,
                scope: .builtInAssistant()
            )
            #expect(runtimeListed.map(\.title) == ["Dec 14 Board Offsite", "Morning Standup"])

            let settings = AgentAccessSettings(
                isEnabled: true,
                enabledAccountIDs: [],
                allowCalendarAndTasksRead: true,
                allowAgentMemoryRead: false
            )
            let broker = LocalMCPBroker(
                backendsProvider: { [] },
                settingsProvider: { settings },
                auditStore: AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false),
                calendarProvider: { snapshot },
                memoryStore: memoryStore,
                timeZone: { tz }
            )
            let iso = ISO8601DateFormatter()
            let req: [String: Any] = [
                "jsonrpc": "2.0",
                "id": "allday-\(tzID)",
                "method": "tools/call",
                "params": [
                    "name": "list_calendar_events",
                    "arguments": [
                        "start": iso.string(from: localDec14Start),
                        "end": iso.string(from: localDec15Start),
                    ]
                ]
            ]
            let data = try #require(
                try await broker.handleJSONRPCData(
                    JSONSerialization.data(withJSONObject: req),
                    client: MCPClientContext(processName: "external-mcp-allday-\(tzID)", pid: 83)
                )
            )
            let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let contentText = try #require(
                ((obj["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
            )
            let payload = try #require(try JSONSerialization.jsonObject(with: Data(contentText.utf8)) as? [String: Any])
            let rows = try #require(payload["events"] as? [[String: Any]])
            #expect(rows.compactMap { $0["title"] as? String } == ["Dec 14 Board Offsite", "Morning Standup"])
            #expect(rows.first?["is_all_day"] as? Bool == true)
            #expect(rows.first?["start_date"] as? String == "2026-12-14")
            #expect(rows.first?["end_date"] as? String == "2026-12-15")
        }
    }

    @Test("find_free_slots validates buffer_minutes bounds at runtime and MCP boundary without overflowing")
    @MainActor
    func findFreeSlotsRejectsOutOfBoundsBufferMinutes() async throws {
        let store = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { .empty },
            memoryStore: store,
            timeZone: { TimeZone(secondsFromGMT: 0)! }
        )
        let start = Date(timeIntervalSince1970: 1_797_152_400) // 2026-12-13T09:00:00Z
        let end = start.addingTimeInterval(8 * 3600)

        for badBuffer in [-1, 121, Int.max, Int.min] {
            await #expect(throws: MailboxToolError.self) {
                _ = try await runtime.analyzeFreeSlots(
                    start: start,
                    end: end,
                    durationMinutes: 30,
                    bufferMinutes: badBuffer,
                    scope: .builtInAssistant()
                )
            }
        }

        let validReport = try await runtime.analyzeFreeSlots(
            start: start,
            end: end,
            durationMinutes: 30,
            bufferMinutes: 120,
            scope: .builtInAssistant()
        )
        #expect(validReport.isComplete)

        let auditStore = AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false)
        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true
        )
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: auditStore,
            calendarProvider: { .empty },
            memoryStore: store,
            timeZone: { TimeZone(secondsFromGMT: 0)! }
        )
        let client = MCPClientContext(processName: "buffer-bounds-client", pid: 99)

        let badBufferPayloads: [Any] = [Int.max, -1, 121, 1.5, 1.0e30, true, "15"]
        for (idx, rawBuffer) in badBufferPayloads.enumerated() {
            let countBefore = auditStore.entries().count
            let req: [String: Any] = [
                "jsonrpc": "2.0",
                "id": "free-slot-buffer-\(idx)",
                "method": "tools/call",
                "params": [
                    "name": "find_free_slots",
                    "arguments": [
                        "start": "2026-12-13T09:00:00Z",
                        "end": "2026-12-13T17:00:00Z",
                        "duration_minutes": 30,
                        "buffer_minutes": rawBuffer,
                    ],
                ],
            ]
            let data = try #require(
                try await broker.handleJSONRPCData(
                    JSONSerialization.data(withJSONObject: req),
                    client: client
                )
            )
            let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let errorDict = obj["error"] as? [String: Any]
            let code = errorDict?["code"] as? Int
            #expect(code == -32602)
            #expect(auditStore.entries().count == countBefore + 1)
            let entry = try #require(auditStore.entries().first)
            #expect(entry.toolName == "find_free_slots")
            #expect(entry.outcome == .denied)
        }
    }

    @Test("list_tasks preserves dueIsDateOnly and due_date across runtime summary and MCP response")
    func listTasksPreservesDateOnlySemantics() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec12MidnightUTC = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0)))

        let floatingTask = PIMTask(
            id: "t-floating",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "t-floating",
            title: "Floating Dec 12 task",
            due: dec12MidnightUTC,
            dueIsDateOnly: true,
            status: .needsAction
        )
        let legacyFloatingTask = PIMTask(
            id: "t-legacy-floating",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "t-legacy-floating",
            title: "Legacy Google floating task",
            due: dec12MidnightUTC,
            dueIsDateOnly: false,
            status: .needsAction,
            rawPayload: #"{"id":"t-legacy-floating","title":"Legacy Google floating task","due":"2026-12-12T00:00:00.000Z"}"#
        )
        let timedMidnightTask = PIMTask(
            id: "t-timed-midnight",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "t-timed-midnight",
            title: "Timed midnight UTC deadline",
            due: dec12MidnightUTC,
            dueIsDateOnly: false,
            status: .needsAction
        )
        let undatedTask = PIMTask(
            id: "t-undated",
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: "t-undated",
            title: "Someday task",
            due: nil,
            dueIsDateOnly: false,
            status: .needsAction
        )

        let calendarSnapshot = MailboxToolCalendarSnapshot(
            events: [],
            tasks: [floatingTask, legacyFloatingTask, timedMidnightTask, undatedTask],
            calendarNamesByCollectionID: [:],
            taskListNamesByCollectionID: ["c1": "Work"],
            userEmails: ["henrik@ogard.no"]
        )
        let runtime = MailboxToolRuntime(
            backendsProvider: { [] },
            calendarProvider: { calendarSnapshot }
        )

        let summaries = try await runtime.listTasks(scope: .builtInAssistant())
        let summaryByID = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, $0) })
        #expect(summaryByID["t-floating"]?.dueIsDateOnly == true)
        #expect(summaryByID["t-legacy-floating"]?.dueIsDateOnly == true)
        #expect(summaryByID["t-timed-midnight"]?.dueIsDateOnly == false)
        #expect(summaryByID["t-undated"]?.dueIsDateOnly == false)

        let settings = AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [],
            allowCalendarAndTasksRead: true
        )
        let auditStore = AgentAccessAuditLogStore(fileURL: nil, postsChangeNotification: false)
        let broker = LocalMCPBroker(
            backendsProvider: { [] },
            settingsProvider: { settings },
            auditStore: auditStore,
            calendarProvider: { calendarSnapshot }
        )
        let client = MCPClientContext(processName: "test-client", pid: 42)
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": ["name": "list_tasks", "arguments": [:]]
        ]
        let responseData = try #require(try await broker.handleJSONRPCData(
            JSONSerialization.data(withJSONObject: request),
            client: client
        ))
        let response = try #require(try JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let text = try #require(
            ((response["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        )
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let rows = try #require(payload["tasks"] as? [[String: Any]])
        let rowByID = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (String, [String: Any])? in
            guard let id = row["task_id"] as? String else { return nil }
            return (id, row)
        })

        #expect(rowByID["t-floating"]?["due"] as? String == "2026-12-12T00:00:00Z")
        #expect(rowByID["t-floating"]?["due_is_date_only"] as? Bool == true)
        #expect(rowByID["t-floating"]?["due_date"] as? String == "2026-12-12")

        #expect(rowByID["t-legacy-floating"]?["due_is_date_only"] as? Bool == true)
        #expect(rowByID["t-legacy-floating"]?["due_date"] as? String == "2026-12-12")

        #expect(rowByID["t-timed-midnight"]?["due"] as? String == "2026-12-12T00:00:00Z")
        #expect(rowByID["t-timed-midnight"]?["due_is_date_only"] as? Bool == false)
        #expect(rowByID["t-timed-midnight"]?["due_date"] == nil)

        #expect(rowByID["t-undated"]?["due"] == nil)
        #expect(rowByID["t-undated"]?["due_is_date_only"] == nil)
        #expect(rowByID["t-undated"]?["due_date"] == nil)
    }
}

private actor NoopPIMCredentialStore: CalDAVCredentialStore {
    func credential(for _: String) async throws -> CalDAVCredential? { nil }
    func setCredential(_: CalDAVCredential, for _: String) async throws {}
    func deleteCredential(for _: String) async throws {}
}

private final class PartialFailureCleanupBackend: MailBackend, @unchecked Sendable {
    private let wrapped: MockBackend
    private let failingMessageIDs: Set<String>
    private let failBlockSender: Bool
    private let nilUndoMessageIDs: Set<String>
    private let movesTheRest: Bool

    init(
        wrapped: MockBackend,
        failingMessageIDs: Set<String>,
        failBlockSender: Bool,
        nilUndoMessageIDs: Set<String> = [],
        movesTheRest: Bool = false
    ) {
        self.wrapped = wrapped
        self.failingMessageIDs = failingMessageIDs
        self.failBlockSender = failBlockSender
        self.nilUndoMessageIDs = nilUndoMessageIDs
        self.movesTheRest = movesTheRest
    }

    var account: BrevAccount { wrapped.account }
    var capabilities: BackendCapabilities { wrapped.capabilities.union([.blockSender]) }
    var extendedCapabilities: BackendExtendedCapabilities { wrapped.extendedCapabilities }
    func extensionService<Service>(_ serviceType: Service.Type) -> Service? { wrapped.extensionService(serviceType) }
    func connect() async throws { try await wrapped.connect() }
    func disconnect() async { await wrapped.disconnect() }
    func folders() async throws -> [Folder] { try await wrapped.folders() }
    func refresh(folder: Folder) async throws { try await wrapped.refresh(folder: folder) }
    func messages(in folder: Folder, pageToken: String?) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try await wrapped.messages(in: folder, pageToken: pageToken)
    }

    func body(for messageID: String) async throws -> MessageBody { try await wrapped.body(for: messageID) }
    func setRead(_ isRead: Bool, for messageIDs: [String]) async throws { try await wrapped.setRead(isRead, for: messageIDs) }
    func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        try await wrapped.setFlagged(isFlagged, for: messageIDs)
    }

    func move(messageIDs: [String], to folder: Folder) async throws {
        if !failingMessageIDs.isDisjoint(with: messageIDs) {
            try await failMove(of: messageIDs, to: folder)
        }
        try await wrapped.move(messageIDs: messageIDs, to: folder)
    }

    private func failMove(of messageIDs: [String], to folder: Folder) async throws {
        let failure = MailBackendError.network(underlying: "Simulated folder move failure")
        let rest = messageIDs.filter { !failingMessageIDs.contains($0) }
        guard movesTheRest, !rest.isEmpty else { throw failure }
        try await wrapped.move(messageIDs: rest, to: folder)
        throw PartialMutationError(completedMessageIDs: rest, underlying: failure)
    }

    func moveWithUndo(
        messageIDs: [String],
        from source: Folder,
        to destination: Folder,
        sourceID: MailSourceID
    ) async throws -> MailMoveUndo? {
        if !failingMessageIDs.isDisjoint(with: messageIDs) {
            try await failMove(of: messageIDs, to: destination)
        }
        try await wrapped.move(messageIDs: messageIDs, to: destination)
        if !nilUndoMessageIDs.isDisjoint(with: messageIDs) {
            return nil
        }
        return MailMoveUndo(
            sourceID: sourceID,
            originalFolder: source,
            action: { [wrapped] in
                try await wrapped.move(messageIDs: messageIDs, to: source)
                return Dictionary(uniqueKeysWithValues: messageIDs.map { ($0, $0) })
            }
        )
    }

    func delete(messageIDs: [String]) async throws { try await wrapped.delete(messageIDs: messageIDs) }
    func save(draft: Draft) async throws -> Draft { try await wrapped.save(draft: draft) }
    func discard(draftID: String) async throws { try await wrapped.discard(draftID: draftID) }
    func send(draft: Draft) async throws -> SendResult { try await wrapped.send(draft: draft) }
    func search(_ query: SearchQuery) async throws -> [MessageHeader] { try await wrapped.search(query) }
    func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        try await wrapped.calendarEvent(from: attachmentID)
    }

    func replyToCalendarInvite(messageID: String, response: AttendeeState) async throws {
        try await wrapped.replyToCalendarInvite(messageID: messageID, response: response)
    }

    func blockSender(email: String) async throws {
        if failBlockSender {
            throw MailBackendError.network(underlying: "Simulated blockSender failure")
        }
    }

    func subscribeToChanges() -> AsyncStream<MailEvent> { wrapped.subscribeToChanges() }
}

private actor CapturingAIBackend: AIBackend {
    nonisolated let identifier = "test-capture"
    nonisolated let displayName = "Test AI"
    nonisolated let transparencyLabel = "Sent to: Test AI"

    private(set) var capturedUserPrompt: String?

    func generateReply(to messages: [AIMessage], instruction _: String?) async throws -> AIResponse {
        capturedUserPrompt = messages.first(where: { $0.role == .user })?.content
        return AIResponse(text: "Aurora sent a sign-in email.")
    }

    func shortcut(_: AIShortcutAction, on text: String) async throws -> AIResponse {
        AIResponse(text: text)
    }
}

private final class ToolRuntimeBodyStubBackend: MailBackend, CachedMessageBodyProviding, @unchecked Sendable {
    private let wrapped: MockBackend
    private let bodies: [String: MessageBody]

    init(wrapped: MockBackend, bodies: [String: MessageBody]) {
        self.wrapped = wrapped
        self.bodies = bodies
    }

    var account: BrevAccount { wrapped.account }
    var capabilities: BackendCapabilities { wrapped.capabilities }
    var extendedCapabilities: BackendExtendedCapabilities { wrapped.extendedCapabilities }

    func extensionService<Service>(_ serviceType: Service.Type) -> Service? {
        if serviceType == CachedMessageBodyProviding.self {
            return self as? Service
        }
        return wrapped.extensionService(serviceType)
    }

    func cachedBody(for messageID: MessageHeader.ID, sourceID _: MailSourceID?) async -> MessageBody? {
        bodies[messageID]
    }

    func connect() async throws { try await wrapped.connect() }
    func disconnect() async { await wrapped.disconnect() }
    func folders() async throws -> [Folder] { try await wrapped.folders() }
    func refresh(folder: Folder) async throws { try await wrapped.refresh(folder: folder) }
    func messages(in folder: Folder, pageToken: String?) async throws -> (
        headers: [MessageHeader],
        nextPageToken: String?
    ) {
        try await wrapped.messages(in: folder, pageToken: pageToken)
    }

    func body(for messageID: String) async throws -> MessageBody {
        if let body = bodies[messageID] { return body }
        return try await wrapped.body(for: messageID)
    }

    func setRead(_ isRead: Bool, for messageIDs: [String]) async throws {
        try await wrapped.setRead(isRead, for: messageIDs)
    }

    func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        try await wrapped.setFlagged(isFlagged, for: messageIDs)
    }

    func move(messageIDs: [String], to folder: Folder) async throws {
        try await wrapped.move(messageIDs: messageIDs, to: folder)
    }

    func delete(messageIDs: [String]) async throws { try await wrapped.delete(messageIDs: messageIDs) }
    func blockSender(email: String) async throws { try await wrapped.blockSender(email: email) }
    func save(draft: Draft) async throws -> Draft { try await wrapped.save(draft: draft) }
    func discard(draftID: String) async throws { try await wrapped.discard(draftID: draftID) }
    func send(draft: Draft) async throws -> SendResult { try await wrapped.send(draft: draft) }
    func search(_ query: SearchQuery) async throws -> [MessageHeader] { try await wrapped.search(query) }
    func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        try await wrapped.calendarEvent(from: attachmentID)
    }

    func replyToCalendarInvite(messageID: String, response: AttendeeState) async throws {
        try await wrapped.replyToCalendarInvite(messageID: messageID, response: response)
    }

    func subscribeToChanges() -> AsyncStream<MailEvent> { wrapped.subscribeToChanges() }
}
