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

import BrevAvatars
import BrevDesign
import BrevThemes
import SwiftUI

/// A question and everything that came of it.
struct AssistantExchange: Identifiable, Equatable {
    private static let preambleID = UUID()
    let id: UUID
    /// The service captions are indexed by turn, independent of scroll identity.
    let startIndex: Int
    var turns: [MailboxChatTurnKind]

    /// Splits a conversation so that every question starts a new exchange.
    static func split(_ turns: [MailboxChatTurnKind]) -> [Self] {
        turns.enumerated().reduce(into: []) { exchanges, item in
            if case .question(let question) = item.element {
                exchanges.append(Self(id: question.id, startIndex: item.offset, turns: [item.element]))
            } else if exchanges.isEmpty {
                exchanges.append(Self(id: preambleID, startIndex: item.offset, turns: [item.element]))
            } else {
                exchanges[exchanges.count - 1].turns.append(item.element)
            }
        }
    }

    /// What was asked, for asking it again.
    var question: String? {
        if case .question(let question)? = turns.first { return question.text }
        return nil
    }
}

/// The conversation with Ask Brev. The side column, the iPhone sheet and the full
/// page all show it, so questions, answers and proposals look the same everywhere.
struct AssistantTranscript: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ObservedObject var controller: MailboxChatController
    /// The service that gets the next question. It's named under the field, so the
    /// conversation only names another one.
    let currentService: String?
    var maxWidth: CGFloat = .infinity
    /// The name of a folder in the account, for a rule that moves mail.
    var folderName: (String) -> String? = { _ in nil }
    let onOpen: (AssistantConversationCard) -> Void
    /// `nil` where the host can't write a reply.
    var onReply: ((AssistantConversationCard) -> Void)?
    /// Sends a question once more after it failed.
    let onAskAgain: (String) -> Void

    private static let edge = BrevSpacing.lg
    @State private var topExchange: UUID?

    var body: some View {
        let exchanges = AssistantExchange.split(controller.turns)
        let services = Self.serviceChanges(in: controller.turns, current: currentService)
        let key = controller.conversationKey
        GeometryReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: BrevSpacing.xl) {
                    ForEach(exchanges) { exchange in
                        let isLatest = exchange.id == exchanges.last?.id
                        exchangeView(exchange, services: services, isLatest: isLatest)
                            // The latest question can always scroll to the top, and
                            // its answer grows in the space below it.
                            .frame(
                                maxWidth: .infinity,
                                minHeight: isLatest ? max(0, proxy.size.height - 2 * Self.edge) : 0,
                                alignment: .topLeading
                            )
                            .id(exchange.id)
                    }
                }
                .scrollTargetLayout()
                .frame(maxWidth: maxWidth, alignment: .leading)
                .padding(Self.edge)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
            #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
            #endif
                .scrollPosition(id: $topExchange, anchor: .top)
                .onChange(of: key, initial: true) { _, newKey in
                    if let newKey, let position = controller.readingPosition(for: newKey),
                       exchanges.contains(where: { $0.id == position }) {
                        topExchange = position
                    } else {
                        topExchange = exchanges.last?.id
                    }
                }
                .onChange(of: topExchange) { _, position in
                    guard let key, let position else { return }
                    controller.setReadingPosition(position, for: key)
                }
                .onChange(of: controller.lastSubmittedQuestionID) { _, latest in
                    guard let latest else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { topExchange = latest }
                }
        }
        .id(key)
    }

    private func exchangeView(_ exchange: AssistantExchange, services: [Int: String], isLatest: Bool) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            ForEach(Array(exchange.turns.enumerated()), id: \.offset) { offset, turn in
                if let service = services[exchange.startIndex + offset] {
                    AssistantCaption(text: service)
                }
                AssistantTurnView(
                    turn: turn,
                    controller: controller,
                    folderName: folderName,
                    onOpen: onOpen,
                    onReply: onReply,
                    onAskAgain: isLatest && offset == exchange.turns.count - 1
                        ? exchange.question.map { question in { onAskAgain(question) } }
                        : nil
                )
            }
            if isLatest, controller.isSending, exchange.turns.last?.isStreaming != true {
                AssistantProgressRow(status: nil)
            }
        }
    }

    /// Which turns came from another service than the one before them.
    static func serviceChanges(in turns: [MailboxChatTurnKind], current: String?) -> [Int: String] {
        var previous = current
        var changes: [Int: String] = [:]
        for (index, turn) in turns.enumerated() {
            guard let label = turn.providerLabel else { continue }
            if previous != label { changes[index] = label }
            previous = label
        }
        return changes
    }
}

