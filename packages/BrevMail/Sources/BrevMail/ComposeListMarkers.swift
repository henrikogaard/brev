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

/// List helpers for the compose editors, chiefly the markers the macOS editor
/// draws itself.
///
/// The macOS editor runs on TextKit 1 (text tables need it), and TextKit 1
/// lays out an `NSTextList` paragraph without its marker unless the marker is
/// literal text in the storage. Keeping markers out of the storage keeps them
/// out of the serialized HTML and the plain-text body, so the editor paints
/// them in the paragraph's leading indent instead. The iOS editor runs on
/// TextKit 2, which draws the markers.
enum ComposeListMarkers {
    /// The leading indent of a list paragraph, where its marker sits.
    static let indent: CGFloat = 24

    /// Returns `style` with a `markerFormat` list and its indent, or without
    /// any list or indent when `markerFormat` is `nil`.
    static func paragraphStyle(
        from style: NSParagraphStyle?,
        markerFormat: NSTextList.MarkerFormat?
    ) -> NSParagraphStyle {
        let result = style.flatMap { $0.mutableCopy() as? NSMutableParagraphStyle } ?? NSMutableParagraphStyle()
        result.textLists = markerFormat.map { [NSTextList(markerFormat: $0, options: 0)] } ?? []
        result.headIndent = markerFormat == nil ? 0 : indent
        result.firstLineHeadIndent = result.headIndent
        return result
    }

    /// Whether `style` keeps a list's indent without the list. AppKit leaves
    /// typing attributes like that when an edit removes the last list
    /// paragraph (Select All, Delete): text typed next would be indented on
    /// screen but saved as a plain paragraph.
    static func hasListIndentWithoutList(_ style: NSParagraphStyle?) -> Bool {
        guard let style else { return false }
        return style.textLists.isEmpty && style.headIndent == indent
    }

    /// Toggles a list on the empty last line, which has no paragraph to style
    /// until text is typed there.
    ///
    /// - Parameters:
    ///   - pending: The list already started on this line, if any.
    ///   - typingStyle: The typing paragraph style; after Return in a list it
    ///     carries that list.
    ///   - textLength: The text length, which is where the empty line starts.
    /// - Returns: The list to apply to the next typed text, and the typing
    ///   paragraph style to set.
    static func toggleOnEmptyLine(
        _ markerFormat: NSTextList.MarkerFormat,
        pending: ComposePendingList?,
        typingStyle: NSParagraphStyle?,
        textLength: Int
    ) -> (pending: ComposePendingList?, typingStyle: NSParagraphStyle) {
        let current = pending?.markerFormat ?? typingStyle?.textLists.first?.markerFormat
        if current == markerFormat {
            return (nil, paragraphStyle(from: typingStyle, markerFormat: nil))
        }
        return (
            ComposePendingList(markerFormat: markerFormat, location: textLength),
            paragraphStyle(from: typingStyle, markerFormat: markerFormat)
        )
    }

    /// One marker to draw: the first character of a list item (a line) and its marker text.
    struct Item: Equatable {
        /// Index of the item's first character in the text storage.
        let characterIndex: Int
        /// Marker text, such as "•" or "2.".
        let marker: String
    }

    /// Returns a marker for every list item in `text`, numbering ordered items
    /// the way the HTML serializer saves them: every line is an item, so a
    /// line break (U+2028) inside a paragraph starts a new one, a run of
    /// adjacent items with the same marker format is one list, and numbering
    /// starts at 1 because the saved `<ol>` has no `start`.
    static func items(in text: NSAttributedString) -> [Item] {
        items(in: text, intersecting: NSRange(location: 0, length: text.length))
    }

    /// Returns the markers of the list paragraphs that intersect `range`.
    /// Numbering walks back to the start of the first line's list, so the
    /// cost is bounded by the lists in `range`, not by the message: text
    /// outside those lists is never walked, but a draw near the end of a list
    /// thousands of items long walks that whole list.
    static func items(in text: NSAttributedString, intersecting range: NSRange) -> [Item] {
        numberedItems(in: text, intersecting: range).map(\.item)
    }

    /// Returns the marker for the empty last line, where the caret sits and
    /// `list` waits for text, or `nil` when the text has no empty last line.
    ///
    /// - Parameters:
    ///   - text: The editor's text storage.
    ///   - list: The pending list, or the list in the typing attributes.
    static func trailingMarker(in text: NSAttributedString, list: NSTextList?) -> String? {
        let string = text.string as NSString
        guard string.length == 0 || string.character(at: string.length - 1) == 0x0A,
              let list else { return nil }
        // The empty last line continues a list that ends right above it.
        if string.length > 0,
           let last = numberedItems(in: text, intersecting: NSRange(location: string.length - 1, length: 0)).last,
           last.format == list.markerFormat {
            return marker(for: list, itemNumber: last.number + 1)
        }
        return marker(for: list, itemNumber: 1)
    }

