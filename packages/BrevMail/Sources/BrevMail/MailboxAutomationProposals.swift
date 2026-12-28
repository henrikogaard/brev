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
import BrevSettings
import Foundation

/// Errors thrown when validating AI-proposed local mail rules or smart mailboxes.
public enum MailboxAutomationProposalError: Error, LocalizedError, Equatable, Sendable {
    case emptyName
    case emptyConditions
    case emptyActions
    case destructiveActionNotAllowed

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return String(localized: "Enter a name for the proposed rule or smart view.", bundle: .module)
        case .emptyConditions:
            return String(localized: "Add at least one condition.", bundle: .module)
        case .emptyActions:
            return String(localized: "Choose at least one action that doesn't delete mail.", bundle: .module)
        case .destructiveActionNotAllowed:
            return String(
                localized: "Ask Brev can't suggest rules that delete mail for good or forward it automatically.",
                bundle: .module
            )
        }
    }
}

/// Validated, non-destructive local mail rule proposal awaiting explicit user confirmation.
public struct MailboxRuleProposal: Identifiable, Equatable, Sendable {
    public var id: String { rule.id }
    public let rule: ServerRule
    public let humanSummary: String
    public let matchingCachedCount: Int

    /// Creates a validated local mail rule proposal.
    public init(rule: ServerRule, humanSummary: String, matchingCachedCount: Int) {
        self.rule = rule
        self.humanSummary = humanSummary
        self.matchingCachedCount = matchingCachedCount
    }

    /// Localized, user-verifiable descriptions of every match condition on `rule`.
    public var conditionLabels: [String] {
        rule.conditions.map(Self.conditionLabel(for:))
    }

    /// Localized, user-verifiable descriptions of every action on `rule`.
    public var actionLabels: [String] {
        rule.actions.map(Self.actionLabel(for:))
    }

    /// The same descriptions with a folder's name in place of its ID.
    /// - Parameter folderName: Finds the name of a folder; the ID is shown when there is none.
    public func actionLabels(folderName: (String) -> String?) -> [String] {
        rule.actions.map { action in
            if case .moveToFolder(let id) = action, let name = folderName(id) {
                return String(localized: "Move to \(name)", bundle: .module)
            }
            return Self.actionLabel(for: action)
        }
    }

    /// Formats a single `ServerRuleCondition` for confirmation review UI.
    public static func conditionLabel(for condition: ServerRuleCondition) -> String {
        switch condition {
        case .senderContains(let value):
            String(localized: "Sender contains “\(value)”", bundle: .module)
        case .recipientContains(let value):
            String(localized: "Recipient contains “\(value)”", bundle: .module)
        case .subjectContains(let value):
            String(localized: "Subject contains “\(value)”", bundle: .module)
        case .hasAttachment:
            String(localized: "Has attachment", bundle: .module)
        case .isUnread:
            String(localized: "Is unread", bundle: .module)
        case .providerPredicate(let value):
            String(localized: "Matches “\(value)”", bundle: .module)
        }
    }

    /// Formats a single `ServerRuleAction` for confirmation review UI.
    public static func actionLabel(for action: ServerRuleAction) -> String {
        switch action {
        case .moveToFolder(let id):
            String(localized: "Move to \(id)", bundle: .module)
        case .archive:
            String(localized: "Archive", bundle: .module)
        case .markRead:
            String(localized: "ruleAction.markAsRead", defaultValue: "Mark as read", bundle: .module)
        case .markUnread:
            String(localized: "ruleAction.markAsUnread", defaultValue: "Mark as unread", bundle: .module)
        case .flag:
            String(localized: "Flag", bundle: .module)
        case .delete:
            String(localized: "Delete", bundle: .module)
        case .forward(let value):
            String(localized: "Forward to \(value)", bundle: .module)
        case .providerAction(let value):
            String(localized: "Action: \(value)", bundle: .module)
        }
    }
}

/// Validated Smart Mailbox (saved search view) proposal awaiting explicit user confirmation.
public struct MailboxSmartMailboxProposal: Identifiable, Equatable, Sendable {
    public var id: String { mailbox.id }
    public let mailbox: SmartMailbox
    public let humanSummary: String
    public let matchingCachedCount: Int

    /// Creates a validated smart mailbox proposal.
    public init(mailbox: SmartMailbox, humanSummary: String, matchingCachedCount: Int) {
        self.mailbox = mailbox
        self.humanSummary = humanSummary
        self.matchingCachedCount = matchingCachedCount
    }

    /// Localized, user-verifiable descriptions of everything the view searches for.
    public var conditionLabels: [String] {
        let query = mailbox.query
        var labels: [String] = []
        if !query.text.isEmpty { labels.append(String(localized: "Contains “\(query.text)”", bundle: .module)) }
        if let from = query.from { labels.append(MailboxRuleProposal.conditionLabel(for: .senderContains(from))) }
        if let to = query.to { labels.append(MailboxRuleProposal.conditionLabel(for: .recipientContains(to))) }
        switch query.hasAttachment {
        case true?: labels.append(MailboxRuleProposal.conditionLabel(for: .hasAttachment))
        case false?: labels.append(String(localized: "Has no attachment", bundle: .module))
        case nil: break
        }
        switch query.isUnread {
        case true?: labels.append(MailboxRuleProposal.conditionLabel(for: .isUnread))
        case false?: labels.append(String(localized: "Is read", bundle: .module))
        case nil: break
        }
        switch query.isStarred {
        case true?: labels.append(String(localized: "Is flagged", bundle: .module))
        case false?: labels.append(String(localized: "Is not flagged", bundle: .module))
        case nil: break
        }
        return labels
    }
}

