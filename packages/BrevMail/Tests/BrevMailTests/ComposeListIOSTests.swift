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

#if os(iOS)
import BrevBackend
@testable import BrevMail
import SwiftUI
import Testing
import UIKit

/// List commands on an empty line did nothing on iOS either (2026-12-16): the
/// editor had no paragraph to style and `UITextView` keeps no list in its
/// typing attributes.
@Suite("Compose lists on iOS", .serialized)
@MainActor
struct ComposeListIOSTests {
    @Test("Bulleted and Numbered List on an empty line make the next typed text a list item", arguments: [false, true])
    func listOnEmptyLine(numbered: Bool) throws {
        let tag = numbered ? "ol" : "ul"
        for (start, prefix) in [("", ""), ("Intro\n", "Intro")] {
            let harness = Harness(text: start)
            let mounted = try harness.mount()
            defer { mounted.teardown() }
            let editor = mounted.editor
            let target = try #require(harness.targetBox.target)
            editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)
            if numbered { target.toggleNumberedList() } else { target.toggleBulletedList() }
            editor.insertText("Item")
            harness.flush.performFlush()
            #expect(harness.html == "\(prefix)<\(tag)><li>Item</li></\(tag)>", "start: \(start.debugDescription)")
            #expect(harness.text == start + "Item")
        }
    }

    @Test(
        "a list started on an empty line continues after Return when typed a key at a time",
        arguments: [false, true]
    )
    func listOnEmptyLineContinuesAfterReturn(numbered: Bool) throws {
        let tag = numbered ? "ol" : "ul"
        let harness = Harness(text: "Intro\n")
        let mounted = try harness.mount()
        defer { mounted.teardown() }
        let editor = mounted.editor
        let target = try #require(harness.targetBox.target)
        editor.selectedRange = NSRange(location: 6, length: 0)
        if numbered { target.toggleNumberedList() } else { target.toggleBulletedList() }
        for (index, word) in ["One", "Two", "Three"].enumerated() {
            if index > 0 { editor.insertText("\n") }
            for character in word {
                editor.insertText(String(character))
            }
        }
        harness.flush.performFlush()
        // UIKit puts a space on the new empty list line when Return is pressed
        // at the end of the text, and typing goes in front of it; that space
        // is UIKit's, not the list's, so leave it out of the comparison.
        let html = try #require(harness.html)
            .replacingOccurrences(of: " +</li>", with: "</li>", options: .regularExpression)
        #expect(html == "Intro<\(tag)><li>One</li><li>Two</li><li>Three</li></\(tag)>")
    }

    @Test("a list started on an empty line is dropped when toggled off or the caret leaves")
    func pendingListIsDropped() throws {
        // Toggled off again before typing.
        var harness = Harness(text: "Intro\n")
        var mounted = try harness.mount()
        var editor = mounted.editor
        var target = try #require(harness.targetBox.target)
        editor.selectedRange = NSRange(location: 6, length: 0)
        target.toggleBulletedList()
        target.toggleBulletedList()
        editor.insertText("Item")
        harness.flush.performFlush()
        #expect(harness.html == "Intro<br>Item")
        mounted.teardown()

        // The caret moves into another paragraph before typing.
        harness = Harness(text: "Intro\n")
        mounted = try harness.mount()
        defer { mounted.teardown() }
        editor = mounted.editor
        target = try #require(harness.targetBox.target)
        editor.selectedRange = NSRange(location: 6, length: 0)
        target.toggleNumberedList()
        editor.selectedRange = NSRange(location: 5, length: 0)
        editor.insertText("!")
        editor.selectedRange = NSRange(location: (editor.text as NSString).length, length: 0)
        editor.insertText("Item")
        harness.flush.performFlush()
        #expect(harness.html == "Intro!<br>Item")
    }

    /// AppKit drops the list but keeps its indent (2026-12-16 review); on iOS
    /// the typing attributes keep the whole list, so the new lines become list
    /// items. Either way the screen and the HTML must agree.
    @Test(
        "Return or a multi-line insert after a list on an empty line never leaves a list indent without a list",
        arguments: ["\n", "foo\nbar", "\nfoo"]
    )
    func listIndentMatchesList(insertion: String) throws {
        let harness = Harness(text: "Intro\n")
        let mounted = try harness.mount()
        defer { mounted.teardown() }
        let editor = mounted.editor
        let target = try #require(harness.targetBox.target)
        editor.selectedRange = NSRange(location: 6, length: 0)
        target.toggleBulletedList()
        editor.insertText(insertion)
        editor.insertText("x")
        harness.flush.performFlush()
        let storage = editor.textStorage
        var hasList = false
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
            let style = value as? NSParagraphStyle
            let isListItem = !(style?.textLists.isEmpty ?? true)
            hasList = hasList || isListItem
            #expect((style?.headIndent ?? 0 > 0) == isListItem, "run \(run)")
            #expect((style?.firstLineHeadIndent ?? 0 > 0) == isListItem, "run \(run)")
        }
        #expect(harness.text == "Intro\n" + insertion + "x")
        let html = try #require(harness.html)
        #expect(html.contains("<li>") == hasList, "\(html)")
        #expect(html.hasPrefix("Intro"))
    }

    // MARK: - Helpers

    private static func editor(in view: UIView) -> ComposeBodyTextView? {
        if let editor = view as? ComposeBodyTextView { return editor }
        return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }

    @MainActor
    private final class Mounted {
        let window: UIWindow
        let editor: ComposeBodyTextView

        init(window: UIWindow, editor: ComposeBodyTextView) {
            self.window = window
            self.editor = editor
        }

        func teardown() {
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    @MainActor
    private final class Harness {
        var text: String
        var html: String?
        var selection: ComposeBodyTextSelection?
        var insertion: ComposeBodyInsertionPoint?
        let flush = ComposeHTMLPublicationFlushBox()
        let targetBox = ComposeIOSRichTextTargetBox()

        init(text: String) {
            self.text = text
        }

        func mount() throws -> Mounted {
            let size = CGSize(width: 390, height: 600)
            let host = UIHostingController(rootView: ComposeBodyEditor(
                text: Binding(get: { self.text }, set: { self.text = $0 }),
                richHTML: Binding(get: { self.html }, set: { self.html = $0 }),
                selection: Binding(get: { self.selection }, set: { self.selection = $0 }),
                insertionPoint: Binding(get: { self.insertion }, set: { self.insertion = $0 }),
                bodyFormat: .richTextHTML,
                appearance: .light,
                htmlPublicationFlushBox: flush,
                textCheckingConfiguration: ComposeTextCheckingPolicy.configuration(isEnabled: false),
                iosRichTextTargetBox: targetBox
            ))
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = CGRect(origin: .zero, size: size)
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let editor = try #require(ComposeListIOSTests.editor(in: host.view))
            return Mounted(window: window, editor: editor)
        }
    }
}
#endif
