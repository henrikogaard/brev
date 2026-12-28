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

/// A ready-made time in a ``TimeChoiceSheet``.
struct TimeChoice: Identifiable, Equatable {
    let id: String
    /// Names the day, because rows for today and tomorrow only show the hour.
    let title: String
    let symbolName: String
    let date: Date
}

/// Chooses a moment in the future: a few ready-made times, each taken with one
/// click, and a date and time of your own. Snooze and Schedule Send share it,
/// so the two look and work the same.
///
/// iOS presents a navigation-stack sheet with an inset-grouped list, where a
/// date of your own has its own page. macOS opens the date under its row.
struct TimeChoiceSheet: View {
    /// The words that differ between the tasks, already localized.
    struct Wording {
        let title: String
        let systemImage: String
        /// What the time is for, for example the message's subject.
        var context: String?
        /// Names what happens with a date of your own.
        let confirm: String
        /// One quiet line under the choices.
        var note: String?
    }

    /// A choice without a time, such as removing the one already set.
    struct ExtraAction {
        let title: String
        let systemImage: String
        let perform: () -> Void
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 28
    #endif

    private let wording: Wording
    private let choices: [TimeChoice]
    private let extraAction: ExtraAction?
    private let now: () -> Date
    private let calendar: Calendar
    private let onConfirm: (Date) -> Void
    private let onCancel: () -> Void
    /// Fixed at presentation, so every row and the date picker's lower bound agree.
    @State private var openedAt: Date
    @State private var customDate: Date
    @State private var phrase = SchedulePhrase()
    #if os(macOS)
    @State private var isCustomExpanded: Bool
    #else
    @State private var path: [Route]
    @State private var detent: PresentationDetent
    #endif

    /// Creates the sheet.
    /// - Parameters:
    ///   - wording: Title, context line, main button and note.
    ///   - choices: The ready-made times in the order they are shown.
    ///   - customDate: Where the date of your own starts.
    ///   - showsCustomDate: Opens with the date of your own.
    ///   - extraAction: A last row without a time.
    ///   - now: The current time. Tests and snapshots pin it.
    ///   - calendar: Calendar and time zone for day arithmetic and labels.
    ///   - onConfirm: Called with the chosen time.
    ///   - onCancel: Called when the sheet is closed without a choice.
    init(
        wording: Wording,
        choices: [TimeChoice],
        customDate: Date,
        showsCustomDate: Bool = false,
        extraAction: ExtraAction? = nil,
        now: @escaping () -> Date,
        calendar: Calendar,
        onConfirm: @escaping (Date) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.wording = wording
        self.choices = choices
        self.extraAction = extraAction
        self.now = now
        self.calendar = calendar
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _openedAt = State(initialValue: now())
        _customDate = State(initialValue: customDate)
        #if os(macOS)
        _isCustomExpanded = State(initialValue: showsCustomDate)
        #else
        _path = State(initialValue: showsCustomDate ? [.customDate] : [])
        _detent = State(initialValue: showsCustomDate ? .large : .medium)
        #endif
    }

    var body: some View {
        #if os(iOS)
        iOSBody
        #else
        macOSBody
        #endif
    }

    private var timeField: some View {
        SchedulePhraseField(phrase: $phrase, now: now) { customDate = $0 }
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
            .onChange(of: customDate) { phrase = SchedulePhrase() }
    }

    private var canConfirmCustomDate: Bool {
        !phrase.isPending && SnoozeSchedule.isValidCustomWake(customDate, now: now())
    }

    private func confirmCustomDate() {
        // A date that has passed while the sheet was open must not count as now.
        guard canConfirmCustomDate else { return }
        onConfirm(customDate)
    }

    private func label(_ choice: TimeChoice, _ style: SnoozeSchedule.LabelStyle) -> String {
        SnoozeSchedule.label(for: choice.date, now: openedAt, calendar: calendar, locale: locale, style: style)
    }
}

// MARK: - iOS

#if os(iOS)
extension TimeChoiceSheet {
    private enum Route: Hashable {
        case customDate
    }

    private var iOSBody: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(choices) { choice in
                        choiceRow(choice)
                    }
                } header: {
                    if let context = wording.context, !context.isEmpty {
                        Text(verbatim: context)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                            .textCase(nil)
                            .lineLimit(2)
                    }
                }

