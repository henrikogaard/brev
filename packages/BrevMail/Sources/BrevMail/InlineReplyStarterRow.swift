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
import BrevDesign
import BrevThemes
import SwiftUI

/// Starts the docked reply with AI Writer (#302): the person's own description
/// of the reply, then the ready-made ones. A narrow reply gathers the
/// ready-made ones in a menu, so none of them is cut off.
struct InlineReplyStarterRow: View {
    @Environment(\.brevTheme) private var theme
    @FocusState private var isDescribing: Bool

    @Binding var description: String
    let isEnabled: (InlineReplyStarter) -> Bool
    let onStart: (InlineReplyStarter) -> Void

    private static let controlHeight: CGFloat = 24

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.sm) {
                descriptionField
                ForEach(InlineReplyStarter.presets, id: \.key) { starter in
                    Button {
                        onStart(starter)
                    } label: {
                        chip { Text(verbatim: starter.title) }
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled(starter))
                }
            }
            HStack(spacing: BrevSpacing.sm) {
                descriptionField
                presetMenu
            }
        }
    }

    private var descriptionField: some View {
        HStack(spacing: BrevSpacing.xs) {
            Image(systemName: "sparkles")
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            TextField(
                String(localized: "Describe your reply: “yes, next week”", bundle: .module),
                text: $description,
                prompt: Text("Describe your reply: “yes, next week”", bundle: .module)
                    .foregroundStyle(theme.placeholderText.color)
            )
            .textFieldStyle(.plain)
            .focused($isDescribing)
            .onSubmit(startDescribed)
            if InlineReplyStarter.described(description).guidance != nil {
                Button(action: startDescribed) {
                    Image(systemName: "arrow.up.circle.fill")
                        .imageScale(.large)
                        .foregroundStyle(theme.accent.color)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(InlineReplyStarter.described(description).title)
                .help(InlineReplyStarter.described(description).title)
            }
        }
        .brevFont(.footnote)
        .padding(.leading, BrevSpacing.sm)
        .padding(.trailing, BrevSpacing.xs)
        .frame(minWidth: 200, idealWidth: 244, maxWidth: .infinity, minHeight: Self.controlHeight)
        .background(Capsule().fill(theme.bgSecondary.color))
        .overlay(
            Capsule().strokeBorder(isDescribing ? theme.accent.color : theme.border.color, lineWidth: 1)
        )
        .disabled(!isEnabled(.described(description)))
    }

    private var presetMenu: some View {
        Menu {
            ForEach(InlineReplyStarter.presets, id: \.key) { starter in
                Button {
                    onStart(starter)
                } label: {
                    Label(starter.title, systemImage: starter.symbolName)
                }
                .disabled(!isEnabled(starter))
            }
        } label: {
            chip {
                HStack(spacing: BrevSpacing.xs) {
                    Text("Quick Replies", bundle: .module)
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func chip(@ViewBuilder label: () -> some View) -> some View {
        label()
            .brevFont(.footnote)
            .lineLimit(1)
            .fixedSize()
            .frame(minHeight: Self.controlHeight - 2 * BrevSpacing.xxs)
            .brevChip(selected: false)
    }

    private func startDescribed() {
        let starter = InlineReplyStarter.described(description)
        // An empty description would silently become a plain "Reply".
        guard starter.guidance != nil else { return }
        onStart(starter)
    }
}
#endif
