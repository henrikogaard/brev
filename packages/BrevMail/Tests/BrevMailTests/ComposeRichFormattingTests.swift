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
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevThemes
import SwiftUI
import Testing

/// Formatting commands found broken in native QA on #279: the Format menu's
/// Bold and Italic did nothing, the composer had no Cmd-B/I/U, a confirmed
/// link was lost when the sheet left focus elsewhere, and reopened Drafts
/// showed the HTML importer's Times instead of the editor font.
@Suite("Compose rich formatting commands", .serialized)
@MainActor
struct ComposeRichFormattingTests {
    @Test("every Format menu text command names a selector the macOS editor answers")
    func formatCommandsReachTheEditor() throws {
        let harness = Harness(text: "Body")
        let editor = try harness.mount()
        // Undo and Redo belong to the window's undo manager, not the text view.
        for command in ComposeRichTextCommand.allCases where command != .undo && command != .redo {
            #expect(editor.responds(to: command.actionSelector), "\(command) is a no-op in the editor")
        }
    }

    @Test("Clear Formatting returns the selection to plain body text")
    func clearFormatting() throws {
        let harness = Harness(text: "Keep styled words")
        let editor = try harness.mount()
        let styled = (editor.string as NSString).range(of: "styled")
        editor.setSelectedRange(styled)
        try harness.perform(.bold, in: editor)
        try harness.perform(.underline, in: editor)
        editor.setSelectedRange(styled)
        try harness.perform(.clearFormatting, in: editor)
        #expect(!Self.traits(in: editor, at: styled.location).contains(.bold))
        #expect(editor.textStorage?.attribute(.underlineStyle, at: styled.location, effectiveRange: nil) == nil)
        #expect(harness.html == "Keep styled words")
    }

