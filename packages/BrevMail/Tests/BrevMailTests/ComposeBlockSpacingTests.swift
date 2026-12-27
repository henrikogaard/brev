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

#if os(macOS)
import AppKit
@testable import BrevMail
import Testing

/// Space around code blocks and tables in the Mac composer.
@Suite("Compose block spacing")
@MainActor
struct ComposeBlockSpacingTests {
    private static func storage(_ parts: [(text: String, block: String?)]) -> NSTextStorage {
        let storage = NSTextStorage()
        for part in parts {
            var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13)]
            attributes[ComposeRichTextAttribute.codeBlockID] = part.block
            storage.append(NSAttributedString(string: part.text, attributes: attributes))
        }
        return storage
    }

    /// The top of each paragraph's text, laid out like the composer does.
    private static func paragraphTops(_ storage: NSTextStorage) -> [CGFloat] {
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        let spacing = ComposeBlockSpacing()
        layoutManager.delegate = spacing
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        var tops: [CGFloat] = []
        layoutManager.enumerateLineFragments(
            forGlyphRange: layoutManager.glyphRange(for: container)
        ) { _, usedRect, _, _, _ in tops.append(usedRect.minY) }
        return tops
    }

    @Test("a code block keeps its lines together and its neighbours away")
    func codeBlock() {
        let plain = Self.paragraphTops(Self.storage([("Before\nlet a = 1\nlet b = 2\nAfter", nil)]))
        let spaced = Self.paragraphTops(Self.storage([
            ("Before\n", nil), ("let a = 1\nlet b = 2\n", "code"), ("After", nil)
        ]))
        let gaps: [CGFloat] = zip(spaced, plain).map { $0 - $1 }
        let space = ComposeBlockSpacing.paragraphSpacing
        #expect(gaps == [0, space, space, 2 * space])
    }

    @Test("two code blocks in a row stay two blocks")
    func neighbouringBlocks() {
        let storage = Self.storage([("one\n", "a"), ("two\n", "b")])
        #expect(ComposeBlockSpacing.startsBlock(at: 0, in: storage))
        #expect(ComposeBlockSpacing.endsBlock(at: 0, in: storage))
        #expect(ComposeBlockSpacing.startsBlock(at: 4, in: storage))
        #expect(ComposeBlockSpacing.endsBlock(at: 4, in: storage))
    }

    @Test("text after a table is pushed down, text inside it is not")
    func table() {
        let storage = Self.storage([("Cell\n", nil), ("After", nil)])
        let cell = NSMutableParagraphStyle()
        cell.textBlocks = [NSTextTableBlock(
            table: NSTextTable(), startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1
        )]
        storage.addAttribute(.paragraphStyle, value: cell, range: NSRange(location: 0, length: 5))
        #expect(!ComposeBlockSpacing.followsTable(at: 0, in: storage))
        #expect(ComposeBlockSpacing.followsTable(at: 5, in: storage))
        #expect(!ComposeBlockSpacing.followsTable(at: storage.length, in: storage))
    }
}
#endif
