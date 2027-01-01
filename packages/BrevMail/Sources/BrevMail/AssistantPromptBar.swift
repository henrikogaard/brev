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
import BrevDesign
import BrevThemes
import SwiftUI

/// Which mail a question is about, and what else it can be about here.
struct AssistantPromptScope {
    /// Short name on the button, for example the sender or the folder.
    let title: String
    let systemImage: String
    /// Empty where the page answers from one mailbox only.
    var choices: [MailboxChatScopeChip] = []
    var onSelect: (MailboxChatScopeChipKind) -> Void = { _ in }
}

/// Where a question goes when it is sent.
struct AssistantPromptService {
    /// For example “On this Mac” or “Sent to: OpenAI (api.openai.com)”.
    let label: String
    /// More than one gives the label a menu.
    var choices: [AIAssistantOption] = []
    var onSelect: ((AIAssistantChoice.Assistant) -> Void)?
}

/// Whether a press on Send may send (#294).
enum AssistantPromptSubmissionGate {
    enum Outcome: Equatable {
        case ignore
        case requestConsent
        case openSettings
        case send(String)
    }

    static func evaluate(
        prompt: String,
        isSending: Bool,
        disabledReason: MailboxChatDisabledReason?
    ) -> Outcome {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return .ignore }
        switch disabledReason?.step {
        case .chooseService: return .openSettings
        case .turnOn: return .requestConsent
        case nil: return .send(trimmed)
        }
    }
}

/// The question field of Ask Brev, the same in the side column, on the full page
/// and on iPhone. Under the text are the mail it covers and the Send button, and
/// under the field the service that gets it.
struct AssistantPromptBar: View {
    @Environment(\.brevTheme) private var theme

    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    let prompt: String
    let scope: AssistantPromptScope?
    /// `nil` where attachments can't be read.
    let includesAttachments: Binding<Bool>?
    let service: AssistantPromptService?
    let isWorking: Bool
    let onSend: () -> Void
    let onStop: () -> Void
    /// `nil` while there is nothing to clear.
    let onStartOver: (() -> Void)?
    var savesHistory: Binding<Bool>?
    @State private var confirmHistoryRemoval = false