                Section {
                    NavigationLink(value: Route.customDate) {
                        plainRow(String(localized: "Choose date & time…", bundle: .module), symbolName: "calendar")
                    }
                    .listRowBackground(theme.bgSecondary.color)
                    .listRowSeparatorTint(theme.separator.color)
                    if let extraAction {
                        Button(action: extraAction.perform) {
                            plainRow(extraAction.title, symbolName: extraAction.systemImage)
                        }
                        .listRowBackground(theme.bgSecondary.color)
                        .listRowSeparatorTint(theme.separator.color)
                    }
                } footer: {
                    if let note = wording.note {
                        Text(verbatim: note)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(theme.bgPrimary.color)
            .navigationTitle(Text(verbatim: wording.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.bgPrimary.color, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module), action: onCancel)
                }
            }
            .navigationDestination(for: Route.self) { _ in
                customDateScreen
            }
        }
        .tint(theme.accent.color)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackground(theme.bgPrimary.color)
        .onAppear {
            // The rows don't fit the medium detent at accessibility sizes.
            if dynamicTypeSize.isAccessibilitySize { detent = .large }
        }
    }

    private func rowIcon(_ symbolName: String) -> some View {
        Image(systemName: symbolName)
            .foregroundStyle(theme.accent.color)
            .frame(width: iconWidth)
            .accessibilityHidden(true)
    }

    private func plainRow(_ title: String, symbolName: String) -> some View {
        HStack(spacing: BrevSpacing.md) {
            rowIcon(symbolName)
            Text(verbatim: title)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
        }
    }

    private func choiceRow(_ choice: TimeChoice) -> some View {
        Button {
            onConfirm(choice.date)
        } label: {
            // The time drops under the title when the row runs out of room
            // (accessibility Dynamic Type sizes).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: BrevSpacing.md) {
                    rowIcon(choice.symbolName)
                    Text(verbatim: choice.title)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Spacer(minLength: BrevSpacing.sm)
                    Text(verbatim: label(choice, .compact))
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                }
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    HStack(spacing: BrevSpacing.md) {
                        rowIcon(choice.symbolName)
                        Text(verbatim: choice.title)
                            .brevFont(.body)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(verbatim: label(choice, .compact))
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, iconWidth + BrevSpacing.md)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .listRowBackground(theme.bgSecondary.color)
        .listRowSeparatorTint(theme.separator.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(choice.title), \(label(choice, .spoken))"))
        .accessibilityAddTraits(.isButton)
    }

    private var customDateScreen: some View {
        List {
            Section {
                timeField
                    .listRowBackground(theme.bgSecondary.color)
                DatePicker(
                    String(localized: "Date", bundle: .module),
                    selection: $customDate,
                    in: openedAt...,
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .labelsHidden()
                .listRowBackground(theme.bgSecondary.color)
            }

            Section {
                DatePicker(
                    String(localized: "Time", bundle: .module),
                    selection: $customDate,
                    in: openedAt...,
                    displayedComponents: .hourAndMinute
                )
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .listRowBackground(theme.bgSecondary.color)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.bgPrimary.color)
        .navigationTitle(Text("Date & Time", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(theme.bgPrimary.color, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(wording.confirm, action: confirmCustomDate)
                    .fontWeight(.semibold)
                    .disabled(!canConfirmCustomDate)
            }
        }
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .onAppear { detent = .large }
        .onDisappear { detent = dynamicTypeSize.isAccessibilitySize ? .large : .medium }
    }
}
#endif

// MARK: - macOS

#if os(macOS)
extension TimeChoiceSheet {
    private var macOSBody: some View {
        BrevDialog(
            wording.title,
            subtitle: wording.context,
            systemImage: wording.systemImage,
            scrolls: false,
            onClose: onCancel
        ) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(choices) { choice in
                    TimeChoiceRow(
                        title: choice.title,
                        symbolName: choice.symbolName,
                        detail: label(choice, .compact),
                        action: { onConfirm(choice.date) }
                    )
                    .accessibilityValue(label(choice, .spoken))
                }
                customRow
                if let extraAction {
                    TimeChoiceRow(
                        title: extraAction.title,
                        symbolName: extraAction.systemImage,
                        action: extraAction.perform
                    )
                }
                if let note = wording.note {
                    Text(verbatim: note)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, BrevSpacing.sm)
                        .padding(.top, BrevSpacing.sm)
                        .padding(.bottom, BrevSpacing.xs)
                }
            }
            .padding(BrevSpacing.sm)
        }
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var customRow: some View {
        TimeChoiceRow(
            title: String(localized: "Choose date & time…", bundle: .module),
            symbolName: "calendar",
            disclosure: isCustomExpanded,
            action: {
                withAnimation(.easeInOut(duration: 0.2)) { isCustomExpanded.toggle() }
            }
        )
        .accessibilityValue(
            isCustomExpanded
                ? String(localized: "Expanded", bundle: .module)
                : String(localized: "Collapsed", bundle: .module)
        )

        if isCustomExpanded {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                timeField
                HStack(spacing: BrevSpacing.sm) {
                    DatePicker(
                        String(localized: "Date & Time", bundle: .module),
                        selection: $customDate,
                        in: openedAt...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.compact)
                    .labelsHidden()
                    .environment(\.calendar, calendar)
                    .environment(\.timeZone, calendar.timeZone)
                    Spacer(minLength: BrevSpacing.sm)
                    BrevButton(verbatim: wording.confirm, style: .primary, action: confirmCustomDate)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canConfirmCustomDate)
                }
            }
            // Lines up with the row titles above.
            .padding(.leading, TimeChoiceRow.titleInset)
            .padding(.trailing, BrevSpacing.sm)
            .padding(.top, BrevSpacing.xs)
            .padding(.bottom, BrevSpacing.md)
        }
    }
}

/// One row in the macOS sheet. The whole row is the button and lights up under
/// the pointer.
private struct TimeChoiceRow: View {
    static let iconWidth: CGFloat = 24
    static var titleInset: CGFloat { BrevSpacing.sm + iconWidth + BrevSpacing.sm }

    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false
    let title: String
    let symbolName: String
    var detail: String?
    /// Set for a row that opens something under it.
    var disclosure: Bool?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: symbolName)
                    .foregroundStyle(theme.accent.color)
                    .frame(width: Self.iconWidth)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: BrevSpacing.sm)
                if let detail {
                    Text(verbatim: detail)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
                if let disclosure {
                    Image(systemName: disclosure ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, BrevSpacing.sm)
            .frame(minHeight: 34)
            .background {
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .fill(theme.textPrimary.color.opacity(isHovered ? 0.06 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
#endif
