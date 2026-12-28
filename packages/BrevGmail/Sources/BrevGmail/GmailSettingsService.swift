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
import Foundation

/// Errors for Gmail settings actions that Gmail cannot express.
enum GmailSettingsError: Error, LocalizedError, Equatable {
    case unsupportedVacationOption
    case filtersCannotBeDisabled
    case filtersHaveNoOrder
    case filterNeedsConditionAndAction
    case unsupportedRuleAction(String)
    case invalidSenderAddress

    var errorDescription: String? {
        switch self {
        case .unsupportedVacationOption:
            String(
                localized: "Gmail's vacation responder can't repeat on weekdays, skip recipients, or reply from another address.",
                bundle: .module
            )
        case .filtersCannotBeDisabled:
            String(localized: "Gmail filters can't be disabled. Delete the filter instead.", bundle: .module)
        case .filtersHaveNoOrder:
            String(localized: "Gmail filters have no order.", bundle: .module)
        case .filterNeedsConditionAndAction:
            String(localized: "A Gmail filter needs at least one condition and one action.", bundle: .module)
        case .unsupportedRuleAction(let action):
            String(localized: "Gmail can't apply this action: \(action)", bundle: .module)
        case .invalidSenderAddress:
            String(localized: "That sender address can't be blocked.", bundle: .module)
        }
    }
}

/// Maps Gmail's vacation responder and filters onto Brev's provider-neutral
/// auto-reply and server-rule services.
///
/// Writes need the `gmail.settings.basic` scope. When it is missing, or Gmail
/// answers 403 insufficient scope, the service throws
/// `AccountPermissionRequiredError` so the UI can ask for consent and retry.
struct GmailSettingsService: AutoReplyManaging, ServerRuleManaging {
    static let vacationID = "gmail-vacation"

    let accountID: String
    let client: any GmailAPIClientProtocol
    /// Returns the scopes granted right now, so a grant made after launch counts.
    let grantedScopes: @Sendable () async -> Set<String>

    // MARK: AutoReplyManaging

    /// Gmail stores a subject and dates, but no weekday repeats or skipped recipients, and it
    /// has no way to reset the counter.
    var autoReplyFeatures: AutoReplyFeatures { [.subject, .schedule] }

    func vacationResponderSettings(for sourceID: MailSourceID) async throws -> [VacationResponderSettings] {
        try await mapped { try await [Self.vacationSettings(from: client.getVacationSettings())] }
    }

    func saveVacationResponder(
        _ draft: VacationResponderDraft,
        sourceID: MailSourceID
    ) async throws -> VacationResponderSettings {
        guard draft.recurrence == .none, draft.excludedRecipients.isEmpty, draft.replyFrom == nil else {
            throw GmailSettingsError.unsupportedVacationOption
        }
        try await requireSettingsScope()
        return try await mapped {
            var settings = try await client.getVacationSettings()
            settings.enableAutoReply = draft.isEnabled
            if let subject = draft.subject { settings.responseSubject = subject }
            // Unchanged text keeps the formatting it has in Gmail.
            if draft.message != Self.vacationSettings(from: settings).message {
                settings.responseBodyPlainText = draft.message
                // Gmail sends the HTML body when present, so clear it or the old text wins.
                settings.responseBodyHtml = nil
            }
            settings.startTime = draft.startsAt.map(Self.milliseconds)
            settings.endTime = draft.endsAt.map(Self.milliseconds)
            return try await Self.vacationSettings(from: client.updateVacationSettings(settings))
        }
    }

    func deleteVacationResponder(id: String, sourceID: MailSourceID) async throws {
        try await requireSettingsScope()
        try await mapped {
            var settings = try await client.getVacationSettings()
            settings.enableAutoReply = false
            _ = try await client.updateVacationSettings(settings)
        }
    }

    func resetVacationResponderCounter(id: String, sourceID: MailSourceID) async throws {
        throw MailBackendError.notSupported(.autoReply)
    }

    // MARK: ServerRuleManaging

    /// Gmail filters have no name and no on/off state; Brev names them after their conditions.
    var ruleFeatures: ServerRuleFeatures { [] }

    func serverRules(for sourceID: MailSourceID) async throws -> [ServerRule] {
        try await mapped { try await client.listFilters().map(Self.rule(from:)) }
    }

    func saveServerRule(_ rule: ServerRule, sourceID: MailSourceID) async throws -> ServerRule {
        guard rule.isEnabled else { throw GmailSettingsError.filtersCannotBeDisabled }
        let filter = try Self.filter(from: rule)
        try await requireSettingsScope()
        return try await mapped {
            let existing = try await client.listFilters()
            let previous = existing.first { $0.id == rule.id }
            // Gmail rejects a duplicate filter, so an unchanged rule is a no-op. Compare
            // after Brev's own mapping: Gmail-only criteria fold into the query and label
            // order changes, so the raw filters differ after a round trip.
            if let previous, let canonical = try? Self.filter(from: Self.rule(from: previous)),
               canonical.hasSameContent(as: filter) {
                return Self.rule(from: previous)
            }
            let created = try await client.createFilter(filter)
            if previous != nil {
                do {
                    try await client.deleteFilter(id: rule.id)
                } catch {
                    // Remove the new filter again so the server keeps only the old rule,
                    // matching what the list still shows, and a retry stays safe.
                    if let createdID = created.id { try? await client.deleteFilter(id: createdID) }
                    throw error
                }
            }
            return Self.rule(from: created)
        }
    }