extension MailboxChatTurnKind {
    /// Where the turn's text was made. A question has none.
    var providerLabel: String? {
        switch self {
        case .question: nil
        case .streaming(_, _, let label),
             .answer(_, _, let label),
             .clarification(_, let label),
             .error(_, let label),
             .actionReview(_, let label),
             .cleanupReview(_, let label),
             .memoryReview(_, let label),
             .memorySaved(_, _, let label),
             .draftReview(_, let label),
             .ruleReview(_, let label),
             .smartMailboxReview(_, let label),
             .commitmentReminders(_, let label),
             .receiptFilingReview(_, _, let label): label
        }
    }

    var isStreaming: Bool {
        if case .streaming = self { return true }
        return false
    }
}

/// Observing only here keeps token paints from rebuilding every completed exchange.
private struct AssistantStreamingTurn: View {
    @Environment(\.brevTheme) private var theme
    @ObservedObject var transcript: MailboxChatTranscript

    var body: some View {
        if case .streaming(let text, let status, _)? = transcript.turns.last(where: \.isStreaming) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                if !text.isEmpty {
                    // Render partial Markdown as inert text once per coalesced paint.
                    Text(verbatim: text)
                        .brevFont(.body, desktopSize: 14)
                        .lineSpacing(4)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                AssistantProgressRow(status: status)
            }
        }
    }
}

/// One turn: a question, an answer with its messages, or something to approve.
private struct AssistantTurnView: View {
    @Environment(\.brevTheme) private var theme

    let turn: MailboxChatTurnKind
    let controller: MailboxChatController
    let folderName: (String) -> String?
    let onOpen: (AssistantConversationCard) -> Void
    let onReply: ((AssistantConversationCard) -> Void)?
    let onAskAgain: (() -> Void)?

    var body: some View {
        switch turn {
        case .question(let prompt):
            question(prompt.text)
        case .streaming:
            AssistantStreamingTurn(transcript: controller.transcript)
        case .answer(let text, let citations, _):
            answer(text, presentation: AssistantAnswerCardsBuilder.build(citations: citations))
        case .clarification(let text, _):
            AssistantAnswerText(text: text).equatable()
        case .error(let text, _):
            BrevInlineStatus(
                message: text,
                tone: .danger,
                actionTitle: onAskAgain == nil ? nil : String(localized: "Try Again", bundle: .module),
                onAction: onAskAgain,
                lineLimit: nil
            )
            .brevInlineStatusPlacement(.form)
        case .actionReview(let plan, _):
            MailboxAgentActionReviewCard(
                plan: plan,
                typedPhrase: typedPhrase(for: plan.id),
                isConfirming: controller.confirmingPlanID == plan.id,
                isDisabled: controller.isSending,
                onConfirm: { phrase in
                    controller.actionConfirmations[plan.id] = nil
                    Task { await controller.confirmAction(planID: plan.id, phrase: phrase) }
                },
                onCancel: { controller.cancelActionReview(planID: plan.id) }
            )
        case .cleanupReview(let plan, _):
            MailboxAgentCleanupReviewCard(
                plan: plan,
                typedPhrase: typedPhrase(for: plan.id),
                isConfirming: controller.confirmingPlanID == plan.id,
                isDisabled: controller.isSending,
                onConfirm: { alsoBlock, phrase in
                    controller.actionConfirmations[plan.id] = nil
                    Task {
                        await controller.confirmCleanup(
                            plan: plan, alsoBlockSender: alsoBlock, confirmationPhrase: phrase
                        )
                    }
                },
                onCancel: { controller.cancelCleanup(id: plan.id) }
            )
            // The block switch belongs to this plan, not to its place in the list.
            .id(plan.id)
        case .memoryReview(let proposal, _):
            MailboxAgentMemoryReviewCard(
                proposal: proposal,
                onApprove: { Task { await controller.approveMemory(proposal) } },
                onDismiss: { controller.dismissMemoryProposal(id: proposal.id) }
            )
        case .memorySaved(let entry, let receiptID, _):
            BrevInlineStatus(
                message: String(localized: "Remembered: \(entry.fact)", bundle: .module),
                tone: .success,
                actionTitle: String(localized: "Undo", bundle: .module),
                onAction: { Task { await controller.undoSavedMemory(receiptID: receiptID) } },
                lineLimit: nil
            )
            .brevInlineStatusPlacement(.form)
        case .draftReview(let proposal, _):
            MailboxAgentDraftReviewCard(
                proposal: proposal,
                isSaving: controller.confirmingPlanID == proposal.id,
                onSave: { Task { await controller.saveDraftProposal(proposal) } },
                onCancel: { controller.cancelDraftProposal(id: proposal.id) }
            )
        case .ruleReview(let proposal, _):
            MailboxAgentRuleReviewCard(
                proposal: proposal,
                folderName: folderName,
                onConfirm: { controller.confirmRuleProposal(proposal) },
                onCancel: { controller.cancelRuleProposal(id: proposal.id) }
            )
        case .smartMailboxReview(let proposal, _):
            MailboxAgentSmartMailboxReviewCard(
                proposal: proposal,
                onConfirm: { controller.confirmSmartMailboxProposal(proposal) },
                onCancel: { controller.cancelSmartMailboxProposal(id: proposal.id) }
            )
        case .commitmentReminders(let items, _):
            MailboxAgentCommitmentRemindersCard(
                commitments: items,
                onRemind: { controller.saveCommitmentReminder($0) },
                onDismiss: { controller.dismissCommitmentReminders() }
            )
        case .receiptFilingReview(let proposal, let accountID, _):
            MailboxAgentReceiptFilingReviewCard(
                proposal: proposal,
                isExecuting: controller.isSending,
                onConfirm: { Task { await controller.confirmReceiptFiling(proposal, accountID: accountID) } },
                onCancel: { controller.cancelReceiptFiling(proposal) }
            )
        }
    }

