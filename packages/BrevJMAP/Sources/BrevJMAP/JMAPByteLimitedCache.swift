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

/// Values by message ID that together stay within a number of bytes. The least recently read go first.
struct JMAPByteLimitedCache<Value> {
    private struct Entry {
        let value: Value
        let bytes: Int
        var lastUse: Int
    }

    let maxBytes: Int
    private let size: (Value) -> Int
    private var entries: [String: Entry] = [:]
    private var uses = 0
    private(set) var bytes = 0

    init(maxBytes: Int, size: @escaping (Value) -> Int) {
        self.maxBytes = maxBytes
        self.size = size
    }

    /// Returns the value and marks it as just read.
    mutating func value(for id: String) -> Value? {
        uses += 1
        entries[id]?.lastUse = uses
        return entries[id]?.value
    }

    /// Stores a value and drops others to make room. A value over the limit is not kept.
    mutating func insert(_ value: Value, for id: String) {
        remove(id)
        let added = size(value)
        guard added <= maxBytes else { return }
        uses += 1
        entries[id] = Entry(value: value, bytes: added, lastUse: uses)
        bytes += added
        guard bytes > maxBytes else { return }
        for (id, _) in entries.sorted(by: { $0.value.lastUse < $1.value.lastUse }) {
            guard bytes > maxBytes else { return }
            remove(id)
        }
    }

    mutating func remove(_ id: String) {
        bytes -= entries.removeValue(forKey: id)?.bytes ?? 0
    }

    mutating func removeAll() {
        entries.removeAll()
        bytes = 0
    }
}

extension JMAPByteLimitedCache<MessageBody> {
    /// Counts the text of each body. Attachments hold only their names and IDs.
    static func bodies(maxBytes: Int) -> Self {
        Self(maxBytes: maxBytes) { body in
            512 + (body.html?.utf8.count ?? 0) + (body.plainText?.utf8.count ?? 0) + body.attachments.count * 512
        }
    }
}