    /// The marker text for item `itemNumber`, drawn the way the HTML
    /// serializer saves the list: a decimal list is an `<ol>` and gets "1.",
    /// every other format is a `<ul>` and gets a bullet.
    static func marker(for list: NSTextList, itemNumber: Int) -> String {
        list.markerFormat == .decimal ? "\(itemNumber)." : "•"
    }

    /// Whether the edit at `editedRange` can change the markers of later
    /// lines: a list item is among the edited lines or right after them.
    ///
    /// - Parameter editedRange: The edited characters, after the edit.
    static func editTouchesList(in text: NSAttributedString, editedRange: NSRange) -> Bool {
        let string = text.string as NSString
        guard string.length > 0 else { return false }
        let start = min(editedRange.location, string.length - 1)
        var location = string.lineRange(for: NSRange(location: start, length: 0)).location
        let end = NSMaxRange(editedRange)
        // The edited lines, then the one after them, which renumbers when the
        // edit joins or splits its list.
        var isFollowing = false
        while location < string.length, !isFollowing {
            isFollowing = location >= end && location > start
            let line = string.lineRange(for: NSRange(location: location, length: 0))
            if list(at: line.location, in: text) != nil { return true }
            location = NSMaxRange(line)
        }
        return false
    }

    private static func numberedItems(
        in text: NSAttributedString,
        intersecting range: NSRange
    ) -> [(item: Item, format: NSTextList.MarkerFormat, number: Int)] {
        let string = text.string as NSString
        guard string.length > 0 else { return [] }
        // Items are lines, as in the serializer's `lineRange(for:)` split.
        let first = string.lineRange(for: NSRange(location: min(range.location, string.length - 1), length: 0))
        // Start numbering where the first line's run of list items starts.
        var location = first.location
        if let format = list(at: location, in: text)?.markerFormat {
            while location > 0 {
                let previous = string.lineRange(for: NSRange(location: location - 1, length: 0))
                guard list(at: previous.location, in: text)?.markerFormat == format else { break }
                location = previous.location
            }
        }
        let end = min(max(NSMaxRange(range), first.location + 1), string.length)
        var result: [(item: Item, format: NSTextList.MarkerFormat, number: Int)] = []
        var previous: (format: NSTextList.MarkerFormat, number: Int)?
        while location < end {
            let line = string.lineRange(for: NSRange(location: location, length: 0))
            if let list = list(at: line.location, in: text) {
                let number = previous.flatMap { $0.format == list.markerFormat ? $0.number + 1 : nil } ?? 1
                if line.location >= first.location {
                    let item = Item(characterIndex: line.location, marker: marker(for: list, itemNumber: number))
                    result.append((item, list.markerFormat, number))
                }
                previous = (list.markerFormat, number)
            } else {
                previous = nil
            }
            location = NSMaxRange(line)
        }
        return result
    }

    /// The list of the line starting at `location`, or `nil` when the HTML
    /// serializer writes that line as something other than a list item.
    private static func list(at location: Int, in text: NSAttributedString) -> NSTextList? {
        guard location < text.length else { return nil }
        let attributes = text.attributes(at: location, effectiveRange: nil)
        guard attributes[ComposeRichTextAttribute.tableCell] == nil,
              attributes[ComposeRichTextAttribute.codeBlockID] == nil,
              attributes[ComposeRichTextAttribute.headingLevel] == nil else { return nil }
        return (attributes[.paragraphStyle] as? NSParagraphStyle)?.textLists.first
    }
}

/// A list started on an empty last line. Text views drop `textLists` from
/// their typing attributes, so the editor keeps the list here and applies it
/// to the first text typed on that line.
///
/// The list lives only while the caret stays alone on that line. Typing there
/// arms it for the one edit in progress; any other edit, selection or undo
/// drops it.
struct ComposePendingList: Equatable {
    /// The list's marker format.
    let markerFormat: NSTextList.MarkerFormat
    /// Start of the empty last line: the text length when the list was started.
    let location: Int
    /// Set when an edit that types text at `location` begins.
    private(set) var isArmed = false

    /// Starts a list for the empty line at `location`.
    init(markerFormat: NSTextList.MarkerFormat, location: Int) {
        self.markerFormat = markerFormat
        self.location = location
    }