    @Test("Clear Formatting with no selection clears the reply but leaves its protected quote")
    func clearFormattingInReply() throws {
        let harness = Harness(text: "Reply text\nQuoted original:\n> Keep this")
        harness.quote = ComposeQuoteProtection(marker: "Quoted original:", edge: .bottom)
        let editor = try harness.mount()
        let reply = (editor.string as NSString).range(of: "Reply")
        editor.setSelectedRange(reply)
        try harness.perform(.bold, in: editor)
        let before = try #require(editor.textStorage?.attributedSubstring(
            from: (editor.string as NSString).range(of: "Quoted original:\n> Keep this")
        ))
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try harness.perform(.clearFormatting, in: editor)
        #expect(!Self.traits(in: editor, at: reply.location).contains(.bold))
        let after = try #require(editor.textStorage?.attributedSubstring(
            from: (editor.string as NSString).range(of: "Quoted original:\n> Keep this")
        ))
        #expect(after.isEqual(to: before))
    }

    @Test("Bold and Italic toggle the selection and keep the HTML in step", arguments: [false, true])
    func toggleSelection(italic: Bool) throws {
        let harness = Harness(text: "Plain word end")
        let editor = try harness.mount()
        let word = (editor.string as NSString).range(of: "word")
        editor.setSelectedRange(word)
        let trait: NSFontDescriptor.SymbolicTraits = italic ? .italic : .bold
        let tag = italic ? "em" : "strong"
        try harness.perform(italic ? .italic : .bold, in: editor)
        #expect(Self.traits(in: editor, at: word.location).contains(trait))
        #expect(!Self.traits(in: editor, at: 0).contains(trait))
        #expect(harness.html?.contains("<\(tag)>word</\(tag)>") == true)
        try harness.perform(italic ? .italic : .bold, in: editor)
        #expect(!Self.traits(in: editor, at: word.location).contains(trait))
        #expect(harness.html?.contains("<\(tag)>") == false)
    }

    @Test("Bold and Italic with no selection apply to the next typed text")
    func toggleTyping() throws {
        let harness = Harness(text: "Start ")
        let editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        try harness.perform(.bold, in: editor)
        try harness.perform(.italic, in: editor)
        editor.insertText("both", replacementRange: editor.selectedRange())
        harness.flush.performFlush()
        let typed = (editor.string as NSString).range(of: "both")
        #expect(Self.traits(in: editor, at: typed.location).contains([.bold, .italic]))
        #expect(!Self.traits(in: editor, at: 0).contains(.bold))
        #expect(harness.html?.contains("<strong><em>both</em></strong>") == true)
    }

    @Test("Cmd-B, Cmd-I and Cmd-U format the focused body instead of reaching the main menu")
    func keyboardShortcuts() throws {
        let harness = Harness(text: "Bold Italic Under")
        let editor = try harness.mount(inWindow: true)
        let text = editor.string as NSString
        for (word, key, check) in [
            ("Bold", "b", { (editor: NSTextView, at: Int) in Self.traits(in: editor, at: at).contains(.bold) }),
            ("Italic", "i", { (editor: NSTextView, at: Int) in Self.traits(in: editor, at: at).contains(.italic) }),
            ("Under", "u", { (editor: NSTextView, at: Int) in
                editor.textStorage?.attribute(.underlineStyle, at: at, effectiveRange: nil) != nil
            })
        ] {
            let range = text.range(of: word)
            editor.setSelectedRange(range)
            #expect(try editor.performKeyEquivalent(with: Self.commandKey(key, window: editor.window)))
            #expect(check(editor, range.location), "Cmd-\(key) did not format \(word)")
        }
        harness.flush.performFlush()
        #expect(harness.html == "<strong>Bold</strong> <em>Italic</em> <u>Under</u>")
    }

    @Test("Cmd-B is left alone when the body is not the focused view")
    func shortcutsNeedFocus() throws {
        let harness = Harness(text: "Bold")
        let editor = try harness.mount(inWindow: true)
        editor.window?.makeFirstResponder(nil)
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(try !editor.performKeyEquivalent(with: Self.commandKey("b", window: editor.window)))
        #expect(!Self.traits(in: editor, at: 0).contains(.bold))
    }

    @Test("a confirmed link reaches the editor even when another field holds focus")
    func linkWithoutFocus() throws {
        let harness = Harness(text: "Read the website today")
        let editor = try harness.mount(inWindow: true)
        let word = (editor.string as NSString).range(of: "website")
        editor.setSelectedRange(word)
        let elsewhere = NSTextField()
        editor.window?.contentView?.addSubview(elsewhere)
        editor.window?.makeFirstResponder(elsewhere)
        let url = try #require(URL(string: "https://example.invalid/qa"))
        harness.targetBox.target?.brevApplyLink(ComposeBodyEditorLinkPayload(url: url, displayText: "website"))
        harness.flush.performFlush()
        let link = editor.textStorage?.attribute(.link, at: word.location, effectiveRange: nil)
        #expect((link as? URL) == url)
        #expect(harness.html == "Read the <a href=\"https://example.invalid/qa\">website</a> today")
        #expect(editor.window?.firstResponder === editor)
    }

    @Test("a reopened Draft uses the editor font and keeps its emphasis", arguments: MailboxFontFamily.allCases)
    func restoredTypography(family: MailboxFontFamily) async throws {
        let html = "Plain <strong>bold</strong> <em>italic</em> <u>under</u>"
        let draft = Draft(id: UUID().uuidString, subject: "Restored", htmlBody: html)
        let restored = try await ComposeDraftBodyRestoration.prepare(draft: draft, format: .richTextHTML)
        let harness = Harness(text: restored.attributedText.string)
        harness.family = family
        harness.restored = restored.attributedText
        let editor = try harness.mount()
        let expected = ComposeEditorTypography.nsFont(family: family, textSize: harness.size)
        let text = editor.string as NSString
        for (word, traits) in [
            ("Plain", NSFontDescriptor.SymbolicTraits()),
            ("bold", .bold),
            ("italic", .italic),
            ("under", NSFontDescriptor.SymbolicTraits())
        ] {
            let font = try #require(editor.textStorage?.attribute(
                .font, at: text.range(of: word).location, effectiveRange: nil
            ) as? NSFont)
            #expect(font.pointSize == expected.pointSize, "\(word) kept the importer's size")
            #expect(font.fontDescriptor.symbolicTraits.intersection([.bold, .italic]) == traits)
            if traits.isEmpty {
                // Emphasis may fall back to the system face (SF Rounded has no italic).
                #expect(font.familyName == expected.familyName, "\(word) kept the importer's family")
            }
        }
        #expect(harness.html == restored.initialEditorHTML)
    }

    @Test("the body paints its own background only when it contrasts with the window theme", arguments: [
        (ComposeBodyAppearance.system, BrevThemeMode.dark, false),
        (.system, .light, false),
        (.dark, .dark, false),
        (.light, .light, false),
        (.light, .dark, true),
        (.dark, .light, true)
    ])
    func paintsContrastingBody(fixture: (ComposeBodyAppearance, BrevThemeMode, Bool)) {
        #expect(fixture.0.paintsOwnBackground(themeMode: fixture.1) == fixture.2)
    }

    @Test(
        "Bulleted and Numbered List on an empty line make the next typed text a list item",
        arguments: [ComposeRichTextCommand.bulletedList, .numberedList]
    )
    func listOnEmptyLine(command: ComposeRichTextCommand) throws {
        let tag = command == .bulletedList ? "ul" : "ol"
        for (start, prefix) in [("", ""), ("Intro\n", "Intro")] {
            let harness = Harness(text: start)
            let editor = try harness.mount()
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            try harness.perform(command, in: editor)
            #expect(try Self.hasMarkerInk(in: editor, paragraphAt: editor.string.utf16.count))
            editor.insertText("Item", replacementRange: editor.selectedRange())
            harness.flush.performFlush()
            #expect(harness.html == "\(prefix)<\(tag)><li>Item</li></\(tag)>", "start: \(start.debugDescription)")
            #expect(harness.text == start + "Item")
        }
    }

    @Test(
        "a list started on an empty line continues after Return when typed a key at a time",
        arguments: [ComposeRichTextCommand.bulletedList, .numberedList]
    )
    func listOnEmptyLineContinuesAfterReturn(command: ComposeRichTextCommand) throws {
        let tag = command == .bulletedList ? "ul" : "ol"
        let markers = command == .bulletedList ? ["•", "•", "•"] : ["1.", "2.", "3."]
        for (start, prefix) in [("", ""), ("Intro\n", "Intro")] {
            let harness = Harness(text: start)
            let editor = try harness.mount(inWindow: true)
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            try harness.perform(command, in: editor)
            // Typed keys arrive one character at a time, as from the keyboard.
            for (index, word) in ["One", "Two", "Three"].enumerated() {
                if index > 0 {
                    editor.insertNewline(nil)
                    #expect(
                        editor.listMarkerPlacements(in: editor.bounds).last?.marker.string == markers[index],
                        "empty line after Return, start: \(start.debugDescription)"
                    )
                }
                for character in word {
                    editor.insertText(String(character), replacementRange: editor.selectedRange())
                }
            }
            harness.flush.performFlush()
            #expect(
                harness.html == "\(prefix)<\(tag)><li>One</li><li>Two</li><li>Three</li></\(tag)>",
                "start: \(start.debugDescription)"
            )
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            #expect(editor.listMarkerPlacements(in: editor.bounds).map(\.marker.string) == markers)
        }
    }

    @Test("choosing the same list again on an empty line turns it off before typing")
    func listOffOnEmptyLine() throws {
        let harness = Harness(text: "Intro\n")
        let editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        try harness.perform(.bulletedList, in: editor)
        try harness.perform(.bulletedList, in: editor)
        #expect(try !Self.hasMarkerInk(in: editor, paragraphAt: 6))
        editor.insertText("Item", replacementRange: editor.selectedRange())
        harness.flush.performFlush()
        #expect(harness.html == "Intro<br>Item")
    }

    @Test("a list started on an empty line is dropped when the caret leaves, text changes elsewhere, or formatting is cleared")
    func pendingListIsDropped() throws {
        // The caret moves away before typing.
        var harness = Harness(text: "Intro\n")
        var editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        try harness.perform(.numberedList, in: editor)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.insertText("A ", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.insertText("Item", replacementRange: editor.selectedRange())
        harness.flush.performFlush()
        #expect(harness.html == "A Intro<br>Item")

        // Text reaches the empty line without typing (undo, a signature), then
        // the caret goes to another paragraph.
        harness = Harness(text: "Intro\n")
        editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        try harness.perform(.bulletedList, in: editor)
        editor.textStorage?.append(NSAttributedString(string: "foo"))
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        editor.insertText("!", replacementRange: editor.selectedRange())
        harness.flush.performFlush()
        #expect(harness.html == "Intro!<br>foo")

        // Clear Formatting drops the waiting list too.
        harness = Harness(text: "Intro\n")
        editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        try harness.perform(.bulletedList, in: editor)
        try harness.perform(.clearFormatting, in: editor)
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        editor.insertText("Item", replacementRange: editor.selectedRange())
        harness.flush.performFlush()
        #expect(harness.html == "Intro<br>Item")
    }

    @Test(
        "a list dropped by Return or a multi-line paste leaves no list indent on the new paragraphs",
        arguments: ["\n", "foo\nbar", "\nfoo"]
    )
    func droppedListLeavesNoIndent(insertion: String) throws {
        let harness = Harness(text: "Intro\n")
        let editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        try harness.perform(.bulletedList, in: editor)
        if insertion == "\n" {
            editor.insertNewline(nil)
        } else {
            // Paste plain text through AppKit's own paste path, on a private pasteboard.
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("brev-list-test-\(UUID().uuidString)"))
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            pasteboard.setString(insertion, forType: .string)
            try #require(editor.readSelection(from: pasteboard, type: .string))
        }
        editor.insertText("x", replacementRange: editor.selectedRange())
        harness.flush.performFlush()
        let storage = try #require(editor.textStorage)
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
            let style = value as? NSParagraphStyle
            #expect(style?.headIndent ?? 0 == 0, "run \(run)")
            #expect(style?.firstLineHeadIndent ?? 0 == 0, "run \(run)")
            #expect(style?.textLists.isEmpty ?? true, "run \(run)")
        }
        let typingStyle = editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle
        #expect(typingStyle?.firstLineHeadIndent ?? 0 == 0)
        #expect(harness.text == "Intro\n" + insertion + "x")
        let html = try #require(harness.html)
        #expect(!html.contains("<ul>") && !html.contains("<li>"), "\(html)")
        #expect(html.hasPrefix("Intro<br>"))
    }

    @Test(
        "Clear Formatting in a list typed a key at a time leaves no list for the next line",
        arguments: [ComposeRichTextCommand.bulletedList, .numberedList]
    )
    func clearFormattingEndsTypedList(command: ComposeRichTextCommand) throws {
        let harness = Harness(text: "")
        let editor = try harness.mount(inWindow: true)
        try harness.perform(command, in: editor)
        for character in "One" {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
        }
        try harness.perform(.clearFormatting, in: editor)
        editor.insertNewline(nil)
        for character in "Two" {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
        }
        harness.flush.performFlush()
        try Self.expectNoListParagraphs(in: editor)
        let html = try #require(harness.html)
        #expect(!html.contains("<li>"), "\(html)")
        #expect(harness.text == "One\nTwo")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(editor.listMarkerPlacements(in: editor.bounds).isEmpty)
    }

    /// 2026-12-17 live QA (#284): a second Return on the empty item after a
    /// list saved an empty `<li>` and kept the list going.
    @Test(
        "Return on an empty list item ends the list instead of saving an empty item",
        arguments: [ComposeRichTextCommand.bulletedList, .numberedList]
    )
    func returnOnEmptyItemEndsList(command: ComposeRichTextCommand) throws {
        let tag = command == .bulletedList ? "ul" : "ol"
        let harness = Harness(text: "")
        let editor = try harness.mount(inWindow: true)
        try harness.perform(command, in: editor)
        for (index, word) in ["One", "Two"].enumerated() {
            if index > 0 { editor.insertNewline(nil) }
            for character in word {
                editor.insertText(String(character), replacementRange: editor.selectedRange())
            }
        }
        editor.insertNewline(nil)
        // Return again on the empty item, as in Mail and TextEdit.
        editor.insertNewline(nil)
        for character in "After" {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
        }
        harness.flush.performFlush()
        #expect(harness.text == "One\nTwo\nAfter")
        let html = try #require(harness.html)
        #expect(html.hasPrefix("<\(tag)><li>One</li><li>Two</li></\(tag)>"), "\(html)")
        #expect(!html.contains("<li></li>") && !html.contains("<li>After</li>"), "\(html)")
        #expect(Self.listFormat(in: editor, at: (editor.string as NSString).range(of: "After").location) == nil)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(editor.listMarkerPlacements(in: editor.bounds).count == 2)
    }

    @Test(
        "Return on an empty item inside a list splits the list there, and Undo puts the item back",
        arguments: [ComposeRichTextCommand.bulletedList, .numberedList]
    )
    func returnOnEmptyMiddleItemSplitsList(command: ComposeRichTextCommand) throws {
        let harness = Harness(text: "One\n\nTwo")
        let editor = try harness.mount(inWindow: true)
        let undoManager = try #require(editor.undoManager)
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        try harness.perform(command, in: editor)
        try #require(Self.listFormat(in: editor, at: 4) != nil)
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        editor.insertNewline(nil)
        undoManager.endUndoGrouping()
        harness.flush.performFlush()
        #expect(harness.text == "One\n\nTwo")
        #expect(Self.listFormat(in: editor, at: 4) == nil)
        let style = editor.textStorage?.attribute(.paragraphStyle, at: 4, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.headIndent ?? 0 == 0)
        #expect(Self.listFormat(in: editor, at: 0) != nil)
        #expect(Self.listFormat(in: editor, at: 5) != nil)
        let html = try #require(harness.html)
        #expect(!html.contains("<li></li>"), "\(html)")
        undoManager.undo()
        #expect(Self.listFormat(in: editor, at: 4) != nil)
    }

    @Test(
        "deleting a whole list leaves no list indent on the text typed or pasted next",
        arguments: [ComposeRichTextCommand.bulletedList, .numberedList], [false, true]
    )
    func deletedListLeavesNoIndent(command: ComposeRichTextCommand, paste: Bool) throws {
        let harness = Harness(text: "One\nTwo\nThree")
        let editor = try harness.mount(inWindow: true)
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        try harness.perform(command, in: editor)
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        if paste {
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("brev-list-test-\(UUID().uuidString)"))
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            pasteboard.setString("Line 1\nLine 2", forType: .string)
            try #require(editor.readSelection(from: pasteboard, type: .string))
        } else {
            for character in "Hi" {
                editor.insertText(String(character), replacementRange: editor.selectedRange())
            }
            editor.insertNewline(nil)
            editor.insertText("Yo", replacementRange: editor.selectedRange())
        }
        harness.flush.performFlush()
        try Self.expectNoListParagraphs(in: editor)
        let html = try #require(harness.html)
        #expect(!html.contains("<li>"), "\(html)")
        #expect(harness.text == (paste ? "Line 1\nLine 2" : "Hi\nYo"))
    }

    @Test("drawing the list markers lays out no text the editor has not laid out yet")
    func drawingMarkersForcesNoLayout() throws {
        let harness = Harness(text: (1 ... 300).map { "Item \($0)" }.joined(separator: "\n"))
        let editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        try harness.perform(.numberedList, in: editor)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let layoutManager = try #require(editor.layoutManager)
        let length = editor.string.utf16.count
        layoutManager.invalidateLayout(
            forCharacterRange: NSRange(location: 0, length: length),
            actualCharacterRange: nil
        )
        let unlaid = layoutManager.firstUnlaidCharacterIndex()
        try #require(unlaid < length)
        let image = NSImage(size: editor.bounds.size)
        image.lockFocus()
        editor.drawListMarkers(in: editor.bounds)
        image.unlockFocus()
        // NSTextView draws only laid-out glyphs; layout forced inside the draw
        // could paint markers beside text that is not drawn until later.
        #expect(layoutManager.firstUnlaidCharacterIndex() == unlaid)
    }

    @Test("a wide number never overlaps its item's text at the Large text size", arguments: [false, true])
    func wideNumbersFit(rightToLeft: Bool) throws {
        let word = rightToLeft ? "عنصر" : "Item"
        let harness = Harness(text: (1 ... 100).map { "\(word) \($0)" }.joined(separator: "\n"))
        harness.size = .large
        let editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        try harness.perform(.numberedList, in: editor)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let layoutManager = try #require(editor.layoutManager)
        let container = try #require(editor.textContainer)
        layoutManager.ensureLayout(for: container)
        let placements = editor.listMarkerPlacements(in: editor.bounds)
        #expect(placements.count == 100)
        #expect(placements.last?.marker.string == "100.")
        for placement in placements {
            let index = try #require(placement.characterIndex)
            // All of the item's first line, wherever its glyphs sit.
            var lineGlyphs = NSRange()
            _ = layoutManager.lineFragmentRect(
                forGlyphAt: layoutManager.glyphIndexForCharacter(at: index),
                effectiveRange: &lineGlyphs
            )
            var line = layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            if (editor.string as NSString).character(at: NSMaxRange(line) - 1) == 0x0A { line.length -= 1 }
            let glyphs = layoutManager.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
            let text = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
            #expect(!placement.frame.intersects(text), "\(placement.marker.string) \(placement.frame) \(text)")
            #expect(rightToLeft ? placement.frame.minX > text.maxX : placement.frame.maxX < text.minX)
            #expect(placement.frame.minX >= editor.textContainerOrigin.x - 0.5)
            #expect(placement.frame.maxX <= editor.textContainerOrigin.x + container.size.width + 0.5)
        }
        #expect(harness.html?.hasPrefix("<ol><li>\(word) 1</li>") == true)
    }

    @Test("Undo and Redo of Clear Formatting redraw the numbers below the change")
    func undoRedrawsNumbersBelow() throws {
        let harness = Harness(text: "A\nB\nC")
        let editor = try harness.mount(inWindow: true)
        let undoManager = try #require(editor.undoManager)
        undoManager.groupsByEvent = false
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        try harness.perform(.numberedList, in: editor)
        undoManager.beginUndoGrouping()
        editor.setSelectedRange(NSRange(location: 2, length: 1))
        try harness.perform(.clearFormatting, in: editor)
        editor.breakUndoCoalescing()
        undoManager.endUndoGrouping()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(editor.listMarkerPlacements(in: editor.bounds).map(\.marker.string) == ["1.", "1."])

        let layoutManager = try #require(editor.layoutManager)
        let cLine = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: 4), effectiveRange: nil)
            .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
        let cMarker = NSRect(x: cLine.minX, y: cLine.minY, width: 24, height: cLine.height)
        for step in ["undo", "redo"] {
            let invalidated = try InvalidationSpy.record(in: editor) {
                if step == "undo" { undoManager.undo() } else { undoManager.redo() }
            }
            #expect(invalidated.contains { $0.contains(cMarker) }, "after \(step): \(invalidated)")
        }
        #expect(editor.listMarkerPlacements(in: editor.bounds).map(\.marker.string) == ["1.", "1."])
        undoManager.undo()
        #expect(editor.listMarkerPlacements(in: editor.bounds).map(\.marker.string) == ["1.", "2.", "3."])
    }

    @Test("a right-to-left list item shows its marker in the right-hand indent")
    func rightToLeftMarker() throws {
        let harness = Harness(text: "مرحبا بالعالم")
        let editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try harness.perform(.bulletedList, in: editor)
        #expect(try Self.hasMarkerInk(in: editor, paragraphAt: 0, rightToLeft: true))
        #expect(harness.html == "<ul><li>مرحبا بالعالم</li></ul>")
    }

    @Test("a list shows its markers while writing without putting them in the text or HTML")
    func listMarkersWhileWriting() throws {
        let harness = Harness(text: "One\nTwo")
        let editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        try harness.perform(.numberedList, in: editor)
        // A selection highlight would paint the indent too.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(try Self.hasMarkerInk(in: editor, paragraphAt: 0))
        #expect(try Self.hasMarkerInk(in: editor, paragraphAt: 4))
        #expect(harness.html == "<ol><li>One</li><li>Two</li></ol>")
        #expect(harness.text == "One\nTwo")
        #expect(editor.string == "One\nTwo")
    }

    @Test("a line break (Ctrl+Return) in a numbered item gets its own number, as the HTML saves it")
    func lineBreakInNumberedItem() throws {
        let harness = Harness(text: "A")
        let editor = try harness.mount()
        editor.setSelectedRange(NSRange(location: 0, length: 1))
        try harness.perform(.numberedList, in: editor)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.insertLineBreak(nil)
        editor.insertText("B", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        editor.insertText("C", replacementRange: editor.selectedRange())
        harness.flush.performFlush()
        #expect(editor.string.unicodeScalars.map(\.value).starts(with: [0x41, 0x2028, 0x42, 0x0A, 0x43]))
        #expect(harness.html == "<ol><li>A\u{2028}</li><li>B</li><li>C</li></ol>")
        #expect(editor.listMarkerPlacements(in: editor.bounds).map(\.marker.string) == ["1.", "2.", "3."])
    }

    @Test("a reopened Draft shows its list markers", arguments: ["ul", "ol"])
    func listMarkersAfterReopening(tag: String) async throws {
        let html = "Intro<\(tag)><li>One</li><li>Two</li></\(tag)>"
        let draft = Draft(id: UUID().uuidString, subject: "Restored", htmlBody: html)
        let restored = try await ComposeDraftBodyRestoration.prepare(draft: draft, format: .richTextHTML)
        let harness = Harness(text: restored.attributedText.string)
        harness.restored = restored.attributedText
        let editor = try harness.mount()
        let text = editor.string as NSString
        #expect(try !Self.hasMarkerInk(in: editor, paragraphAt: 0))
        #expect(try Self.hasMarkerInk(in: editor, paragraphAt: text.range(of: "One").location))
        #expect(try Self.hasMarkerInk(in: editor, paragraphAt: text.range(of: "Two").location))
        #expect(harness.html == restored.initialEditorHTML)
        #expect(!editor.string.contains("•"))
    }

    /// 2026-12-17 live QA (#284): a reopened Draft's body stayed blank until the
    /// pointer moved over it. `NSTextView` starts on TextKit 2 and switches to
    /// TextKit 1 when `layoutManager` is first read, which `drawBackground` did
    /// inside the first draw.
    @Test("a reopened Draft is on TextKit 1 once it is in a window, before its first draw")
    func reopenedDraftSwitchesTextKitBeforeDrawing() async throws {
        let html = "Line one<br><strong>Bold</strong> word<ul><li>One</li><li>Two</li></ul>"
        let draft = Draft(id: UUID().uuidString, subject: "Restored", htmlBody: html)
        let restored = try await ComposeDraftBodyRestoration.prepare(draft: draft, format: .richTextHTML)
        let harness = Harness(text: restored.attributedText.string)
        harness.restored = restored.attributedText
        let editor = try harness.mount(inWindow: true)
        #expect(editor.textLayoutManager == nil, "the first draw would still switch layout systems")
        #expect(harness.html == restored.initialEditorHTML)
        #expect(editor.string == restored.attributedText.string)
    }

    /// 2026-12-17 native check: once a reopened Draft painted on its first draw,
    /// its list had no markers until something redrew it. `NSTextView` draws its
    /// background before it lays out the text it is about to draw.
    @Test("list markers appear in the same draw that first lays out their text", arguments: ["ul", "ol"])
    func listMarkersOnFirstDraw(tag: String) async throws {
        let html = "Intro<\(tag)><li>One</li><li>Two</li></\(tag)>"
        let draft = Draft(id: UUID().uuidString, subject: "Restored", htmlBody: html)
        let restored = try await ComposeDraftBodyRestoration.prepare(draft: draft, format: .richTextHTML)
        let harness = Harness(text: restored.attributedText.string)
        harness.restored = restored.attributedText
        let editor = try harness.mount(inWindow: true)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let layoutManager = try #require(editor.layoutManager)
        let length = editor.string.utf16.count
        layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: length), actualCharacterRange: nil)
        try #require(layoutManager.firstUnlaidCharacterIndex() == 0)
        let firstDraw = try Self.render(editor)
        let text = editor.string as NSString
        #expect(try Self.hasMarkerInk(in: editor, paragraphAt: text.range(of: "One").location, rendered: firstDraw))
        #expect(try Self.hasMarkerInk(in: editor, paragraphAt: text.range(of: "Two").location, rendered: firstDraw))
        #expect(try !Self.hasMarkerInk(in: editor, paragraphAt: 0, rendered: firstDraw))
    }

    // MARK: - Helpers

    /// Records the rects a `ComposeRichTextView` marks for redraw, by adding a
    /// recording override of `setNeedsDisplay(_:)` to that class once.
    @MainActor
    private enum InvalidationSpy {
        private static var target: ComposeRichTextView?
        private static var rects: [NSRect] = []
        private static var isInstalled = false

        static func record(in editor: ComposeRichTextView, during body: () -> Void) throws -> [NSRect] {
            try install()
            target = editor
            rects = []
            body()
            target = nil
            return rects
        }

        private static func install() throws {
            guard !isInstalled else { return }
            let selector = #selector(NSView.setNeedsDisplay(_:))
            let inherited = try #require(class_getInstanceMethod(NSView.self, selector))
            typealias Original = @convention(c) (NSView, Selector, NSRect) -> Void
            let original = unsafeBitCast(method_getImplementation(inherited), to: Original.self)
            let block: @convention(block) (NSView, NSRect) -> Void = { view, rect in
                if view === InvalidationSpy.target { InvalidationSpy.rects.append(rect) }
                original(view, selector, rect)
            }
            try #require(class_addMethod(
                ComposeRichTextView.self,
                selector,
                imp_implementationWithBlock(block),
                method_getTypeEncoding(inherited)
            ))
            isInstalled = true
        }
    }

    /// Expects no paragraph, and no typing style, to carry a list or its indent.
    private static func expectNoListParagraphs(in editor: NSTextView) throws {
        let storage = try #require(editor.textStorage)
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
            let style = value as? NSParagraphStyle
            #expect(style?.textLists.isEmpty ?? true, "run \(run)")
            #expect(style?.headIndent ?? 0 == 0, "run \(run)")
            #expect(style?.firstLineHeadIndent ?? 0 == 0, "run \(run)")
        }
        let typingStyle = editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle
        #expect(typingStyle?.textLists.isEmpty ?? true, "typing")
        #expect(typingStyle?.headIndent ?? 0 == 0, "typing")
        #expect(typingStyle?.firstLineHeadIndent ?? 0 == 0, "typing")
    }

    /// Renders the editor and reports whether anything is painted in the
    /// leading indent of the paragraph's first line (or of the empty last line
    /// when `index` is the text length), left of its first glyph,
    /// where a list marker belongs.
    /// With `rightToLeft`, looks in the right-hand indent instead.
    /// With `rendered`, inspects that earlier rendering instead of drawing now.
    private static func hasMarkerInk(
        in editor: NSTextView,
        paragraphAt index: Int,
        rightToLeft: Bool = false,
        rendered: NSBitmapImageRep? = nil
    ) throws -> Bool {
        let layoutManager = try #require(editor.layoutManager)
        let container = try #require(editor.textContainer)
        layoutManager.ensureLayout(for: container)
        let fragment: NSRect
        let textStart: CGFloat
        if index < editor.string.utf16.count {
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            textStart = editor.textContainerOrigin.x + fragment.minX + layoutManager.location(forGlyphAt: glyph).x
        } else {
            // The empty last line, where the caret sits before anything is typed.
            fragment = layoutManager.extraLineFragmentRect
            // Its used rect leaves out the padding a typed glyph gets.
            textStart = editor.textContainerOrigin.x + layoutManager.extraLineFragmentUsedRect.minX
                + container.lineFragmentPadding
        }
        var gutter = NSRect(
            x: editor.textContainerOrigin.x,
            y: editor.textContainerOrigin.y + fragment.minY,
            width: textStart - editor.textContainerOrigin.x - 1,
            height: fragment.height
        )
        if rightToLeft {
            let style = editor.textStorage?.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
            let textEnd = editor.textContainerOrigin.x + fragment.maxX - container.lineFragmentPadding
                - (style?.firstLineHeadIndent ?? 0)
            gutter.origin.x = textEnd + 1
            gutter.size.width = editor.textContainerOrigin.x + fragment.maxX - gutter.minX
        }
        guard gutter.width > 0 else { return false }
        let rep = try rendered ?? render(editor)
        let scale = CGFloat(rep.pixelsWide) / editor.bounds.width
        let rows = Int(gutter.minY * scale) ..< Int(gutter.maxY * scale)
        let columns = Int(gutter.minX * scale) ..< Int(gutter.maxX * scale)
        for row in rows {
            // The far end of the same row, away from the marker, is background in these short lines.
            guard let background = rep.colorAt(x: rightToLeft ? 0 : rep.pixelsWide - 1, y: row) else { continue }
            for column in columns {
                guard let pixel = rep.colorAt(x: column, y: row) else { continue }
                // The editor may not paint its background, so compare coverage too.
                if abs(pixel.alphaComponent - background.alphaComponent) > 0.3
                    || abs(pixel.brightnessComponent - background.brightnessComponent) > 0.3 {
                    return true
                }
            }
        }
        return false
    }

    /// Draws the editor once, the way a window draws it.
    private static func render(_ editor: NSTextView) throws -> NSBitmapImageRep {
        let rep = try #require(editor.bitmapImageRepForCachingDisplay(in: editor.bounds))
        editor.cacheDisplay(in: editor.bounds, to: rep)
        return rep
    }

    private static func listFormat(in editor: NSTextView, at location: Int) -> NSTextList.MarkerFormat? {
        let style = editor.textStorage?.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
        return style?.textLists.first?.markerFormat
    }

    private static func traits(in editor: NSTextView, at location: Int) -> NSFontDescriptor.SymbolicTraits {
        let font = editor.textStorage?.attribute(.font, at: location, effectiveRange: nil) as? NSFont
        return font?.fontDescriptor.symbolicTraits ?? []
    }

    private static func commandKey(_ key: String, window: NSWindow?) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            characters: key,
            charactersIgnoringModifiers: key,
            isARepeat: false,
            keyCode: 0
        ))
    }

    @MainActor
    private final class Harness {
        var text: String
        var html: String?
        var selection: ComposeBodyTextSelection?
        var insertion: ComposeBodyInsertionPoint?
        var family = MailboxFontFamily.system
        var size = MailboxTextSize.medium
        var restored: NSAttributedString?
        var quote: ComposeQuoteProtection?
        let flush = ComposeHTMLPublicationFlushBox()
        let targetBox = ComposeMacRichTextTargetBox()
        private var host: NSHostingView<ComposeBodyEditor>?
        private var window: NSWindow?

        init(text: String) {
            self.text = text
        }

        func mount(inWindow: Bool = false) throws -> ComposeRichTextView {
            let host = NSHostingView(rootView: ComposeBodyEditor(
                text: Binding(get: { self.text }, set: { self.text = $0 }),
                richHTML: Binding(get: { self.html }, set: { self.html = $0 }),
                selection: Binding(get: { self.selection }, set: { self.selection = $0 }),
                insertionPoint: Binding(get: { self.insertion }, set: { self.insertion = $0 }),
                bodyFormat: .richTextHTML,
                appearance: .light,
                htmlPublicationFlushBox: flush,
                textCheckingConfiguration: ComposeTextCheckingPolicy.configuration(isEnabled: false),
                fontFamily: family,
                textSize: size,
                quoteProtection: quote,
                macRichTextTargetBox: targetBox,
                restoredAttributedText: restored
            ))
            host.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
            if inWindow {
                let window = NSWindow(
                    contentRect: host.frame,
                    styleMask: [.titled],
                    backing: .buffered,
                    defer: true
                )
                window.isReleasedWhenClosed = false
                window.contentView = host
                self.window = window
            }
            host.layoutSubtreeIfNeeded()
            self.host = host
            let editor = try #require(Self.editor(in: host))
            if inWindow { window?.makeFirstResponder(editor) }
            flush.performFlush()
            return editor
        }

        /// Sends the command the way the Format menu does when the body has focus.
        func perform(_ command: ComposeRichTextCommand, in editor: ComposeRichTextView) throws {
            try #require(editor.tryToPerform(command.actionSelector, with: nil))
            flush.performFlush()
        }

        private static func editor(in view: NSView) -> ComposeRichTextView? {
            if let editor = view as? ComposeRichTextView { return editor }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
    }
}
#endif