    private var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if let scope { conversationPicker(scope) }
            field
            footnote
        }
        .confirmationDialog(
            Text("Stop saving chats on this device?", bundle: .module),
            isPresented: $confirmHistoryRemoval, titleVisibility: .visible
        ) {
            Button(role: .destructive) { savesHistory?.wrappedValue = false } label: {
                Text("Remove Saved Chats", bundle: .module)
            }
        } message: {
            Text("This removes saved chats for all accounts on this device. Current chats stay open until you quit Brev.",
                 bundle: .module)
        }
    }

    /// Keep the frequent choices in reach. The field menu also offers other
    /// folders and the full account, and spells out the sender's address.
    @ViewBuilder private func conversationPicker(_ scope: AssistantPromptScope) -> some View {
        let choices = scope.choices.filter {
            $0.isEnabled && ($0.kind == .inbox || $0.kind == .thread || $0.kind == .sender)
        }
        if choices.count > 1, let selected = choices.first(where: \.isSelected) {
            BrevSegmentedControl(
                String(localized: "Search in", bundle: .module),
                selection: Binding(get: { selected.kind }, set: scope.onSelect),
                segments: choices.map { choice in
                    let title = choice.kind == .sender ? String(
                        localized: "chat.scope.sender",
                        defaultValue: "This sender",
                        bundle: .module
                    ) : choice.title
                    return BrevSegment(title, value: choice.kind)
                },
                size: .regular, expands: true
            )
        }
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
        return VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            TextField(text: $text, prompt: Text(verbatim: prompt).foregroundStyle(theme.placeholderText.color), axis: .vertical) {
                Text(verbatim: prompt)
            }
            .textFieldStyle(.plain)
            .labelsHidden()
            .accessibilityLabel(Text(verbatim: prompt))
            .lineLimit(1 ... 6)
            .brevFont(.body, desktopSize: 14)
            .foregroundStyle(theme.textPrimary.color)
            .focused(isFocused)
            #if os(macOS)
                // Return sends and Option-Return makes a new line, as in every chat on the Mac.
                .onSubmit(sendIfPossible)
            #endif
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    sendIfPossible()
                    return .handled
                }

            HStack(spacing: BrevSpacing.sm) {
                scopeControl
                if let includesAttachments {
                    AttachmentReadingToggle(isIncluded: includesAttachments)
                }
                Spacer(minLength: 0)
                sendButton
            }
        }
        .padding(.leading, BrevSpacing.md)
        .padding(.trailing, BrevSpacing.sm)
        .padding(.top, BrevSpacing.md)
        .padding(.bottom, BrevSpacing.sm)
        .background(theme.fieldFill.color, in: shape)
        .modifier(BrevFieldEdge(cornerRadius: BrevRadius.lg, isFocused: isFocused.wrappedValue))
        .contentShape(shape)
        .onTapGesture { isFocused.wrappedValue = true }
    }

    private func sendIfPossible() {
        guard !isEmpty, !isWorking else { return }
        onSend()
    }

    // MARK: - Which mail

    @ViewBuilder
    private var scopeControl: some View {
        if let scope {
            let choices = scope.choices.filter(\.isEnabled)
            if choices.count > 1 {
                Menu {
                    Picker(selection: Binding(
                        get: { choices.first(where: \.isSelected)?.kind ?? choices[0].kind },
                        set: scope.onSelect
                    )) {
                        ForEach(choices) { Text(verbatim: $0.accessibilityLabel).tag($0.kind) }
                    } label: {
                        Text("Search in", bundle: .module)
                    }
                    .pickerStyle(.inline)
                } label: {
                    AssistantPromptMenuLabel(title: scope.title, systemImage: scope.systemImage, showsMenu: true)
                }
                .assistantPromptMenu()
                .accessibilityLabel(Text("Search in \(scope.title)", bundle: .module))
            } else {
                AssistantPromptMenuLabel(title: scope.title, systemImage: scope.systemImage, showsMenu: false)
                    .accessibilityLabel(Text("Search in \(scope.title)", bundle: .module))
            }
        }
    }

    // MARK: - Send and stop

    private var sendButton: some View {
        let canPress = isWorking || !isEmpty
        return Button(action: isWorking ? onStop : sendIfPossible) {
            Image(systemName: isWorking ? "stop.fill" : "arrow.up")
                .font(.system(size: isWorking ? 10 : 13, weight: .bold))
                .foregroundStyle(canPress ? theme.onAccent.color : theme.textSecondary.color)
                .frame(width: Self.sendSize, height: Self.sendSize)
                .background(canPress ? theme.accent.color : theme.neutralFill(), in: Circle())
            #if os(iOS)
                .frame(minWidth: BrevHitTarget.minimum, minHeight: BrevHitTarget.minimum)
            #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canPress)
        .accessibilityLabel(sendLabel)
        .help(sendLabel)
    }

    private var sendLabel: String {
        isWorking ? String(localized: "Stop", bundle: .module) : String(localized: "Send", bundle: .module)
    }

    private static var sendSize: CGFloat {
        #if os(iOS)
        32
        #else
        26
        #endif
    }

    // MARK: - Under the field

    private var footnote: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            serviceControl
            Spacer(minLength: 0)
            if let savesHistory {
                Menu {
                    Toggle(isOn: Binding(
                        get: { savesHistory.wrappedValue },
                        set: { value in
                            if value { savesHistory.wrappedValue = true } else { confirmHistoryRemoval = true }
                        }
                    )) {
                        Text("Save chat history on this device", bundle: .module)
                    }
                } label: {
                    Image(systemName: savesHistory.wrappedValue ? "ellipsis.circle" : "clock.badge.xmark")
                        .imageScale(.large)
                    #if os(iOS)
                        .frame(minWidth: BrevHitTarget.minimum, minHeight: BrevHitTarget.minimum)
                    #else
                        .frame(width: 24, height: 24)
                    #endif
                        .contentShape(Rectangle())
                }
                .assistantPromptMenu()
                .accessibilityLabel(Text("Chat History", bundle: .module))
                .help(Text("Chat History", bundle: .module))
            }
            if let onStartOver {
                Button(action: onStartOver) {
                    Text("Start Over", bundle: .module)
                        .fontWeight(.medium)
                        .foregroundStyle(theme.semanticAccent.color)
                    #if os(iOS)
                        .frame(minHeight: BrevHitTarget.minimum)
                    #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(Text("Clears this conversation", bundle: .module))
            }
        }
        .brevFont(.caption)
        .foregroundStyle(theme.textSecondary.color)
        .padding(.horizontal, BrevSpacing.xs)
    }

    @ViewBuilder
    private var serviceControl: some View {
        if let service {
            if service.choices.count > 1, let onSelect = service.onSelect {
                Menu {
                    ForEach(service.choices) { choice in
                        Button {
                            onSelect(choice.assistant)
                        } label: {
                            if choice.label == service.label {
                                Label("\(choice.name) — \(choice.label)", systemImage: "checkmark")
                            } else {
                                Text(verbatim: "\(choice.name) — \(choice.label)")
                            }
                        }
                    }
                } label: {
                    AssistantPromptMenuLabel(title: service.label, systemImage: nil, showsMenu: true)
                }
                .assistantPromptMenu()
                .accessibilityHint(Text("Chooses another AI service", bundle: .module))
            } else {
                Text(verbatim: service.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Text with an optional symbol and a chevron, for the small menus of the field.
private struct AssistantPromptMenuLabel: View {
    @Environment(\.brevTheme) private var theme

    let title: String
    let systemImage: String?
    let showsMenu: Bool

    var body: some View {
        HStack(spacing: BrevSpacing.xs) {
            if let systemImage {
                Image(systemName: systemImage).imageScale(.small)
            }
            Text(verbatim: title)
                .lineLimit(1)
                .truncationMode(.middle)
            if showsMenu {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
        }
        .brevFont(.caption)
        .foregroundStyle(theme.textSecondary.color)
        #if os(iOS)
            .frame(minHeight: BrevHitTarget.minimum)
        #else
            .frame(minHeight: 22)
        #endif
            .contentShape(Rectangle())
    }
}

private extension View {
    /// Draws a menu as its label alone, in the theme's colours.
    func assistantPromptMenu() -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
    }
}

/// Lets the next question read attachments that are indexed on this device.
struct AttachmentReadingToggle: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var isIncluded: Bool

    var body: some View {
        Button {
            isIncluded.toggle()
        } label: {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "paperclip").imageScale(.small)
                Text("Attachments", bundle: .module)
            }
            .brevFont(.caption)
            .foregroundStyle(isIncluded ? theme.semanticAccent.color : theme.textSecondary.color)
            .padding(.horizontal, BrevSpacing.sm)
            .frame(minHeight: 22)
            .background {
                if isIncluded {
                    Capsule().fill(theme.semanticAccent.color.opacity(BrevStateOpacity.selectedTabFill(
                        mode: theme.mode,
                        increasedContrast: contrast == .increased
                    )))
                }
            }
            #if os(iOS)
            .frame(minHeight: BrevHitTarget.minimum)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(String(localized: "Read indexed attachment excerpts for the next question", bundle: .module))
        .accessibilityAddTraits(isIncluded ? [.isToggle, .isSelected] : .isToggle)
        .help(String(localized: "Read indexed attachment excerpts for the next question", bundle: .module))
    }
}

/// Example questions. A press puts one in the field; nothing is sent until Send.
struct AssistantSuggestionList: View {
    @Environment(\.brevTheme) private var theme

    let suggestions: [AssistantStarterPrompt]
    let onChoose: (AssistantStarterPrompt) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suggestions) { suggestion in
                AssistantLinkRow(icon: suggestion.icon, tint: nil, title: suggestion.title, detail: nil) {
                    onChoose(suggestion)
                }
                .accessibilityHint(Text("Puts the question in the field", bundle: .module))
            }
        }
    }
}

/// A symbol and one or two lines of text that lead somewhere: a suggestion or
/// something from today.
struct AssistantLinkRow: View {
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false

    let icon: String
    /// The colour of a warning. Everything else keeps the accent.
    let tint: Color?
    let title: String
    let detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.md) {
                Image(systemName: icon)
                    .foregroundStyle(tint ?? theme.semanticAccent.color)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .foregroundStyle(theme.textPrimary.color)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail, !detail.isEmpty {
                        Text(verbatim: detail)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .brevFont(.body)
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, BrevSpacing.sm)
            #if os(iOS)
                .frame(minHeight: BrevHitTarget.minimum)
            #endif
                .background(
                    theme.textPrimary.color.opacity(isHovered ? MailContextSeparator.rowHoverOpacity : 0),
                    in: RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
