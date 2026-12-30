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
/// macOS draws the system's shape in the theme's own tones, because the system
/// control can fill the chosen segment with the accent, which looks like a main
/// button in a theme with a dark accent. iOS uses the system control, and a menu at accessibility
/// sizes, where the labels no longer fit side by side.
public struct BrevSegmentedControl<Value: Hashable>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let label: String
    private let segments: [BrevSegment<Value>]
    private let size: BrevButtonSize
    private let expands: Bool
    @Binding private var selection: Value

    /// Creates the control.
    /// - Parameters:
    ///   - label: Already-localized name of what is chosen, for VoiceOver.
    ///   - selection: The chosen value.
    ///   - segments: The options in the order they are shown.
    ///   - size: As tall as a button of the same size on the Mac. iOS has one size.
    ///   - expands: Shares the full width between the segments. iOS always does.
    public init(
        _ label: String,
        selection: Binding<Value>,
        segments: [BrevSegment<Value>],
        size: BrevButtonSize = .regular,
        expands: Bool = false
    ) {
        self.label = label
        self.segments = segments
        self.size = size
        self.expands = expands
        _selection = selection
    }

    public var body: some View {
        #if os(macOS)
        BrevJoinedSegments(label: label, segments: segments, selection: $selection, size: size, expands: expands)
        #else
        if dynamicTypeSize.isAccessibilitySize {
            picker.brevMenuPicker()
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
    private let label: String
    private let options: [Option]
    private let title: KeyPath<Option, String>
    private let size: BrevButtonSize
    @Binding private var selection: Option

    /// Creates tabs using the localized group name and each option's localized title.
    ///
    /// They are compact by default, as tall as the buttons beside them.
    public init(
        label: String,
        options: [Option],
        title: KeyPath<Option, String>,
        selection: Binding<Option>,
        size: BrevButtonSize = .compact
    ) {
        self.label = label
        self.options = options
        self.title = title
        self.size = size
        _selection = selection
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
            size: size,
            expands: false
        )
    }
}

/// The joined shape behind both the control and the tabs.
private struct BrevJoinedSegments<Value: Hashable>: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled
    let label: String
    let segments: [BrevSegment<Value>]
    @Binding var selection: Value
    let size: BrevButtonSize
    let expands: Bool

    var body: some View {
        // As tall as a push button, and as round as one.
        let metrics = BrevPushButtonMetrics(size: size, controlSize: .regular, expands: expands)
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
        HStack(spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                let isSelected = selection == segment.value
                Button {
                    selection = segment.value
                } label: {
                    Text(verbatim: segment.title)
                        .brevFont(.body)
                        .fontWeight(.medium)
                        .foregroundStyle((isSelected ? theme.textOnChosenSegment : theme.secondaryTextOnNeutralFill).color)
                        .lineLimit(1)
                        .padding(.horizontal, expands ? BrevSpacing.xs : BrevSpacing.lg)
                        .frame(maxWidth: expands ? .infinity : nil, minHeight: metrics.height)
                        .background {
                            if isSelected {
                                if theme.usesLayeredSurfaces {
                                    shape.fill(theme.selection.color)
                                    shape.strokeBorder(theme.accent.color.opacity(0.65))
                                } else {
                                    shape
                                        .fill(theme.textPrimary.color
                                            .opacity(BrevStateOpacity.chosenSegmentFill(mode: theme.mode)))
                                }
                                if contrast == .increased {
                                    shape.strokeBorder(theme.textPrimary.color, lineWidth: 2)
                                }
                            }
                        }
                        .overlay(alignment: .leading) {
                            if hasSeparator(before: index) {
                                Rectangle()
                                    .fill(theme.textPrimary.color.opacity(0.2))
                                    .frame(width: 1, height: metrics.height / 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background(shape.fill(theme.neutralFill()))
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(theme.controlBorder.color).allowsHitTesting(false)
            }
        }
        .brevDisabledFade(!isEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    /// A line stands between two segments when neither of them is the chosen one, which has an edge of its own.
    private func hasSeparator(before index: Int) -> Bool {
        index > 0 && segments[index].value != selection && segments[index - 1].value != selection
    }
}
#endif
