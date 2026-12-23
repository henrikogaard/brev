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
@testable import BrevMicrosoftGraph
import Foundation
import Testing

/// Random sequences of what a user, another mail app and a bad connection do to drafts.
///
/// Every text is a new word, such as `T7` from Brev and `O8` from the other app, so it is easy to look for.
@Suite("Microsoft 365 draft sequences")
struct MicrosoftGraphDraftSequenceTests {
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// One user with one composer window at a time.
    private struct Run {
        var random: Generator
        let fixture: MicrosoftGraphLocalDraftTests.Fixture
        var backend: MicrosoftGraphBackend
        /// Whether the other app also changes text and files, and not only flags.
        let allowsEditsElsewhere: Bool
        var window: Draft?
        var log: [String] = []
        /// Texts that must be in Drafts until someone replaces, sends or discards them.
        var kept: Set<String> = []
        /// Texts that another app has replaced. Unchanged, they are not kept.
        var replaced: Set<String> = []
        /// How many drafts the user has. It holds until another app has changed one.
        var draftCount = 0
        var isChangedElsewhere = false
        private var wordCount = 0

        init(seed: Int, fixture: MicrosoftGraphLocalDraftTests.Fixture) {
            random = Generator(state: UInt64(seed))
            self.fixture = fixture
            backend = fixture.backend
            allowsEditsElsewhere = seed.isMultiple(of: 2)
        }

        private var source: MailSourceID { fixture.source }
        private var client: MockGraphClient { fixture.client }

