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

import BrevDesign
import BrevThemes
import SwiftUI

/// Live streaming assistant turn card showing incremental text deltas and active tool progress.
struct MailboxAgentStreamingTurnView: View {
    @Environment(\.brevTheme) private var theme

    let text: String
    let status: String?
    let providerLabel: String?

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            if let providerLabel {
                Text(verbatim: providerLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }

            if !text.isEmpty {
                Text(verbatim: text)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: BrevSpacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Text(verbatim: status ?? String(localized: "Working…", bundle: .module))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .fill(theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .strokeBorder(theme.border.color, lineWidth: 0.5)
        )
    }
}

/// Inline approval card for `MailboxToolCleanupPlan` (Spam + optional Block, Trash, Archive, or Permanent Delete).
struct MailboxAgentCleanupReviewCard: View {
    @Environment(\.brevTheme) private var theme

    let plan: MailboxToolCleanupPlan
    let providerLabel: String?
    let isConfirming: Bool
    let isDisabled: Bool
    let onConfirm: (_ alsoBlockSender: Bool, _ confirmationPhrase: String?) -> Void
    let onCancel: () -> Void

    @State private var blockSenderEnabled: Bool
    @State private var confirmationPhrase = ""

    init(
        plan: MailboxToolCleanupPlan,
        providerLabel: String?,
        isConfirming: Bool,
        isDisabled: Bool,
        onConfirm: @escaping (_ alsoBlockSender: Bool, _ confirmationPhrase: String?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.plan = plan
        self.providerLabel = providerLabel
        self.isConfirming = isConfirming
        self.isDisabled = isDisabled
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _blockSenderEnabled = State(initialValue: plan.alsoBlockSender)
    }

    private var canSubmit: Bool {
        guard !isConfirming, !isDisabled, plan.messageCount > 0 else { return false }
        if let required = plan.requiredConfirmationPhrase {
            return confirmationPhrase.trimmingCharacters(in: .whitespacesAndNewlines) == required
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if let providerLabel {
                Text(verbatim: providerLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }

            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: iconName)
                    .foregroundStyle(plan.requiresTypedConfirmation ? theme.danger.color : theme.warning.color)
                    .accessibilityHidden(true)
                Text(verbatim: cardTitle)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }

            Text(verbatim: summaryLine)
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)

            if !plan.sampleMessages.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(plan.sampleMessages.prefix(3)) { sample in
                        Text(verbatim: "• \(sample.subject)")
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                }
            }

            if plan.canBlockSender, let email = plan.senderEmail {
                Toggle(isOn: $blockSenderEnabled) {
                    Text("Block future mail from \(email)", bundle: .module)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textPrimary.color)
                }
                #if os(macOS)
                .toggleStyle(.checkbox)
                #endif
                .disabled(isConfirming || isDisabled)
            }

