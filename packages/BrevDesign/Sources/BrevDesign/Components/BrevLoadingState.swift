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

/// Fills a page or a dialog while its content is on the way: a small spinner,
/// or a bar when it is known how much is done, over one line that says what is
/// loading. Rows and buttons use a small `ProgressView` of their own.
public struct BrevLoadingState: View {
    @Environment(\.brevTheme) private var theme

    private let title: String
    private let value: Double?

    /// Creates the state from already-localized text.
    /// - Parameters:
    ///   - title: What is loading, for example "Loading contacts…".
    ///   - value: How much is done, from 0 to 1, when that is known.
    public init(_ title: String, value: Double? = nil) {
        self.title = title
        self.value = value
    }

    public var body: some View {
        VStack(spacing: BrevSpacing.sm) {
            if let value {
                ProgressView(value: value).frame(maxWidth: 240)
            } else {
                ProgressView()
                #if os(macOS)
                    .controlSize(.small)
                #endif
            }
            Text(verbatim: title)
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
        .padding(BrevSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
