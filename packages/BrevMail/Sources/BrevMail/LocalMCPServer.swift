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
import BrevDesign
import BrevSettings
import BrevThemes
import Foundation
import Observation
import SwiftUI
#if os(macOS)
import Darwin
#endif

// MARK: - Approval Coordinator (ADR-0026 & ADR-0095)

/// Decision returned by `MCPApprovalCoordinator` for one change-tool request.
public enum MCPApprovalDecision: Equatable, Sendable {
    case approved
    case denied
    case timedOut
    case rateLimited
}

/// Preview metadata shown in Brev's in-app approval dialog before an external MCP
/// agent archives, moves/labels messages, or saves a draft.
public struct MCPApprovalRequest: Identifiable, Equatable, Sendable {
    public struct MessagePreview: Identifiable, Equatable, Sendable {
        public let id: String
        public let sender: String
        public let subject: String

        public init(id: String, sender: String, subject: String) {
            self.id = id
            self.sender = sender
            self.subject = subject
        }
    }

    /// Redacted preview metadata shown before saving an agent-created draft.
    public struct DraftPreview: Equatable, Sendable {
        public let to: [String]
        public let cc: [String]
        public let bcc: [String]
        public let subject: String
        public let bodyPreview: String
        public let isBodyTruncated: Bool
        public let inReplyToSubject: String?

        /// Creates a draft preview for the MCP approval sheet.
        public init(
            to: [String],
            cc: [String] = [],
            bcc: [String] = [],
            subject: String,
            bodyPreview: String,
            isBodyTruncated: Bool = false,
            inReplyToSubject: String? = nil
        ) {
            self.to = to
            self.cc = cc
            self.bcc = bcc
            self.subject = subject
            self.bodyPreview = bodyPreview
            self.isBodyTruncated = isBodyTruncated
            self.inReplyToSubject = inReplyToSubject
        }
    }

    public let id: UUID
    public let clientName: String
    public let clientPID: Int32?
    public let toolName: String
    public let accountID: String
    public let accountLabel: String
    public let targetFolderName: String?
    public let messageCount: Int
    public let previews: [MessagePreview]
    public let draftPreview: DraftPreview?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        clientName: String,
        clientPID: Int32? = nil,
        toolName: String,
        accountID: String,
        accountLabel: String,
        targetFolderName: String? = nil,
        messageCount: Int,
        previews: [MessagePreview],
        draftPreview: DraftPreview? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.clientName = clientName
        self.clientPID = clientPID
        self.toolName = toolName
        self.accountID = accountID
        self.accountLabel = accountLabel
        self.targetFolderName = targetFolderName
        self.messageCount = messageCount
        self.previews = previews
        self.draftPreview = draftPreview
        self.createdAt = createdAt
    }
}

/// Manages single-active-prompt per-call in-app approval for MCP change tools (ADR-0095).
///
/// Enforces:
/// - At most one active prompt at a time (concurrent requests fail closed with `.rateLimited`).
/// - Mandatory per-call user click (no "Approve all" or session-wide auto-approval).
/// - Fail-closed timeout (default 60 seconds) and fail-closed when UI cannot be displayed.
@MainActor
@Observable
public final class MCPApprovalCoordinator {
    /// Currently presented approval prompt, if any.
    public private(set) var activeRequest: MCPApprovalRequest?

    /// Whether Brev can currently display an in-app approval modal.
    public var canDisplayUI: Bool

    private var activeContinuation: CheckedContinuation<MCPApprovalDecision, Never>?
    private var timeoutTask: Task<Void, Never>?

    public init(canDisplayUI: Bool = true) {
        self.canDisplayUI = canDisplayUI
    }

    /// Presents `request` for explicit user approval, failing closed on denial, timeout,
    /// rate-limit contention, or unavailable UI.
    public func requestApproval(
        _ request: MCPApprovalRequest,
        timeoutSeconds: TimeInterval = 60
    ) async -> MCPApprovalDecision {
        guard canDisplayUI else { return .denied }
        guard activeRequest == nil, activeContinuation == nil else {
            return .rateLimited
        }

        activeRequest = request
        return await withCheckedContinuation { continuation in
            activeContinuation = continuation
            let requestID = request.id
            timeoutTask = Task { [weak self] in
                let nanos = UInt64(max(0.01, timeoutSeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled else { return }
                self?.resolve(requestID: requestID, decision: .timedOut)
            }
        }
    }

    /// Approves the currently active change request (single call only).
    public func approveActiveRequest() {
        guard let request = activeRequest else { return }
        resolve(requestID: request.id, decision: .approved)
    }

    /// Denies the currently active change request.
    public func denyActiveRequest() {
        guard let request = activeRequest else { return }
        resolve(requestID: request.id, decision: .denied)
    }

    private func resolve(requestID: UUID, decision: MCPApprovalDecision) {
        guard activeRequest?.id == requestID else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        let continuation = activeContinuation
        activeContinuation = nil
        activeRequest = nil
        continuation?.resume(returning: decision)
    }
}

/// In-app approval sheet shown when a local MCP client requests `archive_messages`,
/// `label_messages`, or `create_draft`.
///
/// The title asks the question, the line under it says who is asking, the first
/// row names the account, and the buttons name what happens.
public struct MCPApprovalSheetView: View {
    @Environment(\.brevTheme) private var theme
    let request: MCPApprovalRequest
    let onApprove: () -> Void
    let onDeny: () -> Void

    public init(
        request: MCPApprovalRequest,
        onApprove: @escaping () -> Void,
        onDeny: @escaping () -> Void
    ) {
        self.request = request
        self.onApprove = onApprove
        self.onDeny = onDeny
    }

    public var body: some View {
        #if os(macOS)
        BrevDialog(MCPApprovalText.question(for: request), subtitle: request.clientName) {
            details
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Don't Allow", bundle: .module),
                confirmTitle: MCPApprovalText.approval(for: request),
                onCancel: onDeny,
                onConfirm: onApprove
            )
        }
        .brevDialogSize(width: 440, maxHeight: 460)
        .brevSheetAppearance(theme)
        #else
        // Only the Mac has local agents.
        EmptyView()
        #endif
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                // A row of its own: the app chooses its name, and a long one must not hide the account.
                fieldRow(label: String(localized: "Account", bundle: .module), value: request.accountLabel)
                if let folder = request.targetFolderName {
                    fieldRow(label: String(localized: "To folder", bundle: .module), value: folder)
                }
            }
            if let draft = request.draftPreview {
                draftPreview(draft)
            } else {
                messagePreviews
            }
            Text(verbatim: MCPApprovalText.limits(for: request))
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var messagePreviews: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(request.previews) { preview in
                if preview.id != request.previews.first?.id { BrevDivider() }
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(preview.subject.isEmpty ? String(localized: "(No subject)", bundle: .module) : preview.subject)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(preview.sender)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, BrevSpacing.sm)
            }
        }
        .modifier(MCPPreviewSurface())
    }

    private func draftPreview(_ draft: MCPApprovalRequest.DraftPreview) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            fieldRow(label: String(localized: "To", bundle: .module), value: draft.to.joined(separator: ", "))
            if !draft.cc.isEmpty {
                fieldRow(label: String(localized: "Cc", bundle: .module), value: draft.cc.joined(separator: ", "))
            }
            if !draft.bcc.isEmpty {
                fieldRow(label: String(localized: "Bcc", bundle: .module), value: draft.bcc.joined(separator: ", "))
            }
            fieldRow(label: String(localized: "Subject", bundle: .module), value: subjectText(draft.subject))
            if let inReplyToSubject = draft.inReplyToSubject {
                fieldRow(label: String(localized: "In reply to", bundle: .module), value: subjectText(inReplyToSubject))
            }
            BrevDivider()
                .padding(.vertical, BrevSpacing.xs)
            Text(draft.bodyPreview)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if draft.isBodyTruncated {
                Text("Only the start of the draft is shown.", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(.vertical, BrevSpacing.sm)
        .modifier(MCPPreviewSurface())
    }

    private func subjectText(_ subject: String) -> String {
        subject.isEmpty ? String(localized: "(No subject)", bundle: .module) : subject
    }

    private func fieldRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            Text(label)
                .foregroundStyle(theme.textSecondary.color)
                .frame(minWidth: 72, alignment: .leading)
            Text(value)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .brevFont(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// The surface behind what an agent wants to change or save.
private struct MCPPreviewSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, BrevSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .brevQuietSurface()
    }
}

/// The words of the approval sheet.
enum MCPApprovalText {
    /// What the agent asks for, as a question.
    static func question(for request: MCPApprovalRequest) -> String {
        let count = request.messageCount
        return switch request.toolName {
        case "archive_messages": String(
                localized: "agentRequest.archive", defaultValue: "Archive \(count) messages?", bundle: .module
            )
        case "label_messages": String(
                localized: "agentRequest.move", defaultValue: "Move \(count) messages?", bundle: .module
            )
        default: String(localized: "Save a draft?", bundle: .module)
        }
    }

    /// The button that says yes.
    static func approval(for request: MCPApprovalRequest) -> String {
        switch request.toolName {
        case "archive_messages": String(localized: "Archive", bundle: .module)
        case "label_messages": String(localized: "Move", bundle: .module)
        default: String(localized: "Save Draft", bundle: .module)
        }
    }

    /// What an agent can never do, whatever is answered here.
    static func limits(for request: MCPApprovalRequest) -> String {
        request.toolName == "create_draft"
            ? String(
                localized: "The draft is saved for you to read and send. Agents can never send or delete mail.",
                bundle: .module
            )
            : String(localized: "Agents can never send or delete mail.", bundle: .module)
    }
}

// MARK: - Local MCP Broker (JSON-RPC 2.0)

/// Caller metadata attached to one local MCP request from a verified same-UID peer.
public struct MCPClientContext: Equatable, Sendable {
    public let processName: String
    public let pid: Int32?
    public let clientInfoName: String?
    /// The key of an app that Brev started for its own assistant. Other programs have none.
    public let sessionToken: String?

    public init(
        processName: String,
        pid: Int32? = nil,
        clientInfoName: String? = nil,
        sessionToken: String? = nil
    ) {
        self.processName = processName
        self.pid = pid
        self.clientInfoName = clientInfoName
        self.sessionToken = sessionToken
    }

    /// Display label recorded in the audit log and approval sheet.
    public var displayName: String {
        if let info = clientInfoName?.trimmingCharacters(in: .whitespacesAndNewlines), !info.isEmpty {
            if let pid {
                return "\(info) (\(processName) #\(pid))"
            }
            return "\(info) (\(processName))"
        }
        if let pid {
            return "\(processName) #\(pid)"
        }
        return processName
    }
}

/// In-process local MCP broker enforcing ADR-0095 consent, cache-only reads,
/// ADR-0088 sign-in code redaction, per-call approval prompts, and local audit logging.
@MainActor
public final class LocalMCPBroker {
    /// Hard page cap for `search_messages` (ADR-0095 §3).
    public static let maxSearchResults = 50
    /// Hard batch cap for `archive_messages` and `label_messages` (ADR-0095 §3).
    public static let maxChangeBatchSize = 25
    /// Hard UTF-8 byte cap for `create_draft` plain-text bodies (64 KiB).
    public static let maxDraftBodyBytes = 64 * 1024
    /// Hard character cap for `create_draft` trimmed subjects.
    public static let maxDraftSubjectLength = 500
    /// Hard total recipient cap across `to`, `cc`, and `bcc` for `create_draft`.
    public static let maxDraftRecipients = 50
    /// Character cap for the body preview displayed in the in-app draft approval sheet.
    private static let maxDraftPreviewCharacters = 400
    /// Line cap for the body preview displayed in the in-app draft approval sheet.
    private static let maxDraftPreviewLines = 6
    /// Allowed argument keys for `create_draft` (enforces schema `additionalProperties: false`).
    private static let createDraftAllowedArgumentKeys: Set<String> = [
        "account_id",
        "to",
        "cc",
        "bcc",
        "subject",
        "body_text",
        "in_reply_to_message_id"
    ]
    /// MCP protocol version advertised during `initialize`.
    public static let protocolVersion = "2024-11-05"

