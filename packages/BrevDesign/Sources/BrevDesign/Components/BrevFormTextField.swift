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

#if os(iOS)
import SwiftUI

/// A text field in a form on iPhone and iPad, where the placeholder says what belongs in it.
///
/// The placeholder has the theme's colour for it. The system's own is too faint on several themes. On the Mac,
/// ``BrevTextField`` does the same in a dialog.
public struct BrevFormTextField: View {
    @Environment(\.brevTheme) private var theme

    private let placeholder: String
    private let name: String
    private let axis: Axis
    private let isSecure: Bool
    @Binding private var text: String

    /// Creates a field from already-localized text.
    /// - Parameters:
    ///   - placeholder: What an empty field shows.
    ///   - text: What is typed.
    ///   - name: The field's name for VoiceOver, when the placeholder isn't one.
    ///   - axis: `.vertical` lets the field grow with its text.
    ///   - isSecure: Hides what is typed, for passwords and tokens.
    public init(
        _ placeholder: String, text: Binding<String>, name: String? = nil, axis: Axis = .horizontal,
        isSecure: Bool = false
    ) {
        self.placeholder = placeholder
        self.name = name ?? placeholder
        self.axis = axis
        self.isSecure = isSecure
        _text = text
    }

    public var body: some View {
        field
            .foregroundStyle(theme.textPrimary.color)
            // The title of a field with a placeholder is never read aloud.
            .accessibilityLabel(Text(verbatim: name))
    }

    @ViewBuilder
    private var field: some View {
        let prompt = Text(verbatim: placeholder).foregroundStyle(theme.placeholderText.color)
        if isSecure {
            SecureField(name, text: $text, prompt: prompt)
        } else {
            TextField(name, text: $text, prompt: prompt, axis: axis)
        }
    }
}
#endif
