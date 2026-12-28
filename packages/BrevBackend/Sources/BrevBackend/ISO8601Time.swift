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

import Foundation

/// Reads and writes ISO 8601 times without making a formatter for each one.
///
/// Making a formatter takes far longer than reading a date, and a mail sync reads thousands of them.
public enum ISO8601Time {
    private static let precise = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()

    private static let formatterLock = NSLock()
    private static let preciseFormatter = formatter([.withInternetDateTime, .withFractionalSeconds])
    private static let plainFormatter = formatter([.withInternetDateTime])

    /// The date in a text such as `2026-12-01T12:00:00Z`, with or without fractions of a second.
    public static func date(from text: String) -> Date? {
        if let date = (try? precise.parse(text)) ?? (try? plain.parse(text)) { return date }
        // Older systems read fewer spellings with a format style than with a formatter.
        return formatterLock.withLock { preciseFormatter.date(from: text) ?? plainFormatter.date(from: text) }
    }

    /// The date as text in UTC with whole seconds.
    public static func string(from date: Date) -> String {
        plain.format(date)
    }

    private static func formatter(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }
}