    func deleteServerRule(id: String, sourceID: MailSourceID) async throws {
        try await requireSettingsScope()
        try await mapped { try await client.deleteFilter(id: id) }
    }

    func reorderServerRules(ids: [String], sourceID: MailSourceID) async throws {
        throw GmailSettingsError.filtersHaveNoOrder
    }

    // MARK: Block sender

    /// Creates a block filter: new mail from the sender skips the inbox and goes to Trash.
    func blockSender(email: String) async throws {
        let address = try Self.blockableAddress(email)
        try await requireSettingsScope()
        let filter = GmailFilter(
            criteria: GmailFilterCriteria(from: address),
            // Gmail rejects SPAM in a filter action ("Invalid label SPAM in AddLabelIds"),
            // so new mail goes to Trash, as Gmail's own "Delete it" filter does.
            action: GmailFilterAction(addLabelIds: ["TRASH"], removeLabelIds: ["INBOX"])
        )
        try await mapped {
            if try await client.listFilters().contains(where: { $0.hasSameContent(as: filter) }) { return }
            _ = try await client.createFilter(filter)
        }
    }

    /// The trimmed sender address, or an error when it could change the meaning of a
    /// Gmail search. The address comes from incoming mail, so it is untrusted.
    static func blockableAddress(_ email: String) throws -> String {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchSyntax = CharacterSet(charactersIn: "\"(){}[]:,;<>\\").union(.whitespacesAndNewlines)
        guard address.split(separator: "@", omittingEmptySubsequences: false).count == 2,
              !address.hasPrefix("@"), !address.hasSuffix("@"),
              address.rangeOfCharacter(from: searchSyntax) == nil
        else { throw GmailSettingsError.invalidSenderAddress }
        return address
    }

    // MARK: Consent

    private var permissionError: AccountPermissionRequiredError {
        AccountPermissionRequiredError(kind: .mailSettings, accountID: accountID)
    }

    private func requireSettingsScope() async throws {
        guard await grantedScopes().contains(gmailSettingsBasicScope) else { throw permissionError }
    }