        private mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0 ..< 100, using: &random) < percent }

        private mutating func newWord(_ prefix: String) -> String {
            wordCount += 1
            return "\(prefix)\(wordCount)"
        }

        static func word(in html: String?) -> String {
            guard let html, let range = html.range(of: "[TO][0-9]+", options: .regularExpression) else { return "" }
            return String(html[range])
        }

        // MARK: Steps

        mutating func step() async throws {
            let isDisturbed = try await disturb()
            let action = Int.random(in: 0 ..< 12, using: &random)
            switch (window, action) {
            case (_, 0 ... 2): try await changeElsewhere()
            case (_, 3):
                log.append("relaunch")
                window = nil
                await calm()
                backend = MicrosoftGraphBackend(
                    account: MicrosoftGraphLocalDraftTests.account, client: client, store: fixture.store
                )
                try await backend.connect()
            case (nil, 4 ... 7): try await open(isDisturbed: isDisturbed)
            case (nil, _): try await start(isDisturbed: isDisturbed)
            case (let draft?, 4 ... 5): try await edit(draft, isDisturbed: isDisturbed)
            case (let draft?, 6): try await addFile(to: draft, isDisturbed: isDisturbed)
            case (let draft?, 7): try await removeFile(from: draft, isDisturbed: isDisturbed)
            case (let draft?, 8): try await save(draft, isDisturbed: isDisturbed)
            case (let draft?, 9): try await send(draft, isDisturbed: isDisturbed)
            case (let draft?, 10): try await discard(draft)
            default:
                log.append("close")
                window = nil
            }
            await calm()
        }

        private func calm() async {
            await client.clearQueuedFailures()
            await client.setNetworkOffline(false)
        }

        /// Now and then, makes a request fail before or after it has reached the server. A lost answer to a
        /// request that creates or sends something is left out, because no client can tell what happened then.
        private mutating func disturb() async throws -> Bool {
            guard chance(35) else { return false }
            switch Int.random(in: 0 ..< 3, using: &random) {
            case 0:
                log.append("[offline]")
                await client.setNetworkOffline(true)
            case 1:
                let call = ["updateDraft", "createDraft", "createReply", "listAttachments", "addAttachment", "deleteAttachment",
                            "sendDraft", "deleteMessage", "fetchMessage"].randomElement(using: &random) ?? ""
                log.append("[\(call) fails]")
                await client.failNext(call, with: .networkFailure)
            default:
                let call = ["updateDraft", "addAttachment", "deleteAttachment", "deleteMessage"]
                    .randomElement(using: &random) ?? ""
                log.append("[answer to \(call) lost]")
                await client.runDuringNext(call) { throw MicrosoftGraphError.networkFailure }
            }
            return true
        }

        private mutating func start(isDisturbed: Bool) async throws {
            let text = newWord("T")
            var draft = Draft(
                id: "local-\(text)", to: [Correspondent(email: "bob@contoso.com")], subject: "Offer", htmlBody: "<p>\(text)</p>"
            )
            if chance(40) {
                draft.inReplyToMessageID = "quote-1@contoso.com"
                draft.threadID = "conv-m1"
            }
            log.append("new \(draft.inReplyToMessageID == nil ? "mail" : "reply")")
            draftCount += 1
            try await save(draft, isDisturbed: isDisturbed)
        }

        private mutating func edit(_ draft: Draft, isDisturbed: Bool) async throws {
            var draft = draft
            let old = Self.word(in: draft.htmlBody)
            draft.htmlBody = draft.htmlBody.replacingOccurrences(of: old, with: newWord("T"))
            log.append("edit \(old)")
            // The user has seen the old text and replaced it.
            kept.remove(old)
            try await save(draft, isDisturbed: isDisturbed)
        }

        private mutating func addFile(to draft: Draft, isDisturbed: Bool) async throws {
            var draft = draft
            log.append("add file")
            try await draft.attachmentIDs.append(backend.uploadAttachment(
                draftID: draft.id, data: Data(newWord("file").utf8), filename: "notes.txt", mimeType: "text/plain",
                sourceID: source
            ))
            try await save(draft, isDisturbed: isDisturbed)
        }

        private mutating func removeFile(from draft: Draft, isDisturbed: Bool) async throws {
            var draft = draft
            guard !draft.attachmentIDs.isEmpty else { return }
            log.append("remove files")
            draft.attachmentIDs = []
            draft.htmlBody = draft.htmlBody.replacingOccurrences(of: "<img[^>]*>", with: "", options: .regularExpression)
            try await save(draft, isDisturbed: isDisturbed)
        }

        private mutating func save(_ draft: Draft, isDisturbed: Bool) async throws {
            window = draft
            let text = Self.word(in: draft.htmlBody)
            log.append("save \(text) with \(draft.attachmentIDs.count) files")
            do {
                let saved = try await backend.save(draft: draft, sourceID: source)
                window = saved
                guard let id = saved.remoteID else { throw Failure("a save gave no server draft") }
                log.append("-> \(id)")
                if !isChangedElsewhere {
                    let server = await client.onServer().first { $0.id == id }
                    guard Self.word(in: server?.body?.content) == text,
                          await client.attachments(for: id).count == draft.attachmentIDs.count
                    else { throw Failure("the server lacks what was saved") }
                }
            } catch {
                try check(error, isDisturbed: isDisturbed)
            }
            if !replaced.contains(text) { kept.insert(text) }
        }

        private mutating func open(isDisturbed: Bool) async throws {
            await calm()
            let rows = try await list()
            guard let row = rows.randomElement(using: &random) else { return }
            log.append("open \(row.id)")
            if isDisturbed {
                // Without an answer, the stored copy opens when there is one.
                await client.failNext("fetchMessage", with: .networkFailure)
                window = try await backend.draft(for: row.id, sourceID: source)
            } else {
                window = try await open(row)
            }
        }

        private func list() async throws -> [MessageHeader] {
            let drafts = try await fixture.folder(.drafts)
            try await backend.refresh(folder: drafts, in: source)
            return try await backend.messages(in: drafts, sourceID: source, pageToken: nil).headers
        }

        /// Opens a row like the composer does, with its checks.
        private func open(_ row: MessageHeader) async throws -> Draft {
            guard let draft = try await backend.draft(for: row.id, sourceID: source) else {
                throw Failure("\(row.id) does not open")
            }
            let files = try await backend.localDraftAttachments(for: draft, sourceID: source)
            if let problem = ComposerRules.problem(in: draft, files: files) { throw Failure("\(problem) in \(draft.htmlBody)") }
            // The composer reads the draft once more when its window appears.
            guard try await backend.draft(for: draft.remoteID ?? draft.id, sourceID: source) == draft else {
                throw Failure("\(row.id) changed while it was opened")
            }
            return draft
        }

        private mutating func send(_ draft: Draft, isDisturbed: Bool) async throws {
            let text = Self.word(in: draft.htmlBody)
            let earlier = await sent(text).count
            for attempt in 0 ..< 4 {
                log.append("send \(text)")
                do {
                    _ = try await backend.send(draft: draft, sourceID: source)
                    let sent = await sent(text)
                    guard sent.count == earlier + 1 else { throw Failure("\(text) was sent \(sent.count - earlier) times") }
                    guard sent.contains(draft.attachmentIDs.count) else { throw Failure("\(text) was sent with other files") }
                    window = nil
                    kept.remove(text)
                    draftCount -= 1
                    return
                } catch {
                    try check(error, isDisturbed: isDisturbed && attempt == 0, asks: attempt < 3)
                    if attempt == 0, isDisturbed, chance(50) {
                        if !replaced.contains(text) { kept.insert(text) }
                        return
                    }
                    await calm()
                }
            }
            throw Failure("\(text) cannot be sent")
        }

        /// How many files each sent message with this text has.
        private func sent(_ text: String) async -> [Int] {
            // A mail that was never on the server as a draft is sent directly.
            var counts = await client.sentMail.filter { Self.word(in: $0.message.body.content) == text }
                .map { $0.message.attachments?.count ?? 0 }
            for message in await client.onServer(in: "sent") where Self.word(in: message.body?.content) == text {
                await counts.append(client.attachments(for: message.id).count)
            }
            return counts
        }

        private mutating func discard(_ draft: Draft) async throws {
            for _ in 0 ..< 3 {
                log.append("discard \(Self.word(in: draft.htmlBody))")
                do {
                    try await backend.discard(draftID: draft.id, confirmedRemoteID: draft.remoteID, sourceID: source)
                    window = nil
                    kept.remove(Self.word(in: draft.htmlBody))
                    draftCount -= 1
                    return
                } catch {
                    try check(error, isDisturbed: true)
                    await calm()
                }
            }
            throw Failure("a draft cannot be discarded")
        }

        private mutating func changeElsewhere() async throws {
            guard let message = await client.onServer().randomElement(using: &random) else { return }
            guard allowsEditsElsewhere, chance(75) else {
                log.append("flag \(message.id)")
                await client.flagElsewhere(message.id)
                return
            }
            isChangedElsewhere = true
            switch Int.random(in: 0 ..< 5, using: &random) {
            case 0:
                log.append("file added to \(message.id) elsewhere")
                await client.attachElsewhere("terms.txt", data: Data(newWord("terms").utf8), to: message.id)
            case 1:
                log.append("files removed from \(message.id) elsewhere")
                await client.removeFilesElsewhere(from: message.id)
            default:
                let old = Self.word(in: message.body?.content), text = newWord("O")
                log.append("\(old) replaced by \(text) in \(message.id) elsewhere")
                kept.remove(old)
                replaced.insert(old)
                kept.insert(text)
                let html = Self.otherHTML.randomElement(using: &random) ?? ""
                if chance(50) {
                    await client.attachElsewhere("logo.png", data: Data(text.utf8), contentID: "logo\(wordCount)", to: message.id)
                }
                await client.editElsewhere(
                    message.id, subject: "Offer", html: html.replacingOccurrences(of: "TEXT", with: text)
                        .replacingOccurrences(of: "IMAGE", with: "logo\(wordCount)")
                )
            }
        }

        private static let otherHTML = [
            """
            <style><!-- p.MsoNormal {margin:0cm} --></style><div class="WordSection1"><p class="MsoNormal">TEXT<o:p></o:p></p>\
            <p class="MsoNormal"><img width=96 src="cid:IMAGE" alt="Logo"><o:p>&nbsp;</o:p></p></div>
            """,
            "<table border=1><tr><td colspan=2><p>TEXT</td></tr><tr><td><b>a</b><td><img src='cid:IMAGE'></table>",
            "<div style='font-weight:bold'>TEXT<br><br></div><blockquote><div>Old <a href=https://example.org>mail</a></div></blockquote>",
            "<!--[if mso]>no<![endif]--><ul><li>TEXT<br>more<ol><li>one</ol></ul><font color=red>end"
        ]

        // MARK: Checks

        /// An action may fail only because of the connection, or once to tell about another app.
        private func check(_ error: any Error, isDisturbed: Bool, asks: Bool = false) throws {
            if let failure = error as? Failure { throw failure }
            // The second one is for a version that is gone, which the user may have sent, also in Brev.
            let isAboutOtherApp = ["changed in another app", "Check Sent"].contains {
                error.localizedDescription.contains($0)
            }
            if isAboutOtherApp, !isChangedElsewhere { throw Failure("another app is blamed for nothing") }
            guard isDisturbed || (asks && isAboutOtherApp) else { throw Failure("unexpected error \(error)") }
        }

        /// Opens every draft in the list until opening adds no new one, and looks for the texts that must be there.
        mutating func finish() async throws {
            log.append("finish")
            var found: Set<String> = [], opened: Set<String> = []
            while let row = try await list().first(where: { !opened.contains($0.id) }) {
                opened.insert(row.id)
                try await found.insert(Self.word(in: open(row).htmlBody))
            }
            guard kept.isSubset(of: found)
            else { throw Failure("\(kept.subtracting(found).sorted()) lost, found \(found.sorted())") }
            guard isChangedElsewhere || opened.count == draftCount else {
                throw Failure("\(opened.count) drafts in the list for \(draftCount)")
            }
        }
    }

    @Test("no text is lost, no draft is split without reason, and every draft opens in the composer", arguments: 0 ..< 10)
    func sequences(block: Int) async throws {
        for seed in (block * 20) ..< (block * 20 + 20) {
            let fixture = try await MicrosoftGraphLocalDraftTests.makeFixture()
            _ = try await MicrosoftGraphLocalDraftTests.reply(in: fixture)
            var run = Run(seed: seed, fixture: fixture)
            do {
                for _ in 0 ..< 25 {
                    try await run.step()
                }
                try await run.finish()
            } catch {
                Issue.record("seed \(seed): \(error)\n\(run.log.joined(separator: "\n"))")
            }
        }
    }
}

