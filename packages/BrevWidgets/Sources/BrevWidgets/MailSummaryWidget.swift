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

#if canImport(WidgetKit)
import SwiftUI
import WidgetKit

/// Timeline entry for the mail summary widget: just the snapshot the
/// app last wrote, plus the entry date WidgetKit requires.
public struct MailSummaryEntry: TimelineEntry {
    public let date: Date
    public let snapshot: WidgetSnapshot?

    public init(date: Date = Date(), snapshot: WidgetSnapshot?) {
        self.date = date
        self.snapshot = snapshot
    }
}

/// Reloads on demand only — the app calls `WidgetCenter.reloadTimelines`
/// whenever it writes a fresh snapshot, so the provider never schedules
/// its own refresh cadence (ADR-0083; widgets do no sync work). The entries
/// for the coming midnights show the same mail with the day written right:
/// "14:32" turns into "Yesterday".
public struct MailSummaryProvider: TimelineProvider {
    private let store: WidgetSnapshotStore

    public init(store: WidgetSnapshotStore = WidgetSnapshotStore()) {
        self.store = store
    }

    public func placeholder(in context: Context) -> MailSummaryEntry {
        MailSummaryEntry(snapshot: WidgetSnapshot(
            generatedAt: .now,
            totalUnread: 3,
            previews: [
                WidgetMessagePreview(
                    senderName: String(localized: "Ina Berg", bundle: .module),
                    subject: String(localized: "Quarterly report", bundle: .module),
                    receivedAt: .now,
                    isUnread: true
                ),
                WidgetMessagePreview(
                    senderName: String(localized: "Jonas Lie", bundle: .module),
                    subject: String(localized: "Lunch tomorrow?", bundle: .module),
                    receivedAt: .now.addingTimeInterval(-900),
                    isUnread: true
                )
            ]
        ))
    }

    public func getSnapshot(in context: Context, completion: @escaping (MailSummaryEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        completion(MailSummaryEntry(snapshot: store.load()))
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<MailSummaryEntry>) -> Void) {
        let snapshot = store.load()
        let entries = Self.entryDates(from: .now, calendar: .current).map { MailSummaryEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .never))
    }

    /// Now and the next six midnights, when the day of each message changes.
    static func entryDates(from now: Date, calendar: Calendar) -> [Date] {
        let today = calendar.startOfDay(for: now)
        return [now] + (1 ... 6).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
    }
}

/// "Inbox" widget: how much is unread, and the newest messages. The small one
/// has room for two, the medium one for three that each open from the widget.
/// On iPhone and iPad it also fits the Lock Screen.
public struct MailSummaryWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: "eu.brevmail.brev.widgets.mail-summary",
            provider: MailSummaryProvider()
        ) { entry in
            MailSummaryWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "Inbox", bundle: .module))
        .description(String(localized: "Your newest messages and how many you haven’t read.", bundle: .module))
        .supportedFamilies(Self.families)
    }

    private static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline]
        #else
        [.systemSmall, .systemMedium]
        #endif
    }
}
#endif