/// Validates and persists user-confirmed local mail rules and smart mailboxes (Slice 7).
///
/// Safety invariants:
/// - Never saves silently; proposals are pure value objects until the user explicitly confirms.
/// - Rejects `.delete` and `.forward` actions fail-closed.
public enum MailboxAutomationProposalBuilder {
    /// Builds a validated non-destructive local `ServerRule` proposal.
    public static func buildRuleProposal(
        name: String,
        senderContains: String? = nil,
        subjectContains: String? = nil,
        hasAttachment: Bool = false,
        isUnread: Bool = false,
        actions: [ServerRuleAction],
        matchingCachedCount: Int = 0
    ) throws -> MailboxRuleProposal {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw MailboxAutomationProposalError.emptyName
        }
        var conditions: [ServerRuleCondition] = []
        if let sender = senderContains?.trimmingCharacters(in: .whitespacesAndNewlines), !sender.isEmpty {
            conditions.append(.senderContains(sender))
        }
        if let subject = subjectContains?.trimmingCharacters(in: .whitespacesAndNewlines), !subject.isEmpty {
            conditions.append(.subjectContains(subject))
        }
        if hasAttachment {
            conditions.append(.hasAttachment)
        }
        if isUnread {
            conditions.append(.isUnread)
        }
        guard !conditions.isEmpty else {
            throw MailboxAutomationProposalError.emptyConditions
        }
        guard !actions.isEmpty else {
            throw MailboxAutomationProposalError.emptyActions
        }
        // Fail closed: assistant may never propose silent deletion or auto-forwarding rules.
        guard !actions.contains(where: \.isDestructive) else {
            throw MailboxAutomationProposalError.destructiveActionNotAllowed
        }

        let rule = ServerRule(
            id: UUID().uuidString,
            name: trimmedName,
            isEnabled: true,
            conditions: conditions,
            actions: actions
        )
        let conditionText = conditions.map(MailboxRuleProposal.conditionLabel(for:)).joined(separator: ", ")
        let actionText = actions.map(MailboxRuleProposal.actionLabel(for:)).joined(separator: ", ")
        let summary = String(
            localized: "When \(conditionText) → \(actionText).",
            bundle: .module
        )
        return MailboxRuleProposal(
            rule: rule,
            humanSummary: summary,
            matchingCachedCount: matchingCachedCount
        )
    }

    /// Persists a user-confirmed `MailboxRuleProposal` into `LocalRulesSettings`.
    public static func saveConfirmedRule(
        _ proposal: MailboxRuleProposal,
        defaults: UserDefaults = .standard
    ) throws {
        guard !proposal.rule.requiresDestructiveConfirmation else {
            throw MailboxAutomationProposalError.destructiveActionNotAllowed
        }
        var settings = LocalRulesSettings.load(from: defaults)
        settings.rules.removeAll { $0.id == proposal.rule.id }
        settings.rules.append(proposal.rule)
        settings.save(to: defaults)
        NotificationCenter.default.post(name: .brevLocalRulesDidChange, object: nil)
    }

    /// Builds a validated `SmartMailbox` proposal from structured criteria.
    public static func buildSmartMailboxProposal(
        name: String,
        text: String = "",
        from: String? = nil,
        hasAttachment: Bool? = nil,
        isUnread: Bool? = nil,
        isStarred: Bool? = nil,
        matchingCachedCount: Int = 0
    ) throws -> MailboxSmartMailboxProposal {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw MailboxAutomationProposalError.emptyName
        }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFrom = from?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAnyCriterion = !trimmedText.isEmpty
            || (trimmedFrom?.isEmpty == false)
            || hasAttachment != nil
            || isUnread != nil
            || isStarred != nil
        guard hasAnyCriterion else {
            throw MailboxAutomationProposalError.emptyConditions
        }

        let query = SmartMailbox.SavedQuery(
            text: trimmedText,
            from: trimmedFrom?.isEmpty == false ? trimmedFrom : nil,
            hasAttachment: hasAttachment,
            isUnread: isUnread,
            isStarred: isStarred
        )
        let mailbox = SmartMailbox(
            id: UUID().uuidString,
            name: trimmedName,
            kind: .messageSearch,
            query: query,
            isEnabled: true
        )
        let summary = "Smart View '\(trimmedName)' matching \(matchingCachedCount) cached messages."
        return MailboxSmartMailboxProposal(
            mailbox: mailbox,
            humanSummary: summary,
            matchingCachedCount: matchingCachedCount
        )
    }

    /// Persists a user-confirmed `MailboxSmartMailboxProposal` into `SmartMailboxSettings`.
    public static func saveConfirmedSmartMailbox(
        _ proposal: MailboxSmartMailboxProposal,
        defaults: UserDefaults = .standard
    ) {
        var settings = SmartMailboxSettings.load(from: defaults)
        settings.mailboxes.removeAll { $0.id == proposal.mailbox.id }
        settings.mailboxes.append(proposal.mailbox)
        settings.save(to: defaults)
    }
}