/// What the composer accepts when it opens a draft: `ComposeRichHTMLAttributedBuilder` in strict mode and
/// `ComposeDraftRestoration.validationError` in BrevMail, where `MicrosoftGraphDraftOpeningTests` uses the real ones.
enum ComposerRules {
    private static let inline: Set<String> = ["a", "img", "strong", "b", "em", "i", "u", "s", "code"]
    /// What each element can hold, besides text where that is allowed.
    private static let content: [String: Set<String>] = [
        "": inline.union(["p", "h1", "h2", "h3", "ul", "ol", "blockquote", "pre", "table", "br"]),
        "p": inline.union(["br"]), "h1": inline, "h2": inline, "h3": inline, "ul": ["li"], "ol": ["li"], "li": inline,
        "blockquote": ["br"], "pre": ["code"], "table": ["tr"], "tr": ["td", "th"], "td": inline.union(["br"]),
        "th": inline.union(["br"])
    ]
    private static let withoutText: Set<String> = ["ul", "ol", "table", "tr"]

    static func problem(in draft: Draft, files: [MIMEMessageAttachment]) -> String? {
        var open = [""], images: Set<String> = [], rest = draft.htmlBody[...]
        while !rest.isEmpty {
            let text = rest.prefix { $0 != "<" }
            rest = rest.dropFirst(text.count)
            if text.contains(">") || (!text.isEmpty && withoutText.contains(open.last ?? "")) { return "misplaced text \(text)" }
            guard !rest.isEmpty else { break }
            guard let end = rest.firstIndex(of: ">") else { return "a broken tag" }
            let tag = String(rest[...end])
            rest = rest[rest.index(after: end)...]
            if tag.hasPrefix("</") {
                guard tag == "</\(open.popLast() ?? "")>" else { return "misplaced \(tag)" }
                continue
            }
            let name = String(tag.dropFirst().prefix { $0.isLetter || $0.isNumber })
            let allowed = content[open.last ?? ""] ?? inline
            guard allowed.contains(name) else { return "misplaced \(tag)" }
            switch name {
            case "a":
                guard tag.wholeMatch(of: #/<a href="(https?://|mailto:)[^"<>]*">/#) != nil else { return "a link \(tag)" }
            case "img":
                guard let match = tag.wholeMatch(of: #/<img src="cid:([^"<>]+)"( alt="[^"<>]*")?>/#)
                else { return "an image \(tag)" }
                images.insert(match.1.lowercased())
            default: guard tag == "<\(name)>" else { return "attributes \(tag)" }
            }
            if name != "img", name != "br" { open.append(name) }
        }
        guard open == [""] else { return "open elements \(open)" }
        guard files.map(\.id) == draft.attachmentIDs else { return "missing files" }
        let inlineIDs = files.filter { $0.isInline || $0.contentID != nil }.map { $0.contentID?.lowercased() ?? "" }
        guard inlineIDs.count == Set(inlineIDs).count, Set(inlineIDs) == images else { return "images \(inlineIDs)" }
        return nil
    }
}
