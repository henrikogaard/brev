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
import SwiftUI

/// A group with buttons that act on it, such as a list the user adds to. They stand
/// below the card on macOS, and are the last rows on iPhone and iPad.
struct SettingsListGroup<Content: View, Actions: View>: View {
    private let title: String
    private let note: String
    private let subtitle: String
    private let content: Content
    private let actions: Actions

    /// Creates a group.
    /// - Parameters:
    ///   - title: The heading. Leave it out for the first group of a page, whose title says enough.
    ///   - note: A few words at the end of the heading on the Mac.
    ///   - subtitle: One short sentence below the rows, only when the rows need it.
    ///   - content: The rows.
    ///   - actions: The buttons, such as "New Rule…". One that deletes comes last, after a ``SettingsButtonSpacer``.
    init(
        title: String = "",
        note: String = "",
        subtitle: String = "",
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.note = note
        self.subtitle = subtitle
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        #if os(iOS)
        SettingsGroup(title: title, note: note, subtitle: subtitle) {
            content
            actions
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            SettingsGroup(title: title, note: note, subtitle: subtitle) { content }
            SettingsButtonRow { actions }
        }
        #endif
    }
}

/// Buttons that stand on their own, such as "Review Privacy Choices…": without a card
/// on macOS, and the rows of a section on iPhone and iPad.
struct SettingsActionGroup<Content: View>: View {
    /// One short sentence below the buttons on iPhone and iPad.
    var phoneNote = ""
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        SettingsGroup(subtitle: phoneNote) { content }
        #else
        SettingsButtonRow { content }
        #endif
    }
}

/// Keeps a button that deletes something away from the others, at the end of the row on macOS.
struct SettingsButtonSpacer: View {
    var body: some View {
        #if os(macOS)
        Spacer(minLength: BrevSpacing.sm)
        #endif
    }
}
