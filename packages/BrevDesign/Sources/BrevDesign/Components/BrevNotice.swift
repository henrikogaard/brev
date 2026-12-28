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

/// Something to know between other content, with room for more than ``BrevInlineStatus``: a symbol of its own, a second
/// line and any buttons. Both have the same shape, so they can stand in one column.
public struct BrevNotice<Actions: View>: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize

    private let title: String
    private let detail: String?
    private let systemImage: String?
    private let tone: BrevInlineStatusTone
    private let isBusy: Bool
    private let progress: Double?
    private let actions: Actions

    /// Creates a notice with buttons.
    /// - Parameters:
    ///   - title: Already-localized text that says what there is to know.
    ///   - detail: Already-localized second line that says what it means.
    ///   - systemImage: A symbol that says what the notice is about. The tone brings one otherwise.
    ///   - tone: Information stays neutral. Only something that went right or wrong gets a colour.
    ///   - isBusy: Shows a spinner instead of the symbol while something is still going on.
    ///   - progress: How much is done, from 0 to 1, drawn as a line under the text.
    ///   - actions: Compact buttons. They stand after the text when there is room, and under it otherwise.
    public init(
        _ title: String,
        detail: String? = nil,
        systemImage: String? = nil,
        tone: BrevInlineStatusTone = .info,
        isBusy: Bool = false,
        progress: Double? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.tone = tone
        self.isBusy = isBusy
        self.progress = progress
        self.actions = actions()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            symbol
            if Actions.self == EmptyView.self {
                texts
            } else if typeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.md) {
                        texts.frame(minWidth: 160, idealWidth: 220)
                        HStack(spacing: BrevSpacing.sm) { actions }.fixedSize()
                    }
                    stacked
                }
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, 10)
        .background(shape.fill(tone.formFill(in: theme)))
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(tone.color(in: theme), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var symbol: some View {
        if isBusy {
            // As wide as a symbol, and in the middle of the first line of text.
            BrevStatusSymbol(name: tone.symbolName, color: .clear)
                .overlay { ProgressView().controlSize(.small) }
        } else {
            BrevStatusSymbol(
                name: systemImage ?? tone.symbolName,
                color: tone == .info ? theme.textSecondary.color : tone.color(in: theme)
            )
        }
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: title)
                .foregroundStyle(theme.textPrimary.color)
            if let detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let progress {
                ProgressView(value: min(max(progress, 0), 1))
                    .tint(theme.accent.color)
                    .padding(.vertical, BrevSpacing.xs)
            }
        }
        .brevFont(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            texts
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) { actions }
            } else {
                HStack(spacing: BrevSpacing.sm) { actions }
            }
        }
    }
}

public extension BrevNotice where Actions == EmptyView {
    /// Creates a notice that only tells.
    init(
        _ title: String,
        detail: String? = nil,
        systemImage: String? = nil,
        tone: BrevInlineStatusTone = .info,
        isBusy: Bool = false,
        progress: Double? = nil
    ) {
        self.init(
            title, detail: detail, systemImage: systemImage, tone: tone, isBusy: isBusy, progress: progress
        ) { EmptyView() }
    }
}
