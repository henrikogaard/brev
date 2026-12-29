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

@testable import BrevSettings
import Foundation
import Testing

@Suite("Move Up and Move Down in a row's menu")
struct SettingsRowMovesTests {
    /// The list after the row at `index` was moved once.
    private func moved(_ list: [String], at index: Int, _ move: (SettingsRowMoves) -> (() -> Void)?) throws -> [String]? {
        var result = list
        let moves = try #require(SettingsRowMoves(index: index, count: list.count) { source, destination in
            // The order SwiftUI's own `onMove` uses.
            let row = result[source.first!]
            result.insert(row, at: destination)
            result.remove(at: source.first! < destination ? source.first! : source.first! + 1)
        })
        guard let action = move(moves) else { return nil }
        action()
        return result
    }

    @Test("a row changes place with the one above or below it")
    func neighbours() throws {
        #expect(try moved(["a", "b", "c"], at: 1) { $0.up } == ["b", "a", "c"])
        #expect(try moved(["a", "b", "c"], at: 1) { $0.down } == ["a", "c", "b"])
    }

    @Test("the first row cannot go up and the last cannot go down")
    func edges() throws {
        #expect(try moved(["a", "b", "c"], at: 0) { $0.up } == nil)
        #expect(try moved(["a", "b", "c"], at: 0) { $0.down } == ["b", "a", "c"])
        #expect(try moved(["a", "b", "c"], at: 2) { $0.down } == nil)
        #expect(try moved(["a", "b", "c"], at: 2) { $0.up } == ["a", "c", "b"])
    }

    @Test("a single row has nowhere to go")
    func single() {
        #expect(SettingsRowMoves(index: 0, count: 1) { _, _ in } == nil)
    }
}
