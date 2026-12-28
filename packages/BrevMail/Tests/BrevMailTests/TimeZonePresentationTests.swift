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

@testable import BrevMail
import Foundation
import Testing

@Suite("Time zones by city")
struct TimeZonePresentationTests {
    /// 5 October 2026, while Norway has summer time.
    private let date = Date(timeIntervalSince1970: 1_791_158_400)

    @Test("a zone is named by its city and how far it is from GMT")
    func titles() {
        #expect(TimeZonePresentation.title(for: "Europe/Oslo", at: date) == "Oslo (GMT+2)")
        #expect(TimeZonePresentation.title(for: "America/New_York", at: date) == "New York (GMT−4)")
        #expect(TimeZonePresentation.title(for: "UTC", at: date) == "UTC")
        #expect(TimeZonePresentation.title(for: "Not/A zone", at: date) == "Not/A zone")
    }

    @Test("UTC is one of the choices, and is found by its name")
    func utc() throws {
        let choices = TimeZonePresentation.choices(at: date)
        let found = choices.filter { TimeZonePresentation.matches($0, query: "utc") }
        #expect(found.map(\.id) == ["UTC"])
        #expect(try TimeZonePresentation.detail(of: #require(found.first)) == "GMT")
    }

    @Test("a city is found by its name, its region and its distance from GMT")
    func search() throws {
        let choices = TimeZonePresentation.choices(at: date)
        let oslo = try #require(choices.first { $0.id == "Europe/Oslo" })
        #expect(TimeZonePresentation.detail(of: oslo) == "Europe · GMT+2")
        for query in ["oslo", " Europe ", "gmt+2", ""] {
            #expect(TimeZonePresentation.matches(oslo, query: query), "\(query)")
        }
        #expect(!TimeZonePresentation.matches(oslo, query: "Bergen"))

        let newYork = try #require(choices.first { $0.id == "America/New_York" })
        for query in ["GMT-4", "GMT−4", "new york"] {
            #expect(TimeZonePresentation.matches(newYork, query: query), "\(query)")
        }
    }
}
