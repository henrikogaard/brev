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
    /// Returns `style` with a `markerFormat` list and its indent, or without
    /// any list or indent when `markerFormat` is `nil`.
    static func paragraphStyle(
        from style: NSParagraphStyle?,
        markerFormat: NSTextList.MarkerFormat?
    ) -> NSParagraphStyle {
        let result = style.flatMap { $0.mutableCopy() as? NSMutableParagraphStyle } ?? NSMutableParagraphStyle()
        result.textLists = markerFormat.map { [NSTextList(markerFormat: $0, options: 0)] } ?? []
        result.headIndent = markerFormat == nil ? 0 : 24
        result.firstLineHeadIndent = result.headIndent
        return result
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

    /// One marker to draw: the first character of a list paragraph and its marker text.
    struct Item: Equatable {
        /// Index of the paragraph's first character in the text storage.
        let characterIndex: Int
        /// Marker text, such as "•" or "2.".
        let marker: String
    }

    /// Returns a marker for every list paragraph in `text`, numbering ordered
    /// items the way the HTML serializer groups them into one list: a run of
    /// adjacent paragraphs with the same marker format.
    static func items(in text: NSAttributedString) -> [Item] {
        numberedItems(in: text).map(\.item)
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
        if let last = numberedItems(in: text).last,
           string.paragraphRange(for: NSRange(location: last.item.characterIndex, length: 0)).upperBound
           == string.length,
           last.format == list.markerFormat {
            return marker(for: list, itemNumber: last.number + 1)
        }
        return marker(for: list, itemNumber: list.startingItemNumber)
    }

    /// The marker text for item `itemNumber`; ordered lists get a trailing
    /// period, as the HTML `<ol>` renders it.
    static func marker(for list: NSTextList, itemNumber: Int) -> String {
        let marker = list.marker(forItemNumber: itemNumber)
        return list.isOrdered ? marker + "." : marker
    }

    private static func numberedItems(
        in text: NSAttributedString
    ) -> [(item: Item, format: NSTextList.MarkerFormat, number: Int)] {
        let string = text.string as NSString
        var result: [(item: Item, format: NSTextList.MarkerFormat, number: Int)] = []
        var previous: (format: NSTextList.MarkerFormat, number: Int)?
        var location = 0
        while location < string.length {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            if let list = list(at: paragraph.location, in: text) {
                let number = previous.flatMap { $0.format == list.markerFormat ? $0.number + 1 : nil }
                    ?? list.startingItemNumber
                let item = Item(characterIndex: paragraph.location, marker: marker(for: list, itemNumber: number))
                result.append((item, list.markerFormat, number))
                previous = (list.markerFormat, number)
            } else {
                previous = nil
            }
            location = NSMaxRange(paragraph)
        }
        return result
    }

    /// The list of the paragraph starting at `location`, or `nil` when the
    /// HTML serializer writes that paragraph as something other than a list item.
    private static func list(at location: Int, in text: NSAttributedString) -> NSTextList? {
        guard location < text.length else { return nil }
        let attributes = text.attributes(at: location, effectiveRange: nil)
        guard attributes[ComposeRichTextAttribute.tableCell] == nil,
              attributes[ComposeRichTextAttribute.codeBlockID] == nil,
              attributes[ComposeRichTextAttribute.headingLevel] == nil else { return nil }
        return (attributes[.paragraphStyle] as? NSParagraphStyle)?.textLists.first
    }
}

/// A list started on an empty last line. `NSTextView` drops `textLists` from
/// its typing attributes, so the editor keeps the list here and applies it to
/// the first text typed on that line.
struct ComposePendingList: Equatable {
    /// The list's marker format.
    let markerFormat: NSTextList.MarkerFormat
    /// Start of the empty last line: the text length when the list was started.
    let location: Int

    /// Whether the list still waits for text: either text was just typed at
    /// `location`, or the caret is still alone on the empty line.
    func isPending(textLength: Int, selection: NSRange) -> Bool {
        textLength > location || (textLength == location && selection == NSRange(location: location, length: 0))
    }

    /// Puts the list on the paragraph typed at `location`.
    ///
    /// - Returns: `false` when no text is there yet.
    @discardableResult
    func apply(to storage: NSTextStorage) -> Bool {
        guard storage.length > location else { return false }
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
extension ComposeRichTextView {
    /// Paints the marker of every list paragraph, and of the empty last line
    /// when the caret is there with a list in its typing attributes, right-
    /// aligned in the paragraph's leading indent.
    func drawListMarkers(textStorage: NSTextStorage, layoutManager: NSLayoutManager) {
        for item in ComposeListMarkers.items(in: textStorage) {
            let glyph = layoutManager.glyphIndexForCharacter(at: item.characterIndex)
            guard glyph < layoutManager.numberOfGlyphs else { continue }
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let glyphLocation = layoutManager.location(forGlyphAt: glyph)
            let attributes = textStorage.attributes(at: item.characterIndex, effectiveRange: nil)
            drawListMarker(
                item.marker,
                font: attributes[.font] as? NSFont,
                color: attributes[.foregroundColor] as? NSColor,
                lineOrigin: fragment.origin,
                textStart: glyphLocation.x,
                baseline: glyphLocation.y
            )
        }

        let selection = selectedRange()
        let typingList = (typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.textLists.first
        let list = pendingList.map { NSTextList(markerFormat: $0.markerFormat, options: 0) } ?? typingList
        guard selection.length == 0, selection.location == textStorage.length,
              let marker = ComposeListMarkers.trailingMarker(in: textStorage, list: list) else { return }
        let fragment = layoutManager.extraLineFragmentRect
        guard fragment.height > 0 else { return }
        let font = typingAttributes[.font] as? NSFont ?? self.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        drawListMarker(
            marker,
            font: font,
            color: typingAttributes[.foregroundColor] as? NSColor,
            lineOrigin: fragment.origin,
            textStart: layoutManager.extraLineFragmentUsedRect.minX - fragment.minX,
            baseline: layoutManager.defaultBaselineOffset(for: font)
        )
    }

    /// Draws one marker so it ends a small gap before the line's first glyph.
    ///
    /// - Parameters:
    ///   - lineOrigin: The line fragment's origin in text-container coordinates.
    ///   - textStart: The first glyph's x offset within the line fragment.
    ///   - baseline: The baseline's y offset within the line fragment.
    private func drawListMarker(
        _ marker: String,
        font: NSFont?,
        color: NSColor?,
        lineOrigin: NSPoint,
        textStart: CGFloat,
        baseline: CGFloat
    ) {
        let font = font ?? self.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let string = NSAttributedString(string: marker, attributes: [
            .font: font,
            .foregroundColor: color ?? textColor ?? NSColor.textColor
        ])
        let gap: CGFloat = 6
        let x = textContainerOrigin.x + lineOrigin.x + max(0, textStart - gap - string.size().width)
        let y = textContainerOrigin.y + lineOrigin.y + baseline - font.ascender
        string.draw(at: NSPoint(x: x, y: y))
    }
}
#endif
