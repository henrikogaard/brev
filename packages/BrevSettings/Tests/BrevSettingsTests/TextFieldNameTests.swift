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

#if os(macOS)
import AppKit
import BrevDesign
@testable import BrevSettings
import SwiftUI
import Testing

/// What VoiceOver calls a text field.
@MainActor
struct TextFieldNameTests {
    @Test("a field is called by its title and not by the example in it")
    func usesTitle() async throws {
        let fields = VStack {
            BrevTextField("Command", text: .constant(""), prompt: "my-agent")
            SettingsEditorTextField(label: "Arguments", text: .constant(""), prompt: "acp")
            BrevTextField("Contains", text: .constant("")).accessibilityLabel(Text(verbatim: "Value of condition 1"))
        }
        .frame(width: 300)
        try await LoadedSettingsImage.host(NSHostingController(rootView: fields), size: CGSize(width: 300, height: 200)) { view in
            for name in ["Command", "Arguments", "Value of condition 1"] {
                let isThere = try await LoadedSettingsImage.waits(for: name, in: view, limit: .seconds(5))
                #expect(isThere, "\(name)")
            }
            for text in ["my-agent", "acp", "Contains"] {
                let isThere = try await LoadedSettingsImage.waits(for: text, in: view, limit: .zero)
                #expect(!isThere, "\(text)")
            }
        }
    }
}
#endif