    private func typedPhrase(for planID: UUID) -> Binding<String> {
        Binding(
            get: { controller.actionConfirmations[planID, default: ""] },
            set: { controller.actionConfirmations[planID] = $0 }
        )
    }

    private func question(_ text: String) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: BrevSpacing.xxl)
            Text(verbatim: text)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.sm)
                .background(
                    theme.selection.color,
                    in: RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
                )
                .accessibilityLabel(Text("You asked: \(text)", bundle: .module))
        }
    }

    private func answer(_ text: String, presentation: AssistantAnswerPresentation) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            AssistantAnswerText(text: text).equatable()
            if !presentation.sections.isEmpty {
                AssistantSourceList(presentation: presentation, onOpen: onOpen)
            }
            let actions = presentation.actionChips.filter { action in
                if case .reply = action { return onReply != nil }
                return true
            }
            if !actions.isEmpty {
                FlowLayout(spacing: BrevSpacing.sm) {
                    ForEach(actions) { action in
                        BrevButton(verbatim: action.title, style: .secondary, size: .compact) { perform(action) }
                    }
                }
            }
        }
    }

    private func perform(_ action: AssistantAnswerActionChip) {
        switch action {
        case .reply(_, let card):
            onReply?(card)
        case .archiveUpdates(_, let cards):
            controller.stageArchiveCards(cards)
        }
    }
}

/// The messages an answer comes from. The first few are enough to check it; the
/// rest are one press away.
private struct AssistantSourceList: View {
    @Environment(\.brevTheme) private var theme

    let presentation: AssistantAnswerPresentation
    let onOpen: (AssistantConversationCard) -> Void

    @State private var showsAll = false

    static let visibleRows = 4

    var body: some View {
        let total = presentation.sections.reduce(0) { $0 + $1.cards.count }
        let sections = showsAll || total <= Self.visibleRows + 1
            ? presentation.sections
            : AssistantAnswerPresentation.first(Self.visibleRows, of: presentation.sections)
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    if presentation.showsHeadings {
                        Text(verbatim: section.kind.title)
                            .brevFont(.callout)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textSecondary.color)
                            .accessibilityAddTraits(.isHeader)
                    }
                    VStack(spacing: 0) {
                        ForEach(section.cards) { card in
                            if card.id != section.cards.first?.id {
                                BrevDivider().padding(.leading, BrevSpacing.md)
                            }
                            AssistantSourceRow(card: card) { onOpen(card) }
                        }
                    }
                    .assistantSurface()
                }
            }
            if !showsAll, total > Self.visibleRows + 1 {
                BrevButton(
                    verbatim: String(localized: "Show All \(total) Messages", bundle: .module),
                    style: .tertiary,
                    size: .compact
                ) { showsAll = true }
            }
        }
    }
}

