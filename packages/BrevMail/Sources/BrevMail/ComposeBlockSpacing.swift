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

/// Keeps text away from code blocks and tables in the Mac composer.
///
/// The space is worked out while the text is laid out instead of being stored in
/// the paragraph styles: Return inside a block copies its style, and a stored gap
/// would then open between the lines of code.
final class ComposeBlockSpacing: NSObject, NSLayoutManagerDelegate {
    /// Room between a block's own text and the edge of its box.
    static let boxPadding: CGFloat = 6
    /// Room from a block's text to the text above and below, box padding included.
    static let paragraphSpacing: CGFloat = 16
    /// Room between a table and the text above and below it.
    static let tableSpacing: CGFloat = 10

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        paragraphSpacingBeforeGlyphAt glyphIndex: Int,
        withProposedLineFragmentRect _: NSRect
    ) -> CGFloat {
        guard let storage = layoutManager.textStorage else { return 0 }
        let index = layoutManager.characterIndexForGlyph(at: glyphIndex)
        if Self.startsBlock(at: index, in: storage) { return Self.paragraphSpacing }
        let own = Self.style(at: index, in: storage)?.paragraphSpacingBefore ?? 0
        return Self.followsTable(at: index, in: storage) ? max(own, Self.tableSpacing) : own
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        paragraphSpacingAfterGlyphAt glyphIndex: Int,
        withProposedLineFragmentRect _: NSRect
    ) -> CGFloat {
        guard let storage = layoutManager.textStorage else { return 0 }
        let index = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return Self.endsBlock(at: index, in: storage)
            ? Self.paragraphSpacing
            : Self.style(at: index, in: storage)?.paragraphSpacing ?? 0
    }

    /// Whether the paragraph at `index` is the first of a code block.
    static func startsBlock(at index: Int, in storage: NSTextStorage) -> Bool {
        guard index < storage.length, let id = blockID(at: index, in: storage) else { return false }
        let start = (storage.string as NSString).paragraphRange(for: NSRange(location: index, length: 0)).location
        return start == 0 || blockID(at: start - 1, in: storage) != id
    }

    /// Whether the paragraph at `index` is the last of a code block.
    static func endsBlock(at index: Int, in storage: NSTextStorage) -> Bool {
        guard index < storage.length, let id = blockID(at: index, in: storage) else { return false }
        let end = NSMaxRange((storage.string as NSString).paragraphRange(for: NSRange(location: index, length: 0)))
        return end >= storage.length || blockID(at: end, in: storage) != id
    }

    /// Whether the paragraph at `index` is the first after a table.
    static func followsTable(at index: Int, in storage: NSTextStorage) -> Bool {
        guard index < storage.length, !isInTable(at: index, in: storage) else { return false }
        let start = (storage.string as NSString).paragraphRange(for: NSRange(location: index, length: 0)).location
        return start > 0 && isInTable(at: start - 1, in: storage)
    }

    private static func isInTable(at index: Int, in storage: NSTextStorage) -> Bool {
        style(at: index, in: storage)?.textBlocks.contains { $0 is NSTextTableBlock } ?? false
    }

    private static func blockID(at index: Int, in storage: NSTextStorage) -> String? {
        storage.attribute(ComposeRichTextAttribute.codeBlockID, at: index, effectiveRange: nil) as? String
    }

    private static func style(at index: Int, in storage: NSTextStorage) -> NSParagraphStyle? {
        guard index < storage.length else { return nil }
        return storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
    }
}
#endif