    /// The list to keep when an edit is about to replace `range` with
    /// `replacement`: armed when it types one line of text on the empty line,
    /// otherwise `nil`.
    ///
    /// - Parameter textLength: The text length before the edit.
    func beforeEdit(replacing range: NSRange, with replacement: String?, textLength: Int) -> ComposePendingList? {
        // Return, or a paste of several lines, drops the list: it would cover only the first line.
        guard !isArmed, textLength == location, range == NSRange(location: location, length: 0),
              let replacement, !replacement.isEmpty, !replacement.contains(where: \.isNewline) else { return nil }
        var armed = self
        armed.isArmed = true
        return armed
    }

    /// The list to keep after the selection changed: while an armed edit is
    /// in progress, or while the caret is still alone on the empty line.
    func afterSelectionChange(textLength: Int, selection: NSRange) -> ComposePendingList? {
        isArmed || (textLength == location && selection == NSRange(location: location, length: 0)) ? self : nil
    }

    /// Puts the list on the paragraph the armed edit typed at `location`.
    ///
    /// - Returns: `false` when the list is not armed or no text is there.
    @discardableResult
    func apply(to storage: NSTextStorage) -> Bool {
        guard isArmed, storage.length > location else { return false }
        let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: location, length: 0))
        let existing = storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
        storage.addAttribute(
            .paragraphStyle,
            value: ComposeListMarkers.paragraphStyle(from: existing, markerFormat: markerFormat),
            range: paragraph
        )
        return true
    }
}

#if os(macOS)
/// A list marker placed in the editor: the text to draw and where.
struct ComposeListMarkerPlacement {
    /// The list item's first character, or `nil` for the empty last line.
    let characterIndex: Int?
    /// The marker with its font and color.
    let marker: NSAttributedString
    /// The marker's frame in view coordinates.
    let frame: NSRect
}

extension ComposeRichTextView {
    /// Paints the list markers in `rect`; see `listMarkerPlacements(in:)`.
    /// Called after the text is drawn, so the text in `rect` is laid out.
    /// Only text already laid out gets its marker: `NSTextView` draws only
    /// laid-out glyphs, and layout forced here, mid-draw, could paint markers
    /// beside text that is not drawn until a later pass.
    func drawListMarkers(in rect: NSRect) {
        for placement in listMarkerPlacements(in: rect, layingOutText: false) {
            placement.marker.draw(at: placement.frame.origin)
        }
    }

    /// The markers of the list paragraphs in `rect`, and of the empty last
    /// line when the caret is there with a list waiting, placed in the
    /// paragraph's leading indent (the right-hand one for right-to-left text).
    ///
    /// - Parameter layingOutText: Whether to lay out the text in `rect` first;
    ///   when `false`, text not laid out yet gets no marker.
    func listMarkerPlacements(in rect: NSRect, layingOutText: Bool = true) -> [ComposeListMarkerPlacement] {
        guard let textStorage, let layoutManager, let container = textContainer else { return [] }
        let padding = container.lineFragmentPadding
        var placements: [ComposeListMarkerPlacement] = []
        let visible = rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let glyphs = textStorage.length == 0 ? NSRange()
            : layingOutText ? layoutManager.glyphRange(forBoundingRect: visible, in: container)
            : layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
        if glyphs.length > 0 {
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            for item in ComposeListMarkers.items(in: textStorage, intersecting: characters) {
                let glyph = layoutManager.glyphIndexForCharacter(at: item.characterIndex)
                guard glyph < layoutManager.numberOfGlyphs else { continue }
                var lineGlyphs = NSRange()
                let fragment = layoutManager.lineFragmentRect(
                    forGlyphAt: glyph,
                    effectiveRange: &lineGlyphs,
                    withoutAdditionalLayout: !layingOutText
                )
                let glyphLocation = layoutManager.location(forGlyphAt: glyph)
                let attributes = textStorage.attributes(at: item.characterIndex, effectiveRange: nil)
                let style = attributes[.paragraphStyle] as? NSParagraphStyle
                let rightToLeft = isRightToLeft(style: style, lineGlyphs: lineGlyphs, layoutManager: layoutManager)
                placements.append(listMarkerPlacement(
                    item.marker,
                    characterIndex: item.characterIndex,
                    font: attributes[.font] as? NSFont,
                    color: attributes[.foregroundColor] as? NSColor,
                    fragment: fragment,
                    textEdge: rightToLeft
                        ? fragment.width - padding - (style?.firstLineHeadIndent ?? 0)
                        : glyphLocation.x,
                    rightToLeft: rightToLeft,
                    baseline: glyphLocation.y
                ))
            }
        }

        let selection = selectedRange()
        let typingStyle = typingAttributes[.paragraphStyle] as? NSParagraphStyle
        let pending = pendingList.flatMap { $0.location == textStorage.length ? $0 : nil }
        let list = pending.map { NSTextList(markerFormat: $0.markerFormat, options: 0) } ?? typingStyle?.textLists.first
        guard selection.length == 0, selection.location == textStorage.length,
              let marker = ComposeListMarkers.trailingMarker(in: textStorage, list: list) else { return placements }
        let fragment = layoutManager.extraLineFragmentRect
        guard fragment.height > 0 else { return placements }
        let font = typingAttributes[.font] as? NSFont ?? self.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let direction = typingStyle?.baseWritingDirection ?? .natural
        let rightToLeft = direction == .rightToLeft
            || (direction == .natural && NSParagraphStyle.defaultWritingDirection(forLanguage: nil) == .rightToLeft)
        placements.append(listMarkerPlacement(
            marker,
            characterIndex: nil,
            font: font,
            color: typingAttributes[.foregroundColor] as? NSColor,
            fragment: fragment,
            textEdge: rightToLeft
                ? fragment.width - padding - (typingStyle?.firstLineHeadIndent ?? 0)
                // The used rect of the empty line leaves out the padding a typed glyph gets.
                : layoutManager.extraLineFragmentUsedRect.minX - fragment.minX + padding,
            rightToLeft: rightToLeft,
            baseline: layoutManager.defaultBaselineOffset(for: font)
        ))
        return placements
    }

