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

/// The seven-day grid inside the Calendar surface (ADR-0072 #6).
///
/// A narrow pane shows a window of days under the full week. Selecting
/// a date moves the window. Column headings open the full day.
public struct CalendarWeekView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showEntireWeek = false
    /// Hour height, ruler width and today circle scale with Dynamic Type.
    @ScaledMetric(relativeTo: .caption) private var hourHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .caption) private var scaledRulerWidth: CGFloat = 48
    private var rulerWidth: CGFloat { min(86, max(44, scaledRulerWidth)) }
    @ScaledMetric(relativeTo: .subheadline) private var dayCircleSize: CGFloat = 28

    /// The week's seven day-starts, first-weekday aware.
    let days: [Date]
    /// All-day occurrences per day, resolved by the caller.
    let allDayFor: (Date) -> [PIMEventOccurrence]
    /// Lane-placed timed occurrences per day, resolved by the caller.
    let lanesFor: (Date) -> [CalendarGridLayout.LanePlacement]
    /// Resolves an event's collection for the block color.
    let collectionFor: (PIMEvent) -> PIMCollection?
    /// Selection shared with the detail pane — an occurrence row ID.
    @Binding var selectedOccurrenceID: PIMEventOccurrence.ID?
    /// Tapping a day header lands here — the root view switches to the
    /// day layout.
    let onSelectDay: (Date) -> Void
    let selectedDay: Date?
    let onFocusDay: (Date) -> Void
    /// Clock for the today highlight.
    let now: Date

    public init(
        days: [Date],
        allDayFor: @escaping (Date) -> [PIMEventOccurrence],
        lanesFor: @escaping (Date) -> [CalendarGridLayout.LanePlacement],
        collectionFor: @escaping (PIMEvent) -> PIMCollection? = { _ in nil },
        selectedOccurrenceID: Binding<PIMEventOccurrence.ID?>,
        onSelectDay: @escaping (Date) -> Void = { _ in },
        selectedDay: Date? = nil,
        onFocusDay: @escaping (Date) -> Void = { _ in },
        now: Date = Date()
    ) {
        self.days = days
        self.allDayFor = allDayFor
        self.lanesFor = lanesFor
        self.collectionFor = collectionFor
        _selectedOccurrenceID = selectedOccurrenceID
        self.onSelectDay = onSelectDay
        self.selectedDay = selectedDay
        self.onFocusDay = onFocusDay
        self.now = now
    }

    public var body: some View {
        #if os(iOS)
        GeometryReader { viewport in
            let focus = days.firstIndex { calendar.isDate($0, inSameDayAs: selectedDay ?? now) } ?? 0
            let window = CalendarNavigationPresentation.weekWindow(
                count: days.count, focus: focus, width: viewport.size.width, largeText: typeSize.isAccessibilitySize
            )
            let canZoom = window.count < days.count
            let visible = showEntireWeek ? days : Array(days[window])
            VStack(spacing: 0) {
                if visible.count < days.count {
                    weekStrip(window: window, focus: focus)
                }
                columns(visible, compactHeader: visible.count < days.count, canZoom: canZoom)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Week view", bundle: .module))
        #else
        columns(days, compactHeader: false)
            .accessibilityLabel(String(localized: "Week view", bundle: .module))
        #endif
    }

    #if os(iOS)
    private func weekStrip(window: Range<Int>, focus: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(days.indices, id: \.self) { index in
                let day = days[index]
                Button { onFocusDay(day) } label: {
                    VStack(spacing: 0) {
                        Text(day.formatted(CalendarGridLayout.displayStyle(.dateTime.weekday(.abbreviated), calendar: calendar)))
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(day.formatted(CalendarGridLayout.displayStyle(.dateTime.day(), calendar: calendar)))
                            .brevFont(.subheadline).fontWeight(.semibold)
                            .foregroundStyle(isToday(day) ? theme.onAccent.color : theme.textPrimary.color)
                            .frame(minWidth: 25, minHeight: 25)
                            .background(Circle().fill(isToday(day) ? theme.accent.color : Color.clear))
                    }
                    .padding(.bottom, BrevSpacing.xs)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background {
                        let leading: CGFloat = index == window.lowerBound ? BrevRadius.md : 0
                        let trailing: CGFloat = index == window.upperBound - 1 ? BrevRadius.md : 0
                        if window.contains(index) {
                            UnevenRoundedRectangle(
                                topLeadingRadius: leading, bottomLeadingRadius: leading,
                                bottomTrailingRadius: trailing, topTrailingRadius: trailing
                            ).fill(theme.selection.color)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if index == focus {
                            Capsule().fill(theme.semanticAccent.color).frame(width: 20, height: 2)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(CalendarGridLayout.dayTitle(for: day, calendar: calendar))
                .accessibilityAddTraits(index == focus ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, BrevSpacing.sm)
    }
    #endif

    private func selection(on day: Date) -> Binding<PIMEventOccurrence.ID?> {
        #if os(iOS)
        Binding(get: { selectedOccurrenceID }, set: { id in
            if id != nil { onFocusDay(day) }
            selectedOccurrenceID = id
        })
        #else
        $selectedOccurrenceID
        #endif
    }

    private func columns(_ days: [Date], compactHeader: Bool, canZoom: Bool = false) -> some View {
        let lanes = days.map(lanesFor)
        let overview = canZoom && !compactHeader
        #if os(iOS)
        let height = hourHeight * 2
        let timed = lanes.flatMap { $0 }
        let start = timed.isEmpty ? 8 : CalendarGridLayout.initialHour(in: timed, selected: selectedOccurrenceID)
        #else
        let height = hourHeight
        let start = 0
        #endif
        return VStack(spacing: 0) {
            headerRow(days, compact: compactHeader, canZoom: canZoom)
            if days.contains(where: { !allDayFor($0).isEmpty }) {
                allDayRow(days, overview: overview)
            }
            CalendarTimeGrid(minimumHourHeight: height, initialHour: start) { hourHeight in
                HStack(spacing: 0) {
                    hourRuler(hourHeight: hourHeight)
                    ForEach(days.indices, id: \.self) { index in
                        CalendarDayColumn(
                            placements: lanes[index],
                            collectionFor: collectionFor,
                            selectedOccurrenceID: selection(on: days[index]),
                            hourHeight: hourHeight,
                            showsHourLabels: false,
                            day: days[index],
                            overview: overview
                        )
                        #if os(iOS)
                        .overlay(alignment: .leading) {
                            BrevSeparator.color(for: theme).frame(width: 0.5)
                        }
                        #endif
                    }
                }
            }
            .id(days.first)
        }
    }

    // MARK: - Header

    private func headerRow(_ days: [Date], compact: Bool, canZoom: Bool) -> some View {
        HStack(spacing: 0) {
            if canZoom {
                Button { showEntireWeek.toggle() } label: {
                    Image(systemName: showEntireWeek ? "plus.magnifyingglass" : "minus.magnifyingglass")
                        .foregroundStyle(theme.semanticAccent.color)
                        .frame(width: rulerWidth, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showEntireWeek
                    ? String(localized: "Focus on selected days", bundle: .module)
                    : String(localized: "Show full week", bundle: .module))
            } else {
                Color.clear.frame(width: rulerWidth, height: 1).accessibilityHidden(true)
            }
            ForEach(days, id: \.self) { day in
                Button {
                    onSelectDay(day)
                } label: {
                    let layout = compact ? AnyLayout(HStackLayout(spacing: BrevSpacing.xs))
                        : AnyLayout(VStackLayout(spacing: BrevSpacing.xxs))
                    layout {
                        Text(day.formatted(
                            CalendarGridLayout.displayStyle(.dateTime.weekday(.abbreviated), calendar: calendar)
                        ))
                        .brevFont(.caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(theme.textSecondary.color)
                        Text(day.formatted(CalendarGridLayout.displayStyle(.dateTime.day(), calendar: calendar)))
                            .brevFont(.subheadline)
                            .foregroundStyle(
                                !compact && isToday(day)
                                    ? theme.onAccent.color
                                    : theme.textPrimary.color
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(minWidth: min(32, dayCircleSize), minHeight: min(32, dayCircleSize))
                            .background(
                                Circle().fill(
                                    !compact && isToday(day)
                                        ? theme.accent.color
                                        : Color.clear
                                )
                            )
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    day.formatted(
                        CalendarGridLayout.displayStyle(.dateTime.weekday(.wide).month().day(), calendar: calendar)
                    )
                )
                .accessibilityHint(
                    String(
                        localized: "Show this day",
                        bundle: .module
                    )
                )
            }
        }
        .dynamicTypeSize(...(canZoom && !compact ? DynamicTypeSize.large : .xxxLarge))
        .padding(.vertical, compact ? 0 : BrevSpacing.xs)
    }

    // MARK: - All-day row

    private func allDayRow(_ days: [Date], overview: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Color.clear
                .frame(width: rulerWidth, height: 1)
                .accessibilityHidden(true)
            ForEach(days, id: \.self) { day in
                VStack(spacing: BrevSpacing.xxs) {
                    ForEach(allDayFor(day)) { occurrence in
                        CalendarEventChip(
                            occurrence: occurrence,
                            collection: collectionFor(occurrence.event),
                            isSelected: selectedOccurrenceID == occurrence.id,
                            overview: overview
                        ) {
                            selection(on: day).wrappedValue = occurrence.id
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 2)
            }
        }
        .padding(.vertical, BrevSpacing.xs)
        .background(theme.bgSecondary.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            String(localized: "All-day events", bundle: .module)
        )
    }

    // MARK: - Hour ruler

    private func hourRuler(hourHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(0 ..< 24, id: \.self) { hour in
                Text(verbatim: CalendarGridLayout.hourLabel(hour, calendar: calendar))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .monospacedDigit()
                    .frame(height: hourHeight, alignment: .top)
            }
        }
        .frame(width: rulerWidth)
        .accessibilityHidden(true)
    }

    private func isToday(_ day: Date) -> Bool {
        calendar.isDate(day, inSameDayAs: now)
    }
}
