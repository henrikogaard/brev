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
import AppKit
import BrevCalendar
@testable import BrevMail
import BrevThemes
import Foundation
import SnapshotTesting
import SwiftUI
import Testing

/// Keep the organizer references at one pixel per point on both Retina
/// desktops and headless CI runners, regardless of the current main screen.
@MainActor
func organizerImage(of host: NSViewController, size: CGSize) -> NSImage {
    let view = host.view
    view.frame.size = size
    view.layoutSubtreeIfNeeded()
    let pixels = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bitmapFormat: .alphaFirst, bytesPerRow: 0, bitsPerPixel: 0
    )!
    pixels.size = size
    view.cacheDisplay(in: view.bounds, to: pixels)
    let image = NSImage(size: size)
    image.addRepresentation(pixels)
    return image
}

/// Snapshot coverage for the Calendar grid layouts (ADR-0072 #6).
/// Set RECORD_SNAPSHOTS=YES to record or refresh the baselines.
@Suite("Calendar grid snapshots")
@MainActor
struct CalendarGridSnapshotTests {
    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    /// 2026-09-21 is a Monday — a clean anchor for week/month fixtures.
    private static let monday = Date(timeIntervalSince1970: 1_789_992_000)

    private static func event(
        id: String,
        summary: String,
        hour: Int,
        minute: Int = 0,
        durationMinutes: Int = 60,
        isAllDay: Bool = false,
        status: PIMEventStatus = .confirmed
    ) -> PIMEventOccurrence {
        let start = utc.date(
            from: DateComponents(
                year: 2026, month: 9, day: 21, hour: hour, minute: minute
            )
        )!
        let record = PIMEvent(
            id: id,
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: id,
            summary: summary,
            start: start,
            end: isAllDay
                ? start.addingTimeInterval(86400)
                : start.addingTimeInterval(
                    TimeInterval(durationMinutes * 60)
                ),
            isAllDay: isAllDay,
            status: status,
            syncedAt: monday
        )
        return PIMEventOccurrence(
            id: record.id,
            event: record,
            originalStart: record.start,
            start: record.start,
            end: record.end,
            occurrenceIndex: nil
        )
    }

    private static let collection = PIMCollection(
        id: "c1",
        sourceID: "s1",
        kind: .calendar,
        displayName: "Work",
        colorHex: "#4A7FB5",
        isReadOnly: false,
        isPrimary: true,
        supportsSyncToken: true,
        providerKey: "c1",
        providerVersion: nil,
        isVisible: true,
        updatedAt: monday
    )

    @Test("the day column renders lanes and the hour ruler",
          arguments: ["light", "dark"])
    func dayColumn(mode: String) {
        let day = Self.monday
        let events = [
            Self.event(id: "e1", summary: "Standup", hour: 9,
                       durationMinutes: 30),
            Self.event(id: "e2", summary: "Design review", hour: 10,
                       durationMinutes: 90),
            Self.event(id: "e3", summary: "Overlap", hour: 10,
                       minute: 30, durationMinutes: 60),
        ]
        let placements = CalendarGridLayout.timedLanes(
            events,
            onDay: day,
            calendar: Self.utc
        )

        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarDayColumn(
            placements: placements,
            collectionFor: { _ in Self.collection },
            selectedOccurrenceID: .constant("e2"),
            hourHeight: 40,
            showsHourLabels: true
        )
        .frame(width: 420)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.calendar, Self.utc)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 960)

        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 420, height: 960)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "dayColumn-\(mode)",
            record: ProcessInfo.processInfo
                .environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("the month grid renders day cells with chips and overflow",
          arguments: ["light", "dark", "tall-dark"])
    func monthGrid(mode: String) {
        let weeks = CalendarGridLayout.monthWeeks(
            containing: Self.monday,
            calendar: Self.utc
        )
        let events: [PIMEventOccurrence] = [
            Self.event(id: "e1", summary: "Standup", hour: 9),
            Self.event(id: "e2", summary: "Review", hour: 11),
            Self.event(id: "e3", summary: "Lunch", hour: 12),
            Self.event(id: "e4", summary: "Extra", hour: 14),
        ]

        let size = mode == "tall-dark" ? CGSize(width: 1120, height: 960) : CGSize(width: 720, height: 560)
        let theme = mode.hasSuffix("dark") ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarMonthView(
            weeks: weeks,
            eventsFor: { day in
                CalendarGridLayout.events(
                    events,
                    onDay: day,
                    calendar: Self.utc
                )
            },
            collectionFor: { _ in Self.collection },
            selectedOccurrenceID: .constant(nil),
            onSelectDay: { _ in },
            now: Self.monday
        )
        .frame(width: size.width, height: size.height)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.calendar, Self.utc)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(origin: .zero, size: size)

        assertSnapshot(
            of: organizerImage(of: host, size: size),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "month-\(mode)",
            record: ProcessInfo.processInfo
                .environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("the week shows its days, hours and events apart from the background", arguments: ["light", "dark"])
    func week(mode: String) {
        let days = CalendarGridLayout.weekDays(containing: Self.monday, calendar: Self.utc)
        let events = [
            Self.event(id: "all", summary: "Offsite", hour: 0, isAllDay: true),
            Self.event(id: "e1", summary: "Standup", hour: 9, durationMinutes: 30),
            Self.event(id: "e2", summary: "Design review with the team", hour: 10, durationMinutes: 120),
            Self.event(id: "e3", summary: "Cancelled call", hour: 13, status: .cancelled),
        ]
        let size = CGSize(width: 900, height: 700)
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let view = CalendarWeekView(
            days: days,
            allDayFor: { CalendarGridLayout.allDayEvents(events, onDay: $0, calendar: Self.utc) },
            lanesFor: { CalendarGridLayout.timedLanes(events, onDay: $0, calendar: Self.utc) },
            collectionFor: { _ in Self.collection },
            selectedOccurrenceID: .constant(nil),
            now: days[2]
        )
        .frame(width: size.width, height: size.height)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.calendar, Self.utc)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(origin: .zero, size: size)

        assertSnapshot(
            of: organizerImage(of: host, size: size),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "week-\(mode)",
            record: ProcessInfo.processInfo
                .environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}
#endif
