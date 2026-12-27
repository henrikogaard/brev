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

/// The day-grouped agenda list inside the Calendar surface (ADR-0072).
///
/// Renders pre-grouped `DaySection`s — already filtered for hidden
/// collections and the local search query — with per-row collection color,
/// time range, title, and location. Cancelled events stay visible with a
/// strikethrough so a provider cancellation never looks like a deletion.
public struct CalendarAgendaView: View {
    /// Day buckets in chronological order.
    let days: [CalendarBrowsingModel.DaySection]
    /// Resolves an event's collection for color and provenance.
    let collectionFor: (PIMEvent) -> PIMCollection?
    /// Selection shared with the detail pane — an occurrence row ID.
    @Binding var selectedOccurrenceID: PIMEventOccurrence.ID?
    /// Clock for the "Today"/"Tomorrow" section titles.
    let now: Date

    public init(
        days: [CalendarBrowsingModel.DaySection],
        collectionFor: @escaping (PIMEvent) -> PIMCollection? = { _ in nil },
        selectedOccurrenceID: Binding<PIMEventOccurrence.ID?>,
        now: Date = Date()
    ) {
        self.days = days
        self.collectionFor = collectionFor
        _selectedOccurrenceID = selectedOccurrenceID
        self.now = now
    }

    public var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(days) { section in
                    Section {
                        ForEach(section.events) { occurrence in
                            let selected = selectedOccurrenceID == occurrence.id
                            Button { selectedOccurrenceID = occurrence.id } label: {
                                eventRow(occurrence)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(
                                top: 3, leading: BrevSpacing.md, bottom: 3, trailing: BrevSpacing.md
                            ))
                            .listRowBackground(PIMSelectionRowBackground(isSelected: selected))
                        }
                    } header: {
                        CalendarAgendaHeader(day: section.day, now: now)
                    }
                }
            }
            .listStyle(.plain)
            #if os(iOS)
                .contentMargins(.top, 0, for: .scrollContent)
                .listSectionSpacing(.compact)
            #endif
                .modifier(DirectorySelection(selection: $selectedOccurrenceID, proxy: proxy) {
                    days.flatMap { $0.events.map(\.id) }
                })
        }
        .accessibilityLabel(
            String(localized: "Calendar events", bundle: .module)
        )
    }

    private func eventRow(
        _ occurrence: PIMEventOccurrence
    ) -> some View {
        CalendarEventRowView(
            occurrence: occurrence,
            collection: collectionFor(occurrence.event)
        )
    }
}

/// Pair relative day labels with the date without repeating it on later days.
struct CalendarAgendaHeader: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar

    let day: Date?
    let now: Date

    var body: some View {
        let today = day.map { calendar.isDate($0, inSameDayAs: now) } ?? false
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            Text(day.map { CalendarEventPresentation.daySectionTitle(for: $0, calendar: calendar, now: now) }
                ?? String(localized: "Undated", bundle: .module))
                .brevFont(.subheadline, desktopSize: 13)
                .fontWeight(.semibold)
                .foregroundStyle(today ? theme.semanticAccent.color : theme.textPrimary.color)
            if let day, today || isTomorrow(day) {
                Text(day.formatted(CalendarGridLayout.displayStyle(.dateTime.weekday().month().day(), calendar: calendar)))
                    .brevFont(.subheadline, desktopSize: 13)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .textCase(nil)
        .padding(.vertical, BrevSpacing.xs)
        .pimSectionHeadingInset()
        .accessibilityElement(children: .combine)
    }

    private func isTomorrow(_ day: Date) -> Bool {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return false }
        return calendar.isDate(day, inSameDayAs: tomorrow)
    }
}

/// One event row in the agenda list — time range, title, location,
/// join-link and collection provenance. Extracted so the row renders
/// identically in the List and in snapshot fixtures (List rows do not
/// materialize inside a bare hosting controller).
public struct CalendarEventRowView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var timeWidth: CGFloat = 76
    @ScaledMetric(relativeTo: .subheadline) private var compactTimeWidth: CGFloat = 56

    /// The occurrence row — projected or raw — being rendered.
    let occurrence: PIMEventOccurrence
    let collection: PIMCollection?

    private var event: PIMEvent { occurrence.event }

    public init(
        occurrence: PIMEventOccurrence,
        collection: PIMCollection? = nil
    ) {
        self.occurrence = occurrence
        self.collection = collection
    }

    public var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    Text(CalendarEventPresentation.agendaTimeText(for: occurrence, calendar: calendar))
                        .brevFont(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                    eventSummary
                }
            } else {
                HStack(spacing: BrevSpacing.sm) {
                    timeColumn
                    eventSummary
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var timeColumn: some View {
        let times = CalendarEventPresentation.agendaTimes(for: occurrence, calendar: calendar)
        let cycle = (calendar.locale ?? .current).hourCycle
        let usesDayPeriod = cycle == .oneToTwelve || cycle == .zeroToEleven
        return VStack(alignment: .trailing, spacing: BrevSpacing.xxs) {
            Text(times.start)
                .brevFont(.subheadline, desktopSize: 14)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textPrimary.color)
            if let end = times.end {
                Text(end)
                    .brevFont(.caption, desktopSize: 12)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .monospacedDigit()
        .lineLimit(occurrence.start == nil || event.isAllDay ? 2 : 1)
        .multilineTextAlignment(.trailing)
        .minimumScaleFactor(0.8)
        .frame(width: usesDayPeriod ? timeWidth : compactTimeWidth, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CalendarEventPresentation.agendaTimeText(for: occurrence, calendar: calendar))
    }

    private var eventSummary: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(event.summary ?? CalendarEventPresentation.untitledTitle())
                .brevFont(.subheadline, desktopSize: 14)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textPrimary.color)
                .strikethrough(event.status == .cancelled)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)

            let metadata = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xxs))
                : AnyLayout(HStackLayout(spacing: BrevSpacing.sm))
            metadata {
                if let collection {
                    Text(collection.displayName)
                }
                if let location = event.location, !location.isEmpty {
                    HStack(spacing: BrevSpacing.xxs) {
                        Image(systemName: "mappin.and.ellipse")
                            .accessibilityHidden(true)
                        Text(location)
                    }
                }
                if event.conferenceURL != nil {
                    Image(systemName: "video")
                        .foregroundStyle(theme.semanticAccent.color)
                        .accessibilityLabel(String(localized: "Has a join link", bundle: .module))
                }
            }
            .brevFont(.caption, desktopSize: 12)
            .foregroundStyle(theme.textSecondary.color)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
        .padding(.vertical, BrevSpacing.sm)
        .padding(.horizontal, BrevSpacing.md)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(collectionColor)
                .frame(width: 3)
                .padding(.vertical, BrevSpacing.sm)
        }
    }

    /// The collection's provider color, or the theme info color when the
    /// provider sent none — never a literal (Rule 1 exempts data-driven
    /// colors; the hex comes from the collection record).
    private var collectionColor: Color {
        guard let hex = collection?.colorHex else {
            return theme.info.color
        }
        return BrevColor(hex).color
    }
}
