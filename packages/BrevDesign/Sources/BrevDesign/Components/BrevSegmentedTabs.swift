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

#if os(macOS)
/// A joined control for changing the visible pane without changing a preference.
public struct BrevSegmentedTabs<Option: Identifiable & Equatable>: View {
    /// Settings has more horizontal room than the mail inspector's toolbar.
    public enum Style {
        case settings
        case inspector
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    private let label: String
    private let options: [Option]
    private let title: KeyPath<Option, String>
    @Binding private var selection: Option
    private let style: Style

    /// Creates tabs using the localized group name and each option's localized title.
    public init(
        label: String,
        options: [Option],
        title: KeyPath<Option, String>,
        selection: Binding<Option>,
        style: Style = .settings
    ) {
        self.label = label
        self.options = options
        self.title = title
        _selection = selection
        self.style = style
    }

    public var body: some View {
        let compact = style == .inspector
        let shape = RoundedRectangle(cornerRadius: compact ? 14 : BrevRadius.md, style: .continuous)
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    selection = option
                } label: {
                    Text(verbatim: option[keyPath: title])
                        .brevFont(.body, desktopSize: compact ? 13 : 14)
                        .fontWeight(.medium)
                        .foregroundStyle(isSelected ? theme.textPrimary.color : theme.textSecondary.color)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 12 : BrevSpacing.lg)
                        .frame(minWidth: compact ? nil : (options.count == 2 ? 132 : 82), minHeight: compact ? 27 : 30)
                        .background {
                            if isSelected {
                                shape.fill(theme.semanticAccent.color.opacity(
                                    BrevStateOpacity.selectedTabFill(
                                        mode: theme.mode,
                                        increasedContrast: contrast == .increased
                                    )
                                ))
                                if contrast == .increased {
                                    shape.strokeBorder(theme.textPrimary.color, lineWidth: 2)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background(shape.fill(theme.textPrimary.color.opacity(compact ? 0.035 : 0.08)))
        .overlay {
            shape.strokeBorder(contrast == .increased ? theme.controlBorder.color : BrevSeparator.color(for: theme))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
#endif