extension AssistantAnswerPresentation {
    /// The first rows across the groups, in order. A group without any falls away.
    static func first(_ limit: Int, of sections: [AssistantAnswerSection]) -> [AssistantAnswerSection] {
        var left = limit
        return sections.compactMap { section in
            guard left > 0 else { return nil }
            let cards = Array(section.cards.prefix(left))
            left -= cards.count
            return AssistantAnswerSection(kind: section.kind, cards: cards)
        }
    }
}

private struct AssistantSourceRow: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 26
    @State private var isHovered = false

    let card: AssistantConversationCard
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: BrevSpacing.sm) {
                BrevAvatarView(email: card.senderEmail, displayName: card.senderName, size: avatarSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                        Text(verbatim: card.senderName)
                            .brevFont(.callout)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if card.citation.isFlagged {
                            Image(systemName: "flag.fill")
                                .imageScale(.small)
                                .foregroundStyle(theme.warning.color)
                                .accessibilityLabel(Text("Flagged", bundle: .module))
                        }
                        Text(verbatim: card.date.formatted(.dateTime.day().month(.abbreviated).locale(locale)))
                            .foregroundStyle(theme.textSecondary.color)
                            .monospacedDigit()
                            .layoutPriority(1)
                    }
                    .brevFont(.caption)
                    Text(verbatim: card.subject)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    if !card.snippet.isEmpty {
                        Text(verbatim: card.snippet)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.textPrimary.color.opacity(isHovered ? MailContextSeparator.rowHoverOpacity : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityHint(String(localized: "Opens this message.", bundle: .module))
    }
}

/// An answer's words. Bold text and lists that a service writes as Markdown are
/// drawn as such; see ``AssistantAnswerFormatter`` for links.
struct AssistantAnswerText: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text }

    @Environment(\.brevTheme) private var theme

    let text: String

    var body: some View {
        Text(AssistantAnswerFormatter.attributed(text))
            .brevFont(.body, desktopSize: 14)
            .lineSpacing(4)
            .foregroundStyle(theme.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Turns an answer's Markdown into plain formatted text.
///
/// Nothing in it can be pressed. An answer repeats what messages say, so a link
/// could come from a sender nobody trusts and hide its address behind other words.
enum AssistantAnswerFormatter {
    static func attributed(_ text: String) -> AttributedString {
        let prepared = text.components(separatedBy: "\n").map(line).joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var result = try? AttributedString(markdown: prepared, options: options) else {
            return AttributedString(text)
        }
        // By link, because one that is partly bold is several runs.
        let links = result.runs[\.link].compactMap { link, range in link.map { (range, $0) } }
        for (range, link) in links.reversed() {
            let title = String(result[range].characters)
            result[range].link = nil
            // The address in full where the text named something else.
            if title != link.absoluteString, "mailto:" + title != link.absoluteString {
                result.insert(AttributedString(" (\(link.absoluteString))"), at: range.upperBound)
            }
        }
        return result
    }

    /// Bullets and headings, which the inline parser leaves as signs.
    private static func line(_ line: String) -> String {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line.dropFirst(indent.count)
        for bullet in ["- ", "* ", "+ "] where rest.hasPrefix(bullet) {
            return indent + "• " + rest.dropFirst(bullet.count)
        }
        let marks = rest.prefix { $0 == "#" }
        if (1 ... 6).contains(marks.count), rest.dropFirst(marks.count).hasPrefix(" ") {
            let title = rest.dropFirst(marks.count + 1).trimmingCharacters(in: .whitespaces)
            return title.isEmpty || title.contains("**") ? title : "**\(title)**"
        }
        return line
    }
}

/// What Brev is doing right now, in a few words.
struct AssistantProgressRow: View {
    @Environment(\.brevTheme) private var theme

    let status: String?

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            ProgressView().controlSize(.small)
            Text(verbatim: status ?? String(localized: "Looking through your mail…", bundle: .module))
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Small quiet text, for the service a text was sent to.
struct AssistantCaption: View {
    @Environment(\.brevTheme) private var theme

    let text: String

    var body: some View {
        Text(verbatim: text)
            .brevFont(.caption)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
