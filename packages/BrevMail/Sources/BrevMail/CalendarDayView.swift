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

/// The single-day grid inside the Calendar surface (ADR-0072 #6).
///
/// All-day events pin to a strip above the hour lanes; timed events
/// render as blocks positioned by start minute and split into lanes when
/// they overlap. Tapping a block selects the event for the detail pane.
public struct CalendarDayView: View {
    /// Points per hour; scales with Dynamic Type so event blocks keep room for text.
    @ScaledMetric(relativeTo: .caption) private var hourHeight: CGFloat = 48
    #if os(iOS)
    private var displayHourHeight: CGFloat { hourHeight * 1.4 }
    #else
    private var displayHourHeight: CGFloat { hourHeight }
    #endif
    /// The displayed day (start-of-day in the display zone).
    let day: Date
    /// All-day occurrences covering the day, pinned above the hour grid.
    let allDayEvents: [PIMEventOccurrence]
    /// Lane-placed timed occurrences covering the day.
    let placements: [CalendarGridLayout.LanePlacement]
    /// Resolves an event's collection for the block color.
    let collectionFor: (PIMEvent) -> PIMCollection?
    /// Selection shared with the detail pane — an occurrence row ID.
    @Binding var selectedOccurrenceID: PIMEventOccurrence.ID?

    public init(
        day: Date,
        allDayEvents: [PIMEventOccurrence],
        placements: [CalendarGridLayout.LanePlacement],
        collectionFor: @escaping (PIMEvent) -> PIMCollection? = { _ in nil },
        selectedOccurrenceID: Binding<PIMEventOccurrence.ID?>
    ) {
        self.day = day
        self.allDayEvents = allDayEvents
        self.placements = placements
        self.collectionFor = collectionFor
        _selectedOccurrenceID = selectedOccurrenceID
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !allDayEvents.isEmpty {
                AllDayStrip(
                    events: allDayEvents,
                    collectionFor: collectionFor,
                    selectedOccurrenceID: $selectedOccurrenceID
                )
            }
            CalendarTimeGrid(minimumHourHeight: displayHourHeight, initialHour: CalendarGridLayout.initialHour(
                in: placements, selected: selectedOccurrenceID
            )) { hourHeight in
                CalendarDayColumn(
                    placements: placements,
                    collectionFor: collectionFor,
                    selectedOccurrenceID: $selectedOccurrenceID,
                    hourHeight: hourHeight,
                    showsHourLabels: true, day: day
                )
            }
            .id(day)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            String(localized: "Day view", bundle: .module)
        )
    }
}

/// The ruler and timed events must use the same scale as the window grows.
struct CalendarTimeGrid<Content: View>: View {
    let minimumHourHeight: CGFloat
    var initialHour = 0
    /// Room for the upper half of the first hour label, which stands on its line.
    @ScaledMetric(relativeTo: .caption) private var inset: CGFloat = 12
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { viewport in
            let height = max(minimumHourHeight, (viewport.size.height - inset) / 24)
            let overflow = max(0, height * 24 + inset - viewport.size.height)
            // Use an initial anchor so scrolling remains under the user's control after sync.
            let offset = min(1, CGFloat(initialHour) * height / max(1, overflow))
            ScrollView { content(height).padding(.top, inset) }
                .defaultScrollAnchor(UnitPoint(x: 0.5, y: offset))
        }
    }
}

/// A line between hours or days.
struct CalendarGridLine: View {
    @Environment(\.brevTheme) private var theme
    let axis: Axis
    var opacity = BrevSeparator.interiorOpacity

    var body: some View {
        BrevHairline(BrevSeparator.color(for: theme, opacity: opacity), axis: axis)
    }
}

/// Sets the all-day events apart from the hours below them.
struct CalendarAllDayBackground: ViewModifier {
    #if os(iOS)
    @Environment(\.brevTheme) private var theme
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content.overlay(alignment: .bottom) {
            CalendarGridLine(axis: .horizontal, opacity: BrevSeparator.edgeOpacity)
        }
        #else
        content.background(theme.bgSecondary.color)
        #endif
    }
}

/// The horizontal all-day strip shared by the day and week grids —
/// one chip per all-day or spanning event covering the day.
struct AllDayStrip: View {
    @Environment(\.brevTheme) private var theme

