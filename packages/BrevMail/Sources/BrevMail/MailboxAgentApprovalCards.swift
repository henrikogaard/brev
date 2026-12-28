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

/// A prepared delete, move, archive, flag or read change for one sender.
struct MailboxAgentActionReviewCard: View {
    let plan: MailboxActionAgentPlan
    /// Kept with the conversation, so it survives a change of layout.
    @Binding var typedPhrase: String
    let isConfirming: Bool
    let isDisabled: Bool
    /// Gets the phrase that approves the plan.
    let onConfirm: (_ phrase: String) -> Void
    let onCancel: () -> Void

    var body: some View {
        let review = MailboxActionAgentReviewPresentation.review(for: plan)
        AssistantCard(
            title: review.title,
            confirmTitle: review.confirmButtonTitle,
            cancelTitle: review.cancelButtonTitle,
            isDestructive: review.isDestructive,
            canConfirm: !isDisabled && MailboxActionAgentReviewInputPolicy.canConfirm(typedPhrase, presentation: review),
            isWorking: isConfirming,
            onCancel: onCancel,
            onConfirm: { onConfirm(review.requiredPhrase == nil ? plan.confirmationChallenge.requiredPhrase : typedPhrase) }
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                if let message = review.message {
                    AssistantCardNote(text: message)
                }
                if review.isDestructive, let warning = review.warningMessage {
                    AssistantCardNote(text: warning)
                }
                ForEach(review.detailRows, id: \.title) { row in
                    AssistantCardFact(title: row.title, value: row.value)
                }
                AssistantCardMessages(
                    rows: review.sampleSubjects.map { .init(subject: $0) },
                    total: review.messageCount
                )
                if !review.isDestructive, let warning = review.warningMessage {
                    BrevInlineStatus(message: warning, tone: .warning, lineLimit: nil)
                }
                if let phrase = review.requiredPhrase {
                    AssistantPhraseField(phrase: phrase, text: $typedPhrase)
                }
            }
        }
    }
}

/// A cleanup of one sender's mail: to Spam, to Trash, to Archive or deleted for good.
struct MailboxAgentCleanupReviewCard: View {
    @Environment(\.brevTheme) private var theme

    let plan: MailboxToolCleanupPlan
    /// Kept with the conversation, so it survives a change of layout.
    @Binding var typedPhrase: String
    let isConfirming: Bool
    let isDisabled: Bool
    let onConfirm: (_ alsoBlockSender: Bool, _ confirmationPhrase: String?) -> Void
    let onCancel: () -> Void

    @State private var blocksSender: Bool

    init(
        plan: MailboxToolCleanupPlan,
        typedPhrase: Binding<String>,
        isConfirming: Bool,
        isDisabled: Bool,
        onConfirm: @escaping (_ alsoBlockSender: Bool, _ confirmationPhrase: String?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.plan = plan
        _typedPhrase = typedPhrase
        self.isConfirming = isConfirming
        self.isDisabled = isDisabled
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _blocksSender = State(initialValue: plan.alsoBlockSender)
    }

    private var canConfirm: Bool {
        guard !isDisabled, plan.messageCount > 0 else { return false }
        return plan.requiredConfirmationPhrase.map { AssistantPhraseField.matches(typedPhrase, phrase: $0) } ?? true
    }

    var body: some View {
        AssistantCard(
            title: Self.title(for: plan),
            confirmTitle: Self.confirmTitle(for: plan.mode, blocksSender: blocksSender && plan.canBlockSender),
            isDestructive: plan.requiresTypedConfirmation,
            canConfirm: canConfirm,
            isWorking: isConfirming,
            onCancel: onCancel,
            onConfirm: { onConfirm(blocksSender, plan.requiresTypedConfirmation ? typedPhrase : nil) }
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                if plan.requiredConfirmationPhrase != nil {
                    AssistantCardNote(text: String(localized: "This cannot be undone.", bundle: .module))
                }
                if let folders = Self.folderSummary(plan.folderCounts) {
                    AssistantCardFact(title: String(localized: "Folders", bundle: .module), value: folders)
                }
                AssistantCardMessages(
                    rows: plan.sampleMessages.map { .init(subject: $0.subject) },
                    total: plan.messageCount
                )
                if plan.canBlockSender, let email = plan.senderEmail {
                    Toggle(isOn: $blocksSender) {
                        Text("Block future mail from \(email)", bundle: .module)
                            .brevFont(.callout)
                            .foregroundStyle(theme.textPrimary.color)
                    }
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #endif
                }
                if let phrase = plan.requiredConfirmationPhrase {
                    AssistantPhraseField(phrase: phrase, text: $typedPhrase)
                }
            }
        }
    }

