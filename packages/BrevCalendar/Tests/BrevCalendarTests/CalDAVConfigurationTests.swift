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

@testable import BrevCalendar
import Foundation
import Testing

@Suite("CalDAVConfiguration")
struct CalDAVConfigurationTests {
    @Test("config round-trips through Codable")
    func codableRoundTrip() throws {
        let config = CalDAVConfiguration(
            principalURL: URL(string: "https://caldav.example.com/principals/user/")!,
            authMode: .oauth2,
            email: "user@example.com"
        )
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(CalDAVConfiguration.self, from: data)
        #expect(decoded == config)
    }
}
