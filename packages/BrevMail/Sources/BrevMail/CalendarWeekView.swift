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
/// One column per weekday, honoring the calendar's first-weekday
/// setting. All-day events pin to a per-column strip; timed events share
/// the lane layout from the day view at a compact hour height. Column
/// headers carry the weekday and day number and highlight today.
public struct CalendarWeekView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    /// Hour height, ruler width and today circle scale with Dynamic Type.
    @ScaledMetric(relativeTo: .caption) private var hourHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .caption) private var rulerWidth: CGFloat = 48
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
    /// Clock for the today highlight.
    let now: Date

    public init(
        days: [Date],
        allDayFor: @escaping (Date) -> [PIMEventOccurrence],
        lanesFor: @escaping (Date) -> [CalendarGridLayout.LanePlacement],
        collectionFor: @escaping (PIMEvent) -> PIMCollection? = { _ in nil },
        selectedOccurrenceID: Binding<PIMEventOccurrence.ID?>,
        onSelectDay: @escaping (Date) -> Void = { _ in },
        now: Date = Date()
    ) {
        self.days = days
        self.allDayFor = allDayFor
        self.lanesFor = lanesFor
        self.collectionFor = collectionFor
        _selectedOccurrenceID = selectedOccurrenceID
        self.onSelectDay = onSelectDay
        self.now = now
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerRow
            if days.contains(where: { !allDayFor($0).isEmpty }) {
                allDayRow
            }
            CalendarTimeGrid(minimumHourHeight: hourHeight) { hourHeight in
                HStack(spacing: 0) {
                    hourRuler(hourHeight: hourHeight)
                    ForEach(days, id: \.self) { day in
                        CalendarDayColumn(
                            placements: lanesFor(day),
                            collectionFor: collectionFor,
                            selectedOccurrenceID: $selectedOccurrenceID,
                            hourHeight: hourHeight,
                            showsHourLabels: false
                        )
                    }
                }
            }
        }
        .accessibilityLabel(
            String(localized: "Week view", bundle: .module)
        )
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 0) {
            // Matches the hour ruler's width so columns align.
            Color.clear
                .frame(width: rulerWidth, height: 1)
                .accessibilityHidden(true)
            ForEach(days, id: \.self) { day in
                Button {
                    onSelectDay(day)
                } label: {
                    VStack(spacing: BrevSpacing.xxs) {
                        Text(day.formatted(
                            CalendarGridLayout.displayStyle(.dateTime.weekday(.abbreviated), calendar: calendar)
                        ))
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        Text(day.formatted(CalendarGridLayout.displayStyle(.dateTime.day(), calendar: calendar)))
                            .brevFont(.subheadline)
                            .foregroundStyle(
                                isToday(day)
                                    ? theme.bgPrimary.color
                                    : theme.textPrimary.color
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(minWidth: dayCircleSize, minHeight: dayCircleSize)
                            .background(
                                Circle().fill(
                                    isToday(day)
                                        ? theme.accent.color
                                        : Color.clear
                                )
                            )
                    }
                    .frame(maxWidth: .infinity)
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
        .padding(.vertical, BrevSpacing.xs)
    }

    // MARK: - All-day row

    private var allDayRow: some View {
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
                            isSelected: selectedOccurrenceID == occurrence.id
                        ) {
                            selectedOccurrenceID = occurrence.id
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 2)
            }
        }
        .padding(.vertical, BrevSpacing.xs)
        .background(theme.bgSecondary.color)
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
                    .foregroundStyle(theme.textTertiary.color)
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
