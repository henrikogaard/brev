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

/// The decoded records of a PIM store's JSON files, kept until a file changes.
///
/// Another store instance can rewrite a file, and removing a source deletes it, so every read first
/// compares the file on disk with the one the records came from.
struct PIMFileRecordCache<Record: Sendable> {
    /// Identifies one version of a file. An atomic write replaces the file, which changes its inode.
    private struct Stamp: Equatable {
        let inode: UInt64
        let byteCount: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        /// Times without a zone follow the device, so a decoded task also depends on where it is.
        let localTimeZone: String

        /// Nil when the file cannot be inspected, for instance because it does not exist.
        init?(of url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            inode = UInt64(info.st_ino)
            byteCount = Int64(info.st_size)
            #if canImport(Darwin)
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            #else
            modifiedSeconds = info.st_mtim.tv_sec
            modifiedNanoseconds = info.st_mtim.tv_nsec
            #endif
            localTimeZone = ICSParser.localTimeZone.identifier
        }
    }

    private var entries: [String: (stamp: Stamp, records: [Record])] = [:]

    /// The records in the file, or none when it does not exist. `decode` runs only when the file is
    /// new or has changed.
    mutating func records(at url: URL, decode: (Data) throws -> [Record]) throws -> [Record] {
        // Taken before the read, so a write in between is noticed the next time.
        let stamp = Stamp(of: url)
        if let entry = entries[url.path], entry.stamp == stamp { return entry.records }
        entries[url.path] = nil
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch where isPIMStoreMissingPathError(error) {
            return []
        }
        let records = try decode(data)
        if let stamp { entries[url.path] = (stamp, records) }
        return records
    }

    /// Replaces the file, creating its directory when needed.
    mutating func write(_ data: Data, of records: [Record], to url: URL) throws {
        entries[url.path] = nil
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        // Another instance may already have replaced the file again.
        if let stamp = Stamp(of: url), stamp.byteCount == data.count {
            entries[url.path] = (stamp, records)
        }
    }

    /// Deletes the file. A missing file is not an error.
    mutating func remove(at url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        entries[url.path] = nil
    }
}
