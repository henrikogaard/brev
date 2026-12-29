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
import SwiftUI

/// The question before you leave a mailing list, and the ways the sender offers. The reader and Subscriptions ask it
/// in the same words.
struct UnsubscribeQuestion: Equatable {
    /// One way to leave the list: what happens, and the button that starts it.
    struct Way: Equatable {
        let method: ListUnsubscribeMethod
        let message: String
        let buttonTitle: String

        init(_ method: ListUnsubscribeMethod) {
            self.method = method
            switch method {
            case .https(let url, _):
                // The page opens in the browser. Brev never calls it by itself (ADR-0006).
                message = String(
                    localized: "Brev opens \(url.host ?? url.absoluteString) in your browser. The site can see your IP address and when you visit.",
                    bundle: .module
                )
                buttonTitle = String(localized: "Open Page", bundle: .module)
            case .mailto(let url):
                let address = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? url.absoluteString
                message = String(
                    localized: "Brev opens a draft to \(address). Nothing is sent until you press Send.",
                    bundle: .module
                )
                buttonTitle = String(localized: "Write Email", bundle: .module)
            }
        }
    }

    let title: String
    /// In the order the sender prefers. The message of the question describes the first.
    let ways: [Way]

    /// Nil when the sender offers no way to leave.
    init?(senderName: String, options: ListUnsubscribeOptions?) {
        guard let options, !options.methods.isEmpty else { return nil }
        title = String(localized: "Unsubscribe from “\(senderName)”?", bundle: .module)
        ways = options.methods.map(Way.init)
    }
}

extension View {
    /// Asks before a mailing list is left.
    /// - Parameters:
    ///   - item: What the question is about. Any answer clears it.
    ///   - question: The words for the item.
    ///   - onConfirm: Runs with the item and the chosen way.
    func unsubscribeAlert<Item>(
        for item: Binding<Item?>,
        question: @escaping (Item) -> UnsubscribeQuestion?,
        onConfirm: @escaping (Item, ListUnsubscribeMethod) -> Void
    ) -> some View {
        let asked = item.wrappedValue
        return alert(
            asked.flatMap(question)?.title ?? "",
            isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } }),
            presenting: asked
        ) { asked in
            ForEach(Array((question(asked)?.ways ?? []).enumerated()), id: \.offset) { _, way in
                Button(way.buttonTitle) { onConfirm(asked, way.method) }
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { asked in
            Text(verbatim: question(asked)?.ways.first?.message ?? "")
        }
    }
}