            if let required = plan.requiredConfirmationPhrase {
                Text(
                    "Permanent deletion cannot be undone. Type \(required) to confirm.",
                    bundle: .module
                )
                .brevFont(.caption)
                .foregroundStyle(theme.danger.color)
                .fixedSize(horizontal: false, vertical: true)

                TextField(required, text: $confirmationPhrase)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isConfirming || isDisabled)
            }

            HStack(spacing: BrevSpacing.sm) {
                Button(String(localized: "Cancel", bundle: .module), action: onCancel)
                    .buttonStyle(.bordered)
                    .disabled(isConfirming)

                Spacer()

                Button(actionButtonTitle) {
                    onConfirm(blockSenderEnabled, plan.requiresTypedConfirmation ? confirmationPhrase : nil)
                }
                .buttonStyle(.borderedProminent)
                .tint(plan.requiresTypedConfirmation ? theme.danger.color : theme.accent.color)
                .disabled(!canSubmit)
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .fill(theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .strokeBorder(
                    plan.requiresTypedConfirmation ? theme.danger.color.opacity(0.45) : theme.border.color,
                    lineWidth: 0.75
                )
        )
    }

    private var iconName: String {
        switch plan.mode {
        case .moveToSpam: "exclamationmark.octagon"
        case .moveToTrash: "trash"
        case .archive: "archivebox"
        case .deletePermanently: "trash.slash"
        }
    }

    private var cardTitle: String {
        switch plan.mode {
        case .moveToSpam: String(localized: "Review spam cleanup", bundle: .module)
        case .moveToTrash: String(localized: "Review move to Trash", bundle: .module)
        case .archive: String(localized: "Review archive", bundle: .module)
        case .deletePermanently: String(localized: "Confirm permanent deletion", bundle: .module)
        }
    }

    private var summaryLine: String {
        let sender = plan.senderEmail ?? plan.senderDomain ?? String(localized: "this sender", bundle: .module)
        let folders = plan.folderCounts
            .sorted(by: { $0.key < $1.key })
            .map { "\($0.value) in \($0.key)" }
            .joined(separator: ", ")
        if folders.isEmpty {
            return String(localized: "\(plan.messageCount) cached messages from \(sender).", bundle: .module)
        }
        return String(localized: "\(plan.messageCount) cached messages from \(sender) (\(folders)).", bundle: .module)
    }

    private var actionButtonTitle: String {
        switch plan.mode {
        case .moveToSpam:
            if blockSenderEnabled && plan.canBlockSender {
                return String(localized: "Move \(plan.messageCount) to Spam & Block", bundle: .module)
            }
            return String(localized: "Move \(plan.messageCount) to Spam", bundle: .module)
        case .moveToTrash:
            return String(localized: "Move \(plan.messageCount) to Trash", bundle: .module)
        case .archive:
            return String(localized: "Archive \(plan.messageCount)", bundle: .module)
        case .deletePermanently:
            return String(localized: "Delete \(plan.messageCount) permanently", bundle: .module)
        }
    }
}

/// Inline approval card for a memory write requested after untrusted content was read.
struct MailboxAgentMemoryReviewCard: View {
    @Environment(\.brevTheme) private var theme

    let proposal: MailboxAgentMemoryProposal
    let providerLabel: String?
    let onApprove: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if let providerLabel {
                Text(verbatim: providerLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }

            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "brain")
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
                Text("Approve memory update?", bundle: .module)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }

            Text(verbatim: proposal.fact)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: proposal.category.displayTitle)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)

            HStack(spacing: BrevSpacing.sm) {
                Button(String(localized: "Ignore", bundle: .module), action: onDismiss)
                    .buttonStyle(.bordered)
                Spacer()
                Button(String(localized: "Save to Memory", bundle: .module), action: onApprove)
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent.color)
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: BrevRadius.md).fill(theme.bgSecondary.color))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(theme.border.color, lineWidth: 0.5))
    }
}

/// Quiet confirmation pill shown when a direct user memory request was saved, with 1-click Undo.
struct MailboxAgentMemorySavedPill: View {
    @Environment(\.brevTheme) private var theme

    let entry: AgentMemoryEntry
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme.success.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Saved to Memory", bundle: .module)
                    .brevFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textPrimary.color)
                Text(verbatim: entry.fact)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(2)
            }
            Spacer(minLength: BrevSpacing.xs)
            Button(String(localized: "Undo", bundle: .module), action: onUndo)
                .buttonStyle(.borderless)
                .foregroundStyle(theme.accent.color)
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: BrevRadius.md).fill(theme.bgSecondary.color))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(theme.border.color, lineWidth: 0.5))
    }
}

/// Inline draft review card; saving stores a Draft for manual review in Brev and never sends mail.
struct MailboxAgentDraftReviewCard: View {
    @Environment(\.brevTheme) private var theme
    @State private var isBodyExpanded = false

    let proposal: MailboxAgentDraftProposal
    let providerLabel: String?
    let isSaving: Bool
    let onSave: () -> Void
    let onCancel: () -> Void

