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

import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// The month grid inside the Calendar surface (ADR-0072 #6).
///
/// Complete weeks covering the displayed month; cells borrowed from
/// adjacent months render dimmed. Each cell shows its day number and
/// as many event chips as fit with a "+N more" overflow — tapping a cell
/// selects the day and the root view switches to the day layout. On a
/// compact iPhone the chips become event dots and the whole cell is one
/// button whose label lists the day's events.
public struct CalendarMonthView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif
    /// The today circle and day-number box scale with Dynamic Type.
    @ScaledMetric(relativeTo: .caption) private var dayNumberSize: CGFloat = 22
    /// Compact cells keep a 44 pt-or-taller touch target at every text size.
    @ScaledMetric(relativeTo: .caption) private var compactCellHeight: CGFloat = 49

    /// Weeks of seven cells covering the displayed month.
    let weeks: [[CalendarGridLayout.MonthDay]]
    /// Occurrence rows covering a day, resolved by the caller.
    let eventsFor: (Date) -> [PIMEventOccurrence]
    /// Resolves an event's collection for the chip color.
    let collectionFor: (PIMEvent) -> PIMCollection?
    /// Selection shared with the detail pane — an occurrence row ID.
    @Binding var selectedOccurrenceID: PIMEventOccurrence.ID?
    /// Tapping a cell lands here — the root view switches to day layout.
    let onSelectDay: (Date) -> Void
    let selectedDay: Date?
    let onShowDay: () -> Void
    /// Clock for the today highlight.
    let now: Date

    #if os(iOS)
    @State private var collapseOverride: Bool?
    #endif
    private static let minimumWeekHeight: CGFloat = 96

    public init(
        weeks: [[CalendarGridLayout.MonthDay]],
        eventsFor: @escaping (Date) -> [PIMEventOccurrence],
        collectionFor: @escaping (PIMEvent) -> PIMCollection? = { _ in nil },
        selectedOccurrenceID: Binding<PIMEventOccurrence.ID?>,
        onSelectDay: @escaping (Date) -> Void = { _ in },
        selectedDay: Date? = nil,
        onShowDay: @escaping () -> Void = {},
        now: Date = Date()
    ) {
        self.weeks = weeks
        self.eventsFor = eventsFor
        self.collectionFor = collectionFor
        _selectedOccurrenceID = selectedOccurrenceID
        self.onSelectDay = onSelectDay
        self.selectedDay = selectedDay
        self.onShowDay = onShowDay
        self.now = now
    }

    public var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            weekdayHeader
            GeometryReader { viewport in
                let height = floor(viewport.size.height / CGFloat(max(weeks.count, 1)))
                ScrollView { grid(weeks, height: max(Self.minimumWeekHeight, height)) }
            }
            #else
            GeometryReader { viewport in
                let wide = viewport.size.width >= 760 && !typeSize.isAccessibilitySize
                let height = max(Self.minimumWeekHeight, (viewport.size.height - 40) / CGFloat(max(1, weeks.count)))
                let collapsed = !wide && (collapseOverride ?? (typeSize.isAccessibilitySize || viewport.size.height < 480))
                let focusedWeek = weeks.first { week in week.contains { isSelected($0.day) } }
                ScrollView {
                    weekdayHeader
                    grid(collapsed ? focusedWeek.map { [$0] } ?? weeks : weeks, height: wide ? height : 0)
                    if !wide, let selectedDay {
                        dayAgenda(selectedDay, collapsed: collapsed)
                    }
                }
            }
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            String(localized: "Month view", bundle: .module)
        )
    }

    private func grid(_ rows: [[CalendarGridLayout.MonthDay]], height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(
                Array(rows.enumerated()),
                id: \.offset
            ) { _, week in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(week) { cell in
                        dayCell(cell, height: height)
                    }
                }
            }
        }
    }

    #if os(iOS)
    private func dayAgenda(_ date: Date, collapsed: Bool) -> some View {
        let events = eventsFor(date)
        return VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Divider()
            HStack(spacing: BrevSpacing.sm) {
                Button(action: onShowDay) {
                    HStack {
                        Text(CalendarGridLayout.dayTitle(for: date, calendar: calendar))
                            .brevFont(.headline)
                            .foregroundStyle(theme.textPrimary.color)
                            .multilineTextAlignment(.leading)
                        Image(systemName: "chevron.forward")
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(String(localized: "Show this day", bundle: .module))
                Button { collapseOverride = !collapsed } label: {
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .foregroundStyle(theme.semanticAccent.color)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed
                    ? String(localized: "Show full month", bundle: .module)
                    : String(localized: "Show selected week", bundle: .module))
            }
            .padding(.horizontal, BrevSpacing.md)
            if events.isEmpty {
                Text("No events", bundle: .module)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.horizontal, BrevSpacing.md)
            }
            ForEach(events) { occurrence in
                let selected = selectedOccurrenceID == occurrence.id
                Button { selectedOccurrenceID = occurrence.id } label: {
                    CalendarEventRowView(occurrence: occurrence, collection: collectionFor(occurrence.event))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, BrevSpacing.md)
                        .padding(.vertical, BrevSpacing.xs)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(PIMSelectionRowBackground(isSelected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.bottom, BrevSpacing.md)
    }
    #endif

    // MARK: - Weekday header

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(weekdaySymbols, id: \.self) { symbol in
                Text(symbol)
                    .brevFont(.footnote)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
            }
        }
        #if os(iOS)
        // A month grid has no room for accessibility-size weekday names.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        #endif
        .padding(.vertical, BrevSpacing.sm)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(BrevSeparator.color(for: theme))
                .frame(height: 0.5)
        }
        .accessibilityHidden(true)
    }

    /// Abbreviated weekday symbols in the calendar's first-weekday order.
    private var weekdaySymbols: [String] {
        let symbols = calendar.shortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    // MARK: - Day cells

    @ViewBuilder
    private func dayCell(_ cell: CalendarGridLayout.MonthDay, height: CGFloat) -> some View {
        if height == 0 {
            compactDayCell(cell)
        } else {
            chipDayCell(cell, height: height)
        }
    }

    /// The spoken label: day, event count and the first titles.
    private func cellLabel(
        _ cell: CalendarGridLayout.MonthDay,
        events: [PIMEventOccurrence]
    ) -> String {
        CalendarMonthCellPresentation.accessibilityLabel(
            day: cell.day,
            events: events,
            isToday: isToday(cell.day),
            calendar: calendar
        )
    }

    @ViewBuilder
    private func dayNumber(_ cell: CalendarGridLayout.MonthDay) -> some View {
        #if os(macOS)
        Text(verbatim: calendar.component(.day, from: cell.day).formatted(.number.grouping(.never)))
            .brevFont(.caption, desktopSize: 12)
            .foregroundStyle(dayNumberColor(cell))
            .frame(width: 22, height: 22)
            .background(Circle().fill(isToday(cell.day) ? theme.accent.color : Color.clear))
        #else
        Text(cell.day.formatted(CalendarGridLayout.displayStyle(.dateTime.day(), calendar: calendar)))
            .brevFont(.subheadline)
            .monospacedDigit()
            .foregroundStyle(dayNumberColor(cell))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(minWidth: dayNumberSize, minHeight: dayNumberSize)
            .background(Circle().fill(isToday(cell.day) ? theme.accent.color : Color.clear))
        #endif
    }

    private func dayNumberColor(_ cell: CalendarGridLayout.MonthDay) -> Color {
        if isToday(cell.day) { return theme.onAccent.color }
        return cell.inMonth ? theme.textPrimary.color : theme.textTertiary.color
    }

    private func compactDayCell(_ cell: CalendarGridLayout.MonthDay) -> some View {
        let dayEvents = eventsFor(cell.day)
        return Button {
            if isSelected(cell.day) {
                openDay(cell.day)
            } else {
                onSelectDay(cell.day)
            }
        } label: {
            VStack(spacing: BrevSpacing.xxs) {
                dayNumber(cell)
                HStack(spacing: 3) {
                    ForEach(
                        Array(dayEvents.prefix(
                            CalendarMonthCellPresentation.dotCount(forEventCount: dayEvents.count)
                        ).enumerated()),
                        id: \.offset
                    ) { _, event in
                        Circle()
                            .fill(dotColor(for: event))
                            .frame(width: 6, height: 6)
                    }
                    if CalendarMonthCellPresentation.hasOverflow(eventCount: dayEvents.count) {
                        Image(systemName: "plus")
                            .font(.system(size: 6, weight: .bold))
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .frame(height: 8)
                .opacity(cell.inMonth ? 1 : 0.5)
                Spacer(minLength: 0)
            }
            .padding(.vertical, BrevSpacing.xs)
            .frame(maxWidth: .infinity, minHeight: max(44, min(64, compactCellHeight)), alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background {
            if isSelected(cell.day) {
                RoundedRectangle(cornerRadius: BrevRadius.md).fill(theme.selection.color)
            }
        }
        .accessibilityAddTraits(isSelected(cell.day) ? .isSelected : [])
        .overlay(alignment: .top) {
            Rectangle()
                .fill(BrevSeparator.color(for: theme))
                .frame(height: 1)
        }
        .accessibilityLabel(cellLabel(cell, events: dayEvents))
        .accessibilityHint(String(localized: "Show this day", bundle: .module))
        .accessibilityAction(named: Text("Show this day", bundle: .module)) { openDay(cell.day) }
    }

    private func isSelected(_ day: Date) -> Bool {
        selectedDay.map { calendar.isDate($0, inSameDayAs: day) } ?? false
    }

    private func openDay(_ date: Date) {
        onSelectDay(date)
        #if os(iOS)
        onShowDay()
        #endif
    }

    private func chipDayCell(_ cell: CalendarGridLayout.MonthDay, height: CGFloat) -> some View {
        let dayEvents = eventsFor(cell.day)
        #if os(macOS)
        // Reserve 28 pt for the date and padding, and one line for overflow
        // only when the last event would not fit.
        let slots = Int((height - 28) / 21)
        let visible = dayEvents.prefix(dayEvents.count > slots ? Int((height - 43) / 21) : slots)
        #else
        let visible = dayEvents.prefix(3)
        #endif
        let overflow = dayEvents.count - visible.count
        return VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Button {
                openDay(cell.day)
            } label: {
                dayNumber(cell)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cellLabel(cell, events: dayEvents))
            .accessibilityHint(
                String(localized: "Show this day", bundle: .module)
            )
            ForEach(visible) { occurrence in
                CalendarEventChip(
                    occurrence: occurrence,
                    collection: collectionFor(occurrence.event),
                    isSelected: selectedOccurrenceID == occurrence.id
                ) {
                    #if os(iOS)
                    onSelectDay(cell.day)
                    #endif
                    selectedOccurrenceID = occurrence.id
                }
            }
            if overflow > 0 {
                Button {
                    openDay(cell.day)
                } label: {
                    Text(String(
                        localized: "+\(overflow) more",
                        bundle: .module
                    ))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .padding(.leading, BrevSpacing.xs)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, BrevSpacing.xxs)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
        .opacity(cell.inMonth ? 1 : 0.55)
        .background(
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())
                .onTapGesture { openDay(cell.day) }
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(BrevSeparator.color(for: theme))
                .frame(height: 1)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(BrevSeparator.color(for: theme))
                .frame(width: 1)
        }
        .accessibilityElement(children: .contain)
    }

    /// The event's collection color, or the accent when the provider sent none.
    private func dotColor(for occurrence: PIMEventOccurrence) -> Color {
        guard let hex = collectionFor(occurrence.event)?.colorHex else {
            return theme.info.color
        }
        return BrevColor(hex).color
    }

    private func isToday(_ day: Date) -> Bool {
        calendar.isDate(day, inSameDayAs: now)
    }
}