    private func mapped<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch GmailAPIError.insufficientPermissions { throw permissionError }
    }

    // MARK: Vacation mapping

    static func vacationSettings(from settings: GmailVacationSettings) -> VacationResponderSettings {
        let plain = settings.responseBodyPlainText ?? ""
        let message = plain.isEmpty ? strippedText(fromHTML: settings.responseBodyHtml ?? "") : plain
        return VacationResponderSettings(
            id: vacationID,
            name: String(localized: "Gmail vacation responder", bundle: .module),
            isEnabled: settings.enableAutoReply ?? false,
            message: message,
            schedule: VacationResponderSchedule(
                startsAt: settings.startTime.map(date(fromMilliseconds:)),
                endsAt: settings.endTime.map(date(fromMilliseconds:)),
                recurrence: .none
            ),
            excludedRecipients: [],
            replyFrom: nil,
            subject: settings.responseSubject.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    private static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    private static func date(fromMilliseconds value: Int64) -> Date { Date(timeIntervalSince1970: Double(value) / 1000) }

    static func strippedText(fromHTML html: String) -> String {
        var text = html.replacingOccurrences(
            of: #"(?i)<\s*(br\s*/?|/p|/div|/li)\s*>"#, with: "\n", options: .regularExpression
        )
        text = text.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        for (entity, value) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Filter mapping

    private static let addLabelPrefix = "Add label: "
    private static let removeLabelPrefix = "Remove label: "
    private static let systemLabelIDs: Set<String> = [
        "INBOX", "UNREAD", "STARRED", "TRASH", "SPAM", "IMPORTANT", "SENT", "DRAFT", "CHAT"
    ]

    private static func isUserLabel(_ id: String) -> Bool {
        !systemLabelIDs.contains(id) && !id.hasPrefix("CATEGORY_")
    }

    static func rule(from filter: GmailFilter) -> ServerRule {
        let criteria = filter.criteria ?? GmailFilterCriteria()
        var conditions: [ServerRuleCondition] = []
        if let from = nonEmpty(criteria.from) { conditions.append(.senderContains(from)) }
        if let to = nonEmpty(criteria.to) { conditions.append(.recipientContains(to)) }
        if let subject = nonEmpty(criteria.subject) { conditions.append(.subjectContains(subject)) }
        if criteria.hasAttachment == true { conditions.append(.hasAttachment) }
        if let query = nonEmpty(criteria.query) { conditions.append(.providerPredicate(query)) }
        if let negated = nonEmpty(criteria.negatedQuery) { conditions.append(.providerPredicate("-(\(negated))")) }
        if let size = criteria.size, let comparison = nonEmpty(criteria.sizeComparison) {
            conditions.append(.providerPredicate("\(comparison == "smaller" ? "smaller" : "larger"):\(size)"))
        }
        if criteria.excludeChats == true { conditions.append(.providerPredicate("-in:chats")) }

        var added = filter.action?.addLabelIds ?? []
        var removed = filter.action?.removeLabelIds ?? []
        var actions: [ServerRuleAction] = []
        let userLabels = added.filter(isUserLabel)
        if removed.contains("INBOX") {
            if userLabels.count == 1, let label = userLabels.first {
                actions.append(.moveToFolder(id: label))
                added.removeAll { $0 == label }
            } else {
                actions.append(.archive)
            }
            removed.removeAll { $0 == "INBOX" }
        }
        if removed.contains("UNREAD") { actions.append(.markRead); removed.removeAll { $0 == "UNREAD" } }
        if added.contains("UNREAD") { actions.append(.markUnread); added.removeAll { $0 == "UNREAD" } }
        if added.contains("STARRED") { actions.append(.flag); added.removeAll { $0 == "STARRED" } }
        if added.contains("TRASH") { actions.append(.delete); added.removeAll { $0 == "TRASH" } }
        if let forward = nonEmpty(filter.action?.forward) { actions.append(.forward(to: forward)) }
        actions += added.map { .providerAction(addLabelPrefix + $0) }
        actions += removed.map { .providerAction(removeLabelPrefix + $0) }

        return ServerRule(
            id: filter.id ?? "",
            name: name(for: criteria),
            isEnabled: true,
            conditions: conditions,
            actions: actions
        )
    }

    static func filter(from rule: ServerRule) throws -> GmailFilter {
        var criteria = GmailFilterCriteria()
        var extraTerms: [String] = []
        for condition in rule.conditions {
            switch condition {
            case .senderContains(let value): setOrQueue(&criteria.from, value, "from", &extraTerms)
            case .recipientContains(let value): setOrQueue(&criteria.to, value, "to", &extraTerms)
            case .subjectContains(let value): setOrQueue(&criteria.subject, value, "subject", &extraTerms)
            case .hasAttachment: criteria.hasAttachment = true
            case .isUnread: extraTerms.append("is:unread")
            case .providerPredicate(let query): extraTerms.append(query)
            }
        }
        if !extraTerms.isEmpty { criteria.query = extraTerms.joined(separator: " ") }

        var added: [String] = []
        var removed: [String] = []
        var forward: String?
        for action in rule.actions {
            switch action {
            case .moveToFolder(let id):
                // All Mail is a synthetic folder, not a Gmail label: moving there is archiving.
                if id != "ALL_MAIL" { append(id, to: &added) }
                append("INBOX", to: &removed)
            case .archive: append("INBOX", to: &removed)
            case .markRead: append("UNREAD", to: &removed)
            case .markUnread: append("UNREAD", to: &added)
            case .flag: append("STARRED", to: &added)
            case .delete: append("TRASH", to: &added)
            case .forward(let address): forward = address
            case .providerAction(let description):
                if description.hasPrefix(addLabelPrefix) {
                    append(String(description.dropFirst(addLabelPrefix.count)), to: &added)
                } else if description.hasPrefix(removeLabelPrefix) {
                    append(String(description.dropFirst(removeLabelPrefix.count)), to: &removed)
                } else {
                    throw GmailSettingsError.unsupportedRuleAction(description)
                }
            }
        }
        guard !rule.conditions.isEmpty, !rule.actions.isEmpty else {
            throw GmailSettingsError.filterNeedsConditionAndAction
        }
        return GmailFilter(
            criteria: criteria,
            action: GmailFilterAction(
                addLabelIds: added.isEmpty ? nil : added,
                removeLabelIds: removed.isEmpty ? nil : removed,
                forward: forward
            )
        )
    }

    private static func setOrQueue(_ field: inout String?, _ value: String, _ operatorName: String, _ queue: inout [String]) {
        if field == nil { field = value } else { queue.append("\(operatorName):(\(value))") }
    }

    private static func append(_ id: String, to ids: inout [String]) {
        if !ids.contains(id) { ids.append(id) }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func name(for criteria: GmailFilterCriteria) -> String {
        if let from = nonEmpty(criteria.from) { return String(localized: "From: \(from)", bundle: .module) }
        if let to = nonEmpty(criteria.to) { return String(localized: "To: \(to)", bundle: .module) }
        if let subject = nonEmpty(criteria.subject) { return String(localized: "Subject: \(subject)", bundle: .module) }
        if let query = nonEmpty(criteria.query) { return String(localized: "Search: \(query)", bundle: .module) }
        return String(localized: "Gmail filter", bundle: .module)
    }
}
