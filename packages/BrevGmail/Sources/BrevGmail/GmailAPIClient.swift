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

import Foundation

/// The response representation requested from `users.messages.get` and
/// `users.threads.get`.
public enum GmailMessageFormat: String, Sendable, Equatable {
    /// IDs and labels only.
    case minimal
    /// IDs, labels, and selected headers.
    case metadata
    /// Parsed MIME payload.
    case full
    /// Base64url-encoded RFC 2822 source.
    case raw
}

/// History record categories accepted by Gmail's `history.list` endpoint.
public enum GmailHistoryType: String, Sendable, Equatable {
    /// A message was added to the mailbox.
    case messageAdded
    /// A message was deleted from the mailbox.
    case messageDeleted
    /// Labels were added to a message.
    case labelAdded
    /// Labels were removed from a message.
    case labelRemoved
}

/// The typed operations needed by the Gmail synchronization foundation.
public protocol GmailAPIClientProtocol: Sendable {
    /// Fetches the authenticated mailbox profile.
    func getProfile() async throws -> GmailProfile
    /// Lists the mailbox label catalog.
    func listLabels() async throws -> [GmailLabel]
    /// Fetches one label by immutable Gmail ID.
    func getLabel(id: String) async throws -> GmailLabel
    /// Lists message references, optionally filtered by labels or Gmail query.
    func listMessages(
        maxResults: Int,
        pageToken: String?,
        labelIDs: [String],
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailMessagePage
    /// Fetches one message detail response.
    func getMessage(
        id: String,
        format: GmailMessageFormat,
        metadataHeaders: [String]
    ) async throws -> GmailMessage
    /// Fetches many message details with per-ID results. Implementations may use
    /// Gmail batch requests; the default calls `getMessage` for each ID with at
    /// most `maxConcurrentRequests` calls in flight. Errors other than
    /// `GmailAPIError` (including cancellation) are thrown.
    func getMessages(
        ids: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>]
    /// Fetches one attachment body.
    func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment
    /// Lists chronological mailbox history after a cursor.
    func listHistory(
        startHistoryID: String,
        maxResults: Int,
        pageToken: String?,
        labelID: String?,
        historyTypes: [GmailHistoryType]
    ) async throws -> GmailHistoryPage
    /// Adds and removes labels on one message.
    func modifyMessageLabels(
        id: String,
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws -> GmailMessage
    /// Adds and removes labels on every message in one thread.
    func modifyThreadLabels(
        id: String,
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws -> GmailThread
    /// Moves one message to Trash.
    func trashMessage(id: String) async throws -> GmailMessage
    /// Restores one message from Trash.
    func untrashMessage(id: String) async throws -> GmailMessage
    /// Permanently deletes one message.
    func deleteMessage(id: String) async throws
    /// Moves one thread to Trash.
    func trashThread(id: String) async throws -> GmailThread
    /// Restores one thread from Trash.
    func untrashThread(id: String) async throws -> GmailThread
    /// Permanently deletes one thread.
    func deleteThread(id: String) async throws
    /// Applies label changes to up to 1,000 messages.
    func batchModifyMessageLabels(
        messageIDs: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws
    /// Permanently deletes up to 1,000 messages in one request.
    func batchDeleteMessages(messageIDs: [String]) async throws
    /// Creates a user label.
    func createLabel(_ label: GmailLabelWrite) async throws -> GmailLabel
    /// Patches a user label.
    func patchLabel(id: String, with label: GmailLabelWrite) async throws -> GmailLabel
    /// Permanently deletes a user label.
    func deleteLabel(id: String) async throws
    /// Creates a draft from RFC 2822 source.
    func createDraft(rawMIME: String, threadID: String?) async throws -> GmailDraft
    /// Replaces a draft's RFC 2822 source.
    func updateDraft(id: String, rawMIME: String, threadID: String?) async throws -> GmailDraft
    /// Permanently deletes a draft.
    func deleteDraft(id: String) async throws
    /// Sends an existing draft.
    func sendDraft(id: String) async throws -> GmailMessage
    /// Sends an RFC 2822 message and returns Gmail's created message.
    func sendMessage(rawMIME: String, threadID: String?) async throws -> GmailMessage
    /// Lists configured send-as identities and signature/default metadata.
    func listSendAs() async throws -> [GmailSendAs]
    /// Reads the vacation responder (`GET users/me/settings/vacation`).
    func getVacationSettings() async throws -> GmailVacationSettings
    /// Replaces the vacation responder (`PUT users/me/settings/vacation`).
    func updateVacationSettings(_ settings: GmailVacationSettings) async throws -> GmailVacationSettings
    /// Lists Gmail filters.
    func listFilters() async throws -> [GmailFilter]
    /// Creates a Gmail filter.
    func createFilter(_ filter: GmailFilter) async throws -> GmailFilter
    /// Deletes a Gmail filter.
    func deleteFilter(id: String) async throws
    /// Registers or renews a Gmail push watch (`POST /users/me/watch`) against a user-owned Pub/Sub topic.
    func watchMailbox(topicName: String, labelIDs: [String]) async throws -> GmailWatchResponse
    /// Cancels an active Gmail push watch (`POST /users/me/stop`).
    func stopWatch() async throws
}

public extension GmailAPIClientProtocol {
    /// Default watch fallback for test doubles that do not exercise push watches.
    func watchMailbox(topicName: String, labelIDs: [String]) async throws -> GmailWatchResponse {
        _ = topicName
        _ = labelIDs
        throw GmailAPIError.invalidRequest
    }

    /// Default stop-watch fallback for test doubles that do not exercise push watches.
    func stopWatch() async throws {
        throw GmailAPIError.invalidRequest
    }
}

public extension GmailAPIClientProtocol {
    func getMessages(
        ids: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        try await gmailFetchIndividually(ids: ids, maxConcurrent: maxConcurrentRequests) { id in
            try await getMessage(id: id, format: format, metadataHeaders: metadataHeaders)
        }
    }

    func modifyMessageLabels(id: String, addLabelIDs: [String],
                             removeLabelIDs: [String]) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func modifyThreadLabels(id: String, addLabelIDs: [String],
                            removeLabelIDs: [String]) async throws -> GmailThread { throw GmailAPIError.invalidRequest }
    func trashMessage(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func untrashMessage(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func deleteMessage(id: String) async throws { throw GmailAPIError.invalidRequest }
    func trashThread(id: String) async throws -> GmailThread { throw GmailAPIError.invalidRequest }
    func untrashThread(id: String) async throws -> GmailThread { throw GmailAPIError.invalidRequest }
    func deleteThread(id: String) async throws { throw GmailAPIError.invalidRequest }
    func batchModifyMessageLabels(messageIDs: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        throw GmailAPIError.invalidRequest
    }

    func batchDeleteMessages(messageIDs: [String]) async throws { throw GmailAPIError.invalidRequest }
    func createLabel(_ label: GmailLabelWrite) async throws -> GmailLabel { throw GmailAPIError.invalidRequest }
    func patchLabel(id: String, with label: GmailLabelWrite) async throws -> GmailLabel { throw GmailAPIError.invalidRequest }
    func deleteLabel(id: String) async throws { throw GmailAPIError.invalidRequest }
    func createDraft(rawMIME: String, threadID: String? = nil) async throws -> GmailDraft { throw GmailAPIError.invalidRequest }
    func updateDraft(id: String, rawMIME: String,
                     threadID: String? = nil) async throws -> GmailDraft { throw GmailAPIError.invalidRequest }
    func deleteDraft(id: String) async throws { throw GmailAPIError.invalidRequest }
    func sendDraft(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func sendMessage(rawMIME: String, threadID: String? = nil) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func listSendAs() async throws -> [GmailSendAs] { throw GmailAPIError.invalidRequest }
    func getVacationSettings() async throws -> GmailVacationSettings { throw GmailAPIError.invalidRequest }
    func updateVacationSettings(_ settings: GmailVacationSettings) async throws -> GmailVacationSettings {
        throw GmailAPIError.invalidRequest
    }

    func listFilters() async throws -> [GmailFilter] { throw GmailAPIError.invalidRequest }
    func createFilter(_ filter: GmailFilter) async throws -> GmailFilter { throw GmailAPIError.invalidRequest }
    func deleteFilter(id: String) async throws { throw GmailAPIError.invalidRequest }
}

/// Typed Gmail REST operations layered over the generic authenticated transport.
public struct GmailAPIClient: GmailAPIClientProtocol, Sendable {
    /// Schema version of `requiredMetadataHeaders`. Bump whenever new headers
    /// are added so opted-in Gmail delta sync backfills older cached rows once.
    public static let metadataHeadersVersion = 1

    /// RFC 5322 headers required to render a useful cached Gmail message.
    public static let requiredMetadataHeaders = [
        "From", "To", "Cc", "Bcc", "Reply-To", "Subject", "Date",
        "Message-ID", "In-Reply-To", "References", "Disposition-Notification-To",
        "Authentication-Results", "Content-Type",
        "List-Unsubscribe", "List-Unsubscribe-Post", "Precedence", "Auto-Submitted"
    ]

    let transport: GmailAPITransport
    let userID: String

    /// Creates a client for `userID`; `me` addresses the authenticated mailbox.
    public init(transport: GmailAPITransport, userID: String = "me") {
        self.transport = transport
        self.userID = userID
    }

    /// Fetches the authenticated mailbox profile.
    public func getProfile() async throws -> GmailProfile {
        return try await transport.send(
            GmailAPIRequest(method: .get, path: "/users/\(Self.pathComponent(userID))/profile"),
            decoding: GmailProfile.self
        )
    }

    /// Lists the mailbox label catalog.
    public func listLabels() async throws -> [GmailLabel] {
        let response: GmailLabelListResponse = try await transport.send(
            GmailAPIRequest(method: .get, path: "/users/\(Self.pathComponent(userID))/labels"),
            decoding: GmailLabelListResponse.self
        )
        return response.labels
    }

    /// Fetches one label by immutable Gmail ID.
    public func getLabel(id: String) async throws -> GmailLabel {
        try validateID(id)
        return try await transport.send(
            GmailAPIRequest(
                method: .get,
                path: "/users/\(Self.pathComponent(userID))/labels/\(Self.pathComponent(id))"
            ),
            decoding: GmailLabel.self
        )
    }

    /// Lists message references, optionally filtered by labels or Gmail query.
    public func listMessages(
        maxResults: Int = 100,
        pageToken: String? = nil,
        labelIDs: [String] = [],
        query: String? = nil,
        includeSpamTrash: Bool = false
    ) async throws -> GmailMessagePage {
        var queryItems = [URLQueryItem(name: "maxResults", value: String(max(1, min(maxResults, 500))))]
        if let pageToken { queryItems.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        if let query { queryItems.append(URLQueryItem(name: "q", value: query)) }
        queryItems += labelIDs.map { URLQueryItem(name: "labelIds", value: $0) }
        if includeSpamTrash { queryItems.append(URLQueryItem(name: "includeSpamTrash", value: "true")) }
        return try await transport.send(
            GmailAPIRequest(
                method: .get,
                path: "/users/\(Self.pathComponent(userID))/messages",
                queryItems: queryItems
            ),
            decoding: GmailMessagePage.self
        )
    }

    /// Searches message references using Gmail's native search-box query syntax.
    public func searchMessages(
        _ query: String,
        maxResults: Int = 100,
        pageToken: String? = nil,
        labelIDs: [String] = [],
        includeSpamTrash: Bool = false
    ) async throws -> GmailMessagePage {
        try await listMessages(
            maxResults: maxResults,
            pageToken: pageToken,
            labelIDs: labelIDs,
            query: query,
            includeSpamTrash: includeSpamTrash
        )
    }

    /// Fetches one message detail response.
    public func getMessage(
        id: String,
        format: GmailMessageFormat = .metadata,
        metadataHeaders: [String] = []
    ) async throws -> GmailMessage {
        try validateID(id)
        var queryItems = [URLQueryItem(name: "format", value: format.rawValue)]
        queryItems += metadataHeaders.map { URLQueryItem(name: "metadataHeaders", value: $0) }
        return try await transport.send(
            GmailAPIRequest(
                method: .get,
                path: "/users/\(Self.pathComponent(userID))/messages/\(Self.pathComponent(id))",
                queryItems: queryItems
            ),
            decoding: GmailMessage.self
        )
    }

    /// Fetches one attachment body.
    public func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
        try validateID(messageID)
        try validateID(attachmentID)
        return try await transport.send(
            GmailAPIRequest(
                method: .get,
                path: "/users/\(Self.pathComponent(userID))/messages/\(Self.pathComponent(messageID))/attachments/\(Self.pathComponent(attachmentID))"
            ),
            decoding: GmailAttachment.self
        )
    }

    /// Lists chronological mailbox history after a cursor.
    public func listHistory(
        startHistoryID: String,
        maxResults: Int = 100,
        pageToken: String? = nil,
        labelID: String? = nil,
        historyTypes: [GmailHistoryType] = []
    ) async throws -> GmailHistoryPage {
        var queryItems = [
            URLQueryItem(name: "startHistoryId", value: startHistoryID),
            URLQueryItem(name: "maxResults", value: String(max(1, min(maxResults, 500))))
        ]
        if let pageToken { queryItems.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        if let labelID { queryItems.append(URLQueryItem(name: "labelId", value: labelID)) }
        queryItems += historyTypes.map { URLQueryItem(name: "historyTypes", value: $0.rawValue) }
        return try await transport.send(
            GmailAPIRequest(
                method: .get,
                path: "/users/\(Self.pathComponent(userID))/history",
                queryItems: queryItems
            ),
            decoding: GmailHistoryPage.self
        )
    }

    /// Adds and removes labels on one message.
    public func modifyMessageLabels(
        id: String,
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws -> GmailMessage {
        try validateLabelMutation(id: id, add: addLabelIDs, remove: removeLabelIDs)
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/messages/\(Self.pathComponent(id))/modify",
                body: Self.encode(GmailLabelMutation(addLabelIDs: addLabelIDs, removeLabelIDs: removeLabelIDs))
            ),
            decoding: GmailMessage.self
        )
    }

    /// Adds and removes labels on every message in one thread.
    public func modifyThreadLabels(
        id: String,
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws -> GmailThread {
        try validateLabelMutation(id: id, add: addLabelIDs, remove: removeLabelIDs)
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/threads/\(Self.pathComponent(id))/modify",
                body: Self.encode(GmailLabelMutation(addLabelIDs: addLabelIDs, removeLabelIDs: removeLabelIDs))
            ),
            decoding: GmailThread.self
        )
    }

    /// Moves one message to Trash.
    public func trashMessage(id: String) async throws -> GmailMessage {
        try await messageAction(id: id, action: "trash")
    }

    /// Restores one message from Trash.
    public func untrashMessage(id: String) async throws -> GmailMessage {
        try await messageAction(id: id, action: "untrash")
    }

    /// Permanently deletes one message.
    public func deleteMessage(id: String) async throws {
        try validateID(id)
        try await transport.send(GmailAPIRequest(
            method: .delete,
            path: "/users/\(Self.pathComponent(userID))/messages/\(Self.pathComponent(id))"
        ))
    }

    /// Moves one thread to Trash.
    public func trashThread(id: String) async throws -> GmailThread {
        try await threadAction(id: id, action: "trash")
    }

    /// Restores one thread from Trash.
    public func untrashThread(id: String) async throws -> GmailThread {
        try await threadAction(id: id, action: "untrash")
    }

    /// Permanently deletes one thread.
    public func deleteThread(id: String) async throws {
        try validateID(id)
        try await transport.send(GmailAPIRequest(
            method: .delete,
            path: "/users/\(Self.pathComponent(userID))/threads/\(Self.pathComponent(id))"
        ))
    }

    /// Applies label changes to up to 1,000 messages.
    public func batchModifyMessageLabels(
        messageIDs: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        guard !messageIDs.isEmpty, messageIDs.count <= 1000 else { throw GmailAPIError.invalidRequest }
        try messageIDs.forEach(validateID)
        try validateLabelMutation(id: "batch", add: addLabelIDs, remove: removeLabelIDs)
        try await transport.send(GmailAPIRequest(
            method: .post,
            path: "/users/\(Self.pathComponent(userID))/messages/batchModify",
            body: Self.encode(GmailBatchLabelMutation(
                ids: messageIDs,
                addLabelIDs: addLabelIDs,
                removeLabelIDs: removeLabelIDs
            ))
        ))
    }

    /// Permanently deletes up to 1,000 messages in one request.
    public func batchDeleteMessages(messageIDs: [String]) async throws {
        guard !messageIDs.isEmpty, messageIDs.count <= 1000 else { throw GmailAPIError.invalidRequest }
        try messageIDs.forEach(validateID)
        try await transport.send(GmailAPIRequest(
            method: .post,
            path: "/users/\(Self.pathComponent(userID))/messages/batchDelete",
            body: Self.encode(GmailBatchDelete(ids: messageIDs))
        ))
    }

    /// Creates a user label.
    public func createLabel(_ label: GmailLabelWrite) async throws -> GmailLabel {
        guard label.name?.isEmpty == false else { throw GmailAPIError.invalidRequest }
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/labels",
                body: Self.encode(label)
            ),
            decoding: GmailLabel.self
        )
    }

    /// Patches a user label.
    public func patchLabel(id: String, with label: GmailLabelWrite) async throws -> GmailLabel {
        try validateID(id)
        return try await transport.send(
            GmailAPIRequest(
                method: .patch,
                path: "/users/\(Self.pathComponent(userID))/labels/\(Self.pathComponent(id))",
                body: Self.encode(label)
            ),
            decoding: GmailLabel.self
        )
    }

    /// Permanently deletes a user label.
    public func deleteLabel(id: String) async throws {
        try validateID(id)
        try await transport.send(GmailAPIRequest(
            method: .delete,
            path: "/users/\(Self.pathComponent(userID))/labels/\(Self.pathComponent(id))"
        ))
    }

    /// Creates a draft from RFC 2822 source.
    public func createDraft(rawMIME: String, threadID: String? = nil) async throws -> GmailDraft {
        try validateRawMIME(rawMIME)
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/drafts",
                body: Self.encode(GmailDraftRequest(message: GmailRawMessage(rawMIME: rawMIME, threadID: threadID)))
            ),
            decoding: GmailDraft.self
        )
    }

    /// Replaces a draft's RFC 2822 source.
    public func updateDraft(id: String, rawMIME: String, threadID: String? = nil) async throws -> GmailDraft {
        try validateID(id)
        try validateRawMIME(rawMIME)
        return try await transport.send(
            GmailAPIRequest(
                method: .put,
                path: "/users/\(Self.pathComponent(userID))/drafts/\(Self.pathComponent(id))",
                body: Self.encode(GmailDraftRequest(message: GmailRawMessage(rawMIME: rawMIME, threadID: threadID)))
            ),
            decoding: GmailDraft.self
        )
    }

    /// Lists drafts with their message identifiers.
    public func listDrafts(maxResults: Int, pageToken: String?) async throws -> GmailDraftPage {
        var queryItems = [URLQueryItem(name: "maxResults", value: String(max(1, min(maxResults, 500))))]
        if let pageToken { queryItems.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        return try await transport.send(
            GmailAPIRequest(
                method: .get,
                path: "/users/\(Self.pathComponent(userID))/drafts",
                queryItems: queryItems
            ),
            decoding: GmailDraftPage.self
        )
    }

    /// Permanently deletes a draft.
    public func deleteDraft(id: String) async throws {
        try validateID(id)
        try await transport.send(GmailAPIRequest(
            method: .delete,
            path: "/users/\(Self.pathComponent(userID))/drafts/\(Self.pathComponent(id))"
        ))
    }

    /// Sends an existing draft.
    public func sendDraft(id: String) async throws -> GmailMessage {
        try validateID(id)
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/drafts/send",
                body: Self.encode(GmailDraftSendRequest(id: id))
            ),
            decoding: GmailMessage.self
        )
    }

    /// Sends an RFC 2822 message and returns Gmail's created message.
    public func sendMessage(rawMIME: String, threadID: String? = nil) async throws -> GmailMessage {
        try validateRawMIME(rawMIME)
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/messages/send",
                body: Self.encode(GmailRawMessage(rawMIME: rawMIME, threadID: threadID))
            ),
            decoding: GmailMessage.self
        )
    }

    /// Lists configured send-as identities and signature/default metadata.
    public func listSendAs() async throws -> [GmailSendAs] {
        let response: GmailSendAsListResponse = try await transport.send(
            GmailAPIRequest(method: .get, path: "/users/\(Self.pathComponent(userID))/settings/sendAs"),
            decoding: GmailSendAsListResponse.self
        )
        return response.sendAs
    }

    /// Reads the vacation responder.
    public func getVacationSettings() async throws -> GmailVacationSettings {
        try await transport.send(
            GmailAPIRequest(method: .get, path: "/users/\(Self.pathComponent(userID))/settings/vacation"),
            decoding: GmailVacationSettings.self
        )
    }

    /// Replaces the vacation responder; Gmail treats omitted fields as cleared.
    public func updateVacationSettings(_ settings: GmailVacationSettings) async throws -> GmailVacationSettings {
        try await transport.send(
            GmailAPIRequest(
                method: .put,
                path: "/users/\(Self.pathComponent(userID))/settings/vacation",
                body: Self.encode(settings)
            ),
            decoding: GmailVacationSettings.self
        )
    }

    /// Lists Gmail filters.
    public func listFilters() async throws -> [GmailFilter] {
        let response: GmailFilterListResponse = try await transport.send(
            GmailAPIRequest(method: .get, path: "/users/\(Self.pathComponent(userID))/settings/filters"),
            decoding: GmailFilterListResponse.self,
            ifEmpty: GmailFilterListResponse(filter: nil)
        )
        return response.filter ?? []
    }

    /// Creates a Gmail filter.
    public func createFilter(_ filter: GmailFilter) async throws -> GmailFilter {
        try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/settings/filters",
                body: Self.encode(filter)
            ),
            decoding: GmailFilter.self
        )
    }

    /// Deletes a Gmail filter.
    public func deleteFilter(id: String) async throws {
        try validateID(id)
        try await transport.send(GmailAPIRequest(
            method: .delete,
            path: "/users/\(Self.pathComponent(userID))/settings/filters/\(Self.pathComponent(id))"
        ))
    }

    /// Registers or renews a Gmail push watch (`POST /users/me/watch`) for opt-in zero-content wake relays.
    public func watchMailbox(topicName: String, labelIDs: [String] = ["INBOX"]) async throws -> GmailWatchResponse {
        let sanitizedTopic = topicName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitizedTopic.isEmpty else { throw GmailAPIError.invalidRequest }
        let normalizedLabels = labelIDs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let request = GmailWatchRequest(
            topicName: sanitizedTopic,
            labelIDs: normalizedLabels.isEmpty ? ["INBOX"] : normalizedLabels
        )
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/watch",
                body: Self.encode(request)
            ),
            decoding: GmailWatchResponse.self
        )
    }

    /// Cancels any active Gmail mailbox push watch (`POST /users/me/stop`).
    public func stopWatch() async throws {
        try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/stop"
            )
        )
    }

    private func messageAction(id: String, action: String) async throws -> GmailMessage {
        try validateID(id)
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/messages/\(Self.pathComponent(id))/\(action)"
            ),
            decoding: GmailMessage.self
        )
    }

    private func threadAction(id: String, action: String) async throws -> GmailThread {
        try validateID(id)
        return try await transport.send(
            GmailAPIRequest(
                method: .post,
                path: "/users/\(Self.pathComponent(userID))/threads/\(Self.pathComponent(id))/\(action)"
            ),
            decoding: GmailThread.self
        )
    }

    private func validateLabelMutation(id: String, add: [String], remove: [String]) throws {
        try validateID(id)
        guard add.count <= 100, remove.count <= 100 else { throw GmailAPIError.invalidRequest }
        try (add + remove).forEach(validateID)
    }

    private func validateID(_ id: String) throws {
        guard !id.isEmpty, id != ".", id != ".." else { throw GmailAPIError.invalidRequest }
    }

    private func validateRawMIME(_ rawMIME: String) throws {
        guard !rawMIME.isEmpty else { throw GmailAPIError.invalidRequest }
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        do { return try JSONEncoder().encode(value) }
        catch { throw GmailAPIError.invalidRequest }
    }

    private static func pathComponent(_ value: String) -> String {
        GmailAPIPathComponentEncoder.encode(value)
    }
}

