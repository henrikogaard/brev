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
import SwiftUI

/// Asks before AI is turned on from where someone wants to use it, rather than in Settings.
struct AIConsentAlert: ViewModifier {
    @AppStorage(AIWriterSettings.Key.isEnabled) private var isEnabled = false
    @AppStorage(AIWriterSettings.Key.consentGiven) private var isConsentGiven = false
    @Binding var isPresented: Bool
    /// The assistant that would get the text.
    let assistant: (any AIBackend)?

    func body(content: Content) -> some View {
        content.alert(String(localized: "Turn on AI?", bundle: .module), isPresented: $isPresented) {
            Button(String(localized: "Turn On", bundle: .module)) {
                isConsentGiven = true
                isEnabled = true
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(Self.message(for: assistant))
        }
    }

    /// Says where the text goes. Brev can't promise what a company does with it afterwards.
    static func message(for assistant: (any AIBackend)?) -> String {
        let use = if let assistant, !assistant.isOnDeviceZeroNetwork {
            String(
                localized: "When you ask for help, Brev sends the text it needs to \(assistant.displayName).",
                bundle: .module
            )
        } else {
            String(localized: "Brev helps when you ask for it, and the text stays on this device.", bundle: .module)
        }
        return [use, String(localized: "You can turn AI off at any time in Settings → AI.", bundle: .module)]
            .joined(separator: " ")
    }
}
