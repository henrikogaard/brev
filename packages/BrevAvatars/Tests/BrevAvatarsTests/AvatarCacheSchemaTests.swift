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

@testable import BrevAvatars
import Foundation
import SQLite3
import Testing

@Suite("AvatarCache schema")
struct AvatarCacheSchemaTests {
    @Test("legacy etag column is migrated away without losing cached rows")
    func migratesLegacyEtagColumn() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrevAvatarsSchemaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let databaseURL = directory.appendingPathComponent("avatars.sqlite")
        defer { try? FileManager.default.removeItem(at: directory) }

        var database: OpaquePointer?
        #expect(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let legacySQL = """
        CREATE TABLE sender_avatar (
            email TEXT NOT NULL,
            preference_key TEXT NOT NULL,
            source TEXT NOT NULL,
            image_data BLOB,
            fetched_at INTEGER NOT NULL,
            expires_at INTEGER NOT NULL,
            etag TEXT,
            PRIMARY KEY (email, preference_key)
        );
        INSERT INTO sender_avatar (email, preference_key, source, image_data, fetched_at, expires_at, etag)
        VALUES ('alex@example.test', 'contacts=0;bimi=0;gravatar=0;favicon=1', 'favicon', X'010203', 100, 4102444800, 'stale');
        """
        #expect(sqlite3_exec(database, legacySQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
        database = nil

        let cache = try SQLiteAvatarCache(databaseURL: databaseURL)
        let avatar = await cache.cachedAvatar(
            for: "alex@example.test",
            preferences: AvatarPreferences(useContacts: false, useFavicon: true),
            now: Date(timeIntervalSince1970: 200)
        )
        #expect(avatar?.source == .favicon)
        #expect(avatar?.imageData == Data([1, 2, 3]))

        var migratedDatabase: OpaquePointer?
        #expect(sqlite3_open(databaseURL.path, &migratedDatabase) == SQLITE_OK)
        defer { sqlite3_close(migratedDatabase) }
        var statement: OpaquePointer?
        #expect(sqlite3_prepare_v2(migratedDatabase, "PRAGMA table_info(sender_avatar);", -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var columns: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) {
                columns.append(String(cString: name))
            }
        }
        #expect(!columns.contains("etag"))
    }

    @Test("disk-backed SQLiteAvatarCache enables WAL journal mode")
    func enablesWALJournalMode() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrevAvatarsWALTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let databaseURL = directory.appendingPathComponent("avatars.sqlite")
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = try SQLiteAvatarCache(databaseURL: databaseURL)
        _ = cache

        var database: OpaquePointer?
        #expect(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        #expect(sqlite3_prepare_v2(database, "PRAGMA journal_mode;", -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        let mode = sqlite3_column_text(statement, 0).map { String(cString: $0).lowercased() }
        #expect(mode == "wal")
    }

    @Test("finding expired and oldest rows uses an index, also after migrating an older database")
    func indexesDates() async throws {
        try await Self.withDatabaseURL { databaseURL in
            var database: OpaquePointer?
            #expect(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
            defer { sqlite3_close(database) }
            let legacySQL = """
            CREATE TABLE sender_avatar (
                email TEXT NOT NULL, preference_key TEXT NOT NULL, source TEXT NOT NULL, image_data BLOB,
                fetched_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, etag TEXT,
                PRIMARY KEY (email, preference_key)
            );
            """
            #expect(sqlite3_exec(database, legacySQL, nil, nil, nil) == SQLITE_OK)
            sqlite3_close(database)
            database = nil
            // Opening twice covers a database that already has the indexes.
            for _ in 0 ..< 2 {
                _ = try SQLiteAvatarCache(databaseURL: databaseURL)
            }
            #expect(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
            for query in [
                "DELETE FROM sender_avatar WHERE expires_at <= 1",
                "SELECT rowid FROM sender_avatar ORDER BY fetched_at LIMIT 64"
            ] {
                var statement: OpaquePointer?
                #expect(sqlite3_prepare_v2(database, "EXPLAIN QUERY PLAN \(query);", -1, &statement, nil) == SQLITE_OK)
                defer { sqlite3_finalize(statement) }
                #expect(sqlite3_step(statement) == SQLITE_ROW)
                let plan = sqlite3_column_text(statement, 3).map { String(cString: $0) }
                #expect(plan?.contains("INDEX sender_avatar_") == true)
            }
        }
    }

    @Test("pruning removes expired rows, then the oldest ones until the cache fits")
    func evictsOldestRows() async throws {
        try await Self.withDatabaseURL { databaseURL in
            let limit = 1024 * 1024
            let cache = try SQLiteAvatarCache(databaseURL: databaseURL, maximumByteCount: limit)
            let preferences = AvatarPreferences(useFavicon: true)
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            let image = Data(repeating: 1, count: 8 * 1024)
            // Twice the limit. One second between rows, so no pruning happens on the way.
            for index in 0 ..< 256 {
                let now = start.addingTimeInterval(TimeInterval(index))
                await cache.store(
                    ResolvedAvatar(email: "\(index)@example.test", source: .favicon, imageData: image),
                    preferences: preferences,
                    expiresAt: index == 255 ? now.addingTimeInterval(60) : now.addingTimeInterval(86400),
                    now: now
                )
            }
            let later = start.addingTimeInterval(1000)
            var kept: [Int] = []
            for index in 0 ..< 256
                where await cache.cachedAvatar(for: "\(index)@example.test", preferences: preferences, now: later) != nil {
                kept.append(index)
            }
            // The newest row had expired. Of the others, only the newest remain.
            let oldest = try #require(kept.first)
            #expect(kept == Array(oldest ..< 255))
            #expect(oldest > 0)
            #expect(kept.count > 32)
            #expect(kept.count * image.count <= limit)
        }
    }

    private static func withDatabaseURL(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrevAvatarsCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory.appendingPathComponent("avatars.sqlite"))
    }
}
