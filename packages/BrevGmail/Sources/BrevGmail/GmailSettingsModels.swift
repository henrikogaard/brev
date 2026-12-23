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

/// OAuth scope that lets Brev change Gmail settings (vacation responder and
/// filters). Requested only when the user turns on a feature that needs it.
public let gmailSettingsBasicScope = "https://www.googleapis.com/auth/gmail.settings.basic"

/// Gmail vacation responder (`users.settings.vacation`).
public struct GmailVacationSettings: Codable, Sendable, Equatable {
    /// Whether the responder is on.
    public var enableAutoReply: Bool?
    /// Subject line Gmail sends.
    public var responseSubject: String?
    /// Plain-text reply body.
    public var responseBodyPlainText: String?
    /// HTML reply body. Gmail prefers it over the plain-text body when set.
    public var responseBodyHtml: String?
    /// Reply only to people in the user's contacts.
    public var restrictToContacts: Bool?
    /// Reply only to people in the user's domain.
    public var restrictToDomain: Bool?
    /// Start of the active period in epoch milliseconds.
    public var startTime: Int64?
    /// End of the active period in epoch milliseconds.
    public var endTime: Int64?

    /// Creates vacation settings.
    public init(
        enableAutoReply: Bool? = nil,
        responseSubject: String? = nil,
        responseBodyPlainText: String? = nil,
        responseBodyHtml: String? = nil,
        restrictToContacts: Bool? = nil,
        restrictToDomain: Bool? = nil,
        startTime: Int64? = nil,
        endTime: Int64? = nil
    ) {
        self.enableAutoReply = enableAutoReply
        self.responseSubject = responseSubject
        self.responseBodyPlainText = responseBodyPlainText
        self.responseBodyHtml = responseBodyHtml
        self.restrictToContacts = restrictToContacts
        self.restrictToDomain = restrictToDomain
        self.startTime = startTime
        self.endTime = endTime
    }

    private enum CodingKeys: String, CodingKey {
        case enableAutoReply, responseSubject, responseBodyPlainText, responseBodyHtml
        case restrictToContacts, restrictToDomain, startTime, endTime
    }

    /// Decodes Gmail's string-encoded epoch milliseconds (numbers are tolerated too).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enableAutoReply = try container.decodeIfPresent(Bool.self, forKey: .enableAutoReply)
        responseSubject = try container.decodeIfPresent(String.self, forKey: .responseSubject)
        responseBodyPlainText = try container.decodeIfPresent(String.self, forKey: .responseBodyPlainText)
        responseBodyHtml = try container.decodeIfPresent(String.self, forKey: .responseBodyHtml)
        restrictToContacts = try container.decodeIfPresent(Bool.self, forKey: .restrictToContacts)
        restrictToDomain = try container.decodeIfPresent(Bool.self, forKey: .restrictToDomain)
        startTime = try Self.decodeMillis(container, .startTime)
        endTime = try Self.decodeMillis(container, .endTime)
    }

    /// Encodes epoch milliseconds as strings, as the Gmail API expects.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(enableAutoReply, forKey: .enableAutoReply)
        try container.encodeIfPresent(responseSubject, forKey: .responseSubject)
        try container.encodeIfPresent(responseBodyPlainText, forKey: .responseBodyPlainText)
        try container.encodeIfPresent(responseBodyHtml, forKey: .responseBodyHtml)
        try container.encodeIfPresent(restrictToContacts, forKey: .restrictToContacts)
        try container.encodeIfPresent(restrictToDomain, forKey: .restrictToDomain)
        try container.encodeIfPresent(startTime.map(String.init), forKey: .startTime)
        try container.encodeIfPresent(endTime.map(String.init), forKey: .endTime)
    }

    private static func decodeMillis(
        _ container: KeyedDecodingContainer<CodingKeys>,
        _ key: CodingKeys
    ) throws -> Int64? {
        if let text = try? container.decodeIfPresent(String.self, forKey: key) { return Int64(text) }
        return try? container.decodeIfPresent(Int64.self, forKey: key)
    }
}

/// Match conditions of a Gmail filter.
public struct GmailFilterCriteria: Codable, Sendable, Equatable {
    /// Sender address or name.
    public var from: String?
    /// Recipient address or name.
    public var to: String?
    /// Subject text.
    public var subject: String?
    /// Gmail search query the message must match.
    public var query: String?
    /// Gmail search query the message must not match.
    public var negatedQuery: String?
    /// Message must have an attachment.
    public var hasAttachment: Bool?
    /// Exclude chat messages.
    public var excludeChats: Bool?
    /// Size in bytes, compared as `sizeComparison` says.
    public var size: Int?
    /// `larger` or `smaller`.
    public var sizeComparison: String?

    /// Creates filter criteria.
    public init(
        from: String? = nil,
        to: String? = nil,
        subject: String? = nil,
        query: String? = nil,
        negatedQuery: String? = nil,
        hasAttachment: Bool? = nil,
        excludeChats: Bool? = nil,
        size: Int? = nil,
        sizeComparison: String? = nil
    ) {
        self.from = from
        self.to = to
        self.subject = subject
        self.query = query
        self.negatedQuery = negatedQuery
        self.hasAttachment = hasAttachment
        self.excludeChats = excludeChats
        self.size = size
        self.sizeComparison = sizeComparison
    }
}

/// What a Gmail filter does to matching messages.
public struct GmailFilterAction: Codable, Sendable, Equatable {
    /// Labels to add.
    public var addLabelIds: [String]?
    /// Labels to remove.
    public var removeLabelIds: [String]?
    /// Verified address to forward to.
    public var forward: String?

    /// Creates a filter action.
    public init(addLabelIds: [String]? = nil, removeLabelIds: [String]? = nil, forward: String? = nil) {
        self.addLabelIds = addLabelIds
        self.removeLabelIds = removeLabelIds
        self.forward = forward
    }
}

/// A Gmail filter (`users.settings.filters`). Filters cannot be edited or ordered.
public struct GmailFilter: Codable, Sendable, Equatable, Identifiable {
    /// Server-assigned ID; nil before creation.
    public var id: String?
    /// Match conditions.
    public var criteria: GmailFilterCriteria?
    /// Actions applied to matches.
    public var action: GmailFilterAction?

    /// Creates a filter.
    public init(id: String? = nil, criteria: GmailFilterCriteria? = nil, action: GmailFilterAction? = nil) {
        self.id = id
        self.criteria = criteria
        self.action = action
    }

    /// Whether `other` has the same criteria and action, ignoring IDs.
    func hasSameContent(as other: GmailFilter) -> Bool {
        criteria == other.criteria && action?.asStored == other.action?.asStored
    }
}

private extension GmailFilterAction {
    /// The action as Gmail lists it later: a filter that moves mail to Trash loses "remove from Inbox".
    var asStored: GmailFilterAction {
        guard addLabelIds?.contains("TRASH") == true else { return self }
        var stored = self
        stored.removeLabelIds?.removeAll { $0 == "INBOX" }
        if stored.removeLabelIds?.isEmpty == true { stored.removeLabelIds = nil }
        return stored
    }
}

struct GmailFilterListResponse: Codable, Sendable {
    let filter: [GmailFilter]?
}