    private let backendsProvider: @MainActor () -> [any MailBackend]
    private let settingsProvider: @MainActor () -> AgentAccessSettings
    private let auditStore: AgentAccessAuditLogStore
    private let approvalCoordinator: MCPApprovalCoordinator
    private let approvalTimeoutSeconds: TimeInterval
    private let now: @Sendable () -> Date
    private let toolRuntime: MailboxToolRuntime
    /// What the apps that Brev started for its own assistant may read, by their key.
    private var assistantSessions: [String: AssistantSession] = [:]
    private var probes = Set<String>()
    var hasAssistantProbe: Bool { !probes.isEmpty }
    var startProbeServer: (() throws -> Void)?
    var reconcileAfterProbe: (() -> Void)?

    /// Opens the same transport as a conversation, with no accounts or tools.
    /// Setup must work before a provider is chosen, even when external MCP is off.
    public func openAssistantProbe() throws -> String {
        try startProbeServer?()
        let token = UUID().uuidString.lowercased() + "-" + UUID().uuidString.lowercased()
        probes.insert(token)
        return token
    }

    private struct AssistantSession {
        let accountID: String
        let mailScope: AIAgentMailScope?
        var mayReadAttachments = false
    }

    /// Creates a local MCP broker operating strictly on Brev's in-memory `MailBackend` instances.
    @MainActor
    public init(
        backendsProvider: @escaping @MainActor () -> [any MailBackend],
        settingsProvider: @escaping @MainActor () -> AgentAccessSettings = { AgentAccessSettings.load() },
        auditStore: AgentAccessAuditLogStore = .shared,
        approvalCoordinator: MCPApprovalCoordinator? = nil,
        approvalTimeoutSeconds: TimeInterval = 60,
        calendarProvider: @escaping @Sendable () async -> MailboxToolCalendarSnapshot = { .empty },
        memoryStore: AgentMemoryStore = .shared,
        semanticSearchIndex: LocalSemanticSearchIndex = LocalSemanticSearchIndex(),
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: @escaping @Sendable () -> TimeZone = { .current }
    ) {
        self.backendsProvider = backendsProvider
        self.settingsProvider = settingsProvider
        self.auditStore = auditStore
        self.approvalCoordinator = approvalCoordinator ?? MCPApprovalCoordinator()
        self.approvalTimeoutSeconds = approvalTimeoutSeconds
        self.now = now
        toolRuntime = MailboxToolRuntime(
            backendsProvider: backendsProvider,
            calendarProvider: calendarProvider,
            memoryStore: memoryStore,
            semanticSearchIndex: semanticSearchIndex,
            now: now,
            timeZone: timeZone
        )
    }

    /// Evicts any retained offline semantic search vectors for `accountID` in the broker's runtime.
    public func clearSemanticIndex(accountID: String) async {
        await toolRuntime.clearSemanticIndex(accountID: accountID)
    }

    /// Opens a session for an app that Brev started for its own assistant, and returns its key.
    ///
    /// The app may read this one account, whatever the user has chosen for programs outside Brev.
    public func openAssistantSession(accountID: String, mailScope: AIAgentMailScope? = nil) -> String {
        let token = UUID().uuidString.lowercased() + "-" + UUID().uuidString.lowercased()
        assistantSessions[token] = AssistantSession(accountID: accountID, mailScope: mailScope)
        return token
    }

    /// Says whether an assistant session may read attachments. The user decides that for each question.
    public func setAttachmentReading(_ isAllowed: Bool, sessionToken: String) {
        assistantSessions[sessionToken]?.mayReadAttachments = isAllowed
    }

    /// Ends one assistant session. Its key opens nothing any more.
    public func endAssistantSession(token: String) {
        assistantSessions.removeValue(forKey: token)
        if probes.remove(token) != nil { reconcileAfterProbe?() }
    }

    /// Ends the assistant sessions of an account, for example when the user no longer wants AI for it.
    public func endAssistantSessions(accountID: String) {
        assistantSessions = assistantSessions.filter { $0.value.accountID != accountID }
    }

    /// What `client` may reach right now. Looked up again before every answer, so a change counts at once.
    private func effectiveSettings(for client: MCPClientContext) -> AgentAccessSettings {
        guard let token = client.sessionToken else { return settingsProvider() }
        guard let session = assistantSessions[token] else { return .defaults }
        return AgentAccessSettings(
            isEnabled: true,
            enabledAccountIDs: [session.accountID],
            allowCalendarAndTasksRead: true,
            allowAgentMemoryRead: true
        )
    }

    private func mailScope(for client: MCPClientContext) -> AIAgentMailScope? {
        client.sessionToken.flatMap { assistantSessions[$0]?.mailScope }
    }

    /// Recheck both the broker token and mailbox after suspension. The account can
    /// survive a mailbox switch, and a provider may still be finishing an old turn.
    private func isCurrent(_ client: MCPClientContext) async -> Bool {
        guard let token = client.sessionToken else { return true }
        guard let session = assistantSessions[token] else { return false }
        if let expected = session.mailScope?.mailboxID {
            let source = await toolRuntime.resolvedSourceID(
                accountID: session.accountID, scope: .externalAgent(settings: effectiveSettings(for: client))
            )
            guard source?.mailboxID == expected else { return false }
        }
        return assistantSessions[token] != nil
    }

    private func mayReadAttachments(_ client: MCPClientContext) -> Bool {
        client.sessionToken.map { assistantSessions[$0]?.mayReadAttachments == true } ?? true
    }

    /// Handles one JSON-RPC 2.0 MCP payload and returns the serialized JSON-RPC response,
    /// or `nil` for JSON-RPC notifications with no `id`.
    public func handleJSONRPCData(_ data: Data, client: MCPClientContext) async -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encodeJSON(errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        }

        let scopedClient = MCPClientContext(
            processName: client.processName,
            pid: client.pid,
            clientInfoName: client.clientInfoName,
            sessionToken: object["_brevSessionToken"] as? String
        )

        let id = object["id"]
        guard let method = object["method"] as? String else {
            guard let id else { return nil }
            return encodeJSON(errorResponse(id: id, code: -32600, message: "Invalid Request"))
        }

        let params = object["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let clientInfo = (params["clientInfo"] as? [String: Any])?["name"] as? String
            _ = clientInfo
            guard let id else { return nil }
            let result: [String: Any] = [
                "protocolVersion": Self.protocolVersion,
                "capabilities": [
                    "tools": ["listChanged": false]
                ],
                "serverInfo": [
                    "name": "brev-local-mcp",
                    "version": "1.0.0"
                ]
            ]
            return encodeJSON(successResponse(id: id, result: result))

        case "notifications/initialized":
            return nil

        case "ping":
            guard let id else { return nil }
            return encodeJSON(successResponse(id: id, result: [:]))

        case "tools/list":
            guard let id else { return nil }
            if let token = scopedClient.sessionToken, assistantSessions[token] == nil {
                return encodeJSON(successResponse(id: id, result: ["tools": [] as [[String: Any]]]))
            }
            let boundary = mailScope(for: scopedClient)
            let tools = Self.toolDefinitions(for: effectiveSettings(for: scopedClient)).filter {
                boundary?.permitsTool($0["name"] as? String ?? "") != false
            }
            return encodeJSON(successResponse(id: id, result: ["tools": tools]))

        case "tools/call":
            guard let id else { return nil }
            let toolName = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard await isCurrent(scopedClient) else {
                return encodeJSON(errorResponse(id: id, code: -32001, message: "This conversation in Brev has ended."))
            }
            guard mailScope(for: scopedClient)?.permitsTool(toolName) != false else {
                return encodeJSON(errorResponse(id: id, code: -32002, message: "Outside this conversation."))
            }
            let response = await handleToolCall(
                id: id,
                toolName: toolName,
                arguments: arguments,
                client: scopedClient
            )
            // Preserve a more specific refusal (for example a revoked approval).
            // No successful payload may outlive its account or session.
            if response["error"] == nil, await !isCurrent(scopedClient) {
                return encodeJSON(errorResponse(id: id, code: -32001, message: "This conversation in Brev has ended."))
            }
            return encodeJSON(response)

        default:
            guard let id else { return nil }
            return encodeJSON(errorResponse(id: id, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func handleToolCall(
        id: Any,
        toolName: String,
        arguments: [String: Any],
        client: MCPClientContext
    ) async -> [String: Any] {
        let settings = effectiveSettings(for: client)
        guard settings.isEnabled else {
            recordAudit(
                client: client,
                toolName: toolName.isEmpty ? "unknown" : toolName,
                accountID: "none",
                parameterSummary: "master_disabled",
                outcome: .blockedDisabled
            )
            return errorResponse(
                id: id,
                code: -32001,
                message: client.sessionToken == nil
                    ? "Agent access is disabled in Brev Settings → AI → Use Brev from other AI apps."
                    : "This conversation in Brev has ended."
            )
        }

        switch toolName {
        case "list_accounts":
            return handleListAccounts(id: id, settings: settings, client: client)
        case "list_folders":
            return await handleListFolders(id: id, arguments: arguments, settings: settings, client: client)
        case "get_cache_coverage":
            return await handleGetCacheCoverage(id: id, arguments: arguments, settings: settings, client: client)
        case "search_messages":
            return await handleSearchMessages(id: id, arguments: arguments, settings: settings, client: client)
        case "read_message":
            return await handleReadMessage(id: id, arguments: arguments, settings: settings, client: client)
        case "read_thread":
            return await handleReadThread(id: id, arguments: arguments, settings: settings, client: client)
        case "read_attachment_text":
            return await handleReadAttachmentText(id: id, arguments: arguments, settings: settings, client: client)
        case "list_calendar_events":
            return await handleListCalendarEvents(id: id, arguments: arguments, settings: settings, client: client)
        case "find_scheduling_conflicts":
            return await handleFindSchedulingConflicts(id: id, arguments: arguments, settings: settings, client: client)
        case "find_free_slots":
            return await handleFindFreeSlots(id: id, arguments: arguments, settings: settings, client: client)
        case "list_tasks":
            return await handleListTasks(id: id, arguments: arguments, settings: settings, client: client)
        case "read_user_memory":
            return await handleReadUserMemory(id: id, arguments: arguments, settings: settings, client: client)
        case "archive_messages":
            return await handleChangeMessages(
                id: id,
                toolName: "archive_messages",
                arguments: arguments,
                settings: settings,
                client: client
            )
        case "label_messages":
            return await handleChangeMessages(
                id: id,
                toolName: "label_messages",
                arguments: arguments,
                settings: settings,
                client: client
            )
        case "create_draft":
            return await handleCreateDraft(
                id: id,
                arguments: arguments,
                settings: settings,
                client: client
            )
        default:
            recordAudit(
                client: client,
                toolName: toolName.isEmpty ? "unknown" : toolName,
                accountID: "none",
                parameterSummary: "excluded_or_unknown_tool",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32601,
                message: "Tool '\(toolName)' is not exposed by Brev."
            )
        }
    }

    private func handleListAccounts(
        id: Any,
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) -> [String: Any] {
        let optedIn = backendsProvider()
            .filter { settings.isAccountEnabled($0.account.id) }
            .map { backend -> [String: Any] in
                [
                    "account_id": backend.account.id,
                    "label": backend.account.displayName.isEmpty
                        ? backend.account.emailAddress
                        : backend.account.displayName
                ]
            }
        recordAudit(
            client: client,
            toolName: "list_accounts",
            accountID: "none",
            parameterSummary: "returned=\(optedIn.count)",
            outcome: .allowed
        )
        return toolSuccessResponse(id: id, payload: ["accounts": optedIn])
    }

    private func postAwaitAccountError(
        id: Any,
        toolName: String,
        accountID: String,
        client: MCPClientContext,
        parameterSuffix: String = ""
    ) -> [String: Any]? {
        let suffix = parameterSuffix.isEmpty ? "" : " \(parameterSuffix)"
        let liveSettings = effectiveSettings(for: client)
        guard liveSettings.isAccountEnabled(accountID) else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: "none",
                parameterSummary: "consent_revoked\(suffix)",
                outcome: .blockedDisabled
            )
            return errorResponse(id: id, code: -32001, message: "Agent access was disabled before completion.")
        }
        guard resolveOptedInBackend(accountID: accountID, settings: liveSettings) != nil else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: "none",
                parameterSummary: "account_unavailable\(suffix)",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }
        return nil
    }

