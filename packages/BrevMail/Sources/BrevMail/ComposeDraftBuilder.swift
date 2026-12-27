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
import BrevWidgets
import Foundation

public struct ComposePrefill: Equatable, Sendable {
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var bodyText: String
    public var attachmentFileURLs: [URL]
    /// Only an in-app reply can supply these resolved addresses. An external
    /// link's To field must never override a reply's recipients.
    var quickReplyAlias: ServerAlias?
    var quickReplyRecipients: [String]?

    static func quickReply(text: String?, alias: ServerAlias?, recipients: [String] = []) -> ComposePrefill? {
        guard text?.isEmpty == false || alias != nil || !recipients.isEmpty else { return nil }
        var prefill = ComposePrefill(bodyText: text ?? "")
        prefill.quickReplyAlias = alias
        prefill.quickReplyRecipients = recipients.isEmpty ? nil : recipients
        return prefill
    }

    public init(
        to: [String] = [],
        cc: [String] = [],
        bcc: [String] = [],
        subject: String = "",
        bodyText: String = "",
        attachmentFileURLs: [URL] = []
    ) {
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.bodyText = bodyText
        self.attachmentFileURLs = attachmentFileURLs
    }

    public var isEmpty: Bool {
        to.isEmpty
            && cc.isEmpty
            && bcc.isEmpty
            && subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && attachmentFileURLs.isEmpty
    }

    /// Parses a `mailto:` URL per RFC 6068 (see `MailtoURL`).
    ///
    /// Returns `nil` if the URL scheme is not `mailto`.
    public init?(mailtoURL url: URL) {
        guard let mailto = MailtoURL(url: url) else { return nil }
        self.init(
            to: mailto.to,
            cc: mailto.cc,
            bcc: mailto.bcc,
            subject: mailto.subject ?? "",
            bodyText: mailto.body ?? ""
        )
    }
}

public enum SharedComposePayload {
    public static func prefill(from url: URL) -> ComposePrefill? {
        prefill(from: url, allowedAttachmentRoot: shareHandoffRoot())
    }

    /// Core parser. `allowedAttachmentRoot` confines which file URLs may be
    /// attached: only files inside that directory are accepted, and `nil`
    /// rejects all attachments (fail safe). The `brev://` scheme is public, so
    /// any other app or a web page can invoke
    /// `brev://compose?...&attachment=file://…`; without this confinement a
    /// crafted URL could attach an arbitrary file from the app sandbox.
    static func prefill(from url: URL, allowedAttachmentRoot: URL?) -> ComposePrefill? {
        guard url.scheme?.lowercased() == "brev",
              url.host == "compose",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let queryItems = components.queryItems ?? []

        // Direct-field form used by App Intents / Shortcuts:
        // brev://compose?to=a@b&subject=…&body=… — no attachment
        // params on this path, so the file confinement can't be
        // bypassed through it. A bare brev://compose still returns a
        // non-nil (empty) prefill: the URL is an explicit compose
        // request, so it should open a blank composer.
        if !queryItems.contains(where: { $0.name == "shared" }) {
            var to: [String] = []
            var cc: [String] = []
            var bcc: [String] = []
            var subject = ""
            var bodyText = ""
            for item in queryItems {
                guard let value = item.value, !value.isEmpty else { continue }
                switch item.name {
                case "to": to.append(value)
                case "cc": cc.append(value)
                case "bcc": bcc.append(value)
                case "subject": subject = value
                case "body": bodyText = value
                default: break
                }
            }
            return ComposePrefill(
                to: to, cc: cc, bcc: bcc,
                subject: subject, bodyText: bodyText
            )
        }

        guard let encodedPayload = queryItems.first(where: { $0.name == "shared" })?.value else {
            return nil
        }

        var payloadComponents = URLComponents()
        payloadComponents.percentEncodedQuery = encodedPayload

        var parts: [String] = []
        var attachmentFileURLs: [URL] = []
        for queryItem in payloadComponents.queryItems ?? [] {
            switch queryItem.name {
            case "text":
                if let value = queryItem.value, !value.isEmpty {
                    parts.append(value)
                }
            case "url":
                if let value = queryItem.value, !value.isEmpty {
                    parts.append(value)
                }
            case "attachment":
                if let value = queryItem.value,
                   !value.isEmpty,
                   let fileURL = URL(string: value),
                   fileURL.isFileURL,
                   isFileURL(fileURL, within: allowedAttachmentRoot) {
                    attachmentFileURLs.append(fileURL)
                }
            default:
                break
            }
        }

        let prefill = ComposePrefill(
            bodyText: parts.joined(separator: "\n\n"),
            attachmentFileURLs: attachmentFileURLs
        )
        return prefill.isEmpty ? nil : prefill
    }