private struct GmailLabelListResponse: Decodable {
    let labels: [GmailLabel]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        labels = try container.decodeIfPresent([GmailLabel].self, forKey: .labels) ?? []
    }

    private enum CodingKeys: String, CodingKey { case labels }
}

private struct GmailLabelMutation: Encodable {
    let addLabelIDs: [String]
    let removeLabelIDs: [String]

    private enum CodingKeys: String, CodingKey {
        case addLabelIDs = "addLabelIds"
        case removeLabelIDs = "removeLabelIds"
    }
}

private struct GmailBatchDelete: Encodable {
    let ids: [String]
}

private struct GmailBatchLabelMutation: Encodable {
    let ids: [String]
    let addLabelIDs: [String]
    let removeLabelIDs: [String]

    private enum CodingKeys: String, CodingKey {
        case ids
        case addLabelIDs = "addLabelIds"
        case removeLabelIDs = "removeLabelIds"
    }
}

private struct GmailDraftRequest: Encodable {
    let message: GmailRawMessage
}

private struct GmailDraftSendRequest: Encodable {
    let id: String
}

private struct GmailSendAsListResponse: Decodable {
    let sendAs: [GmailSendAs]

    private enum CodingKeys: String, CodingKey { case sendAs }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sendAs = try container.decodeIfPresent([GmailSendAs].self, forKey: .sendAs) ?? []
    }
}