    private func handleListFolders(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard let accountID = arguments["account_id"] as? String, !accountID.isEmpty else {
            recordAudit(
                client: client,
                toolName: "list_folders",
                accountID: "none",
                parameterSummary: "missing_account_id",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required argument 'account_id'.")
        }
        guard let backend = resolveOptedInBackend(accountID: accountID, settings: settings) else {
            recordAudit(
                client: client,
                toolName: "list_folders",
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }

        do {
            let folders = try await backend.cachedFolders()
            if let error = postAwaitAccountError(id: id, toolName: "list_folders", accountID: accountID, client: client) {
                return error
            }
            let serialized = folders.map { folder -> [String: Any] in
                [
                    "folder_id": folder.id,
                    "name": folder.name,
                    "role": folder.role.rawValue,
                    "unread_count": folder.unreadCount
                ]
            }
            recordAudit(
                client: client,
                toolName: "list_folders",
                accountID: accountID,
                parameterSummary: "folders=\(serialized.count)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: ["folders": serialized])
        } catch {
            recordAudit(
                client: client,
                toolName: "list_folders",
                accountID: accountID,
                parameterSummary: "folders_read_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't read local folders.")
        }
    }

    private func handleSearchMessages(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard let accountID = arguments["account_id"] as? String, !accountID.isEmpty else {
            recordAudit(
                client: client,
                toolName: "search_messages",
                accountID: "none",
                parameterSummary: "missing_account_id",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required argument 'account_id'.")
        }
        guard resolveOptedInBackend(accountID: accountID, settings: settings) != nil else {
            recordAudit(
                client: client,
                toolName: "search_messages",
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }

        let rawQuery = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let folderID = (arguments["folder_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedLimit = arguments["limit"] as? Int ?? 20
        let limit = min(max(1, requestedLimit), Self.maxSearchResults)

        do {
            let afterDate = try MailboxToolRuntime.parseOptionalStrictISO8601Timestamp(
                arguments["after"],
                field: "after"
            )
            let beforeDate = try MailboxToolRuntime.parseOptionalStrictISO8601Timestamp(
                arguments["before"],
                field: "before"
            )
            let boundary = mailScope(for: client)
            if let folder = boundary?.folderID, let folderID, !folderID.isEmpty, folderID != folder {
                throw MailboxToolError.scopeNotPermitted("Outside this folder.")
            }
            let filter = MailboxToolSearchFilter(
                query: rawQuery,
                from: arguments["from"] as? String,
                exactFromEmail: boundary?.senderEmail,
                mailScope: boundary,
                to: arguments["to"] as? String,
                subject: arguments["subject"] as? String,
                folderID: boundary?.folderID ?? (folderID?.isEmpty == false ? folderID : nil),
                after: afterDate,
                before: beforeDate,
                isUnread: arguments["is_unread"] as? Bool,
                isFlagged: arguments["is_flagged"] as? Bool,
                hasAttachments: arguments["has_attachments"] as? Bool,
                limit: limit
            )
            let searchResult = try await toolRuntime.searchMessages(
                accountID: accountID,
                filter: filter,
                scope: .externalAgent(settings: settings),
                isStillAuthorized: { [weak self] in
                    guard let self else { return false }
                    let liveSettings = effectiveSettings(for: client)
                    return liveSettings.isAccountEnabled(accountID)
                        && resolveOptedInBackend(accountID: accountID, settings: liveSettings) != nil
                }
            )
            if let error = postAwaitAccountError(id: id, toolName: "search_messages", accountID: accountID, client: client) {
                return error
            }
            let formatter = ISO8601DateFormatter()
            let results = searchResult.messages.map { item -> [String: Any] in
                [
                    "message_id": item.id,
                    "thread_id": item.threadID,
                    "folder_id": item.folderID,
                    "from": item.from,
                    "subject": item.subject,
                    "date": formatter.string(from: item.date),
                    "snippet": item.snippet,
                    "is_read": item.isRead,
                    "is_flagged": item.isFlagged,
                    "has_attachments": item.hasAttachments
                ]
            }
            recordAudit(
                client: client,
                toolName: "search_messages",
                accountID: accountID,
                parameterSummary: "query_len=\(rawQuery.count) limit=\(limit) results=\(results.count)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: [
                "messages": results,
                "truncated": searchResult.truncated
            ])
        } catch MailboxToolError.excludedFolder {
            recordAudit(
                client: client,
                toolName: "search_messages",
                accountID: accountID,
                parameterSummary: "blocked_trash_or_spam folder=\(folderID ?? "")",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32602,
                message: "Searching Trash or Spam is permanently excluded from MCP."
            )
        } catch MailboxToolError.accountUnavailable, MailboxToolError.scopeNotPermitted {
            if let error = postAwaitAccountError(id: id, toolName: "search_messages", accountID: accountID, client: client) {
                return error
            }
            recordAudit(
                client: client,
                toolName: "search_messages",
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        } catch let error as MailboxToolError {
            recordAudit(
                client: client,
                toolName: "search_messages",
                accountID: accountID,
                parameterSummary: "invalid_argument",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: error.localizedDescription)
        } catch {
            recordAudit(
                client: client,
                toolName: "search_messages",
                accountID: accountID,
                parameterSummary: "search_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Local search failed.")
        }
    }

    private func handleGetCacheCoverage(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard let accountID = arguments["account_id"] as? String, !accountID.isEmpty else {
            recordAudit(
                client: client,
                toolName: "get_cache_coverage",
                accountID: "none",
                parameterSummary: "missing_account_id",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required argument 'account_id'.")
        }
        guard resolveOptedInBackend(accountID: accountID, settings: settings) != nil else {
            recordAudit(
                client: client,
                toolName: "get_cache_coverage",
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }
        do {
            let coverage = try await toolRuntime.getCacheCoverage(
                accountID: accountID,
                scope: .externalAgent(settings: settings)
            )
            if let error = postAwaitAccountError(id: id, toolName: "get_cache_coverage", accountID: accountID, client: client) {
                return error
            }
            let formatter = ISO8601DateFormatter()
            let folderPayloads: [[String: Any]] = coverage.folders.map { folder in
                [
                    "folder_id": folder.id,
                    "name": folder.name,
                    "role": folder.role.rawValue,
                    "is_incomplete": folder.isIncomplete
                ]
            }
            var payload: [String: Any] = [
                "account_id": coverage.accountID,
                "has_incomplete_folders": coverage.hasIncompleteFolders,
                "folders": folderPayloads
            ]
            if let retryAt = coverage.retryAvailableAt {
                payload["retry_available_at"] = formatter.string(from: retryAt)
            }
            recordAudit(
                client: client,
                toolName: "get_cache_coverage",
                accountID: accountID,
                parameterSummary: "folders=\(folderPayloads.count) incomplete=\(coverage.hasIncompleteFolders)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: payload)
        } catch {
            recordAudit(
                client: client,
                toolName: "get_cache_coverage",
                accountID: accountID,
                parameterSummary: "coverage_read_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't inspect local cache coverage.")
        }
    }

    private func handleReadThread(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard let accountID = arguments["account_id"] as? String, !accountID.isEmpty,
              let messageID = arguments["message_id"] as? String, !messageID.isEmpty
        else {
            recordAudit(
                client: client,
                toolName: "read_thread",
                accountID: "none",
                parameterSummary: "missing_arguments",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required arguments 'account_id' and 'message_id'.")
        }
        guard resolveOptedInBackend(accountID: accountID, settings: settings) != nil else {
            recordAudit(
                client: client,
                toolName: "read_thread",
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }
        do {
            let thread = try await toolRuntime.readThread(
                accountID: accountID,
                messageID: messageID,
                scope: .externalAgent(settings: settings)
            )
            if let error = postAwaitAccountError(id: id, toolName: "read_thread", accountID: accountID, client: client) {
                return error
            }
            let formatter = ISO8601DateFormatter()
            let boundary = mailScope(for: client)
            let messages = thread.messages.filter {
                boundary?.matches(id: $0.id, threadID: $0.threadID, folderID: $0.folderID, sender: $0.fromEmail) != false
            }
            if boundary?.isNarrow == true, !messages.contains(where: { $0.id == messageID }) {
                return errorResponse(id: id, code: -32004, message: "Message not found in local cache.")
            }
            let serializedMessages: [[String: Any]] = messages.map { item in
                [
                    "message_id": item.id,
                    "folder_id": item.folderID,
                    "from": item.from,
                    "to": item.to,
                    "cc": item.cc,
                    "subject": item.subject,
                    "date": formatter.string(from: item.date),
                    "body_text": item.bodyText,
                    "is_body_truncated": item.isBodyTruncated,
                    "attachments": item.attachments.map { attachment -> [String: Any] in
                        [
                            "name": attachment.name,
                            "mime_type": attachment.mimeType,
                            "size_bytes": attachment.sizeBytes
                        ]
                    }
                ]
            }
            recordAudit(
                client: client,
                toolName: "read_thread",
                accountID: accountID,
                parameterSummary: "message_id=\(thread.anchorMessageID) count=\(serializedMessages.count)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: [
                "account_id": thread.accountID,
                "anchor_message_id": thread.anchorMessageID,
                "messages": serializedMessages,
                "omitted_message_count": boundary?.isNarrow == true ? 0 : thread.omittedMessageCount
            ])
        } catch MailboxToolError.excludedFolder {
            recordAudit(
                client: client,
                toolName: "read_thread",
                accountID: accountID,
                parameterSummary: "blocked_trash_or_spam",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32602,
                message: "Reading messages in Trash or Spam is permanently excluded from MCP."
            )
        } catch {
            recordAudit(
                client: client,
                toolName: "read_thread",
                accountID: accountID,
                parameterSummary: "thread_not_found",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32004, message: "Thread not found in local cache.")
        }
    }

    private func handleReadAttachmentText(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard let accountID = arguments["account_id"] as? String, !accountID.isEmpty else {
            recordAudit(
                client: client,
                toolName: "read_attachment_text",
                accountID: "none",
                parameterSummary: "missing_account_id",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required argument 'account_id'.")
        }
        let messageID = arguments["message_id"] as? String
        let query = arguments["query"] as? String
        let limit = min(max(1, arguments["limit"] as? Int ?? 5), 10)
        guard (messageID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            || (query?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        else {
            recordAudit(
                client: client,
                toolName: "read_attachment_text",
                accountID: accountID,
                parameterSummary: "missing_message_id_and_query",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Provide either 'message_id' or 'query'.")
        }
        guard resolveOptedInBackend(accountID: accountID, settings: settings) != nil else {
            recordAudit(
                client: client,
                toolName: "read_attachment_text",
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }
        guard mayReadAttachments(client) else {
            recordAudit(
                client: client,
                toolName: "read_attachment_text",
                accountID: accountID,
                parameterSummary: "attachments_not_included",
                outcome: .blockedDisabled
            )
            return errorResponse(
                id: id,
                code: -32001,
                message: "The user has not included attachments in this message. The paperclip below the message field does that."
            )
        }
        guard toolRuntime.isAttachmentTextReadingEnabled(
            accountID: accountID,
            scope: .externalAgent(settings: settings)
        ) else {
            recordAudit(
                client: client,
                toolName: "read_attachment_text",
                accountID: accountID,
                parameterSummary: "attachment_indexing_disabled",
                outcome: .blockedDisabled
            )
            return errorResponse(
                id: id,
                code: -32001,
                message: "Local attachment indexing is disabled for this account."
            )
        }
        do {
            let boundary = mailScope(for: client)
            let excerpts = try await toolRuntime.readAttachmentText(
                accountID: accountID,
                messageID: messageID,
                query: query,
                folderID: boundary?.folderID,
                senderEmail: boundary?.senderEmail,
                mailScope: boundary,
                limit: limit,
                scope: .externalAgent(settings: settings)
            )
            if let error = postAwaitAccountError(id: id, toolName: "read_attachment_text", accountID: accountID, client: client) {
                return error
            }
            guard mayReadAttachments(client), toolRuntime.isAttachmentTextReadingEnabled(
                accountID: accountID,
                scope: .externalAgent(settings: effectiveSettings(for: client))
            ) else {
                recordAudit(
                    client: client,
                    toolName: "read_attachment_text",
                    accountID: "none",
                    parameterSummary: "attachment_indexing_revoked",
                    outcome: .blockedDisabled
                )
                return errorResponse(
                    id: id,
                    code: -32001,
                    message: "Local attachment indexing was disabled before completion."
                )
            }
            let serialized: [[String: Any]] = excerpts.map { item in
                [
                    "message_id": item.messageID,
                    "attachment_id": item.attachmentID,
                    "filename": item.filename,
                    "excerpt": item.excerpt,
                    "truncated": item.truncated
                ]
            }
            recordAudit(
                client: client,
                toolName: "read_attachment_text",
                accountID: accountID,
                parameterSummary: "count=\(serialized.count)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: [
                "account_id": accountID,
                "attachments": serialized
            ])
        } catch MailboxToolError.excludedFolder {
            recordAudit(
                client: client,
                toolName: "read_attachment_text",
                accountID: accountID,
                parameterSummary: "blocked_trash_or_spam",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32602,
                message: "Reading attachments in Trash or Spam is permanently excluded from MCP."
            )
        } catch {
            recordAudit(
                client: client,
                toolName: "read_attachment_text",
                accountID: accountID,
                parameterSummary: "attachment_read_error",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32004, message: error.localizedDescription)
        }
    }

    private func handleListCalendarEvents(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard settings.canReadCalendarAndTasks else {
            recordAudit(
                client: client,
                toolName: "list_calendar_events",
                accountID: "none",
                parameterSummary: "calendar_access_disabled",
                outcome: .blockedDisabled
            )
            return errorResponse(
                id: id,
                code: -32001,
                message: "Calendar & Tasks access for external agents is turned off in Brev Settings → AI → Use Brev from other AI apps."
            )
        }
        guard let start = Self.parseISO8601Date(arguments["start"] as? String),
              let end = Self.parseISO8601Date(arguments["end"] as? String)
        else {
            recordAudit(
                client: client,
                toolName: "list_calendar_events",
                accountID: "calendar",
                parameterSummary: "invalid_date_range",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing valid ISO-8601 'start' and 'end' arguments.")
        }
        do {
            let events = try await toolRuntime.listCalendarEvents(
                start: start,
                end: end,
                scope: .externalAgent(settings: settings)
            )
            guard effectiveSettings(for: client).canReadCalendarAndTasks else {
                recordAudit(
                    client: client,
                    toolName: "list_calendar_events",
                    accountID: "none",
                    parameterSummary: "consent_revoked",
                    outcome: .blockedDisabled
                )
                return errorResponse(id: id, code: -32001, message: "Agent access was disabled before completion.")
            }
            let formatter = ISO8601DateFormatter()
            let rows: [[String: Any]] = events.map { Self.serializedCalendarEvent($0, formatter: formatter) }
            recordAudit(
                client: client,
                toolName: "list_calendar_events",
                accountID: "calendar",
                parameterSummary: "events=\(rows.count)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: ["events": rows])
        } catch let error as MailboxToolError {
            recordAudit(
                client: client,
                toolName: "list_calendar_events",
                accountID: "calendar",
                parameterSummary: "invalid_argument",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: error.localizedDescription)
        } catch {
            recordAudit(
                client: client,
                toolName: "list_calendar_events",
                accountID: "calendar",
                parameterSummary: "calendar_read_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't read cached calendar events.")
        }
    }

    private func handleFindSchedulingConflicts(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard settings.canReadCalendarAndTasks else {
            recordAudit(
                client: client,
                toolName: "find_scheduling_conflicts",
                accountID: "none",
                parameterSummary: "calendar_access_disabled",
                outcome: .blockedDisabled
            )
            return errorResponse(
                id: id,
                code: -32001,
                message: "Calendar & Tasks access for external agents is turned off in Brev Settings → AI → Use Brev from other AI apps."
            )
        }
        guard let start = Self.parseISO8601Date(arguments["start"] as? String),
              let end = Self.parseISO8601Date(arguments["end"] as? String)
        else {
            recordAudit(
                client: client,
                toolName: "find_scheduling_conflicts",
                accountID: "calendar",
                parameterSummary: "invalid_date_range",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing valid ISO-8601 'start' and 'end' arguments.")
        }
        do {
            let report = try await toolRuntime.analyzeSchedulingConflicts(
                start: start,
                end: end,
                scope: .externalAgent(settings: settings)
            )
            guard effectiveSettings(for: client).canReadCalendarAndTasks else {
                recordAudit(
                    client: client,
                    toolName: "find_scheduling_conflicts",
                    accountID: "none",
                    parameterSummary: "consent_revoked",
                    outcome: .blockedDisabled
                )
                return errorResponse(id: id, code: -32001, message: "Agent access was disabled before completion.")
            }
            let formatter = ISO8601DateFormatter()
            let rows: [[String: Any]] = report.conflicts.map { conflict in
                [
                    "id": conflict.id,
                    "kind": conflict.kind.rawValue,
                    "is_cross_calendar": conflict.isCrossCalendar,
                    "overlap_start": formatter.string(from: conflict.overlapStart),
                    "overlap_end": formatter.string(from: conflict.overlapEnd),
                    "primary": Self.serializedCalendarEvent(conflict.primary, formatter: formatter),
                    "secondary": Self.serializedCalendarEvent(conflict.secondary, formatter: formatter)
                ]
            }
            var payload: [String: Any] = [
                "conflicts": rows,
                "coverage_complete": report.isComplete,
                "incomplete_recurrence_series_count": report.incompleteRecurrenceSeriesCount,
                "unreadable_calendar_source_count": report.unreadableCalendarSourceCount
            ]
            if let reason = MailboxToolRuntime.calendarIncompleteCoverageReason(
                incompleteRecurrenceSeriesCount: report.incompleteRecurrenceSeriesCount,
                unreadableCalendarSourceCount: report.unreadableCalendarSourceCount
            ) {
                payload["warning"] = "Conflict detection may be incomplete because \(reason)."
            }
            recordAudit(
                client: client,
                toolName: "find_scheduling_conflicts",
                accountID: "calendar",
                parameterSummary: "conflicts=\(rows.count) complete=\(report.isComplete)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: payload)
        } catch let error as MailboxToolError {
            recordAudit(
                client: client,
                toolName: "find_scheduling_conflicts",
                accountID: "calendar",
                parameterSummary: "invalid_argument",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: error.localizedDescription)
        } catch {
            recordAudit(
                client: client,
                toolName: "find_scheduling_conflicts",
                accountID: "calendar",
                parameterSummary: "calendar_read_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't inspect cached calendar conflicts.")
        }
    }

    private func handleFindFreeSlots(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard settings.canReadCalendarAndTasks else {
            recordAudit(
                client: client,
                toolName: "find_free_slots",
                accountID: "none",
                parameterSummary: "calendar_access_disabled",
                outcome: .blockedDisabled
            )
            return errorResponse(
                id: id,
                code: -32001,
                message: "Calendar & Tasks access for external agents is turned off in Brev Settings → AI → Use Brev from other AI apps."
            )
        }
        guard let start = Self.parseISO8601Date(arguments["start"] as? String),
              let end = Self.parseISO8601Date(arguments["end"] as? String)
        else {
            recordAudit(
                client: client,
                toolName: "find_free_slots",
                accountID: "calendar",
                parameterSummary: "invalid_date_range",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing valid ISO-8601 'start' and 'end' arguments.")
        }
        guard let durationMinutes = Self.parseOptionalIntArgument(arguments["duration_minutes"], default: 30),
              let bufferMinutes = Self.parseOptionalIntArgument(arguments["buffer_minutes"], default: 0),
              let maxSuggestions = Self.parseOptionalIntArgument(arguments["max_suggestions"], default: 5)
        else {
            recordAudit(
                client: client,
                toolName: "find_free_slots",
                accountID: "calendar",
                parameterSummary: "invalid_argument",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Slot duration, buffer, and suggestion limits must be integers.")
        }
        do {
            let report = try await toolRuntime.analyzeFreeSlots(
                start: start,
                end: end,
                durationMinutes: durationMinutes,
                bufferMinutes: bufferMinutes,
                maxSuggestions: maxSuggestions,
                scope: .externalAgent(settings: settings)
            )
            guard effectiveSettings(for: client).canReadCalendarAndTasks else {
                recordAudit(
                    client: client,
                    toolName: "find_free_slots",
                    accountID: "none",
                    parameterSummary: "consent_revoked",
                    outcome: .blockedDisabled
                )
                return errorResponse(id: id, code: -32001, message: "Agent access was disabled before completion.")
            }
            let formatter = ISO8601DateFormatter()
            let rows: [[String: Any]] = report.slots.map { slot in
                [
                    "start": formatter.string(from: slot.start),
                    "end": formatter.string(from: slot.end)
                ]
            }
            var payload: [String: Any] = [
                "slots": rows,
                "coverage_complete": report.isComplete,
                "incomplete_recurrence_series_count": report.incompleteSeries.count,
                "unreadable_calendar_source_count": report.unreadableCalendarSourceCount
            ]
            if let reason = MailboxToolRuntime.calendarIncompleteCoverageReason(
                incompleteRecurrenceSeriesCount: report.incompleteSeries.count,
                unreadableCalendarSourceCount: report.unreadableCalendarSourceCount
            ) {
                payload["warning"] = "Free-slot suggestions were suppressed because \(reason)."
            }
            recordAudit(
                client: client,
                toolName: "find_free_slots",
                accountID: "calendar",
                parameterSummary: "duration=\(durationMinutes)m slots=\(rows.count) complete=\(report.isComplete)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: payload)
        } catch let error as MailboxToolError {
            recordAudit(
                client: client,
                toolName: "find_free_slots",
                accountID: "calendar",
                parameterSummary: "invalid_argument",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: error.localizedDescription)
        } catch {
            recordAudit(
                client: client,
                toolName: "find_free_slots",
                accountID: "calendar",
                parameterSummary: "calendar_read_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't compute free calendar slots.")
        }
    }

    private func handleListTasks(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard settings.canReadCalendarAndTasks else {
            recordAudit(
                client: client,
                toolName: "list_tasks",
                accountID: "none",
                parameterSummary: "calendar_access_disabled",
                outcome: .blockedDisabled
            )
            return errorResponse(
                id: id,
                code: -32001,
                message: "Calendar & Tasks access for external agents is turned off in Brev Settings → AI → Use Brev from other AI apps."
            )
        }
        let includeCompleted = arguments["include_completed"] as? Bool ?? false
        do {
            let tasks = try await toolRuntime.listTasks(
                includeCompleted: includeCompleted,
                scope: .externalAgent(settings: settings)
            )
            guard effectiveSettings(for: client).canReadCalendarAndTasks else {
                recordAudit(
                    client: client,
                    toolName: "list_tasks",
                    accountID: "none",
                    parameterSummary: "consent_revoked",
                    outcome: .blockedDisabled
                )
                return errorResponse(id: id, code: -32001, message: "Agent access was disabled before completion.")
            }
            let formatter = ISO8601DateFormatter()
            let rows: [[String: Any]] = tasks.map { task in
                var dict: [String: Any] = [
                    "task_id": task.id,
                    "title": task.title,
                    "status": task.status.rawValue
                ]
                if let listName = task.listName { dict["list_name"] = listName }
                if let notes = task.notes { dict["notes"] = notes }
                if let due = task.due {
                    dict["due"] = formatter.string(from: due)
                    dict["due_is_date_only"] = task.dueIsDateOnly
                    if task.dueIsDateOnly {
                        dict["due_date"] = Self.utcDateOnlyString(due)
                    }
                }
                return dict
            }
            recordAudit(
                client: client,
                toolName: "list_tasks",
                accountID: "tasks",
                parameterSummary: "tasks=\(rows.count)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: ["tasks": rows])
        } catch {
            recordAudit(
                client: client,
                toolName: "list_tasks",
                accountID: "tasks",
                parameterSummary: "tasks_read_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't read cached tasks.")
        }
    }

    private func handleReadUserMemory(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard settings.canReadAgentMemory else {
            recordAudit(
                client: client,
                toolName: "read_user_memory",
                accountID: "none",
                parameterSummary: "memory_access_disabled",
                outcome: .blockedDisabled
            )
            return errorResponse(
                id: id,
                code: -32001,
                message: "Agent memory sharing for external agents is turned off in Brev Settings → AI → Use Brev from other AI apps."
            )
        }
        let category: AgentMemoryCategory?
        if let rawValue = arguments["category"], !(rawValue is NSNull) {
            guard let rawCategory = rawValue as? String else {
                recordAudit(
                    client: client,
                    toolName: "read_user_memory",
                    accountID: "memory",
                    parameterSummary: "invalid_category",
                    outcome: .denied
                )
                return errorResponse(id: id, code: -32602, message: "Argument 'category' must be a string.")
            }
            let trimmedCategory = rawCategory.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCategory.isEmpty, let parsed = AgentMemoryCategory(rawValue: trimmedCategory) else {
                recordAudit(
                    client: client,
                    toolName: "read_user_memory",
                    accountID: "memory",
                    parameterSummary: "invalid_category",
                    outcome: .denied
                )
                return errorResponse(id: id, code: -32602, message: "Unknown memory category '\(rawCategory)'.")
            }
            category = parsed
        } else {
            category = nil
        }
        do {
            let result = try await toolRuntime.readUserMemory(
                category: category,
                scope: .externalAgent(settings: settings)
            )
            guard effectiveSettings(for: client).canReadAgentMemory else {
                recordAudit(
                    client: client,
                    toolName: "read_user_memory",
                    accountID: "none",
                    parameterSummary: "consent_revoked",
                    outcome: .blockedDisabled
                )
                return errorResponse(id: id, code: -32001, message: "Agent access was disabled before completion.")
            }
            let rows: [[String: Any]] = result.entries.map { entry in
                [
                    "category": entry.category.rawValue,
                    "fact": entry.fact,
                    "pinned": entry.isPinned
                ]
            }
            recordAudit(
                client: client,
                toolName: "read_user_memory",
                accountID: "memory",
                parameterSummary: "entries=\(rows.count)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: [
                "summary": result.summary,
                "entries": rows
            ])
        } catch {
            recordAudit(
                client: client,
                toolName: "read_user_memory",
                accountID: "memory",
                parameterSummary: "memory_read_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't read shared agent memory.")
        }
    }

    private static func serializedCalendarEvent(
        _ event: MailboxToolCalendarEventSummary,
        formatter: ISO8601DateFormatter
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "id": event.id,
            "event_id": event.eventID,
            "collection_id": event.collectionID,
            "title": event.title,
            "is_all_day": event.isAllDay,
            "status": event.status.rawValue,
            "attendees": event.attendees
        ]
        if let calendarName = event.calendarName { dict["calendar_name"] = calendarName }
        if let start = event.start {
            dict["start"] = formatter.string(from: start)
            if event.isAllDay {
                dict["start_date"] = Self.utcDateOnlyString(start)
            }
        }
        if let end = event.end {
            dict["end"] = formatter.string(from: end)
            if event.isAllDay {
                dict["end_date"] = Self.utcDateOnlyString(end)
            }
        }
        if let location = event.location { dict["location"] = location }
        return dict
    }

    private static func utcDateOnlyString(_ date: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let components = utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    private static func parseISO8601Date(_ raw: String?) -> Date? {
        MailboxToolRuntime.parseStrictISO8601Timestamp(raw)
    }

    private static func parseOptionalIntArgument(_ raw: Any?, default defaultValue: Int) -> Int? {
        guard let raw, !(raw is NSNull) else { return defaultValue }
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return nil
        }
        return raw as? Int
    }

    private func handleReadMessage(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard let accountID = arguments["account_id"] as? String, !accountID.isEmpty,
              let messageID = arguments["message_id"] as? String, !messageID.isEmpty
        else {
            recordAudit(
                client: client,
                toolName: "read_message",
                accountID: "none",
                parameterSummary: "missing_arguments",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required arguments 'account_id' and 'message_id'.")
        }
        guard let backend = resolveOptedInBackend(accountID: accountID, settings: settings) else {
            recordAudit(
                client: client,
                toolName: "read_message",
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }

        do {
            let boundary = mailScope(for: client)
            let folders = try await backend.cachedFolders()
            let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
            let excludedMessageIDs = await excludedMessageIDs(in: folders, backend: backend)
            if excludedMessageIDs.contains(messageID) {
                recordAudit(
                    client: client,
                    toolName: "read_message",
                    accountID: accountID,
                    parameterSummary: "blocked_trash_or_spam",
                    outcome: .denied
                )
                return errorResponse(
                    id: id,
                    code: -32602,
                    message: "Reading messages in Trash or Spam is permanently excluded from MCP."
                )
            }
            let matchedHeaders = try await findHeaders(
                messageIDs: [messageID],
                in: backend,
                folders: folders,
                excludedFolderIDs: excludedFolderIDs,
                excludedMessageIDs: excludedMessageIDs
            )
            guard let header = matchedHeaders[messageID],
                  boundary?.matches(id: header.id, threadID: header.threadID, folderID: header.folderID,
                                    sender: header.from.email) != false else {
                // Never log unresolved caller-supplied `message_id` values so an
                // agent cannot inject sign-in codes into the local audit log.
                recordAudit(
                    client: client,
                    toolName: "read_message",
                    accountID: accountID,
                    parameterSummary: "header_cache_miss",
                    outcome: .denied
                )
                return errorResponse(
                    id: id,
                    code: -32004,
                    message: "Message not found in local cache."
                )
            }
            // ADR-0095 §2: read_message must stay strictly cache-only and never trigger
            // provider network fetches on a cache miss.
            guard let cacheProvider = backend.extensionService(CachedMessageBodyProviding.self),
                  let body = await cacheProvider.cachedBody(for: messageID, sourceID: nil)
            else {
                recordAudit(
                    client: client,
                    toolName: "read_message",
                    accountID: accountID,
                    parameterSummary: "cache_miss message_id=\(messageID)",
                    outcome: .denied
                )
                return errorResponse(
                    id: id,
                    code: -32004,
                    message: "Message body is not in Brev's local cache."
                )
            }
            if let error = postAwaitAccountError(
                id: id,
                toolName: "read_message",
                accountID: accountID,
                client: client,
                parameterSuffix: "message_id=\(messageID)"
            ) {
                return error
            }
            let rawText = Self.sanitizedPlainText(from: body)
            let safeBody = Self.redactedForSignInCodes(rawText)
            let attachments = body.attachments.map { attachment -> [String: Any] in
                [
                    "name": attachment.name,
                    "mime_type": attachment.mimeType,
                    "size_bytes": attachment.sizeBytes
                ]
            }
            let formatter = ISO8601DateFormatter()
            let payload: [String: Any] = [
                "message_id": messageID,
                "body_text": safeBody,
                "attachments": attachments,
                "from": Self.formatCorrespondent(header.from),
                "to": header.to.map(Self.formatCorrespondent),
                "cc": header.cc.map(Self.formatCorrespondent),
                "subject": Self.redactedForSignInCodes(header.subject),
                "date": formatter.string(from: header.date),
                "folder_id": header.folderID
            ]
            recordAudit(
                client: client,
                toolName: "read_message",
                accountID: accountID,
                parameterSummary: "message_id=\(messageID)",
                outcome: .allowed
            )
            return toolSuccessResponse(id: id, payload: payload)
        } catch {
            recordAudit(
                client: client,
                toolName: "read_message",
                accountID: accountID,
                parameterSummary: "read_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32004, message: "Message not found in local cache.")
        }
    }

    private func handleChangeMessages(
        id: Any,
        toolName: String,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        guard let accountID = arguments["account_id"] as? String, !accountID.isEmpty,
              let rawIDs = arguments["message_ids"] as? [String]
        else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: "none",
                parameterSummary: "missing_arguments",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required arguments 'account_id' and 'message_ids'.")
        }
        let messageIDs = Array(NSOrderedSet(array: rawIDs.filter { !$0.isEmpty })) as? [String] ?? []
        guard !messageIDs.isEmpty else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: settings.isAccountEnabled(accountID) ? accountID : "none",
                parameterSummary: "empty_message_ids",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "'message_ids' must contain at least one message ID.")
        }
        guard messageIDs.count <= Self.maxChangeBatchSize else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: settings.isAccountEnabled(accountID) ? accountID : "none",
                parameterSummary: "batch_too_large count=\(messageIDs.count)",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32602,
                message: "Batch size exceeds the maximum of \(Self.maxChangeBatchSize) messages."
            )
        }
        guard let backend = resolveOptedInBackend(accountID: accountID, settings: settings) else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }

        let folders: [Folder]
        let targetFolder: Folder
        // The user can look at another mailbox of the account before answering.
        let sourceID = await (try? backend.currentMailbox()).map { backend.sourceID(for: $0) }
        do {
            folders = try await backend.cachedFolders()
            if toolName == "archive_messages" {
                guard let archive = NotificationActionExecutor.archiveDestinationFolder(in: folders) else {
                    recordAudit(
                        client: client,
                        toolName: toolName,
                        accountID: accountID,
                        parameterSummary: "no_archive_folder",
                        outcome: .denied
                    )
                    return errorResponse(id: id, code: -32005, message: "No Archive folder available on this account.")
                }
                targetFolder = archive
            } else {
                guard let folderID = arguments["folder_id"] as? String, !folderID.isEmpty else {
                    recordAudit(
                        client: client,
                        toolName: toolName,
                        accountID: accountID,
                        parameterSummary: "missing_folder_id",
                        outcome: .denied
                    )
                    return errorResponse(id: id, code: -32602, message: "Missing required argument 'folder_id'.")
                }
                guard let matched = folders.first(where: { $0.id == folderID }) else {
                    recordAudit(
                        client: client,
                        toolName: toolName,
                        accountID: accountID,
                        parameterSummary: "folder_not_found folder=\(Self.redactedForSignInCodes(folderID))",
                        outcome: .denied
                    )
                    return errorResponse(id: id, code: -32005, message: "Target folder not found.")
                }
                // ADR-0095 §3: permanently exclude Trash and Spam moves over MCP.
                guard matched.role != .trash && matched.role != .spam else {
                    recordAudit(
                        client: client,
                        toolName: toolName,
                        accountID: accountID,
                        parameterSummary: "blocked_trash_or_spam folder=\(Self.redactedForSignInCodes(folderID))",
                        outcome: .denied
                    )
                    return errorResponse(
                        id: id,
                        code: -32602,
                        message: "Moving messages to Trash or Spam is permanently excluded from MCP."
                    )
                }
                targetFolder = matched
            }
        } catch {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "folders_load_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't inspect account folders.")
        }

        let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
        let excludedMessageIDs = await excludedMessageIDs(in: folders, backend: backend)
        // ADR-0095 §3: mail in Trash and Spam is out of reach, also to take it out of there.
        guard excludedMessageIDs.isDisjoint(with: messageIDs) else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "blocked_trash_or_spam count=\(messageIDs.count)",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32602,
                message: "Changing messages in Trash or Spam is permanently excluded from MCP."
            )
        }
        let previewHeaders = await (try? findHeaders(
            messageIDs: Set(messageIDs),
            in: backend,
            folders: folders,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: excludedMessageIDs
        )) ?? [:]
        // The user approves what the prompt shows, so every message must be known.
        let previews = messageIDs.compactMap { messageID in
            previewHeaders[messageID].map { header in
                MCPApprovalRequest.MessagePreview(
                    id: messageID,
                    sender: Self.formatCorrespondent(header.from),
                    subject: Self.redactedForSignInCodes(header.subject)
                )
            }
        }
        guard previews.count == messageIDs.count else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "header_cache_miss count=\(messageIDs.count)",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32004,
                message: "One or more messages were not found in the local cache. Nothing was changed."
            )
        }

        let accountLabel = backend.account.displayName.isEmpty
            ? backend.account.emailAddress
            : backend.account.displayName
        let approvalRequest = MCPApprovalRequest(
            clientName: client.displayName,
            clientPID: client.pid,
            toolName: toolName,
            accountID: accountID,
            accountLabel: accountLabel,
            targetFolderName: toolName == "label_messages" ? targetFolder.name : nil,
            messageCount: messageIDs.count,
            previews: previews,
            createdAt: now()
        )

        let decision = await approvalCoordinator.requestApproval(
            approvalRequest,
            timeoutSeconds: approvalTimeoutSeconds
        )
        let paramSummary = "count=\(messageIDs.count) folder=\(targetFolder.id) ids=\(messageIDs.prefix(3).joined(separator: ","))"

        switch decision {
        case .approved:
            // Re-verify opt-in and live session grant before mutating in case Settings or ACP sessions changed while waiting.
            guard effectiveSettings(for: client).isAccountEnabled(accountID) else {
                recordAudit(
                    client: client,
                    toolName: toolName,
                    accountID: "none",
                    parameterSummary: "consent_revoked",
                    outcome: .blockedDisabled
                )
                return errorResponse(id: id, code: -32001, message: "Agent access was disabled before execution.")
            }
            do {
                if let sourceID {
                    try await backend.move(messageIDs: messageIDs, to: targetFolder, sourceID: sourceID)
                } else {
                    try await backend.move(messageIDs: messageIDs, to: targetFolder)
                }
                recordAudit(
                    client: client,
                    toolName: toolName,
                    accountID: accountID,
                    parameterSummary: paramSummary,
                    outcome: .approved
                )
                return toolSuccessResponse(id: id, payload: [
                    "status": "approved",
                    "moved_count": messageIDs.count,
                    "target_folder_id": targetFolder.id
                ])
            } catch let error as PartialMutationError where !error.completedMessageIDs.isEmpty {
                recordAudit(
                    client: client,
                    toolName: toolName,
                    accountID: accountID,
                    parameterSummary: "moved=\(error.completedMessageIDs.count) \(paramSummary)",
                    outcome: .approved
                )
                return toolSuccessResponse(id: id, payload: [
                    "status": "partially_applied",
                    "moved_count": error.completedMessageIDs.count,
                    "moved_message_ids": error.completedMessageIDs,
                    "failed_count": messageIDs.count - error.completedMessageIDs.count,
                    "target_folder_id": targetFolder.id
                ])
            } catch {
                recordAudit(
                    client: client,
                    toolName: toolName,
                    accountID: accountID,
                    parameterSummary: "move_failed \(paramSummary)",
                    outcome: .denied
                )
                return errorResponse(id: id, code: -32006, message: "Failed to apply approved mailbox change.")
            }

        case .denied:
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: paramSummary,
                outcome: .denied
            )
            return errorResponse(id: id, code: -32010, message: "User denied the request in Brev.")

        case .timedOut:
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: paramSummary,
                outcome: .timedOut
            )
            return errorResponse(id: id, code: -32011, message: "Approval request timed out in Brev.")

        case .rateLimited:
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "concurrent_approval_rejected \(paramSummary)",
                outcome: .rateLimited
            )
            return errorResponse(
                id: id,
                code: -32012,
                message: "Another approval prompt is already active in Brev. Wait and retry."
            )
        }
    }

    private func handleCreateDraft(
        id: Any,
        arguments: [String: Any],
        settings: AgentAccessSettings,
        client: MCPClientContext
    ) async -> [String: Any] {
        let toolName = "create_draft"
        guard let accountID = arguments["account_id"] as? String, !accountID.isEmpty else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: "none",
                parameterSummary: "missing_account_id",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required argument 'account_id'.")
        }
        guard let backend = resolveOptedInBackend(accountID: accountID, settings: settings) else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: "none",
                parameterSummary: "account_unavailable",
                outcome: .blockedAccount
            )
            return errorResponse(id: id, code: -32002, message: "Account not found.")
        }

        let unknownKeys = Set(arguments.keys).subtracting(Self.createDraftAllowedArgumentKeys)
        guard unknownKeys.isEmpty else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "unknown_arguments count=\(unknownKeys.count)",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Unsupported argument(s) for 'create_draft'.")
        }

        let toAddresses: [String]
        let ccAddresses: [String]
        let bccAddresses: [String]
        do {
            toAddresses = try Self.validatedDraftRecipients(from: arguments["to"], required: true)
            ccAddresses = try Self.validatedDraftRecipients(from: arguments["cc"], required: false)
            bccAddresses = try Self.validatedDraftRecipients(from: arguments["bcc"], required: false)
        } catch let validationError as DraftArgumentValidationError {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: validationError.auditReason,
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: validationError.message)
        } catch {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "invalid_recipients",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Invalid recipient email address.")
        }

        let totalRecipients = toAddresses.count + ccAddresses.count + bccAddresses.count
        guard totalRecipients <= Self.maxDraftRecipients else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "too_many_recipients count=\(totalRecipients)",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32602,
                message: "Total recipients exceed the maximum of \(Self.maxDraftRecipients)."
            )
        }

        guard let rawSubject = arguments["subject"] as? String else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "missing_subject",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required argument 'subject'.")
        }
        let subject = rawSubject
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard subject.count <= Self.maxDraftSubjectLength else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "subject_too_long len=\(subject.count)",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32602,
                message: "Draft subject exceeds the maximum of \(Self.maxDraftSubjectLength) characters."
            )
        }

        guard let bodyText = arguments["body_text"] as? String else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "missing_body_text",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32602, message: "Missing required argument 'body_text'.")
        }
        let bodyBytes = bodyText.utf8.count
        guard bodyBytes <= Self.maxDraftBodyBytes else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "body_too_large bytes=\(bodyBytes)",
                outcome: .denied
            )
            return errorResponse(
                id: id,
                code: -32602,
                message: "Draft body exceeds the maximum size of 64 KiB."
            )
        }

        let folders: [Folder]
        do {
            folders = try await backend.folders()
        } catch {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "folders_load_failed",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32003, message: "Couldn't inspect account folders.")
        }
        guard folders.contains(where: { $0.role == .drafts }) else {
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "no_drafts_folder",
                outcome: .denied
            )
            return errorResponse(id: id, code: -32005, message: "No Drafts folder available on this account.")
        }

        var replyHeader: MessageHeader?
        if let rawReplyArg = arguments["in_reply_to_message_id"], !(rawReplyArg is NSNull) {
            guard let rawReplyID = rawReplyArg as? String else {
                recordAudit(
                    client: client,
                    toolName: toolName,
                    accountID: accountID,
                    parameterSummary: "invalid_in_reply_to",
                    outcome: .denied
                )
                return errorResponse(id: id, code: -32602, message: "'in_reply_to_message_id' must be a string.")
            }
            let replyID = rawReplyID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !replyID.isEmpty {
                do {
                    let excludedFolderIDs = Set(folders.filter { $0.role == .trash || $0.role == .spam }.map(\.id))
                    let excludedIDs = await excludedMessageIDs(in: folders, backend: backend)
                    if excludedIDs.contains(replyID) {
                        recordAudit(
                            client: client,
                            toolName: toolName,
                            accountID: accountID,
                            parameterSummary: "in_reply_to_unavailable",
                            outcome: .denied
                        )
                        return errorResponse(id: id, code: -32004, message: "Referenced message not found in local cache.")
                    }
                    let matched = try await findHeaders(
                        messageIDs: [replyID],
                        in: backend,
                        folders: folders,
                        excludedFolderIDs: excludedFolderIDs,
                        excludedMessageIDs: excludedIDs
                    )
                    guard let resolved = matched[replyID] else {
                        // Never log unresolved caller-supplied message IDs.
                        recordAudit(
                            client: client,
                            toolName: toolName,
                            accountID: accountID,
                            parameterSummary: "in_reply_to_not_found",
                            outcome: .denied
                        )
                        return errorResponse(id: id, code: -32004, message: "Referenced message not found in local cache.")
                    }
                    replyHeader = resolved
                } catch {
                    recordAudit(
                        client: client,
                        toolName: toolName,
                        accountID: accountID,
                        parameterSummary: "in_reply_to_lookup_failed",
                        outcome: .denied
                    )
                    return errorResponse(id: id, code: -32004, message: "Referenced message not found in local cache.")
                }
            }
        }

        let safeSubject = Self.redactedForSignInCodes(subject)
        let (bodyPreview, isBodyTruncated) = Self.draftBodyPreview(from: bodyText)
        let safeReplySubject = replyHeader.map { Self.redactedForSignInCodes($0.subject) }

        let accountLabel = backend.account.displayName.isEmpty
            ? backend.account.emailAddress
            : backend.account.displayName
        let approvalRequest = MCPApprovalRequest(
            clientName: client.displayName,
            clientPID: client.pid,
            toolName: toolName,
            accountID: accountID,
            accountLabel: accountLabel,
            targetFolderName: nil,
            messageCount: 0,
            previews: [],
            draftPreview: MCPApprovalRequest.DraftPreview(
                to: toAddresses,
                cc: ccAddresses,
                bcc: bccAddresses,
                subject: safeSubject,
                bodyPreview: bodyPreview,
                isBodyTruncated: isBodyTruncated,
                inReplyToSubject: safeReplySubject
            ),
            createdAt: now()
        )

        let replyTag = replyHeader != nil ? " reply=true" : ""
        // Never store caller-supplied subject or raw draft body text in audit logs so
        // bare sign-in codes or private draft content can never hit disk.
        let paramSummary =
            "to=\(toAddresses.count) cc=\(ccAddresses.count) bcc=\(bccAddresses.count) subject_len=\(subject.count) body_bytes=\(bodyBytes)\(replyTag)"

        let decision = await approvalCoordinator.requestApproval(
            approvalRequest,
            timeoutSeconds: approvalTimeoutSeconds
        )

        switch decision {
        case .approved:
            // Re-verify opt-in and live session grant before saving in case Settings or ACP sessions changed while waiting.
            guard effectiveSettings(for: client).isAccountEnabled(accountID) else {
                recordAudit(
                    client: client,
                    toolName: toolName,
                    accountID: "none",
                    parameterSummary: "consent_revoked",
                    outcome: .blockedDisabled
                )
                return errorResponse(id: id, code: -32001, message: "Agent access was disabled before execution.")
            }
            let draft = Draft(
                id: UUID().uuidString,
                threadID: replyHeader?.threadID,
                inReplyToMessageID: replyHeader?.rfcMessageID,
                to: toAddresses.map { Correspondent(email: $0) },
                cc: ccAddresses.map { Correspondent(email: $0) },
                bcc: bccAddresses.map { Correspondent(email: $0) },
                subject: subject,
                htmlBody: ComposeHTMLBodyPolicy.html(fromEditorText: bodyText)
            )
            do {
                let saved = try await backend.save(draft: draft)
                recordAudit(
                    client: client,
                    toolName: toolName,
                    accountID: accountID,
                    parameterSummary: paramSummary,
                    outcome: .approved
                )
                return toolSuccessResponse(id: id, payload: [
                    "draft_id": saved.id,
                    "account_id": accountID,
                    "subject": Self.redactedForSignInCodes(saved.subject),
                    "recipient_count": totalRecipients,
                    "status": "saved_as_draft"
                ])
            } catch {
                recordAudit(
                    client: client,
                    toolName: toolName,
                    accountID: accountID,
                    parameterSummary: "save_failed \(paramSummary)",
                    outcome: .denied
                )
                return errorResponse(id: id, code: -32006, message: "Failed to save approved draft.")
            }

        case .denied:
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: paramSummary,
                outcome: .denied
            )
            return errorResponse(id: id, code: -32010, message: "User denied the request in Brev.")

        case .timedOut:
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: paramSummary,
                outcome: .timedOut
            )
            return errorResponse(id: id, code: -32011, message: "Approval request timed out in Brev.")

        case .rateLimited:
            recordAudit(
                client: client,
                toolName: toolName,
                accountID: accountID,
                parameterSummary: "concurrent_approval_rejected \(paramSummary)",
                outcome: .rateLimited
            )
            return errorResponse(
                id: id,
                code: -32012,
                message: "Another approval prompt is already active in Brev. Wait and retry."
            )
        }
    }

    private struct DraftArgumentValidationError: Error {
        let auditReason: String
        let message: String
    }

    private static func validatedDraftRecipients(from rawValue: Any?, required: Bool) throws -> [String] {
        if rawValue == nil || rawValue is NSNull {
            if required {
                throw DraftArgumentValidationError(
                    auditReason: "missing_to_recipients",
                    message: "Missing required argument 'to' (non-empty array of valid email addresses)."
                )
            }
            return []
        }
        guard let values = rawValue as? [String] else {
            throw DraftArgumentValidationError(
                auditReason: "invalid_recipient_type",
                message: "Recipient fields must be arrays of email address strings."
            )
        }
        if required && values.isEmpty {
            throw DraftArgumentValidationError(
                auditReason: "empty_to_recipients",
                message: "'to' must contain at least one valid email address."
            )
        }
        var validated: [String] = []
        validated.reserveCapacity(values.count)
        for raw in values {
            guard !raw.contains("\r"), !raw.contains("\n") else {
                throw DraftArgumentValidationError(
                    auditReason: "invalid_recipient_address",
                    message: "Recipient email address contains invalid characters."
                )
            }
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard isValidDraftEmail(trimmed) else {
                throw DraftArgumentValidationError(
                    auditReason: "invalid_recipient_address",
                    message: "One or more recipient email addresses are invalid."
                )
            }
            validated.append(trimmed)
        }
        return validated
    }

    private static let dotAtomAllowedBytes: Set<UInt8> = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-/=?^_`{|}~".utf8
    )

    private static func isValidDraftEmail(_ address: String) -> Bool {
        guard !address.isEmpty, address.utf8.count <= 254 else { return false }
        let parts = address.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = String(parts[0])
        let domain = String(parts[1])
        guard !local.isEmpty,
              local.utf8.count <= 64,
              !local.hasPrefix("."),
              !local.hasSuffix("."),
              !local.contains("..")
        else { return false }
        for segment in local.split(separator: ".", omittingEmptySubsequences: false) {
            guard !segment.isEmpty,
                  segment.utf8.allSatisfy({ dotAtomAllowedBytes.contains($0) })
            else { return false }
        }
        return MailAccountAutodiscovery.isValidServerHost(domain)
    }

    private static func draftBodyPreview(from bodyText: String) -> (preview: String, isTruncated: Bool) {
        let redacted = redactedForSignInCodes(bodyText)
        if redacted != bodyText {
            return (redacted, false)
        }
        let normalized = bodyText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var truncated = false
        let lineBounded: String
        if lines.count > maxDraftPreviewLines {
            lineBounded = lines.prefix(maxDraftPreviewLines).joined(separator: "\n")
            truncated = true
        } else {
            lineBounded = normalized
        }
        if lineBounded.count > maxDraftPreviewCharacters {
            return (String(lineBounded.prefix(maxDraftPreviewCharacters)) + "…", true)
        }
        return (truncated ? lineBounded + "…" : lineBounded, truncated)
    }

    private func resolveOptedInBackend(
        accountID: String,
        settings: AgentAccessSettings
    ) -> (any MailBackend)? {
        guard settings.isAccountEnabled(accountID) else { return nil }
        return backendsProvider().first { $0.account.id == accountID }
    }

    private func excludedMessageIDs(
        in folders: [Folder],
        backend: any MailBackend
    ) async -> Set<MessageHeader.ID> {
        var excluded: Set<MessageHeader.ID> = []
        for folder in folders where folder.role == .trash || folder.role == .spam {
            if let matches = try? await backend.search(SearchQuery(
                text: "",
                folderID: folder.id,
                execution: .cacheOnly
            )) {
                for header in matches {
                    excluded.insert(header.id)
                }
            }
        }
        return excluded
    }

    private func findHeaders(
        messageIDs: Set<String>,
        in backend: any MailBackend,
        folders: [Folder],
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>?
    ) async throws -> [String: MessageHeader] {
        guard !messageIDs.isEmpty else { return [:] }
        var remaining = messageIDs
        var resolved: [String: MessageHeader] = [:]
        for folder in folders where folder.role != .trash && folder.role != .spam {
            let matches = try await backend.search(SearchQuery(
                text: "",
                folderID: folder.id,
                execution: .cacheOnly
            ))
            for header in matches where remaining.contains(header.id) {
                resolved[header.id] = header
                remaining.remove(header.id)
            }
            if remaining.isEmpty { break }
        }
        // Fallback for archived messages without a catalog folder (e.g., unlabeled Gmail
        // mail mapped to synthetic `ALL_MAIL`): query the local cache unscoped while
        // still enforcing Trash/Spam exclusion.
        if !remaining.isEmpty {
            let excludedIDs: Set<MessageHeader.ID>
            if let excludedMessageIDs {
                excludedIDs = excludedMessageIDs
            } else {
                excludedIDs = await self.excludedMessageIDs(in: folders, backend: backend)
            }
            let unscoped = try await backend.search(SearchQuery(
                text: "",
                folderID: nil,
                execution: .cacheOnly
            ))
            for header in unscoped where remaining.contains(header.id)
                && !excludedFolderIDs.contains(header.folderID)
                && !excludedIDs.contains(header.id) {
                resolved[header.id] = header
                remaining.remove(header.id)
            }
        }
        return resolved
    }

    private func recordAudit(
        client: MCPClientContext,
        toolName: String,
        accountID: String,
        parameterSummary: String,
        outcome: AgentAccessAuditOutcome
    ) {
        auditStore.record(AgentAccessAuditEntry(
            timestamp: now(),
            clientName: client.displayName,
            clientPID: client.pid,
            toolName: toolName,
            accountID: accountID,
            parameterSummary: parameterSummary,
            outcome: outcome
        ))
    }

    /// ADR-0088 / ADR-0095 fail-closed credential guard delegating to the shared `MailboxToolRuntime` redactor.
    static func redactedForSignInCodes(_ text: String) -> String {
        MailboxToolRuntime.redactSignInCodes(text)
    }

    private static func sanitizedPlainText(from body: MessageBody) -> String {
        MailboxToolRuntime.sanitizedPlainText(from: body)
    }

    private static func formatCorrespondent(_ correspondent: Correspondent) -> String {
        MailboxToolRuntime.formatCorrespondent(correspondent)
    }

    private static func toolDefinitions(for settings: AgentAccessSettings) -> [[String: Any]] {
        var tools: [[String: Any]] = [
            [
                "name": "list_accounts",
                "description": "List opaque account IDs and labels for accounts opted in to local agent access.",
                "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false]
            ],
            [
                "name": "list_folders",
                "description": "List folders, roles, and unread counts for an opted-in account from local state.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["account_id": ["type": "string"]],
                    "required": ["account_id"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "get_cache_coverage",
                "description": "Report per-folder local cache completeness for an opted-in account without contacting the server.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["account_id": ["type": "string"]],
                    "required": ["account_id"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "search_messages",
                "description": "Search locally cached messages on an opted-in account (cache-only, max 50 results).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "account_id": ["type": "string"],
                        "query": ["type": "string"],
                        "from": ["type": "string"],
                        "to": ["type": "string"],
                        "subject": ["type": "string"],
                        "folder_id": ["type": "string"],
                        "after": ["type": "string"],
                        "before": ["type": "string"],
                        "is_unread": ["type": "boolean"],
                        "is_flagged": ["type": "boolean"],
                        "has_attachments": ["type": "boolean"],
                        "limit": ["type": "integer", "minimum": 1, "maximum": maxSearchResults]
                    ],
                    "required": ["account_id"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "read_message",
                "description": "Read sanitized plain text, basic headers, and attachment names for one cached message.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "account_id": ["type": "string"],
                        "message_id": ["type": "string"]
                    ],
                    "required": ["account_id", "message_id"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "read_thread",
                "description": "Read the chronological locally cached conversation around one message (Trash/Spam excluded).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "account_id": ["type": "string"],
                        "message_id": ["type": "string"]
                    ],
                    "required": ["account_id", "message_id"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "read_attachment_text",
                "description": "Read locally indexed attachment text for a message or search query (cache-only, OTP-redacted, Trash/Spam excluded).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "account_id": ["type": "string"],
                        "message_id": ["type": "string"],
                        "query": ["type": "string"],
                        "limit": ["type": "integer", "minimum": 1, "maximum": 10]
                    ],
                    "required": ["account_id"],
                    "additionalProperties": false
                ]
            ]
        ]

        if settings.canReadCalendarAndTasks {
            tools.append(contentsOf: [
                [
                    "name": "list_calendar_events",
                    "description": "List locally cached calendar events in an ISO-8601 date range.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "start": ["type": "string"],
                            "end": ["type": "string"]
                        ],
                        "required": ["start", "end"],
                        "additionalProperties": false
                    ]
                ],
                [
                    "name": "find_scheduling_conflicts",
                    "description": "Find overlapping meetings and duplicate bookings across cached calendars.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "start": ["type": "string"],
                            "end": ["type": "string"]
                        ],
                        "required": ["start", "end"],
                        "additionalProperties": false
                    ]
                ],
                [
                    "name": "find_free_slots",
                    "description": "Suggest open meeting slots from cached calendars.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "start": ["type": "string"],
                            "end": ["type": "string"],
                            "duration_minutes": ["type": "integer", "minimum": 1, "maximum": 480],
                            "buffer_minutes": ["type": "integer", "minimum": 0, "maximum": 120],
                            "max_suggestions": ["type": "integer", "minimum": 1, "maximum": 15]
                        ],
                        "required": ["start", "end"],
                        "additionalProperties": false
                    ]
                ],
                [
                    "name": "list_tasks",
                    "description": "List locally cached tasks.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "include_completed": ["type": "boolean"]
                        ],
                        "additionalProperties": false
                    ]
                ]
            ])
        }

        if settings.canReadAgentMemory {
            tools.append([
                "name": "read_user_memory",
                "description": "Read Brev's shared user memory summary.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "category": ["type": "string"]
                    ],
                    "additionalProperties": false
                ]
            ])
        }

        // Many apps ask before they use a tool, unless it says that it only reads.
        tools = tools.map { $0.merging(["annotations": ["readOnlyHint": true]]) { $1 } }

        tools.append(contentsOf: [
            [
                "name": "archive_messages",
                "description": "Archive up to 25 messages after explicit in-app user approval in Brev.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "account_id": ["type": "string"],
                        "message_ids": ["type": "array", "items": ["type": "string"], "maxItems": maxChangeBatchSize]
                    ],
                    "required": ["account_id", "message_ids"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "label_messages",
                "description": "Move up to 25 messages to a non-Trash, non-Spam folder after explicit in-app user approval in Brev.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "account_id": ["type": "string"],
                        "message_ids": ["type": "array", "items": ["type": "string"], "maxItems": maxChangeBatchSize],
                        "folder_id": ["type": "string"]
                    ],
                    "required": ["account_id", "message_ids", "folder_id"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "create_draft",
                "description": "Save a plain-text draft for manual review after explicit in-app user approval in Brev. Never sends mail.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "account_id": ["type": "string"],
                        "to": [
                            "type": "array",
                            "items": ["type": "string"],
                            "minItems": 1,
                            "maxItems": maxDraftRecipients
                        ],
                        "cc": [
                            "type": "array",
                            "items": ["type": "string"],
                            "maxItems": maxDraftRecipients
                        ],
                        "bcc": [
                            "type": "array",
                            "items": ["type": "string"],
                            "maxItems": maxDraftRecipients
                        ],
                        "subject": ["type": "string", "maxLength": maxDraftSubjectLength],
                        "body_text": [
                            "type": "string",
                            "description": "Plain text draft body. Must not exceed 65,536 bytes when encoded as UTF-8."
                        ],
                        "in_reply_to_message_id": ["type": "string"]
                    ],
                    "required": ["account_id", "to", "subject", "body_text"],
                    "additionalProperties": false
                ]
            ]
        ])

        return tools
    }

    private func toolSuccessResponse(id: Any, payload: [String: Any]) -> [String: Any] {
        let text: String
        if let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
           let serialized = String(data: jsonData, encoding: .utf8) {
            text = serialized
        } else {
            text = "{}"
        }
        return successResponse(id: id, result: [
            "content": [
                ["type": "text", "text": text]
            ]
        ])
    }

    private func successResponse(id: Any, result: [String: Any]) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ]
    }

    private func encodeJSON(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

#if os(macOS)

// MARK: - User-private Unix domain socket listener (zero TCP/UDP ports, ADR-0095 §1)

/// Listens on a `0600` user-private `AF_UNIX` stream socket and enforces same-UID peer credentials.
/// Never opens any TCP or UDP socket.
public final class LocalMCPUnixSocketServer: @unchecked Sendable {
    /// Serializes client descriptor registration, shutdown, and closing under a single lock so
    /// `stop()` can never shut down a descriptor number after it has been closed and recycled.
    private final class ClientRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var isAccepting = false
        private var activeClients: [UUID: Int32] = [:]

        func open() {
            lock.lock()
            isAccepting = true
            lock.unlock()
        }

        func register(_ fd: Int32) -> UUID? {
            lock.lock()
            defer { lock.unlock() }
            guard isAccepting else { return nil }
            let token = UUID()
            activeClients[token] = fd
            return token
        }

        func closeClient(token: UUID) {
            lock.lock()
            let fd = activeClients.removeValue(forKey: token)
            if let fd {
                close(fd)
            }
            lock.unlock()
        }

        func shutdownAllAndCloseAccepting() {
            lock.lock()
            isAccepting = false
            for fd in activeClients.values {
                _ = shutdown(fd, SHUT_RDWR)
            }
            lock.unlock()
        }
    }

    public let socketURL: URL
    private let broker: LocalMCPBroker
    private let queue = DispatchQueue(label: "eu.brevmail.local-mcp-socket", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private let clientRegistry = ClientRegistry()
    private let setMode: @Sendable (String, mode_t) -> Int32
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var ownsSocketFile = false

    public convenience init(
        socketURL: URL = AgentAccessSocketConfiguration.defaultSocketURL(), broker: LocalMCPBroker
    ) {
        self.init(socketURL: socketURL, broker: broker, setFolderMode: { chmod($0, $1) })
    }

    /// Tests pass `setFolderMode` to act like the sandbox, which refuses to change the shared folder.
    init(socketURL: URL, broker: LocalMCPBroker, setFolderMode: @escaping @Sendable (String, mode_t) -> Int32) {
        self.socketURL = socketURL
        self.broker = broker
        setMode = setFolderMode
    }

    deinit {
        stop()
    }

    /// Whether the Unix domain socket is currently listening.
    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listenFD >= 0
    }

    /// Starts listening on the user-private `0600` Unix domain socket.
    /// Refuses to unlink a socket owned by another live listener (`EADDRINUSE`),
    /// while cleaning up stale/abandoned socket files left by a prior crash.
    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard listenFD < 0 else { return }

        let parentDir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        var dirStat = stat()
        guard lstat(parentDir.path, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR,
              dirStat.st_uid == geteuid()
        else {
            throw POSIXError(.EACCES)
        }
        // macOS makes the shared folder private itself, and a sandboxed app may not change that folder's permissions.
        if dirStat.st_mode & 0o777 != 0o700 {
            guard setMode(parentDir.path, mode_t(0o700)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
            }
        }

        let pathBytes = Array(socketURL.path.utf8)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxPathLen else {
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathBytes.enumerated() {
                rawBuffer[index] = byte
            }
        }

        if Self.isLiveUnixSocket(addr: addr) {
            throw POSIXError(.EADDRINUSE)
        }
        // Only remove an abandoned socket file after confirming no live listener owns it.
        var st = stat()
        if lstat(socketURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK {
            unlink(socketURL.path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EADDRINUSE)
        }

        // Enforce 0600 user-private permissions immediately after bind (ADR-0095 §1).
        guard chmod(socketURL.path, mode_t(0o600)) == 0 else {
            let err = errno
            close(fd)
            unlink(socketURL.path)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EACCES)
        }

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            unlink(socketURL.path)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        listenFD = fd
        ownsSocketFile = true
        clientRegistry.open()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptNextConnection()
        }
        source.setCancelHandler {
            close(fd)
        }
        acceptSource = source
        source.resume()
    }

    /// Stops listening, terminates any active client sockets, and unlinks the Unix domain socket
    /// file only if this server instance bound it.
    public func stop() {
        lock.lock()
        let source = acceptSource
        acceptSource = nil
        listenFD = -1
        let shouldUnlink = ownsSocketFile
        ownsSocketFile = false
        lock.unlock()

        clientRegistry.shutdownAllAndCloseAccepting()
        source?.cancel()
        if shouldUnlink {
            unlink(socketURL.path)
        }
    }

    private static func isLiveUnixSocket(addr: sockaddr_un) -> Bool {
        let probeFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probeFD >= 0 else { return false }
        defer { close(probeFD) }
        var mutableAddr = addr
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &mutableAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(probeFD, sockPtr, addrLen)
            }
        }
        return connected == 0
    }

    private func acceptNextConnection() {
        lock.lock()
        let fd = listenFD
        lock.unlock()
        guard fd >= 0 else { return }

        let clientFD = accept(fd, nil, nil)
        guard clientFD >= 0 else { return }

        // Prevent SIGPIPE from terminating Brev if an agent disconnects while awaiting approval.
        var noSigPipe: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        // Verify peer UID matches current macOS user (ADR-0095 §1).
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
            close(clientFD)
            return
        }

        var peerPID: pid_t = 0
        var pidLen = socklen_t(MemoryLayout<pid_t>.size)
        _ = getsockopt(clientFD, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &pidLen)
        let processName = Self.resolveProcessName(pid: peerPID)
        let clientContext = MCPClientContext(
            processName: processName,
            pid: peerPID > 0 ? peerPID : nil
        )

        guard let token = clientRegistry.register(clientFD) else {
            close(clientFD)
            return
        }

        let registry = clientRegistry
        queue.async { [broker] in
            defer { registry.closeClient(token: token) }
            Self.serveClient(fd: clientFD, client: clientContext, broker: broker)
        }
    }

    private static func serveClient(fd: Int32, client: MCPClientContext, broker: LocalMCPBroker) {
        var sessionClient = client
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let bytesRead = read(fd, &chunk, chunk.count)
            if bytesRead <= 0 { break }
            buffer.append(contentsOf: chunk[0 ..< bytesRead])

            while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: 0 ..< newlineIndex)
                buffer.removeSubrange(0 ... newlineIndex)
                guard !lineData.isEmpty else { continue }

                if let declaredName = Self.initializedClientName(from: lineData) {
                    let attributed = declaredName == client.processName
                        ? declaredName
                        : "\(declaredName) (via \(client.processName))"
                    sessionClient = MCPClientContext(processName: attributed, pid: client.pid)
                }

                let currentClient = sessionClient
                let semaphore = DispatchSemaphore(value: 0)
                var responseData: Data?
                Task { @MainActor in
                    responseData = await broker.handleJSONRPCData(lineData, client: currentClient)
                    semaphore.signal()
                }
                semaphore.wait()

                if var output = responseData {
                    output.append(0x0A)
                    let wroteAll = output.withUnsafeBytes { rawPtr -> Bool in
                        guard let base = rawPtr.baseAddress else { return false }
                        var totalWritten = 0
                        while totalWritten < output.count {
                            let written = write(fd, base.advanced(by: totalWritten), output.count - totalWritten)
                            if written <= 0 { return false }
                            totalWritten += written
                        }
                        return true
                    }
                    if !wroteAll { return }
                }
            }
        }
    }

    private static func initializedClientName(from lineData: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              (object["method"] as? String) == "initialize",
              let params = object["params"] as? [String: Any],
              let clientInfo = params["clientInfo"] as? [String: Any],
              let rawName = clientInfo["name"] as? String
        else { return nil }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(80))
    }

    private static func resolveProcessName(pid: pid_t) -> String {
        guard pid > 0 else { return "local-agent" }
        var nameBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let count = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        if count > 0 {
            let name = String(cString: nameBuffer)
            if !name.isEmpty { return name }
        }
        return "local-agent"
    }
}
#endif