    static func title(for plan: MailboxToolCleanupPlan) -> String {
        let sender = plan.senderEmail ?? plan.senderDomain ?? String(localized: "this sender", bundle: .module)
        let count = plan.messageCount
        switch plan.mode {
        case .moveToSpam:
            return MailboxActionAgentQuestion.move(count: count, sender: sender, to: folderName(.spam))
        case .moveToTrash:
            return MailboxActionAgentQuestion.move(count: count, sender: sender, to: folderName(.trash))
        case .archive:
            return MailboxActionAgentQuestion.move(count: count, sender: sender, to: folderName(.archive))
        case .deletePermanently:
            return MailboxActionAgentQuestion.delete(count: count, sender: sender, permanently: true)
        }
    }

    /// “Inbox (8), Archive (4)”, or only the name when there is one folder.
    static func folderSummary(_ counts: [String: Int]) -> String? {
        guard !counts.isEmpty else { return nil }
        if counts.count == 1 { return counts.keys.first }
        return counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { "\($0.key) (\($0.value))" }
            .formatted(.list(type: .and, width: .narrow))
    }

    private static func folderName(_ role: FolderRole) -> String {
        FolderAliasPreferencesPolicy.standardDisplayName(for: role) ?? ""
    }

    private static func confirmTitle(for mode: MailboxToolCleanupMode, blocksSender: Bool) -> String {
        switch mode {
        case .moveToSpam where blocksSender: String(localized: "Move to Spam and Block", bundle: .module)
        case .moveToSpam: String(localized: "Move to Spam", bundle: .module)
        case .moveToTrash: String(localized: "Move to Trash", bundle: .module)
        case .archive: String(localized: "Archive", bundle: .module)
        case .deletePermanently: String(localized: "Delete Permanently", bundle: .module)
        }
    }
}

/// Something Brev would like to remember about the user.
struct MailboxAgentMemoryReviewCard: View {
    @Environment(\.brevTheme) private var theme

    let proposal: MailboxAgentMemoryProposal
    let onApprove: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        AssistantCard(
            title: String(localized: "Remember this?", bundle: .module),
            confirmTitle: String(localized: "Remember", bundle: .module),
            cancelTitle: String(localized: "Don't Remember", bundle: .module),
            onCancel: onDismiss,
            onConfirm: onApprove
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: proposal.fact)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: proposal.category.displayTitle)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }
}

/// A draft to look over. Saving puts it in Drafts and never sends anything.
struct MailboxAgentDraftReviewCard: View {
    @Environment(\.brevTheme) private var theme
    @State private var showsWholeText = false
    /// The heights of the preview and of the whole text, once they are laid out.
    @State private var previewHeight: CGFloat = 0
    @State private var wholeHeight: CGFloat = 0

    let proposal: MailboxAgentDraftProposal
    let isSaving: Bool
    let onSave: () -> Void
    let onCancel: () -> Void

    static let previewLines = 8

    /// A text that surely doesn't fit the preview. Whether a shorter one does, depends on the
    /// width and the text size, so it is measured.
    static func needsShowAll(_ text: String) -> Bool {
        text.split(separator: "\n", omittingEmptySubsequences: false).count > previewLines || text.count > 360
    }

    private var isCut: Bool {
        Self.needsShowAll(proposal.bodyText) || wholeHeight > previewHeight + 1
    }

    /// The whole text, laid out only to see whether the preview leaves some of it out.
    private var measuredText: some View {
        Text(verbatim: proposal.bodyText)
            .brevFont(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wholeHeight = $0 }
    }

    var body: some View {
        AssistantCard(
            title: String(localized: "Save this draft?", bundle: .module),
            confirmTitle: String(localized: "Save Draft", bundle: .module),
            isWorking: isSaving,
            onCancel: onCancel,
            onConfirm: onSave
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    ForEach(Array(headerLines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    Text(verbatim: proposal.subject)
                        .brevFont(.callout)
                        .fontWeight(.semibold)
                    Text(verbatim: proposal.bodyText)
                        .brevFont(.callout)
                        .lineLimit(showsWholeText ? nil : Self.previewLines)
                        .textSelection(.enabled)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                        .background(alignment: .topLeading) { measuredText }
                }
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                if showsWholeText || isCut {
                    BrevButton(
                        verbatim: showsWholeText
                            ? String(localized: "Show Less", bundle: .module)
                            : String(localized: "showWholeText.action", defaultValue: "Show All", bundle: .module),
                        style: .secondary,
                        size: .compact
                    ) { showsWholeText.toggle() }
                }
                AssistantCardNote(
                    text: String(localized: "It goes to Drafts. You send it yourself.", bundle: .module)
                )
            }
        }
    }