public extension GmailAPIClient {
    /// Fetches one label by immutable Gmail ID.
    func label(id: String) async throws -> GmailLabel { try await getLabel(id: id) }

    /// Fetches one message detail response.
    func message(id: String, format: GmailMessageFormat = .metadata) async throws -> GmailMessage {
        try await getMessage(id: id, format: format)
    }

    /// Fetches one attachment body.
    func attachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
        try await getAttachment(messageID: messageID, attachmentID: attachmentID)
    }
}

extension GmailAPIClient: GmailAPITransporting {
    /// Current account-wide provider pause, shared with direct transport requests.
    public var retryAvailableAt: Date? { transport.retryAvailableAt }

    /// Returns the authenticated mailbox profile for the read backend.
    public func profile() async throws -> GmailProfile {
        try await getProfile()
    }

    /// Lists messages using the read backend's single-label projection.
    public func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int
    ) async throws -> GmailMessagePage {
        try await listMessages(
            maxResults: maxResults,
            pageToken: pageToken,
            labelIDs: labelID.map { [$0] } ?? [],
            query: query,
            includeSpamTrash: false
        )
    }

    /// Lists one label projection while preserving Gmail's spam/trash switch.
    public func listMessages(
        labelID: String?,
        query: String?,
        pageToken: String?,
        maxResults: Int,
        includeSpamTrash: Bool
    ) async throws -> GmailMessagePage {
        try await listMessages(
            maxResults: maxResults,
            pageToken: pageToken,
            labelIDs: labelID.map { [$0] } ?? [],
            query: query,
            includeSpamTrash: includeSpamTrash
        )
    }

    /// Loads many messages through Gmail batch requests where possible.
    public func getMessages(
        messageIDs: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        try await getMessages(
            ids: messageIDs,
            format: format,
            metadataHeaders: metadataHeaders,
            maxConcurrentRequests: maxConcurrentRequests
        )
    }

    /// Loads one Gmail message in the requested representation.
    public func getMessage(
        messageID: String,
        format: GmailMessageFormat
    ) async throws -> GmailMessage {
        try await getMessage(id: messageID, format: format)
    }

    /// Loads one Gmail message in the requested representation, requesting
    /// only the listed headers for metadata-format reads.
    public func getMessage(
        messageID: String,
        format: GmailMessageFormat,
        metadataHeaders: [String]
    ) async throws -> GmailMessage {
        try await getMessage(id: messageID, format: format, metadataHeaders: metadataHeaders)
    }
}
