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

import BrevThemes
import SwiftUI

/// What a page or list says when it has nothing to show: a symbol, a title, one
/// line that helps and, when something can change it, one button.
///
/// It fills the space it gets. Give it a minimum height where it replaces
/// content in the middle of a page.
public struct BrevEmptyState: View {
    @Environment(\.brevTheme) private var theme

    private let title: String
    private let message: String?
    private let systemImage: String
    private let actionTitle: String?
    private let actionSystemImage: String?
    private let onAction: (() -> Void)?

    /// Creates the state from already-localized text.
    /// - Parameters:
    ///   - title: What is missing or went wrong, in a few words.
    ///   - message: What fills the page, or the reason it is empty.
    ///   - systemImage: SF Symbol for the kind of content.
    ///   - actionTitle: Title of the one button. Left out without an action.
    ///   - actionSystemImage: Optional symbol on the button.
    ///   - onAction: Runs when the button is pressed.
    public init(
        title: String,
        message: String? = nil,
        systemImage: String,
        actionTitle: String? = nil,
        actionSystemImage: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actionTitle = actionTitle
        self.actionSystemImage = actionSystemImage
        self.onAction = onAction
    }

    public var body: some View {
        // The system's own layout, so the symbol grows with the text size.
        ContentUnavailableView {
            Label {
                Text(verbatim: title).foregroundStyle(theme.textPrimary.color)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(theme.textSecondary.color)
            }
        } description: {
            if let message, !message.isEmpty {
                Text(verbatim: message).foregroundStyle(theme.textSecondary.color)
            }
        } actions: {
            if let actionTitle, let onAction {
                BrevButton(
                    verbatim: actionTitle,
                    systemImage: actionSystemImage,
                    style: .secondary,
                    action: onAction
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