    /// The share extension's app-group handoff directory, or `nil` if the
    /// container can't be resolved (then no attachment is accepted — fail safe).
    private static func shareHandoffRoot() -> URL? {
        WidgetSnapshotStore.defaultDirectory()?
            .appendingPathComponent("ShareHandoff", isDirectory: true)
    }

    /// Whether `url` resolves to a path inside `root` (symlinks resolved). A nil
    /// root rejects everything.
    static func isFileURL(_ url: URL, within root: URL?) -> Bool {
        guard let root else { return false }
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        var rootPath = resolvedRoot.path
        if !rootPath.hasSuffix("/") { rootPath += "/" }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        return resolved.hasPrefix(rootPath)
    }

    /// Removes imported share-extension staging directories once their files
    /// have been copied into compose state. URLs outside Brev's app-group
    /// handoff root are ignored, so arbitrary file URLs cannot be deleted.
    static func purgeImportedHandoffDirectories(for urls: [URL]) {
        guard let root = shareHandoffRoot() else { return }
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        for url in urls {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard isFileURL(resolved, within: resolvedRoot),
                  resolved.pathComponents.count > resolvedRoot.pathComponents.count
            else { continue }
            let relativeComponents = Array(resolved.pathComponents.dropFirst(resolvedRoot.pathComponents.count))
            guard let handoffID = relativeComponents.first,
                  !handoffID.isEmpty,
                  relativeComponents.count >= 2
            else { continue }
            let directory = resolvedRoot.appendingPathComponent(handoffID, isDirectory: true)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

// swiftlint:disable function_parameter_count
enum ComposeBodyFormat: Equatable, Sendable {
    case plainText
    case richTextHTML
}

enum ComposeDraftBuilder {
    static func draft(
        id: String,
        remoteID: String? = nil,
        identityID: String? = nil,
        replyingTo: MessageHeader?,
        forwardingFrom: MessageHeader?,
        to: [String],
        cc: [String],
        bcc: [String],
        subject: String,
        bodyText: String,
        bodyHTML: String? = nil,
        bodyFormat: ComposeBodyFormat = .plainText,
        signatureBody: String? = nil,
        attachmentIDs: [String] = [],
        scheduledFor: Date? = nil,
        readReceiptNotificationTo: String? = nil,
        securityMode: OutboundMessageSecurityMode = .none
    ) -> Draft {
        let htmlBody: String
        switch bodyFormat {
        case .plainText:
            htmlBody = ComposeHTMLBodyPolicy.html(fromEditorText: bodyText)
        case .richTextHTML:
            htmlBody = ComposeHTMLBodyPolicy.richHTML(fromEditorHTML: bodyHTML ?? bodyText)
        }
        let finalBody = injectSignature(
            into: htmlBody,
            signatureBody: signatureBody,
            isReplyOrForward: replyingTo != nil || forwardingFrom != nil
        )
        let readReceiptAddress = readReceiptNotificationTo?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Draft(
            id: id,
            remoteID: remoteID,
            identityID: identityID,
            threadID: replyingTo?.threadID,
            // Use the RFC Message-ID (not the internal folderID:uid id) so the
            // recipient's client can thread the reply/forward.
            inReplyToMessageID: replyingTo?.rfcMessageID,
            forwardedMessageID: forwardingFrom?.rfcMessageID,
            to: recipients(from: to),
            cc: recipients(from: cc),
            bcc: recipients(from: bcc),
            subject: subject,
            htmlBody: finalBody,
            attachmentIDs: attachmentIDs,
            scheduledFor: scheduledFor,
            readReceiptRequest: readReceiptAddress.flatMap {
                $0.isEmpty ? nil : ReadReceiptRequest(notificationTo: $0)
            },
            securityMode: securityMode
        )
    }

    static func injectSignature(
        into body: String,
        signatureBody: String?,
        isReplyOrForward: Bool
    ) -> String {
        guard let signatureBody,
              !signatureBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return body
        }
        let separator = "<br><hr size=\"1\" noshade=\"noshade\">"
        let signatureBlock = "<div class=\"signature\">\(ComposeHTMLBodyPolicy.signatureHTML(from: signatureBody))</div>"
        return body + separator + signatureBlock
    }

    /// Returns the inline images still referenced by `bodyHTML`.
    ///
    /// - Parameters:
    ///   - registry: The per-compose registry that owns staged inline images.
    ///   - draftID: The draft ID (informational; not used to mutate the draft here).
    ///   - bodyHTML: The current serialised HTML body of the compose.
    ///   - reconcileRegistry: When `true` (default), prunes unreferenced images from
    ///     `registry`. Pass `false` during live save/autosave so Undo can still
    ///     restore a recently deleted inline image without losing its bytes.
    /// - Returns: The inline images referenced by `bodyHTML`.
    static func inlineAttachments(
        fromRegistry registry: ComposeInlineImageRegistry,
        draftID: String,
        bodyHTML: String,
        reconcileRegistry: Bool = true
    ) -> [ComposeInlineImage] {
        let referencedCIDs = ComposeInlineImageRegistry.contentIDs(inHTML: bodyHTML)
        if reconcileRegistry {
            registry.reconcile(keepingContentIDs: referencedCIDs)
            return registry.staged
        }
        return registry.referencedImages(keepingContentIDs: referencedCIDs)
    }

    static func canSave(
        to: [String],
        cc: [String],
        bcc: [String],
        subject: String,
        bodyText: @autoclosure () -> String,
        hasAttachments: Bool,
        hasPreservedQuotedHTML: Bool = false,
        hasInlineImages: @autoclosure () -> Bool = false
    ) -> Bool {
        hasAttachments
            || hasPreservedQuotedHTML
            || !recipientAddresses(from: to + cc + bcc).isEmpty
            || !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !bodyText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || hasInlineImages()
    }

    static func canSend(to: [String], cc: [String] = [], bcc: [String] = []) -> Bool {
        let recipients = recipientAddresses(from: to + cc + bcc)
        return !recipients.isEmpty && recipients.allSatisfy(RecipientAddressValidator.isLikelyEmailAddress)
    }

    static func recipientAddresses(from values: [String]) -> [String] {
        values
            .flatMap { value in
                value.split(omittingEmptySubsequences: true) { $0 == "," || $0 == ";" }
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func recipients(from values: [String]) -> [Correspondent] {
        recipientAddresses(from: values).map { Correspondent(email: $0) }
    }
}

// swiftlint:enable function_parameter_count

enum ComposeHTMLBodyPolicy {
    /// Plain editor text to HTML. Runs of `>`-prefixed lines become a real
    /// `<blockquote>` (which our reader and other clients style as a quote)
    /// instead of escaped `&gt;` markers rendering literally in the copy.
    static func html(fromEditorText text: String) -> String {
        let lines = normalizeLineEndings(text).split(separator: "\n", omittingEmptySubsequences: false)
        return html(fromLines: lines.map { (isQuote: $0.hasPrefix(">"), text: $0) })
    }

    /// Groups lines into escaped text joined by `<br>` and `<blockquote>`
    /// runs. Whether a line is a quote is decided by the caller.
    private static func html(fromLines lines: [(isQuote: Bool, text: Substring)]) -> String {
        var segments: [String] = []
        var textLines: [Substring] = []
        var quoteLines: [Substring] = []

        func flushTextLines() {
            guard !textLines.isEmpty else { return }
            segments.append(
                escapeHTML(textLines.joined(separator: "\n"))
                    .replacingOccurrences(of: "\n", with: "<br>")
            )
            textLines.removeAll(keepingCapacity: true)
        }
        func flushQuoteLines() {
            guard !quoteLines.isEmpty else { return }
            let inner = quoteLines
                .map { escapeHTML(quoteMarkerStripped($0)).replacingOccurrences(of: "\n", with: "<br>") }
                .joined(separator: "<br>")
            segments.append("<blockquote>\(inner)</blockquote>")
            quoteLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if line.isQuote {
                flushTextLines()
                quoteLines.append(line.text)
            } else {
                flushQuoteLines()
                textLines.append(line.text)
            }
        }
        flushTextLines()
        flushQuoteLines()
        return segments.joined()
    }

    /// Plain editor text to HTML with every `>` kept as text: escapes the
    /// text and turns line breaks into `<br>`, without quote detection.
    static func literalHTML(fromEditorText text: String) -> String {
        escapeHTML(normalizeLineEndings(text)).replacingOccurrences(of: "\n", with: "<br>")
    }

    static func richHTML(fromEditorHTML editorHTML: String) -> String {
        let normalized = normalizeLineEndings(editorHTML)
        let withoutUnsafeBlocks = removingUnsafeHTMLBlocks(from: normalized)
        // A tag starts with `<` directly followed by a name, `/`, `!` or `?`.
        // Anything else, such as `<ada@example.org>` in a reply header or
        // `a < b`, is text and is escaped rather than dropped (#278).
        let tagPattern = #"<(?:/?[A-Za-z][A-Za-z0-9]*(?:[\s/][^>]*)?|[!?][^>]*)>"#
        guard let regex = try? NSRegularExpression(pattern: tagPattern) else {
            return Self.html(fromEditorText: withoutUnsafeBlocks)
        }

        let nsRange = NSRange(withoutUnsafeBlocks.startIndex..., in: withoutUnsafeBlocks)
        var result = ""
        var lastIndex = withoutUnsafeBlocks.startIndex
        var preDepth = 0
        var codeDepth = 0
        // A plain `>` line becomes a quote only in top-level text at a line
        // start: the body start, after `<br>` or after a closing block tag.
        var openDepth = 0
        var followsLineBreak = true
        for match in regex.matches(in: withoutUnsafeBlocks, range: nsRange) {
            guard let range = Range(match.range, in: withoutUnsafeBlocks) else { continue }
            let textSlice = String(withoutUnsafeBlocks[lastIndex ..< range.lowerBound])
            if preDepth > 0 || codeDepth > 0 {
                if !textSlice.isEmpty {
                    result.append(escapeHTML(decodeHTMLEntities(textSlice)))
                }
            } else {
                appendEscapedRichText(
                    textSlice,
                    quotesAllowed: openDepth == 0,
                    startsLine: followsLineBreak,
                    to: &result
                )
            }
            if !textSlice.isEmpty {
                followsLineBreak = false
            }
            let rawTag = String(withoutUnsafeBlocks[range])
            let sanitizedTag = sanitizedRichHTMLTag(rawTag)
            if let sanitizedTag, sanitizedTag != "<br>", !sanitizedTag.hasPrefix("<img") {
                openDepth = sanitizedTag.hasPrefix("</") ? max(0, openDepth - 1) : openDepth + 1
            }
            followsLineBreak = sanitizedTag == "<br>"
                || sanitizedTag.map { Self.closingBlockTags.contains($0) } == true
            if let sanitizedTag {
                if sanitizedTag == "<pre>" {
                    preDepth += 1
                } else if sanitizedTag == "</pre>" {
                    preDepth = max(0, preDepth - 1)
                } else if sanitizedTag == "<code>" {
                    codeDepth += 1
                } else if sanitizedTag == "</code>" {
                    codeDepth = max(0, codeDepth - 1)
                }
                result.append(sanitizedTag)
            }
            lastIndex = range.upperBound
        }
        let tail = String(withoutUnsafeBlocks[lastIndex...])
        if preDepth > 0 || codeDepth > 0 {
            if !tail.isEmpty {
                result.append(escapeHTML(decodeHTMLEntities(tail)))
            }
        } else {
            appendEscapedRichText(tail, quotesAllowed: openDepth == 0, startsLine: followsLineBreak, to: &result)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let closingBlockTags: Set<String> = [
        "</blockquote>", "</div>", "</h1>", "</h2>", "</h3>", "</ol>", "</p>", "</pre>", "</table>", "</ul>"
    ]

    static func signatureHTML(from signatureBody: String) -> String {
        if containsHTMLMarkup(signatureBody) {
            return signatureBody
        }
        return html(fromEditorText: signatureBody)
    }

    static func editorText(fromStoredHTML html: String) -> String {
        let normalized = normalizeLineEndings(html)
        let withQuotes = restoreQuoteMarkers(in: normalized)
        let withLineBreaks = withQuotes
            .replacingOccurrences(
                of: #"(?i)<\s*br\s*/?\s*>"#,
                with: "\n",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?i)<\s*hr\b[^>]*>"#,
                with: "\n--------------------\n",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?i)</\s*(p|div|li|tr|pre|h[1-6])\s*>"#,
                with: "\n",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?i)</\s*(td|th)\s*>"#,
                with: "\t",
                options: .regularExpression
            )
        let withoutTags = withLineBreaks.replacingOccurrences(
            of: #"<[^>]+>"#,
            with: "",
            options: .regularExpression
        )
        return decodeHTMLEntities(withoutTags).trimmingCharacters(in: .newlines)
    }

    /// Strips one `>` quote marker plus a single optional space, keeping
    /// deeper `>>` nesting visible as text inside the blockquote.
    private static func quoteMarkerStripped(_ line: Substring) -> String {
        var stripped = line.dropFirst()
        if stripped.hasPrefix(" ") { stripped = stripped.dropFirst() }
        return String(stripped)
    }

    /// Converts `<blockquote>` regions back to `>`-prefixed lines so a
    /// saved draft round-trips into the editor with its quote intact.
    private static func restoreQuoteMarkers(in html: String) -> String {
        let pattern = #"(?is)<blockquote\b[^>]*>(.*?)</\s*blockquote\s*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return html
        }
        let nsRange = NSRange(html.startIndex..., in: html)
        var result = ""
        var last = html.startIndex
        for match in regex.matches(in: html, range: nsRange) {
            guard let whole = Range(match.range, in: html),
                  let innerRange = Range(match.range(at: 1), in: html) else { continue }
            result += html[last ..< whole.lowerBound]
            let innerLines = String(html[innerRange])
                .replacingOccurrences(
                    of: #"(?i)<\s*br\s*/?\s*>"#,
                    with: "\n",
                    options: .regularExpression
                )
                .components(separatedBy: "\n")
                .map { $0.isEmpty ? ">" : "> \($0)" }
                .joined(separator: "\n")
            // A `<br>` adjacent to the block-level tag already supplies the
            // line break; only inject one where nothing else does.
            if !result.isEmpty, !result.hasSuffix("\n"), !result.hasSuffix("<br>") {
                result += "\n"
            }
            result += innerLines
            let remainder = html[whole.upperBound...]
            if !remainder.isEmpty, !remainder.hasPrefix("<br>") {
                result += "\n"
            }
            last = whole.upperBound
        }
        result += html[last...]
        return result
    }

    private static func normalizeLineEndings(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func removingUnsafeHTMLBlocks(from value: String) -> String {
        value.replacingOccurrences(
            of: #"(?is)<\s*(script|style|iframe|object|embed|form|meta|link)\b[^>]*>.*?</\s*\1\s*>"#,
            with: "",
            options: .regularExpression
        )
    }

    /// Escapes a text slice of editor HTML.
    ///
    /// Only a literal `>` at a line start marks a plain-text quote line. An
    /// escaped `&gt;` is a `>` the serializer kept as text on purpose, such as
    /// a formatted `> ` line (#278), so quotes are found before decoding.
    /// - Parameters:
    ///   - quotesAllowed: Whether the slice is top-level text, outside any element.
    ///   - startsLine: Whether the slice's first line starts a line in the body.
    private static func appendEscapedRichText(
        _ text: String,
        quotesAllowed: Bool,
        startsLine: Bool,
        to result: inout String
    ) {
        guard !text.isEmpty else { return }
        let lines = normalizeLineEndings(text)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
            .map { index, line in
                (
                    isQuote: quotesAllowed && (index > 0 || startsLine) && line.hasPrefix(">"),
                    text: Substring(normalizeLineEndings(decodeHTMLEntities(String(line))))
                )
            }
        result.append(html(fromLines: lines))
    }

    private static func sanitizedRichHTMLTag(_ rawTag: String) -> String? {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), !trimmed.hasPrefix("<!--") else {
            return nil
        }

        if trimmed.dropFirst().trimmingCharacters(in: .whitespaces).hasPrefix("/") {
            let tagName = tagName(in: trimmed, closing: true)
            switch canonicalTagName(tagName) {
            case "a", "blockquote", "code", "div", "em", "h1", "h2", "h3",
                 "li", "ol", "p", "pre", "s", "strong", "table", "tbody",
                 "td", "th", "thead", "tr", "u", "ul":
                return "</\(canonicalTagName(tagName))>"
            default:
                return nil
            }
        }

        let tagName = canonicalTagName(tagName(in: trimmed, closing: false))
        switch tagName {
        case "br":
            return "<br>"
        case "a":
            guard let href = attribute("href", in: trimmed),
                  isSafeLinkURL(href) else {
                return "<a>"
            }
            return "<a href=\"\(escapeHTML(decodeHTMLEntities(href)))\">"
        case "img":
            guard let src = attribute("src", in: trimmed),
                  isSafeInlineImageSource(src) else {
                return nil
            }
            let alt = attribute("alt", in: trimmed).map { " alt=\"\(escapeHTML(decodeHTMLEntities($0)))\"" } ?? ""
            return "<img src=\"\(escapeHTML(decodeHTMLEntities(src)))\"\(alt)>"
        case "blockquote", "code", "div", "em", "h1", "h2", "h3",
             "li", "ol", "p", "pre", "s", "strong", "table", "tbody",
             "td", "th", "thead", "tr", "u", "ul":
            return "<\(tagName)>"
        default:
            return nil
        }
    }

    private static func tagName(in tag: String, closing: Bool) -> String {
        let prefix = closing ? #"<\s*/\s*([A-Za-z0-9]+)"# : #"<\s*([A-Za-z0-9]+)"#
        guard let regex = try? NSRegularExpression(pattern: prefix),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: tag) else {
            return ""
        }
        return String(tag[range]).lowercased()
    }

    private static func canonicalTagName(_ tagName: String) -> String {
        switch tagName.lowercased() {
        case "b": return "strong"
        case "i": return "em"
        case "del", "strike": return "s"
        default: return tagName.lowercased()
        }
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else {
            return nil
        }
        for index in 1 ..< match.numberOfRanges {
            guard match.range(at: index).location != NSNotFound,
                  let range = Range(match.range(at: index), in: tag) else {
                continue
            }
            return String(tag[range])
        }
        return nil
    }

    private static func isSafeLinkURL(_ value: String) -> Bool {
        let lowercased = decodeHTMLEntities(value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return lowercased.hasPrefix("https://")
            || lowercased.hasPrefix("http://")
            || lowercased.hasPrefix("mailto:")
    }

    private static func isSafeInlineImageSource(_ value: String) -> Bool {
        decodeHTMLEntities(value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasPrefix("cid:")
    }

    private static func containsHTMLMarkup(_ value: String) -> Bool {
        let knownHTMLTagPattern = #"<\s*/?\s*(?:a|b|blockquote|br|div|em|font|hr|i|img|li|ol|p|span|strong|table|tbody|td|th|thead|tr|u|ul)\b[^>]*>"#
        return value.range(of: knownHTMLTagPattern, options: [.caseInsensitive, .regularExpression]) != nil
    }

    private static func decodeHTMLEntities(_ value: String) -> String {
        ComposeHTMLPasteSanitizer.decodeHTMLEntities(value)
    }
}

enum ComposeAutoSavePolicy {
    static let inactivityDelayNanoseconds: UInt64 = 30_000_000_000

    static func shouldScheduleAutoSave(
        canSave: Bool,
        hasPersistedDraft: Bool = false,
        isBusy: Bool,
        isBlocked: Bool
    ) -> Bool {
        (canSave || hasPersistedDraft) && !isBusy && !isBlocked
    }

    static func shouldAutoSaveOnDismiss(
        canSave: Bool,
        hasPersistedDraft: Bool = false,
        isBusy: Bool,
        hasCompletedExplicitOperation: Bool
    ) -> Bool {
        (canSave || hasPersistedDraft) && !isBusy && !hasCompletedExplicitOperation
    }
}

public struct ComposeDraftRecoverySnapshot: Codable, Equatable, Sendable {
    let draftID: String
    let remoteID: String?
    let to: [String]
    let cc: [String]
    let bcc: [String]
    let subject: String
    let bodyText: String

    static func recoverableNewMessageDraft(from draft: Draft) -> Self? {
        guard draft.inReplyToMessageID == nil,
              draft.forwardedMessageID == nil else {
            return nil
        }
        return Self(
            draftID: draft.id,
            remoteID: draft.remoteID,
            to: draft.to.map(\.email),
            cc: draft.cc.map(\.email),
            bcc: draft.bcc.map(\.email),
            subject: draft.subject,
            bodyText: ComposeHTMLBodyPolicy.editorText(fromStoredHTML: draft.htmlBody)
        )
    }
}

/// What the compose window tells the user about new-message recovery, or about
/// a send that leaving Brev stopped.
enum ComposeDraftRecoveryNotice: Equatable {
    case recovered
    case notReopened
    case sendStoppedInBackground

    var message: String {
        switch self {
        case .recovered:
            String(localized: "Draft recovered from a previous session.", bundle: .module)
        case .notReopened:
            String(localized: "Your last draft couldn't be reopened here. Any saved copy is still in Drafts.", bundle: .module)
        case .sendStoppedInBackground:
            String(localized: "Not sent. You left Brev before Undo Send ended, so this is now a draft.", bundle: .module)
        }
    }
}

enum ComposeDraftRecoveryStore {
    static func save(
        _ snapshot: ComposeDraftRecoverySnapshot,
        accountID: BrevAccount.ID,
        sourceID: MailSourceID?,
        defaults: UserDefaults = .standard
    ) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: storageKey(accountID: accountID, sourceID: sourceID))
    }

    static func load(
        accountID: BrevAccount.ID,
        sourceID: MailSourceID?,
        defaults: UserDefaults = .standard
    ) -> ComposeDraftRecoverySnapshot? {
        guard let data = defaults.data(forKey: storageKey(accountID: accountID, sourceID: sourceID)) else {
            return nil
        }
        return try? JSONDecoder().decode(ComposeDraftRecoverySnapshot.self, from: data)
    }

    static func clear(
        accountID: BrevAccount.ID,
        sourceID: MailSourceID?,
        defaults: UserDefaults = .standard
    ) {
        defaults.removeObject(forKey: storageKey(accountID: accountID, sourceID: sourceID))
    }

    static func clear(
        matching draft: Draft,
        accountID: BrevAccount.ID,
        sourceID: MailSourceID?,
        defaults: UserDefaults = .standard
    ) {
        clear(draftID: draft.id, remoteID: draft.remoteID, accountID: accountID, sourceID: sourceID, defaults: defaults)
    }

    /// Removes the record only when it points at this draft, so one compose
    /// window never forgets another window's recovery.
    static func clear(
        draftID: String,
        remoteID: String?,
        accountID: BrevAccount.ID,
        sourceID: MailSourceID?,
        defaults: UserDefaults = .standard
    ) {
        guard let snapshot = load(accountID: accountID, sourceID: sourceID, defaults: defaults),
              snapshot.draftID == draftID
              || (remoteID != nil && snapshot.remoteID == remoteID) else { return }
        clear(accountID: accountID, sourceID: sourceID, defaults: defaults)
    }

    private static func storageKey(accountID: BrevAccount.ID, sourceID: MailSourceID?) -> String {
        let mailboxID = sourceID?.mailboxID ?? "primary"
        return "compose.recovery.v1.\(accountID).\(mailboxID)"
    }
}

/// Updates the `ComposeDraftRecoveryStore` for a new-message compose session.
///
/// Call this from any code path that receives a `ComposeCompletion` for a
/// new-message (non-reply, non-forward) compose — both the sheet path in
/// `BrevMailRootView` and the detached-window path in
/// `DetachedComposeWindowView`. Reply/forward completions are silently
/// ignored because `ComposeDraftRecoverySnapshot.recoverableNewMessageDraft`
/// returns `nil` for those drafts.
///
/// - Parameters:
///   - completion: The completion value reported by `ComposeView`.
///   - accountID: The account that owns the draft.
///   - sourceID: The mailbox source the draft belongs to.
///   - isCurrentPresentation: Whether a saved draft may update recovery. Successful
///     sends still remove matching recovery after presentation/request teardown.
///   - defaults: The recovery store; tests use an isolated suite.
func updateComposeDraftRecovery(
    for completion: ComposeCompletion,
    accountID: BrevAccount.ID,
    sourceID: MailSourceID?,
    isCurrentPresentation: Bool = true,
    defaults: UserDefaults = .standard
) {
    switch completion {
    case .savedDraft(let draft):
        guard isCurrentPresentation,
              let snapshot = ComposeDraftRecoverySnapshot.recoverableNewMessageDraft(from: draft) else {
            return
        }
        ComposeDraftRecoveryStore.save(snapshot, accountID: accountID, sourceID: sourceID, defaults: defaults)
    case .keptDraftOnDevice:
        // The compose closes right after this and ends its own recovery.
        break
    case .sentMessage(let draft, _, _):
        guard ComposeDraftRecoverySnapshot.recoverableNewMessageDraft(from: draft) != nil else {
            return
        }
        ComposeDraftRecoveryStore.clear(matching: draft, accountID: accountID, sourceID: sourceID, defaults: defaults)
    }
}
