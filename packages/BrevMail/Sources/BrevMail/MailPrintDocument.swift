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
import BrevDesign
import BrevSettings
import BrevThemes
import Foundation

/// Builds portable, deterministic print output (plain text or safe,
/// self-contained HTML) for one or more messages. Used by both the
/// macOS NSPrint renderer and the iOS UIKit print driver so print
/// content stays identical across platforms. Remote content is never
/// referenced — HTML bodies are reduced to escaped text.
public enum MailPrintDocument {
    public typealias PrintableMessage = (header: MessageHeader, body: MessageBody?)

    /// A deterministic plain-text rendering of the messages.
    public static func plainText(messages: [PrintableMessage]) -> String {
        messages.enumerated().map { index, message in
            let separator = index > 0 ? "\n\(String(repeating: "-", count: 72))\n\n" : ""
            return separator + plainTextBlock(message)
        }.joined()
    }

    /// A self-contained HTML rendering (escaped body, inline minimal CSS,
    /// no external resources) suitable for `UIMarkupTextPrintFormatter`.
    public static func html(messages: [PrintableMessage]) -> String {
        let style = MessageBodyStyle.resolve(
            theme: .brevPaper,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .original,
            bodyInsetPoints: 44
        )
        let bodyBlocks = messages.enumerated().map { index, message -> String in
            let rule = index > 0 ? "<hr/>" : ""
            return rule + htmlBlock(message)
        }.joined()
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"/>\
        <style>\(style.documentCSS)\
        h1{font-size:1.45em;margin:0 0 8px}\
        .meta{color:\(style.mutedTextColorCSS);font-size:.92em}\
        pre{white-space:pre-wrap;font:inherit;margin:0;background:transparent}</style>\
        </head><body>\(bodyBlocks)</body></html>
        """
    }

    // MARK: - Private plain-text helpers

    private static func plainTextBlock(_ message: PrintableMessage) -> String {
        ([subject(of: message.header)] + headerLines(for: message.header) + ["", bodyText(message.body)])
            .joined(separator: "\n") + "\n"
    }

    // MARK: - Private HTML helpers

    private static func htmlBlock(_ message: PrintableMessage) -> String {
        let meta = headerLines(for: message.header).map(escape).joined(separator: "<br/>")
        return "<h1>\(escape(subject(of: message.header)))</h1><div class=\"meta\">\(meta)</div>"
            + "<pre>\(escape(bodyText(message.body)))</pre>"
    }

    // MARK: - Shared helpers

    /// The subject printed as a message's title.
    static func subject(of header: MessageHeader) -> String {
        header.subject.isEmpty ? String(localized: "(No subject)", bundle: .module) : header.subject
    }

    /// Sender, recipients and date, one per line, as printed under the
    /// subject on every platform.
    static func headerLines(for header: MessageHeader) -> [String] {
        var lines = [String(localized: "From: \(correspondent(header.from))", bundle: .module)]
        if !header.to.isEmpty {
            let recipients = header.to.map(correspondent).joined(separator: ", ")
            lines.append(String(localized: "recipients.to", defaultValue: "To: \(recipients)", bundle: .module))
        }
        if !header.cc.isEmpty {
            let recipients = header.cc.map(correspondent).joined(separator: ", ")
            lines.append(String(localized: "Cc: \(recipients)", bundle: .module))
        }
        let date = dateFormatter.string(from: header.date)
        lines.append(String(localized: "Date: \(date)", bundle: .module))
        return lines
    }

    /// Prefers the HTML body (matching the reader) and reduces it to
    /// plain text without invoking WebKit, keeping output deterministic
    /// and remote-content-free. Falls back to `plainText` when HTML is absent.
    static func bodyText(_ body: MessageBody?) -> String {
        if let html = body?.html, !html.isEmpty { return htmlToPlainText(html) }
        if let plainText = body?.plainText, !plainText.isEmpty { return plainText }
        return ""
    }

    /// Reduces HTML to readable text with its paragraphs and line breaks,
    /// and without the contents of style and script blocks.
    static func htmlToPlainText(_ html: String) -> String {
        HTMLTextStripper.plainText(from: html)
    }

    private static func correspondent(_ c: Correspondent) -> String {
        if let name = c.name, !name.isEmpty { return "\(name) <\(c.email)>" }
        return c.email
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = CalendarClockFormat.displayLocale()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }
}
