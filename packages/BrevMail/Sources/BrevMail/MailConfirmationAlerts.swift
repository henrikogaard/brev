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

/// The questions before mail is deleted or a sender is blocked, worded the same
/// in every list and in the reader.
///
/// An alert, because these come from the keyboard, a menu or a swipe as often as
/// from a button. A question that belongs to one button or row is a
/// `confirmationDialog` on that control.
extension View {
    /// Asks before mail is deleted.
    /// - Parameters:
    ///   - isPresented: Whether the question is open. Any answer closes it.
    ///   - item: What is deleted. `onDelete` gets it back, because closing the
    ///     question clears the state behind it first.
    ///   - confirmation: Counts what happens to the item.
    ///   - onDelete: Runs when the answer is Delete.
    func deleteMailAlert<Item>(
        isPresented: Binding<Bool>,
        item: Item?,
        confirmation: @escaping (Item) -> MailDeleteConfirmation,
        onDelete: @escaping (Item) -> Void
    ) -> some View {
        alert(
            item.map { confirmation($0).question } ?? "",
            isPresented: isPresented,
            presenting: item
        ) { item in
            Button(String(localized: "Delete", bundle: .module), role: .destructive) { onDelete(item) }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { item in
            Text(verbatim: confirmation(item).message)
        }
    }

    /// Asks before all mail from an address is kept out of the inbox.
    /// - Parameters:
    ///   - isPresented: Whether the question is open. Any answer closes it.
    ///   - item: The message, or what stands for it. `onBlock` gets it back.
    ///   - address: The sender's address.
    ///   - onBlock: Runs when the answer is Block.
    func blockSenderAlert<Item>(
        isPresented: Binding<Bool>,
        item: Item?,
        address: (Item) -> String,
        onBlock: @escaping (Item) -> Void
    ) -> some View {
        alert(
            item.map { String(localized: "Block \(address($0))?", bundle: .module) } ?? "",
            isPresented: isPresented,
            presenting: item
        ) { item in
            Button(String(localized: "Block", bundle: .module), role: .destructive) { onBlock(item) }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { _ in
            Text("Future messages from this address won't reach your inbox.", bundle: .module)
        }
    }

    /// Asks before a message is sent that may lack a file or go outside the company.
    /// - Parameters:
    ///   - warning: What the question is about. Any answer clears it.
    ///   - onSend: Runs when the answer is Send Anyway.
    func sendAnywayAlert(
        warning: Binding<ComposeSendGuardWarning?>,
        onSend: @escaping () -> Void
    ) -> some View {
        alert(
            warning.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { warning.wrappedValue != nil },
                set: { if !$0 { warning.wrappedValue = nil } }
            ),
            presenting: warning.wrappedValue
        ) { _ in
            Button(String(localized: "Send Anyway", bundle: .module), action: onSend)
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { warning in
            Text(verbatim: warning.message)
        }
    }
}
