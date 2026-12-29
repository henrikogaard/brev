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

import BrevBackend
import Foundation

#if os(macOS)
import AppKit

@MainActor
enum MessagePrintExportRenderer {
    typealias PrintableMessage = (header: MessageHeader, body: MessageBody?)

    private static let contentInset: CGFloat = 44

    static func presentPrintPanel(header: MessageHeader, body: MessageBody?) {
        presentPrintPanel(messages: [(header, body)])
    }

    static func presentPrintPanel(messages: [PrintableMessage]) {
        let view = printableView(messages: messages)
        let operation = NSPrintOperation(view: view)
        operation.printInfo.horizontalPagination = .fit
        operation.printInfo.verticalPagination = .automatic
        operation.printInfo.isVerticallyCentered = false
        operation.printPanel.options.insert(.showsPaperSize)
        operation.printPanel.options.insert(.showsOrientation)
        operation.run()
    }

    static func exportPDF(header: MessageHeader, body: MessageBody?, to url: URL) throws {
        try exportPDF(messages: [(header, body)], to: url)
    }

    static func exportPDF(messages: [PrintableMessage], to url: URL, locale: Locale = .current) throws {
        let paper = MailPaper.size(for: locale)
        let view = printableView(messages: messages, width: paper.width, minimumHeight: paper.height)
        let data = view.dataWithPDF(inside: view.bounds)
        try data.write(to: url)
    }

    // A PDF fills a whole sheet. A print operation adds its own paper margins,
    // so giving it a full sheet of empty space can create another page.
    static func printableView(
        messages: [PrintableMessage],
        width: CGFloat = 612,
        minimumHeight: CGFloat = 0
    ) -> NSView {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        // Paper is white, whatever the app looks like on screen.
        textView.appearance = NSAppearance(named: .aqua)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textStorage?.setAttributedString(printableContent(messages: messages))
        textView.textContainerInset = NSSize(width: contentInset, height: contentInset)
        textView.textContainer?.containerSize = NSSize(
            width: width - contentInset * 2,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let usedRect = textView.layoutManager?.usedRect(for: textView.textContainer!) ?? .zero
        textView.frame = NSRect(
            x: 0,
            y: 0,
            width: width,
            height: max(ceil(usedRect.maxY) + (contentInset * 2), minimumHeight)
        )
        return textView
    }

    private static func printableContent(messages: [PrintableMessage]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, message) in messages.enumerated() {
            if index > 0 { result.append(rule) }
            result.append(printableContent(header: message.header, body: message.body))
        }
        return result
    }

    private static func printableContent(header: MessageHeader, body: MessageBody?) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(line(MailPrintDocument.subject(of: header), size: 20, weight: .semibold, spacingAfter: 6))
        let details = MailPrintDocument.headerLines(for: header)
        for (index, detail) in details.enumerated() {
            result.append(line(
                detail,
                size: 11,
                color: .secondaryLabelColor,
                spacingAfter: index == details.count - 1 ? 16 : 2
            ))
        }
        result.append(line(bodyText(body), size: 13))
        return result
    }

    /// A thin line across the page between two messages.
    private static var rule: NSAttributedString {
        let line = NSTextBlock()
        line.setContentWidth(100, type: .percentageValueType)
        line.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
        line.setBorderColor(.tertiaryLabelColor, for: .minY)
        line.setWidth(20, type: .absoluteValueType, for: .margin, edge: .minY)
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = [line]
        return NSAttributedString(
            string: "\n",
            attributes: [.font: NSFont.systemFont(ofSize: 6), .paragraphStyle: paragraph]
        )
    }

    private static func line(
        _ text: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        color: NSColor = .labelColor,
        spacingAfter: CGFloat = 0
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = spacingAfter
        return NSAttributedString(
            string: text + "\n",
            attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
    }

    private static func bodyText(_ body: MessageBody?) -> String {
        // Delegate to the shared producer so macOS and iOS use identical
        // body-text reduction. The print/PDF security hardening (strip
        // <style>/<script>/comment blocks before tag removal so their source
        // never leaks into the output) now lives in MailPrintDocument.
        MailPrintDocument.bodyText(body)
    }
}
#endif