    /// Whether a list paragraph runs right to left: its base writing direction,
    /// or for a natural direction the lowest bidi level on its first line,
    /// which is the paragraph's own level. The paragraph's closing newline is
    /// left out: it reports level 0 even in a right-to-left paragraph.
    private func isRightToLeft(
        style: NSParagraphStyle?,
        lineGlyphs: NSRange,
        layoutManager: NSLayoutManager
    ) -> Bool {
        switch style?.baseWritingDirection ?? .natural {
        case .rightToLeft: return true
        case .leftToRight: return false
        default:
            guard lineGlyphs.length > 0 else { return false }
            var levels = [UInt8](repeating: 0, count: lineGlyphs.length)
            var characters = [Int](repeating: 0, count: lineGlyphs.length)
            let count = levels.withUnsafeMutableBufferPointer { levelBuffer in
                characters.withUnsafeMutableBufferPointer { characterBuffer in
                    layoutManager.getGlyphs(
                        in: lineGlyphs,
                        glyphs: nil,
                        properties: nil,
                        characterIndexes: characterBuffer.baseAddress,
                        bidiLevels: levelBuffer.baseAddress
                    )
                }
            }
            let string = (layoutManager.textStorage?.string ?? "") as NSString
            let textLevels = zip(levels.prefix(count), characters.prefix(count)).compactMap { level, index in
                index < string.length && string.character(at: index) == 0x0A ? nil : level
            }
            return (textLevels.min() ?? 0) % 2 == 1
        }
    }

    /// Places one marker a small gap outside the text's leading edge, inside
    /// the indent. A marker too wide for the indent ("100." in large text) is
    /// drawn smaller so it never covers the text; widening the indent instead
    /// would change the layout as the list grows.
    ///
    /// - Parameters:
    ///   - fragment: The line fragment in text-container coordinates.
    ///   - textEdge: The x offset within the fragment where the text starts:
    ///     its left edge, or its right edge for right-to-left text.
    ///   - baseline: The baseline's y offset within the line fragment.
    private func listMarkerPlacement(
        _ marker: String,
        characterIndex: Int?,
        font: NSFont?,
        color: NSColor?,
        fragment: NSRect,
        textEdge: CGFloat,
        rightToLeft: Bool,
        baseline: CGFloat
    ) -> ComposeListMarkerPlacement {
        var font = font ?? self.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let color = color ?? textColor ?? NSColor.textColor
        let gap: CGFloat = 6
        let minimumGap: CGFloat = 2
        // The indent between the container edge and the text.
        let room = rightToLeft ? fragment.width - textEdge : textEdge
        var string = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: color])
        var size = string.size()
        while size.width + minimumGap > room, font.pointSize > 4 {
            let scaled = max(4, (font.pointSize * (room - minimumGap) / size.width * 2).rounded(.down) / 2)
            font = NSFont(descriptor: font.fontDescriptor, size: min(scaled, font.pointSize - 0.5)) ?? font
            string = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: color])
            size = string.size()
        }
        let offset = rightToLeft
            ? min(textEdge + gap, fragment.width - size.width)
            : max(0, textEdge - gap - size.width)
        let origin = NSPoint(
            x: textContainerOrigin.x + fragment.minX + offset,
            y: textContainerOrigin.y + fragment.minY + baseline - font.ascender
        )
        return ComposeListMarkerPlacement(
            characterIndex: characterIndex,
            marker: string,
            frame: NSRect(origin: origin, size: size)
        )
    }
}
#endif
