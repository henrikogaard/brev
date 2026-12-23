/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the following conditions:

 The above copyright notice and this permission notice shall be included in all
 copies or substantial portions of the Software.

 THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 SOFTWARE.
 */

import BrevBackend
import CryptoKit
import Foundation

/// Digests of one text Brev gave a Gmail draft.
///
/// Every save gives a Gmail draft a new message ID. When Brev never heard the answer to its own save, only the text
/// tells whether the version in Gmail came from Brev or from another app.
public struct GmailServerText: Codable, Sendable, Equatable {
    /// Digest of what Gmail shows: subject, recipients, text and files.
    public let message: String
    /// Digest of the whole stored draft, with what Gmail does not show, such as the chosen sender. Empty when Brev
    /// cannot tell.
    public let draft: String
}

extension GmailServerText {
    init(_ draft: Draft, files: [MIMEMessageAttachment]) {
        message = Self.digest(
            subject: draft.subject, recipients: [draft.to, draft.cc, draft.bcc], text: draft.htmlBody,
            files: files.map { ($0.filename, $0.data.count) }
        )
        var content = draft
        content.remoteID = nil
        content.scheduledFor = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        self.draft = (try? encoder.encode(content)).map(Self.digest) ?? ""
    }

    /// The digest of a version in Gmail. Letter case in addresses, line endings and white space around the text do
    /// not count, because Gmail and other apps may change them.
    static func message(header: MessageHeader, body: MessageBody) -> String {
        digest(
            subject: header.subject, recipients: [header.to, header.cc, header.bcc],
            text: body.html ?? body.plainText ?? "", files: body.attachments.map { ($0.name, $0.sizeBytes) }
        )
    }

    private static func digest(
        subject: String, recipients: [[Correspondent]], text: String, files: [(name: String, size: Int)]
    ) -> String {
        // A name with a comma, such as Doe, John, comes back as two people, one of them without an address.
        let addresses = recipients.map { list in
            list.map { $0.email.lowercased() }.filter { $0.contains("@") }.sorted().joined(separator: ",")
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var parts = [subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")]
        parts += addresses
        parts.append(lines.trimmingCharacters(in: .whitespacesAndNewlines))
        parts += files.map { "\($0.name)|\($0.size)" }.sorted()
        let text = parts.map(\.precomposedStringWithCanonicalMapping).joined(separator: "\u{0}")
        return digest(Data(text.utf8))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Plain text from another app as the HTML that a `Draft` holds.
    static func html(fromPlainText text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
    }
}
