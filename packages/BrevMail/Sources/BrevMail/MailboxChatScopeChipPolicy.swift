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

enum MailboxChatScopeChipKind: String, Equatable, Sendable, CaseIterable {
    case sender
    case folder
    case account
    case thread
    case inbox

    var symbolName: String {
        switch self {
        case .sender: "person"
        case .folder: "folder"
        case .account: "tray.full"
        case .thread: "bubble.left.and.bubble.right"
        case .inbox: "tray"
        }
    }
}

struct MailboxChatScopeChip: Equatable, Identifiable, Sendable {
    var id: MailboxChatScopeChipKind { kind }

    let kind: MailboxChatScopeChipKind
    let title: String
    let accessibilityLabel: String
    let isEnabled: Bool
    let isSelected: Bool
}

/// Builds the mailbox chat scope chip row for the current scope.
enum MailboxChatScopeChipPolicy {
    static func chips(
        context: MailboxChatScopeContext,
        selected: MailboxChatScopeChipKind
    ) -> [MailboxChatScopeChip] {
        MailboxChatScopeChipKind.allCases.map { kind in
            MailboxChatScopeChip(
                kind: kind,
                title: context.chipShortTitle(for: kind),
                accessibilityLabel: context.chipAccessibilityLabel(for: kind),
                isEnabled: context.isChipEnabled(kind),
                isSelected: selected == kind
            )
        }
    }
}

extension MailboxChatScopeContext {
    func promptScope(
        selected: MailboxChatScopeChipKind, onSelect: @escaping (MailboxChatScopeChipKind) -> Void
    ) -> AssistantPromptScope {
        let order: [MailboxChatScopeChipKind] = [.inbox, .thread, .sender, .folder, .account]
        let chips = MailboxChatScopeChipPolicy.chips(context: self, selected: selected)
        let choices = order.compactMap { kind in chips.first { $0.kind == kind && $0.isEnabled } }
        // Without a menu there is nowhere else to see which mailbox is in scope.
        if selected == .account, choices.count == 1, choices.first?.kind == .account, let accountLabel {
            return AssistantPromptScope(title: accountLabel, systemImage: selected.symbolName)
        }
        return AssistantPromptScope(
            title: chipShortTitle(for: selected), systemImage: selected.symbolName,
            choices: choices, onSelect: onSelect
        )
    }
}

extension MailboxChatScope {
    var fieldPrompt: String {
        switch self {
        case .thread: String(localized: "Ask about this thread…", bundle: .module)
        case .sender: String(localized: "Ask about this sender…", bundle: .module)
        case .folder: String(localized: "Ask about this folder…", bundle: .module)
        case .account: String(localized: "askYourMail.prompt", defaultValue: "Ask about your mail…", bundle: .module)
        }
    }
}
