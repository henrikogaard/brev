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
#else
import UIKit
#endif
@testable import BrevMail
import Testing

/// The macOS compose editor draws list markers itself because TextKit 1 does
/// not (2026-12-16: Bulleted List indented the line but showed no bullet).
/// The pending-list rule for an empty line is shared with the iOS editor, so
/// this suite runs on both.
///
/// It stays on the main actor: the first `NSTextStorage` initializes `NSFont`,
/// which posts a defaults change that main-queue observers must answer. Off the
/// main thread that can deadlock with a test that needs a font there.
@MainActor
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

    @Test("markers follow how the HTML saves the list: numbers for decimal, a bullet for every other format")
    func markersFollowTheSerializer() {
        let text = Self.body([("a", .lowercaseAlpha), ("b", .lowercaseAlpha), ("i", .lowercaseRoman), ("o", .circle)])
        #expect(ComposeListMarkers.items(in: text).map(\.marker) == ["•", "•", "•", "•"])
        #expect(ComposeRichTextHTMLSerializer.html(from: text).hasPrefix("<ul><li>a</li><li>b</li></ul><ul>"))
        let alpha = NSTextList(markerFormat: .lowercaseAlpha, options: 0)
        #expect(ComposeListMarkers.trailingMarker(in: NSAttributedString(), list: alpha) == "•")
        let numbered = Self.body([("A", .decimal), ("B", .decimal)])
        #expect(ComposeListMarkers.items(in: numbered).map(\.marker) == ["1.", "2."])
    }

    @Test("a line break (U+2028, Ctrl+Return) starts a new item, as the HTML saves it")
    func lineBreakStartsAnItem() {
        // "A<line break>B" is one paragraph, but the serializer splits list
        // items with lineRange, so A and B are two list items in the HTML.
        let text = Self.body([("A\u{2028}B", .decimal), ("C", .decimal)])
        #expect(ComposeRichTextHTMLSerializer.html(from: text) == "<ol><li>A\u{2028}</li><li>B</li><li>C</li></ol>")
        #expect(ComposeListMarkers.items(in: text) == [
            .init(characterIndex: 0, marker: "1."),
            .init(characterIndex: 2, marker: "2."),
            .init(characterIndex: 4, marker: "3.")
        ])
        #expect(ComposeListMarkers.items(in: text, intersecting: NSRange(location: 4, length: 1)) == [
            .init(characterIndex: 4, marker: "3.")
        ])
        // An edit on the line after the break touches the list.
        let mixed = NSMutableAttributedString(string: "Plain\u{2028}A")
        mixed.addAttribute(.paragraphStyle, value: Self.style(.decimal), range: NSRange(location: 6, length: 1))
        #expect(ComposeRichTextHTMLSerializer.html(from: mixed) == "Plain\u{2028}<ol><li>A</li></ol>")
        #expect(ComposeListMarkers.editTouchesList(in: mixed, editedRange: NSRange(location: 0, length: 1)))
        #expect(ComposeListMarkers.trailingMarker(
            in: Self.body([("A\u{2028}B", .decimal), ("", nil)]),
            list: NSTextList(markerFormat: .decimal, options: 0)
        ) == "3.")
    }

    @Test("numbers start at 1 whatever the list's starting number, as the saved <ol> has no start")
    func numbersStartAtOne() {
        let text = NSMutableAttributedString(attributedString: Self.body([("A", .decimal), ("B", .decimal)]))
        let list = NSTextList(markerFormat: .decimal, options: 0)
        list.startingItemNumber = 5
        let style = NSMutableParagraphStyle()
        style.textLists = [list]
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        #expect(ComposeRichTextHTMLSerializer.html(from: text) == "<ol><li>A</li><li>B</li></ol>")
        #expect(ComposeListMarkers.items(in: text).map(\.marker) == ["1.", "2."])
        #expect(ComposeListMarkers.trailingMarker(in: NSAttributedString(), list: list) == "1.")
    }

    @Test("an edit in or right above a list can renumber the markers below it")
    func editTouchesList() {
        // "Plain\nA\nB\nEnd\nTail": A and B are numbered.
        let text = Self.body([("Plain", nil), ("A", .decimal), ("B", .decimal), ("End", nil), ("Tail", nil)])
        let string = text.string as NSString
        let a = string.range(of: "A").location
        let end = string.range(of: "End").location
        let tail = string.range(of: "Tail").location
        #expect(ComposeListMarkers.editTouchesList(in: text, editedRange: NSRange(location: a, length: 1)))
        // The paragraph right above the list: joining or splitting it renumbers the list.
        #expect(ComposeListMarkers.editTouchesList(in: text, editedRange: NSRange(location: 2, length: 0)))
        #expect(ComposeListMarkers.editTouchesList(in: text, editedRange: NSRange(location: 0, length: 6)))
        #expect(!ComposeListMarkers.editTouchesList(in: text, editedRange: NSRange(location: end, length: 2)))
        #expect(!ComposeListMarkers.editTouchesList(in: text, editedRange: NSRange(location: tail, length: 0)))
        #expect(!ComposeListMarkers.editTouchesList(in: NSAttributedString(), editedRange: NSRange(location: 0, length: 0)))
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

    @Test("markers for part of the text are numbered from the start of their list")
    func visibleRange() {
        let text = Self.body([("Plain", nil), ("A", .decimal), ("B", .decimal), ("C", .decimal), ("End", nil)])
        let cLocation = (text.string as NSString).range(of: "C").location
        #expect(ComposeListMarkers.items(in: text, intersecting: NSRange(location: cLocation, length: 1)) == [
            .init(characterIndex: cLocation, marker: "3.")
        ])
        #expect(ComposeListMarkers.items(in: text, intersecting: NSRange(location: 0, length: 3)).isEmpty)
    }

    @Test("a pending list goes on text typed on its line and on nothing else")
    func pendingList() throws {
        let pending = ComposePendingList(markerFormat: .decimal, location: 6)
        let caret = NSRange(location: 6, length: 0)
        #expect(pending.afterSelectionChange(textLength: 6, selection: caret) == pending)
        #expect(pending.afterSelectionChange(textLength: 6, selection: NSRange(location: 2, length: 0)) == nil)
        // Text that reached the line without typing (undo, a signature) ends it.
        #expect(pending.afterSelectionChange(textLength: 9, selection: NSRange(location: 9, length: 0)) == nil)
        #expect(pending.beforeEdit(replacing: NSRange(location: 2, length: 0), with: "x", textLength: 6) == nil)
        #expect(pending.beforeEdit(replacing: caret, with: "x", textLength: 9) == nil)
        #expect(pending.beforeEdit(replacing: caret, with: "\n", textLength: 6) == nil)
        #expect(pending.beforeEdit(replacing: caret, with: nil, textLength: 6) == nil)
        // A paste of several lines drops it too: the list would cover only the first line.
        #expect(pending.beforeEdit(replacing: caret, with: "foo\nbar", textLength: 6) == nil)

        let storage = NSTextStorage(string: "Intro\nItem")
        #expect(!pending.apply(to: storage), "only an armed edit takes the list")
        let armed = try #require(pending.beforeEdit(replacing: caret, with: "Item", textLength: 6) as ComposePendingList?)
        #expect(armed.afterSelectionChange(textLength: 10, selection: NSRange(location: 10, length: 0)) == armed)
        #expect(armed.apply(to: storage))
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
