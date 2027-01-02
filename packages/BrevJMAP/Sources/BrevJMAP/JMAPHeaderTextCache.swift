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

/// The searchable text of stored headers, normalized and held in memory only.
///
/// Lets a text search pass over rows that cannot match without decrypting them. It never decides that a row
/// matches: candidates are still read and checked with `PreparedSearchQuery.matches`.
final class JMAPHeaderTextCache: @unchecked Sendable {
    private struct Folder: Hashable {
        let accountID: String
        let folderID: String
    }

    private let maxBytes: Int
    private let lock = NSLock()
    private var texts: [Folder: [String: String]] = [:]
    private var bytes = 0
    private var revision = 0
    /// Normalizing follows the locale, so text from another locale cannot be compared.
    private var localeID = Locale.current.identifier

    /// - Parameter maxBytes: Text beyond this is not kept, and its rows are decrypted for every search.
    init(maxBytes: Int = 16 * 1024 * 1024) {
        self.maxBytes = maxBytes
    }

    /// Changes whenever text is forgotten. Read it before the rows whose text is handed to `add`.
    var currentRevision: Int { lock.withLock { revision } }

    /// Every field that a search can match, normalized. The separator keeps text from matching across fields.
    static func text(for header: MessageHeader) -> String {
        let people = [header.from] + header.to + header.cc + header.bcc
        let fields = [header.subject, header.snippet] + people.flatMap { [$0.email, $0.name ?? ""] }
        let text = fields.map(SearchTextNormalizer.normalized).joined(separator: "\u{1}")
        return text.utf8.allSatisfy { $0 < 128 } ? text : text.precomposedStringWithCanonicalMapping
    }

    /// The words that must all occur in the text of a matching row. Empty when `query` has none.
    static func needles(of query: PreparedSearchQuery) -> [String] {
        [query.normalizedText, query.normalizedFrom, query.normalizedTo, query.normalizedSubject]
            .compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// The known text in `accountID`, by folder ID and then message ID.
    func texts(accountID: String) -> [String: [String: String]] {
        lock.withLock {
            forgetOtherLocaleUnlocked()
            return Dictionary(uniqueKeysWithValues: texts.filter { $0.key.accountID == accountID }
                .map { ($0.key.folderID, $0.value) })
        }
    }

    /// Whether a row with this text can match `needles`. Can be true for a row that does not match.
    static func canMatch(_ text: String, needles: [String]) -> Bool {
        needles.allSatisfy { SearchTextNormalizer.containsNormalized(text, needle: $0) }
    }

    /// Keeps the text of rows read since `revision`, unless a row has been written meanwhile.
    func add(_ rows: [(header: MessageHeader, text: String)], accountID: String, readAt revision: Int) {
        lock.withLock {
            forgetOtherLocaleUnlocked()
            guard revision == self.revision else { return }
            for (header, text) in rows where bytes + text.utf8.count <= maxBytes {
                let folder = Folder(accountID: accountID, folderID: header.folderID)
                bytes += text.utf8.count - (texts[folder]?[header.id]?.utf8.count ?? 0)
                texts[folder, default: [:]][header.id] = text
            }
        }
    }

    /// Forgets messages that were written or deleted, in every folder. Call after the change is committed, since
    /// a search reads the old row until then.
    func forget(accountID: String, messageIDs: Set<String>) {
        lock.withLock {
            revision += 1
            for folder in texts.keys where folder.accountID == accountID {
                for id in messageIDs {
                    bytes -= texts[folder]?.removeValue(forKey: id)?.utf8.count ?? 0
                }
            }
        }
    }

    /// Forgets one folder, or the whole account when `folderID` is `nil`.
    func forget(accountID: String, folderID: String?) {
        lock.withLock {
            revision += 1
            for folder in texts.keys where folder.accountID == accountID && folder.folderID == folderID ?? folder.folderID {
                bytes -= texts.removeValue(forKey: folder)?.values.reduce(0) { $0 + $1.utf8.count } ?? 0
            }
        }
    }

    private func forgetOtherLocaleUnlocked() {
        let current = Locale.current.identifier
        guard current != localeID else { return }
        localeID = current
        texts = [:]
        bytes = 0
        revision += 1
    }
}