    let events: [PIMEventOccurrence]
    let collectionFor: (PIMEvent) -> PIMCollection?
    @Binding var selectedOccurrenceID: PIMEventOccurrence.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            ForEach(events) { occurrence in
                CalendarEventChip(
                    occurrence: occurrence,
                    collection: collectionFor(occurrence.event),
                    isSelected: selectedOccurrenceID == occurrence.id
                ) {
                    selectedOccurrenceID = occurrence.id
                }
            }
        }
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CalendarAllDayBackground())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            String(localized: "All-day events", bundle: .module)
        )
    }
}

/// One tappable event chip — a colored leading bar plus the title,
/// used by the all-day strip and the month cells.
struct CalendarEventChip: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar

    let occurrence: PIMEventOccurrence
    let collection: PIMCollection?
    let isSelected: Bool
    var overview = false
    let action: () -> Void

    private var event: PIMEvent { occurrence.event }

    var body: some View {
        Button(action: action) {
            HStack(spacing: BrevSpacing.xs) {
                RoundedRectangle(cornerRadius: BrevRadius.sm)
                    .fill(chipColor)
                    .frame(width: overview ? nil : 3, height: overview ? 12 : nil)
                    .accessibilityHidden(true)
                if !overview {
                    Text(
                        event.summary
                            ?? CalendarEventPresentation.untitledTitle()
                    )
                    .brevFont(.caption, desktopSize: 12)
                    .foregroundStyle(theme.textPrimary.color)
                    .strikethrough(event.status == .cancelled)
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, BrevSpacing.xs)
            .padding(.vertical, BrevSpacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: BrevRadius.sm)
                    .fill(isSelected ? theme.selection.color : restingFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The color bar must follow the label, even in a tall month cell.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(
            CalendarEventPresentation.accessibilityLabel(
                for: occurrence,
                calendar: calendar
            )
        )
        .accessibilityAddTraits(
            isSelected ? .isSelected : []
        )
    }

    private var restingFill: Color {
        #if os(macOS)
        chipColor.opacity(CalendarDayColumn.eventTintOpacity)
        #else
        theme.bgSecondary.color
        #endif
    }

    /// The collection's provider color, or the theme info color when the
    /// provider sent none (Rule 1 exempts data-driven colors).
    private var chipColor: Color {
        guard let hex = collection?.colorHex else {
            return theme.info.color
        }
        return BrevColor(hex).color
    }
}

/// The hour-lane grid for one day, shared by the day view (full height,
/// hour labels) and the week view (compact, labels only on the leading
/// column).
struct CalendarDayColumn: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar

    let placements: [CalendarGridLayout.LanePlacement]
    let collectionFor: (PIMEvent) -> PIMCollection?
    @Binding var selectedOccurrenceID: PIMEventOccurrence.ID?
    /// Points per hour — 48 in the day view, tighter in week columns.
    var hourHeight: CGFloat = 48
    /// Whether a leading hour ruler renders inside this column.
    var showsHourLabels = true
    var day: Date?
    var overview = false
    /// Width of the hour ruler; scales with the hour labels.
    @ScaledMetric(relativeTo: .caption) private var rulerWidth: CGFloat = 48

    @ScaledMetric(relativeTo: .caption) private var lineHeight: CGFloat = 16
    private let hours = 0 ..< 24
    /// How much of its calendar's colour an event is filled with.
    #if os(macOS)
    static let eventTintOpacity = 0.18
    #else
    static let eventTintOpacity = 0.14
    #endif

    var body: some View {
        HStack(spacing: 0) {
            if showsHourLabels {
                hourRuler
            }
            gridArea
        }
    }

    private var hourRuler: some View {
        VStack(spacing: 0) {
            ForEach(hours, id: \.self) { hour in
                Text(verbatim: CalendarGridLayout.hourLabel(hour, calendar: calendar))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .monospacedDigit()
                    .alignmentGuide(.top) { $0[VerticalAlignment.center] }
                    .frame(height: hourHeight, alignment: .top)
            }
        }
        .frame(width: rulerWidth)
        .accessibilityHidden(true)
    }

    private var gridArea: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Hour gridlines.
                VStack(spacing: 0) {
                    ForEach(hours, id: \.self) { _ in
                        VStack(spacing: 0) {
                            CalendarGridLine(axis: .horizontal)
                            Spacer(minLength: 0)
                        }
                        .frame(height: hourHeight, alignment: .top)
                    }
                }
                // Event blocks.
                ForEach(placements) { placement in
                    eventBlock(placement, width: geo.size.width)
                }
                if let day, calendar.isDateInToday(day) {
                    TimelineView(.everyMinute) { clock in
                        let time = calendar.dateComponents([.hour, .minute], from: clock.date)
                        let position = CGFloat(time.hour ?? 0) + CGFloat(time.minute ?? 0) / 60
                        // A line through a meeting title looks like a cancelled event.
                        let y = position * hourHeight
                        let occupied = placements.contains { placement in
                            let start = CGFloat(placement.startMinute / 60) * hourHeight
                            return y >= start && y < start + blockHeight(placement)
                        }
                        Rectangle().fill(theme.semanticAccent.color)
                            .frame(maxWidth: occupied ? 6 : .infinity)
                            .frame(height: 1)
                            .overlay(alignment: .leading) {
                                Circle().fill(theme.semanticAccent.color).frame(width: 6, height: 6)
                            }
                            .offset(y: y)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(height: hourHeight * 24)
    }

    private func blockHeight(_ placement: CalendarGridLayout.LanePlacement) -> CGFloat {
        max(CGFloat(placement.durationMinutes / 60) * hourHeight, 18)
    }

    private func eventBlock(
        _ placement: CalendarGridLayout.LanePlacement,
        width: CGFloat
    ) -> some View {
        let laneWidth = width / CGFloat(max(placement.laneCount, 1))
        let x = laneWidth * CGFloat(placement.lane)
        let y = CGFloat(placement.startMinute / 60) * hourHeight
        let height = blockHeight(placement)
        let occurrence = placement.occurrence
        let event = occurrence.event
        let tint = blockColor(for: event)
        let selected = selectedOccurrenceID == occurrence.id
        let lines = max(1, Int((height - 2 * BrevSpacing.xxs) / lineHeight))
        #if os(iOS)
        let showTime = lines >= 2 && (showsHourLabels || lines >= 3) && laneWidth >= 104 * lineHeight / 16
        let titleLines = min(lines - (showTime ? 1 : 0), 3)
        #else
        let showTime = lines >= 2
        let titleLines = lines >= 3 ? 2 : 1
        #endif
        return Button {
            selectedOccurrenceID = occurrence.id
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if overview {
                    Color.clear
                } else {
                    let title = event.summary ?? CalendarEventPresentation.untitledTitle()
                    Group {
                        #if os(iOS)
                        if titleLines >= 2, laneWidth < 82 * lineHeight / 16 {
                            let words = title.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(words.indices, id: \.self) { index in
                                    Text(verbatim: String(words[index])).lineLimit(1)
                                }
                            }
                        } else {
                            Text(title)
                        }
                        #else
                        Text(title)
                        #endif
                    }
                    .brevFont(.caption, desktopSize: 12)
                    .foregroundStyle(theme.textPrimary.color)
                    .strikethrough(event.status == .cancelled)
                    .fontWeight(.semibold)
                    .lineLimit(titleLines)
                    if showTime {
                        Text(CalendarEventPresentation.agendaTimeText(
                            for: occurrence,
                            calendar: calendar
                        ))
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .minimumScaleFactor(0.8)
                        .lineLimit(1)
                    }
                }
            }
            .padding(.leading, BrevSpacing.sm)
            .padding(.trailing, BrevSpacing.xxs)
            .padding(.vertical, BrevSpacing.xxs)
            .frame(
                width: max(1, laneWidth - 2),
                height: height,
                alignment: .topLeading
            )
            .background(selected ? theme.selection.color : tint.opacity(overview ? 0.38 : Self.eventTintOpacity))
            // Without it the hour lines run through the text.
            .background(theme.bgPrimary.color)
            .overlay(alignment: .leading) { tint.frame(width: 3) }
            .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: BrevRadius.sm)
                        .strokeBorder(theme.semanticAccent.color, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x, y: y)
        .accessibilityLabel(
            CalendarEventPresentation.accessibilityLabel(
                for: occurrence,
                calendar: calendar
            )
        )
        .accessibilityAddTraits(
            selectedOccurrenceID == occurrence.id ? .isSelected : []
        )
    }

    private func blockColor(for event: PIMEvent) -> Color {
        guard let hex = collectionFor(event)?.colorHex else {
            return theme.info.color
        }
        return BrevColor(hex).color
    }
}