    private var headerLines: [String] {
        var lines: [String] = []
        if let account = proposal.accountLabel, !account.isEmpty {
            lines.append(String(format: String(localized: "Account: %@", bundle: .module), account))
        }
        lines.append(String(
            localized: "recipients.to",
            defaultValue: "To: \(proposal.to.joined(separator: ", "))",
            bundle: .module
        ))
        if !proposal.cc.isEmpty {
            lines.append(String(
                format: String(localized: "Cc: %@", bundle: .module), proposal.cc.joined(separator: ", ")
            ))
        }
        if !proposal.bcc.isEmpty {
            lines.append(String(
                format: String(localized: "Bcc: %@", bundle: .module), proposal.bcc.joined(separator: ", ")
            ))
        }
        return lines
    }
}

/// A rule Brev would run on this device.
struct MailboxAgentRuleReviewCard: View {
    let proposal: MailboxRuleProposal
    /// The name of a folder in the account, for a rule that moves mail.
    var folderName: (String) -> String? = { _ in nil }
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        AssistantCard(
            title: String(localized: "Create the rule “\(proposal.rule.name)”?", bundle: .module),
            confirmTitle: String(localized: "Create Rule", bundle: .module),
            onCancel: onCancel,
            onConfirm: onConfirm
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                let conditions = proposal.conditionLabels
                let actions = proposal.actionLabels(folderName: folderName)
                if !conditions.isEmpty {
                    AssistantCardFact(
                        title: String(localized: "When", bundle: .module), value: conditions.joined(separator: "\n")
                    )
                }
                if !actions.isEmpty {
                    AssistantCardFact(
                        title: String(localized: "Then", bundle: .module), value: actions.joined(separator: "\n")
                    )
                }
                if conditions.isEmpty, actions.isEmpty {
                    AssistantCardNote(text: proposal.humanSummary)
                }
            }
        }
    }
}

/// A Smart View built from the question.
struct MailboxAgentSmartMailboxReviewCard: View {
    let proposal: MailboxSmartMailboxProposal
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        AssistantCard(
            title: String(localized: "Create the Smart View “\(proposal.mailbox.name)”?", bundle: .module),
            confirmTitle: String(localized: "Create Smart View", bundle: .module),
            onCancel: onCancel,
            onConfirm: onConfirm
        ) {
            AssistantCardFact(
                title: String(localized: "Shows mail that", bundle: .module),
                value: proposal.conditionLabels.joined(separator: "\n")
            )
        }
    }
}

/// Promises and requests found in mail, each with a reminder one press away.
struct MailboxAgentCommitmentRemindersCard: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale

    let commitments: [ExtractedCommitment]
    let onRemind: (ExtractedCommitment) -> Void
    let onDismiss: () -> Void

    var body: some View {
        AssistantCard(
            title: String(localized: "Set a reminder?", bundle: .module),
            confirmTitle: nil,
            cancelTitle: String(localized: "Close", bundle: .module),
            onCancel: onDismiss
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                ForEach(commitments) { item in
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: BrevSpacing.md) {
                            text(for: item)
                                .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)
                            remindButton(for: item)
                        }
                        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                            text(for: item)
                            remindButton(for: item)
                        }
                    }
                }
            }
        }
    }

    private func text(for item: ExtractedCommitment) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: item.summary)
                .brevFont(.callout)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: Self.detail(for: item, locale: locale))
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func remindButton(for item: ExtractedCommitment) -> some View {
        BrevButton(verbatim: String(localized: "Remind Me", bundle: .module), style: .secondary, size: .compact) {
            onRemind(item)
        }
    }

    /// Who it is about, and when the reminder comes.
    static func detail(for item: ExtractedCommitment, locale: Locale, now: Date = Date()) -> String {
        let when = item.toFollowUpReminder(now: now).dueAt.formatted(
            .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().locale(locale)
        )
        return item.counterpartName.isEmpty ? when : "\(item.counterpartName) · \(when)"
    }
}

/// Receipts Brev found and the folder it would put them in.
struct MailboxAgentReceiptFilingReviewCard: View {
    let proposal: ReceiptFilingProposal
    let isExecuting: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        AssistantCard(
            title: String(
                localized: "Move \(proposal.items.count) receipts to \(proposal.targetFolder.name)?", bundle: .module
            ),
            confirmTitle: String(localized: "Move Receipts", bundle: .module),
            isWorking: isExecuting,
            onCancel: onCancel,
            onConfirm: onConfirm
        ) {
            AssistantCardMessages(
                rows: proposal.items.map {
                    .init(
                        subject: $0.header.subject,
                        sender: [$0.vendor, $0.amountText].compactMap { $0 }.joined(separator: " · ")
                    )
                },
                total: proposal.items.count
            )
        }
    }
}
