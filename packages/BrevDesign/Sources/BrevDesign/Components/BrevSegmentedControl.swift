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

/// One choice in a ``BrevSegmentedControl``.
public struct BrevSegment<Value: Hashable>: Identifiable {
    /// Already-localized title.
    public let title: String
    /// What choosing the segment selects.
    public let value: Value

    /// The value identifies the segment.
    public var id: Value { value }

    /// Creates a choice.
    public init(_ title: String, value: Value) {
        self.title = title
        self.value = value
    }
}

/// The one control for choosing between two to five short options that are all
/// visible at once.
///
/// macOS draws it in the theme's own tones, because the system control fills
/// the chosen segment with the accent and looks like a main button in a theme
/// with a dark accent. iOS uses the system control, and a menu at accessibility
/// sizes, where the labels no longer fit side by side.
public struct BrevSegmentedControl<Value: Hashable>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let label: String
    private let segments: [BrevSegment<Value>]
    private let expands: Bool
    @Binding private var selection: Value

    /// Creates the control.
    /// - Parameters:
    ///   - label: Already-localized name of what is chosen, for VoiceOver.
    ///   - selection: The chosen value.
    ///   - segments: The options in the order they are shown.
    ///   - expands: Shares the full width between the segments. iOS always does.
    public init(
        _ label: String,
        selection: Binding<Value>,
        segments: [BrevSegment<Value>],
        expands: Bool = false
    ) {
        self.label = label
        self.segments = segments
        self.expands = expands
        _selection = selection
    }

    public var body: some View {
        #if os(macOS)
        BrevJoinedSegments(
            label: label,
            segments: segments,
            selection: $selection,
            metrics: .init(expands: expands)
        )
        #else
        if dynamicTypeSize.isAccessibilitySize {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented)
        }
        #endif
    }

    #if os(iOS)
    private var picker: some View {
        Picker(label, selection: $selection) {
            ForEach(segments) { segment in
                Text(verbatim: segment.title).tag(segment.value)
            }
        }
        .labelsHidden()
    }
    #endif
}

#if os(macOS)
/// Joined tabs for changing the visible pane without changing a preference.
public struct BrevSegmentedTabs<Option: Identifiable & Equatable>: View {
    /// Settings has more horizontal room than the mail inspector's toolbar.
    public enum Style {
        case settings
        case inspector
    }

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
        BrevJoinedSegments(
            label: label,
            segments: options.map { BrevSegment($0[keyPath: title], value: $0.id) },
            selection: Binding(
                get: { selection.id },
                set: { id in
                    guard let option = options.first(where: { $0.id == id }) else { return }
                    selection = option
                }
            ),
            metrics: style == .inspector
                ? .inspector
                : .init(minWidth: options.count == 2 ? 132 : 82, fontSize: 14, height: 30)
        )
    }
}

/// The joined shape behind both the control and the tabs.
private struct BrevJoinedSegments<Value: Hashable>: View {
    struct Metrics {
        var minWidth: CGFloat?
        var expands = false
        var fontSize: CGFloat = 13
        var padding: CGFloat = BrevSpacing.lg
        var height: CGFloat = 28
        var cornerRadius: CGFloat = BrevRadius.md
        var trackOpacity = 0.08

        /// The mail inspector's narrow toolbar.
        static var inspector: Metrics {
            Metrics(padding: BrevSpacing.md, height: 27, cornerRadius: 14, trackOpacity: 0.035)
        }
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled
    let label: String
    let segments: [BrevSegment<Value>]
    @Binding var selection: Value
    let metrics: Metrics

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
        HStack(spacing: 0) {
            ForEach(segments) { segment in
                let isSelected = selection == segment.value
                Button {
                    selection = segment.value
                } label: {
                    Text(verbatim: segment.title)
                        .brevFont(.body, desktopSize: metrics.fontSize)
                        .fontWeight(.medium)
                        .foregroundStyle(isSelected ? theme.textPrimary.color : theme.textSecondary.color)
                        .lineLimit(1)
                        .padding(.horizontal, metrics.expands ? BrevSpacing.xs : metrics.padding)
                        .frame(
                            minWidth: metrics.minWidth,
                            maxWidth: metrics.expands ? .infinity : nil,
                            minHeight: metrics.height
                        )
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
        .background(shape.fill(theme.textPrimary.color.opacity(metrics.trackOpacity)))
        .overlay {
            shape.strokeBorder(contrast == .increased ? theme.controlBorder.color : BrevSeparator.color(for: theme))
                .allowsHitTesting(false)
        }
        .brevDisabledFade(!isEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
#endif
