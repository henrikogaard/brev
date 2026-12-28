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

import SwiftUI

/// Opens the mailbox chat for the message in the reader.
///
/// One object per reader with the latest closure. A new closure in the environment on
/// every root body pass would invalidate the whole reader subtree each time, also when
/// the value is `Equatable`: SwiftUI compares raw bytes until it has prepared the type.
@MainActor
final class ReaderAskAIAction {
    private var handler: (@MainActor () -> Void)?

    func update(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    func perform() {
        handler?()
    }
}

private struct ReaderAskAIActionModifier: ViewModifier {
    let handler: @MainActor () -> Void
    @State private var action = ReaderAskAIAction()

    func body(content: Content) -> some View {
        action.update(handler)
        return content.environment(\.readerAskAIAction, action)
    }
}

extension View {
    /// Offers "Ask Brev" in the menu of the readers below.
    func readerAskAIAction(_ handler: @escaping @MainActor () -> Void) -> some View {
        modifier(ReaderAskAIActionModifier(handler: handler))
    }
}

private struct ReaderAskAIActionKey: EnvironmentKey {
    static let defaultValue: ReaderAskAIAction? = nil
}

private struct OpenReaderSenderKey: EnvironmentKey {
    static let defaultValue: OpenReaderSenderAction? = nil
}

/// The window owns this action, which is independent of the message being displayed.
struct OpenReaderSenderAction: Equatable {
    let perform: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    /// Opens sender details in the desktop window that owns this reader.
    var openReaderSender: OpenReaderSenderAction? {
        get { self[OpenReaderSenderKey.self] }
        set { self[OpenReaderSenderKey.self] = newValue }
    }

    /// The pushed iPhone reader offers it from its single ••• menu; `nil` hides the item.
    var readerAskAIAction: ReaderAskAIAction? {
        get { self[ReaderAskAIActionKey.self] }
        set { self[ReaderAskAIActionKey.self] = newValue }
    }
}

/// The ••• menu entry that hands the open message to the AI mailbox chat.
struct ReaderAskAIMenuButton: View {
    let action: ReaderAskAIAction

    var body: some View {
        Button(action: action.perform) {
            Label(
                String(localized: "Ask Brev", bundle: .module),
                systemImage: MailContextColumnVisibility.toolbarSymbolName
            )
        }
    }
}
