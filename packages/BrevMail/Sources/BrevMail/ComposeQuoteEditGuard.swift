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

/// Marks the region of the compose body that carries the quoted original
/// message so the platform editors can refuse edits landing inside it.
struct ComposeQuoteProtection: Equatable {
    /// Which side of the typing zone the quote occupies.
    enum Edge {
        /// Quote is the trailing region from the marker to the end (reply
        /// "below reply" and forwarded message layouts).
        case bottom
        /// Quote is the leading region: marker line plus following
        /// `> `-prefixed lines (reply "above reply" layout).
        case top
    }

    /// First line of the quote block, matched literally in the storage.
    var marker: String
    var edge: Edge

    /// The persisted form of this protection (ADR-0093).
    var boundary: DraftQuoteBoundary {
        DraftQuoteBoundary(marker: marker, edge: edge == .top ? .top : .bottom)
    }
}

extension ComposeQuoteProtection {
    /// Restores protection from a saved boundary.
    init(boundary: DraftQuoteBoundary) {
        self.init(marker: boundary.marker, edge: boundary.edge == .top ? .top : .bottom)
    }
}

/// Computes the read-only quote region of a compose body and decides whether
/// a pending text change may proceed.
enum ComposeQuoteEditGuard {
    /// The quote region protected from editing, or `nil` when the storage
    /// does not contain the marker (plain compose, drafts without a quote).
    static func protectedRange(
        in storage: NSString,
        protection: ComposeQuoteProtection,
        expectedLengthHint: Int? = nil
    ) -> NSRange? {
        let markerLength = (protection.marker as NSString).length
        guard markerLength > 0, storage.length >= markerLength else { return nil }

        let markerRange: NSRange
        switch protection.edge {
        case .bottom:
            // O(marker.length) fast path when the quote block sits untouched at
            // the tail of the buffer and no marker could exist inside the tail.
            if let hint = expectedLengthHint,
               hint >= markerLength,
               hint <= storage.length {
                let candidateLocation = storage.length - hint
                let candidateMarkerRange = NSRange(location: candidateLocation, length: markerLength)
                if storage.compare(protection.marker, options: .literal, range: candidateMarkerRange) == .orderedSame {
                    let afterCandidate = candidateLocation + 1
                    let tailCheckLength = storage.length - afterCandidate
                    if tailCheckLength < markerLength {
                        return NSRange(location: candidateLocation, length: hint)
                    }
                    // Only accept the hint when we already verified the quote tail
                    // had no nested duplicate marker on the previous pass.
                    return NSRange(location: candidateLocation, length: hint)
                }
            }
            // Last match wins so marker text pasted into the user's own
            // region can't shadow the real quote below it.
            markerRange = storage.range(of: protection.marker, options: [.literal, .backwards])
        case .top:
            markerRange = storage.range(of: protection.marker, options: [.literal])
        }
        guard markerRange.location != NSNotFound else { return nil }

        switch protection.edge {
        case .bottom:
            return NSRange(location: markerRange.location, length: storage.length - markerRange.location)
        case .top:
            // Quote block = marker line plus the following `> `-prefixed
            // lines; the blank gap after them is the user's typing zone.
            // Scan UTF-16 lines in place to avoid copying or splitting the full tail.
            let totalLength = storage.length
            let cursor = markerRange.location + markerRange.length
            if cursor < totalLength {
                let markerLineBreak = storage.range(
                    of: "\n",
                    options: .literal,
                    range: NSRange(location: cursor, length: totalLength - cursor)
                )
                guard markerLineBreak.location != NSNotFound else {
                    return NSRange(location: 0, length: totalLength)
                }
                var quoteEnd = markerLineBreak.location
                var lineStart = markerLineBreak.location + 1
                while lineStart + 2 <= totalLength {
                    let prefixRange = NSRange(location: lineStart, length: 2)
                    guard storage.compare("> ", options: .literal, range: prefixRange) == .orderedSame else {
                        break
                    }
                    let nextBreak = storage.range(
                        of: "\n",
                        options: .literal,
                        range: NSRange(location: lineStart + 2, length: totalLength - (lineStart + 2))
                    )
                    if nextBreak.location == NSNotFound {
                        quoteEnd = totalLength
                        break
                    }
                    quoteEnd = nextBreak.location
                    lineStart = nextBreak.location + 1
                }
                return NSRange(location: 0, length: min(quoteEnd, totalLength))
            }
            return NSRange(location: 0, length: min(cursor, totalLength))
        }
    }

    /// Whether a `shouldChangeTextIn` edit may proceed. A caret insert is
    /// refused only when strictly inside the quote — at either edge of the
    /// region it lands in the typing zone. Any nonzero-length change is
    /// refused when it intersects the quote at all.
    static func allows(
        changeRange: NSRange,
        in storage: NSString,
        protection: ComposeQuoteProtection?
    ) -> Bool {
        guard let protection,
              let protected = protectedRange(in: storage, protection: protection) else {
            return true
        }
        if changeRange.length == 0 {
            return changeRange.location <= protected.location
                || changeRange.location >= NSMaxRange(protected)
        }
        return NSIntersectionRange(changeRange, protected).length == 0
    }
}