    private var needsExpansionToggle: Bool {
        !proposal.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if let providerLabel {
                Text(verbatim: providerLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }

            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
                Text("Review draft", bundle: .module)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }

            VStack(alignment: .leading, spacing: 2) {
                if let accountLabel = proposal.accountLabel, !accountLabel.isEmpty {
                    Text(
                        String(
                            format: String(localized: "Account: %@", bundle: .module),
                            accountLabel
                        )
                    )
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                }
                Text(
                    String(
                        localized: "draftReview.to",
                        defaultValue: "To: \(proposal.to.joined(separator: ", "))",
                        bundle: .module
                    )
                )
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                if !proposal.cc.isEmpty {
                    Text(
                        String(
                            format: String(localized: "Cc: %@", bundle: .module),
                            proposal.cc.joined(separator: ", ")
                        )
                    )
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                }
                if !proposal.bcc.isEmpty {
                    Text(
                        String(
                            format: String(localized: "Bcc: %@", bundle: .module),
                            proposal.bcc.joined(separator: ", ")
                        )
                    )
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                }
                Text(verbatim: proposal.subject)
                    .brevFont(.callout)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textPrimary.color)
                Text(verbatim: proposal.bodyText)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(isBodyExpanded ? nil : 8)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                if needsExpansionToggle {
                    Button {
                        isBodyExpanded.toggle()
                    } label: {
                        Text(
                            isBodyExpanded
                                ? String(localized: "Show less", bundle: .module)
                                : String(localized: "Show full draft", bundle: .module)
                        )
                        .brevFont(.caption)
                        .foregroundStyle(theme.accent.color)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }

            Text("Saves to Drafts for your review — never sends automatically.", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textTertiary.color)

            HStack(spacing: BrevSpacing.sm) {
                Button(String(localized: "Cancel", bundle: .module), action: onCancel)
                    .buttonStyle(.bordered)
                    .disabled(isSaving)
                Spacer()
                Button(String(localized: "Save Draft", bundle: .module), action: onSave)
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent.color)
                    .disabled(isSaving)
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: BrevRadius.md).fill(theme.bgSecondary.color))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(theme.border.color, lineWidth: 0.5))
    }
}

/// Inline approval card for a proposed non-destructive local mail rule.
struct MailboxAgentRuleReviewCard: View {
    @Environment(\.brevTheme) private var theme

    let proposal: MailboxRuleProposal
    let providerLabel: String?
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if let providerLabel {
                Text(verbatim: providerLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }

            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
                Text("Create local mail rule?", bundle: .module)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }

            Text(verbatim: proposal.rule.name)
                .brevFont(.callout)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textPrimary.color)

            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                if !proposal.conditionLabels.isEmpty {
                    Text("When", bundle: .module)
                        .brevFont(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.textSecondary.color)
                    ForEach(Array(proposal.conditionLabels.enumerated()), id: \.offset) { _, label in
                        HStack(alignment: .top, spacing: BrevSpacing.xs) {
                            Text(verbatim: "•")
                                .brevFont(.caption)
                                .foregroundStyle(theme.textTertiary.color)
                                .accessibilityHidden(true)
                            Text(verbatim: label)
                                .brevFont(.caption)
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !proposal.actionLabels.isEmpty {
                    Text("Then", bundle: .module)
                        .brevFont(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.top, proposal.conditionLabels.isEmpty ? 0 : BrevSpacing.xxs)
                    ForEach(Array(proposal.actionLabels.enumerated()), id: \.offset) { _, label in
                        HStack(alignment: .top, spacing: BrevSpacing.xs) {
                            Text(verbatim: "•")
                                .brevFont(.caption)
                                .foregroundStyle(theme.textTertiary.color)
                                .accessibilityHidden(true)
                            Text(verbatim: label)
                                .brevFont(.caption)
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(BrevSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: BrevRadius.sm).fill(theme.bgPrimary.color))
            .overlay(RoundedRectangle(cornerRadius: BrevRadius.sm).strokeBorder(theme.border.color, lineWidth: 0.5))

            if proposal.conditionLabels.isEmpty, proposal.actionLabels.isEmpty {
                Text(verbatim: proposal.humanSummary)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: BrevSpacing.sm) {
                Button(String(localized: "Cancel", bundle: .module), action: onCancel)
                    .buttonStyle(.bordered)
                Spacer()
                Button(String(localized: "Save Rule", bundle: .module), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent.color)
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: BrevRadius.md).fill(theme.bgSecondary.color))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(theme.border.color, lineWidth: 0.5))
    }
}

/// Inline approval card for a proposed Smart Mailbox saved view.
struct MailboxAgentSmartMailboxReviewCard: View {
    @Environment(\.brevTheme) private var theme

    let proposal: MailboxSmartMailboxProposal
    let providerLabel: String?
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if let providerLabel {
                Text(verbatim: providerLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }

            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "tray.full")
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
                Text("Create Smart View?", bundle: .module)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }

            Text(verbatim: proposal.mailbox.name)
                .brevFont(.callout)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textPrimary.color)

            Text(verbatim: proposal.humanSummary)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: BrevSpacing.sm) {
                Button(String(localized: "Cancel", bundle: .module), action: onCancel)
                    .buttonStyle(.bordered)
                Spacer()
                Button(String(localized: "Create View", bundle: .module), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent.color)
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: BrevRadius.md).fill(theme.bgSecondary.color))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(theme.border.color, lineWidth: 0.5))
    }
}

/// Inline card turning extracted commitments into 1-click local follow-up reminders.
struct MailboxAgentCommitmentRemindersCard: View {
    @Environment(\.brevTheme) private var theme

    let commitments: [ExtractedCommitment]
    let providerLabel: String?
    let onRemind: (ExtractedCommitment) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack {
                Text("Suggested follow-up reminders", bundle: .module)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
                Button(String(localized: "Dismiss", bundle: .module), action: onDismiss)
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.textSecondary.color)
            }

            ForEach(commitments) { item in
                HStack(alignment: .top, spacing: BrevSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.summary)
                            .brevFont(.callout)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                        if !item.counterpartName.isEmpty {
                            Text(verbatim: item.counterpartName)
                                .brevFont(.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    Spacer(minLength: BrevSpacing.xs)
                    Button(String(localized: "Remind me", bundle: .module)) {
                        onRemind(item)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: BrevRadius.md).fill(theme.bgSecondary.color))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(theme.border.color, lineWidth: 0.5))
    }
}

/// Inline approval card for reversibly filing detected receipts into a target folder.
struct MailboxAgentReceiptFilingReviewCard: View {
    @Environment(\.brevTheme) private var theme

    let proposal: ReceiptFilingProposal
    let providerLabel: String?
    let isExecuting: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if let providerLabel {
                Text(verbatim: providerLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }

            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "doc.text.magnifyingglass")
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
                Text(
                    String(
                        format: String(localized: "File %lld receipts to %@?", bundle: .module),
                        Int64(proposal.items.count),
                        proposal.targetFolder.name
                    )
                )
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            }

            Text(
                "Moves receipts to Archive. Undo is available after confirmation when supported by your provider.",
                bundle: .module
            )
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)

            HStack(spacing: BrevSpacing.sm) {
                Button(String(localized: "Cancel", bundle: .module), action: onCancel)
                    .buttonStyle(.bordered)
                    .disabled(isExecuting)
                Spacer()
                Button(String(localized: "File Receipts", bundle: .module), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent.color)
                    .disabled(isExecuting)
            }
        }
        .padding(BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: BrevRadius.md).fill(theme.bgSecondary.color))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(theme.border.color, lineWidth: 0.5))
    }
}
