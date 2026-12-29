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
import BrevThemes
import SwiftUI

/// Shared by the two custom mail pickers and the new-event form. Applying a
/// suggestion only fills the date controls. Their normal confirmation still runs.
struct SchedulePhraseField: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var displayCalendar
    @Environment(\.timeZone) private var timeZone
    @FocusState private var focused: Bool

    @Binding var phrase: SchedulePhrase
    var now: () -> Date = { Date() }
    let onApply: (Date) -> Void

    private var calendar: Calendar {
        var result = displayCalendar
        result.timeZone = timeZone
        return result
    }

    private var field: some View {
        let title = String(localized: "Type a time, like Friday 3pm", bundle: .module)
        let text = Binding(
            get: { phrase.text },
            set: { phrase = SchedulePhrase($0, now: now(), calendar: calendar) }
        )
        let row = HStack(spacing: BrevSpacing.xs) {
            TextField(title, text: text, prompt: Text(verbatim: title).foregroundStyle(theme.placeholderText.color))
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityLabel(Text(verbatim: title))
            if phrase.isPending {
                clearButton
            }
        }
        #if os(macOS)
        return row.brevTextField()
        #else
        // Always in a form or list row, which has a surface of its own.
        return row
            .textFieldStyle(.plain)
            .frame(minHeight: 28)
        #endif
    }

    private var clearButton: some View {
        Button {
            phrase = SchedulePhrase()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(theme.textSecondary.color)
            #if os(iOS)
                .frame(width: 44, height: 44)
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Clear", bundle: .module))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            field
                .autocorrectionDisabled()
                .focused($focused)
                .onSubmit { apply() }

            if let date = phrase.suggestion(at: now()) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        preview(date).fixedSize()
                        Spacer(minLength: BrevSpacing.xs)
                        applyButton.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                        preview(date)
                        applyButton
                    }
                }
            } else if phrase.isPending {
                Text("Try “tomorrow at 10” or pick a future time below.", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func preview(_ date: Date) -> some View {
        let style = Date.FormatStyle(
            date: nil, time: nil, locale: locale, calendar: calendar, timeZone: calendar.timeZone
        ).weekday().month().day().year().hour().minute()
        return Text(verbatim: date.formatted(style))
            .brevFont(.callout)
            .foregroundStyle(theme.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var applyButton: some View {
        BrevButton("Use Time", style: .secondary, size: .compact, bundle: .module, action: apply)
    }

    private func apply() {
        guard let date = phrase.suggestion(at: now()) else { return }
        onApply(date)
        phrase = SchedulePhrase()
        focused = false
    }
}
