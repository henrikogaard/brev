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

@testable import BrevBackend
import Darwin
import Foundation
import Testing

@Suite("IMAPDateParser lock-free RFC 5322 & INTERNALDATE performance", .serialized)
struct IMAPDateParserPerformanceTests {
    private static let legacyRFC5322Formats = [
        "EEE, d MMM yyyy HH:mm:ss Z",
        "d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm Z",
        "d MMM yyyy HH:mm Z",
        "EEE, d MMM yyyy HH:mm:ss zzz",
        "d MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm zzz",
        "d MMM yyyy HH:mm zzz",
        "EEE, d MMM yyyy HH:mm:ss",
        "d MMM yyyy HH:mm:ss",
        "EEE, d MMM yyyy HH:mm",
        "d MMM yyyy HH:mm"
    ]

    private static let legacyInternalDateFormats = [
        "d-MMM-yyyy HH:mm:ss Z",
        "d-MMM-yyyy HH:mm:ss zzz"
    ]

    private static func makeFormatters(_ formats: [String]) -> [DateFormatter] {
        formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            return formatter
        }
    }

    private static func legacyParseRFC5322(_ value: String, formatters: [DateFormatter]) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var candidates = [trimmed]
        var stripped = trimmed
        while stripped.hasSuffix(")") {
            guard let opening = stripped.lastIndex(of: "(") else { break }
            let prefix = stripped[..<opening].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prefix.isEmpty else { break }
            stripped = String(prefix)
        }
        if stripped != trimmed {
            candidates.append(stripped)
        }
        for candidate in candidates {
            for formatter in formatters {
                if let date = formatter.date(from: candidate) {
                    return date
                }
            }
        }
        return nil
    }

    private static func legacyParseInternalDate(_ value: String, formatters: [DateFormatter]) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for formatter in formatters {
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }
        return nil
    }

    @Test("fast RFC 5322 and INTERNALDATE parsers match DateFormatter across valid, edge, and invalid inputs")
    func parityWithDateFormatter() {
        let rfcFormatters = Self.makeFormatters(Self.legacyRFC5322Formats)
        let internalFormatters = Self.makeFormatters(Self.legacyInternalDateFormats)

        let rfcSamples: [String] = [
            "Sun, 27 Dec 2026 14:35:10 +0000",
            "Sun, 27 Dec 2026 14:35:10 +0100",
            "Sun, 27 Dec 2026 14:35:10 -0700",
            "Sun, 27 Dec 2026 14:35:10 +0530",
            "Sun, 27 Dec 2026 14:35:10 +0000 (UTC)",
            "Sun, 27 Dec 2026 14:35:10 +0200 (CEST)",
            "27 Dec 2026 14:35:10 +0000",
            "Sun, 27 Dec 2026 14:35 +0000",
            "27 Dec 2026 14:35 +0100",
            "Sun, 27 Dec 2026 14:35:10 GMT",
            "Sun, 27 Dec 2026 14:35:10 UTC",
            "27 Dec 2026 14:35 GMT",
            "Sun, 27 Dec 2026 14:35:10",
            "27 Dec 2026 14:35:10",
            "Sun, 27 Dec 2026 14:35",
            "27 Dec 2026 14:35",
            "Thu, 1 Jan 1970 00:00:00 +0000",
            "Thu, 29 Feb 2024 23:59:59 +0000",
            "Mon, 15 Jan 2024 09:05:03 -0500",
            "Tue, 20 Feb 2024 01:02:03 +0900",
            "Wed, 13 Mar 2024 12:00:00 +0000",
            "Thu, 4 Apr 2024 08:15:30 +0200",
            "Fri, 10 May 2024 16:45:00 -0400",
            "Sat, 15 Jun 2024 22:10:05 +0000",
            "Sun, 7 Jul 2024 07:07:07 +0000",
            "Mon, 19 Aug 2024 18:30:00 +0100",
            "Tue, 3 Sep 2024 04:20:10 -0800",
            "Thu, 31 Oct 2024 23:59:59 +0000",
            "Sat, 30 Nov 2024 11:11:11 +0000",
            "  Sun,  27  Dec  2026  09:05:00  +0000  ",
            "Sun, 27 Dec 2026 14:35:10 PST",
            // Invalid or mismatched weekday cases must agree with DateFormatter (nil).
            "Mon, 27 Dec 2026 14:35:10 +0000",
            "29 Feb 2025 12:00:00 +0000",
            "32 Dec 2026 12:00:00 +0000",
            "27 Foo 2026 12:00:00 +0000",
            "27 Dec 2026 25:00:00 +0000",
            "27 Dec 2026 12:60:00 +0000",
            "",
            "   ",
            "not-a-date"
        ]
        for sample in rfcSamples {
            let expected = Self.legacyParseRFC5322(sample, formatters: rfcFormatters)
            let actual = IMAPDateParser.date(from: sample)
            #expect(
                actual == expected,
                "RFC 5322 mismatch for '\(sample)': actual=\(String(describing: actual)) expected=\(String(describing: expected))"
            )
        }

        let internalSamples: [String] = [
            "27-Dec-2026 14:35:10 +0000",
            "7-Jan-2026 09:05:03 +0100",
            "29-Feb-2024 23:59:59 -0500",
            "15-Aug-2024 12:00:00 GMT",
            "15-Aug-2024 12:00:00 UTC",
            "15-Aug-2024 12:00:00 PST",
            " 01-Jan-1970 00:00:00 +0000 ",
            "29-Feb-2025 12:00:00 +0000",
            "31-Apr-2026 12:00:00 +0000",
            "",
            "garbage"
        ]
        for sample in internalSamples {
            let expected = Self.legacyParseInternalDate(sample, formatters: internalFormatters)
            let actual = IMAPDateParser.internalDate(from: sample)
            #expect(
                actual == expected,
                "INTERNALDATE mismatch for '\(sample)': actual=\(String(describing: actual)) expected=\(String(describing: expected))"
            )
        }
    }

    @Test("alternating Release CPU benchmark: cached DateFormatter vs lock-free IMAPDateParser")
    func alternatingDateParserBenchmark() {
        let rfcFormatters = Self.makeFormatters(Self.legacyRFC5322Formats)
        let internalFormatters = Self.makeFormatters(Self.legacyInternalDateFormats)

        // Realistic mix of RFC 5322 Date headers (with/without comments, with/without seconds, GMT, offsets)
        // and IMAP INTERNALDATE values across 1,000 envelopes (2,000 parses per run).
        let templates = [
            "Sun, 27 Dec 2026 14:35:10 +0000",
            "Sun, 27 Dec 2026 14:35:10 +0100 (CET)",
            "27 Dec 2026 14:35:10 -0500",
            "Sun, 27 Dec 2026 14:35 +0000",
            "Sun, 27 Dec 2026 14:35:10 GMT",
            "Thu, 29 Feb 2024 23:59:59 +0200",
            "Mon, 15 Jan 2024 09:05:03 -0800 (PST)",
            "27 Dec 2026 14:35:10"
        ]
        let internalTemplates = [
            "27-Dec-2026 14:35:10 +0000",
            "7-Jan-2026 09:05:03 +0100",
            "29-Feb-2024 23:59:59 -0500",
            "15-Aug-2024 12:00:00 GMT"
        ]
        let rfcCorpus = (0 ..< 1000).map { templates[$0 % templates.count] }
        let internalCorpus = (0 ..< 1000).map { internalTemplates[$0 % internalTemplates.count] }

        func measureLegacy() -> Double {
            let start = Self.threadCPUMs()
            var checksum: Double = 0
            for value in rfcCorpus {
                checksum += Self.legacyParseRFC5322(value, formatters: rfcFormatters)?.timeIntervalSince1970 ?? 0
            }
            for value in internalCorpus {
                checksum += Self.legacyParseInternalDate(value, formatters: internalFormatters)?.timeIntervalSince1970 ?? 0
            }
            let elapsed = Self.threadCPUMs() - start
            #expect(checksum > 0)
            return elapsed
        }

        func measureFast() -> Double {
            let start = Self.threadCPUMs()
            var checksum: Double = 0
            for value in rfcCorpus {
                checksum += IMAPDateParser.date(from: value)?.timeIntervalSince1970 ?? 0
            }
            for value in internalCorpus {
                checksum += IMAPDateParser.internalDate(from: value)?.timeIntervalSince1970 ?? 0
            }
            let elapsed = Self.threadCPUMs() - start
            #expect(checksum > 0)
            return elapsed
        }

        // Warm once.
        _ = measureLegacy()
        _ = measureFast()

        let runs = 7
        var legacyMs: [Double] = []
        var fastMs: [Double] = []
        for run in 0 ..< runs {
            if run.isMultiple(of: 2) {
                legacyMs.append(measureLegacy())
                fastMs.append(measureFast())
            } else {
                fastMs.append(measureFast())
                legacyMs.append(measureLegacy())
            }
        }

        let legacyMed = Self.median(legacyMs)
        let fastMed = Self.median(fastMs)
        print(
            String(
                format: "PERF backend.imap-date parses=%d runs=%d legacy_cpu_ms_med=%.3f [%.3f..%.3f] fast_cpu_ms_med=%.3f [%.3f..%.3f] speedup=%.1fx",
                rfcCorpus.count + internalCorpus.count,
                runs,
                legacyMed,
                legacyMs.min() ?? 0,
                legacyMs.max() ?? 0,
                fastMed,
                fastMs.min() ?? 0,
                fastMs.max() ?? 0,
                legacyMed / max(fastMed, 0.0001)
            )
        )
    }

    private static func threadCPUMs() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1_000_000.0
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
