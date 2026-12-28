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

import BrevBackend
import Foundation
import Testing

struct ISO8601TimeTests {
    private static let samples = [
        "1969-12-31T23:59:59Z", "2000-02-29T00:00:00Z", "2024-02-29T23:59:59.999Z", "2026-12-01T12:00:00.5Z",
        "2026-07-15T14:30:45+02:00", "2026-07-15T14:30:45.250+05:45", "2026-07-15T14:30:45-0700",
        "2026-13-01T00:00:00Z", "2026-12-01T12:00:00", "2026-12-01", "not a date", ""
    ]

    private static func milliseconds(_ date: Date?) -> Int? {
        date.map { Int(($0.timeIntervalSince1970 * 1000).rounded()) }
    }

    @Test("reads the same dates as new formatters, also from many threads at once")
    func readsLikeNewFormatters() async {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        let expected = Self.samples.map { Self.milliseconds(precise.date(from: $0) ?? plain.date(from: $0)) }
        #expect(expected.compactMap { $0 }.count == 7)

        await withTaskGroup(of: [[Int?]].self) { group in
            for _ in 0 ..< 8 {
                group.addTask {
                    (0 ..< 50).map { _ in Self.samples.map { Self.milliseconds(ISO8601Time.date(from: $0)) } }
                }
            }
            for await rounds in group {
                #expect(rounds.allSatisfy { $0 == expected })
            }
        }
    }

    @Test("writes UTC with whole seconds")
    func writesUTC() {
        #expect(ISO8601Time.string(from: Date(timeIntervalSince1970: 1_709_251_199.75)) == "2024-02-29T23:59:59Z")
        #expect(ISO8601Time.string(from: Date(timeIntervalSince1970: -1)) == "1969-12-31T23:59:59Z")
    }
}
