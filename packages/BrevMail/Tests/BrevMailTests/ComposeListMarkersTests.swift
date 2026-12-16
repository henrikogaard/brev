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

/// The macOS compose editor draws list markers itself because TextKit 1 does
/// not (2026-12-16: Bulleted List indented the line but showed no bullet).
@Suite("Compose list markers")
struct ComposeListMarkersTests {
    @Test("bulleted paragraphs get a bullet and plain ones none")
    func bullets() {
        let text = Self.body([("One", .disc), ("Plain", nil), ("Two", .disc)])
        #expect(ComposeListMarkers.items(in: text) == [
            .init(characterIndex: 0, marker: "•"),
            .init(characterIndex: 10, marker: "•")
        ])
    }

    @Test("numbered items count up within a list and restart after a break")
    func numbering() {
        let text = Self.body([("A", .decimal), ("B", .decimal), ("Plain", nil), ("C", .decimal), ("D", .disc)])
        #expect(ComposeListMarkers.items(in: text).map(\.marker) == ["1.", "2.", "1.", "•"])
    }

    @Test("an empty item between items keeps its marker and its number")
    func emptyItem() {
        let text = Self.body([("A", .decimal), ("", .decimal), ("C", .decimal)])
        #expect(ComposeListMarkers.items(in: text).map(\.marker) == ["1.", "2.", "3."])
    }

    @Test("the empty last line shows the next marker when a list waits for text there")
    func trailingLine() {
        let numbered = NSTextList(markerFormat: .decimal, options: 0)
        let listThenNewline = Self.body([("A", .decimal), ("", nil)])
        #expect(ComposeListMarkers.trailingMarker(in: listThenNewline, list: numbered) == "2.")
        let bullets = NSTextList(markerFormat: .disc, options: 0)
        #expect(ComposeListMarkers.trailingMarker(in: listThenNewline, list: bullets) == "•")
        #expect(ComposeListMarkers.trailingMarker(in: listThenNewline, list: nil) == nil)
        #expect(ComposeListMarkers.trailingMarker(in: NSAttributedString(), list: numbered) == "1.")
        // The last line holds text, so there is no empty line to mark.
        #expect(ComposeListMarkers.trailingMarker(in: Self.body([("A", .decimal)]), list: numbered) == nil)
    }

    @Test("a list command on the empty last line starts a pending list or turns the list off")
    func toggleOnEmptyLine() {
        let on = ComposeListMarkers.toggleOnEmptyLine(.disc, pending: nil, typingStyle: nil, textLength: 6)
        #expect(on.pending == ComposePendingList(markerFormat: .disc, location: 6))
        #expect(on.typingStyle.firstLineHeadIndent == 24)
        let switched = ComposeListMarkers.toggleOnEmptyLine(
            .decimal, pending: on.pending, typingStyle: on.typingStyle, textLength: 6
        )
        #expect(switched.pending?.markerFormat == .decimal)
        let off = ComposeListMarkers.toggleOnEmptyLine(
            .decimal, pending: switched.pending, typingStyle: switched.typingStyle, textLength: 6
        )
        #expect(off.pending == nil)
        #expect(off.typingStyle.textLists.isEmpty)
        #expect(off.typingStyle.firstLineHeadIndent == 0)
        // After Return in a list the typing style already carries the list.
        let afterReturn = ComposeListMarkers.toggleOnEmptyLine(
            .disc, pending: nil, typingStyle: Self.style(.disc), textLength: 6
        )
        #expect(afterReturn.pending == nil)
        #expect(afterReturn.typingStyle.textLists.isEmpty)
    }

    @Test("a pending list goes on the first text typed on its line and lapses when the caret leaves")
    func pendingList() {
        let pending = ComposePendingList(markerFormat: .decimal, location: 6)
        let storage = NSTextStorage(string: "Intro\n")
        #expect(!pending.apply(to: storage))
        #expect(pending.isPending(textLength: 6, selection: NSRange(location: 6, length: 0)))
        #expect(!pending.isPending(textLength: 6, selection: NSRange(location: 2, length: 0)))
        #expect(!pending.isPending(textLength: 5, selection: NSRange(location: 5, length: 0)))
        storage.append(NSAttributedString(string: "Item"))
        #expect(pending.isPending(textLength: 10, selection: NSRange(location: 10, length: 0)))
        #expect(pending.apply(to: storage))
        #expect(ComposeListMarkers.items(in: storage) == [.init(characterIndex: 6, marker: "1.")])
        #expect(ComposeRichTextHTMLSerializer.html(from: storage) == "Intro<ol><li>Item</li></ol>")
    }

    // MARK: - Helpers

    private static func style(_ format: NSTextList.MarkerFormat?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        if let format {
            style.textLists = [NSTextList(markerFormat: format, options: 0)]
            style.headIndent = 24
            style.firstLineHeadIndent = 24
        }
        return style
    }

    /// Builds one paragraph per entry, each with its own `NSTextList` like the
    /// editor's list command makes.
    private static func body(_ lines: [(String, NSTextList.MarkerFormat?)]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let suffix = index < lines.count - 1 ? "\n" : ""
            result.append(NSAttributedString(
                string: line.0 + suffix,
                attributes: [.paragraphStyle: style(line.1)]
            ))
        }
        return result
    }
}
#endif
