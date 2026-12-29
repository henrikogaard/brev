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
import BrevBackend
@testable import BrevMail
import BrevSettings
import Foundation
import SwiftUI
import Testing

/// "Time format" in Settings → General is for every time Brev writes, not only the calendar's.
@Suite("Time format")
@MainActor
struct TimeFormatTests {
    @Test("a window writes its times with the clock chosen in Settings", arguments: [
        (.twentyFourHour, "en_US", "15:05"), (.twelveHour, "en_GB", "3:05"), (.system, "en_US", "3:05"),
        (.system, "en_GB", "15:05"),
    ] as [(CalendarClockFormat, String, String)])
    func windowClock(format: CalendarClockFormat, region: String, expected: String) throws {
        let suite = "TimeFormatTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(format.rawValue, forKey: CalendarClockFormat.key)

        let seen = SeenLocale()
        let host = NSHostingView(rootView: LocaleReader(seen: seen)
            .brevRootAppearance(session: Self.session(), defaults: defaults)
            .environment(\.locale, Locale(identifier: region)))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        host.layoutSubtreeIfNeeded()

        let afternoon = try #require(Calendar.current.date(bySettingHour: 15, minute: 5, second: 0, of: Date()))
        #expect(try OutboxList.time(of: afternoon, locale: #require(seen.locale)).hasPrefix(expected))
    }

    @Test("a toast uses the same clock")
    func clockWithoutAView() throws {
        let suite = "TimeFormatTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(CalendarClockFormat.displayLocale(defaults: defaults) == .autoupdatingCurrent)
        defaults.set(CalendarClockFormat.twentyFourHour.rawValue, forKey: CalendarClockFormat.key)
        #expect(CalendarClockFormat.displayLocale(defaults: defaults).hourCycle == .zeroToTwentyThree)
    }

    @Test("the Outbox gives the day of an older change, without the year")
    func olderChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try #require(calendar.date(from: DateComponents(year: 2024, month: 6, day: 4, hour: 9, minute: 30)))
        let text = OutboxList.time(of: date, calendar: calendar, locale: Locale(identifier: "en_GB"))
        #expect(text.contains("4 Jun") && text.contains("9:30"))
        #expect(!text.contains("2024"))
    }

    private static func session() -> AppSession {
        AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: EmptyTokenStore(),
            loginCoordinator: { AppSession.LoginResult(backend: MockBackend(), account: MockBackend().account) }
        )
    }
}

private actor EmptyTokenStore: TokenStore {
    func token(for accountID: String) -> Token? { nil }
    func setToken(_ token: Token, for accountID: String) {}
    func clearToken(for accountID: String) {}
}

@MainActor
private final class SeenLocale {
    var locale: Locale?
}

private struct LocaleReader: View {
    @Environment(\.locale) private var locale
    let seen: SeenLocale

    var body: some View {
        let _ = seen.locale = locale
        Color.clear
    }
}
#endif
