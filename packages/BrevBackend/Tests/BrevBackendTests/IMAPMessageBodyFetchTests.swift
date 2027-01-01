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

@testable import BrevBackend
import Foundation
import Testing

@Suite("IMAP message body round trips")
struct IMAPMessageBodyFetchTests {
    private static let structure = #"BODYSTRUCTURE (("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "7BIT" 5 1)("TEXT" "HTML" ("CHARSET" "UTF-8") NIL NIL "7BIT" 11 1) "ALTERNATIVE")"#
    private static let header = "Subject: Hi\r\nDisposition-Notification-To: ada@example.org\r\n\r\n"
    private static let combinedStructure = "UID FETCH 43 (BODYSTRUCTURE BODY.PEEK[HEADER])"
    private static let combinedText = "UID FETCH 43 (BODY.PEEK[1] BODY.PEEK[2])"

    private static func literal(_ label: String, _ text: String) -> String {
        "\(label) {\(text.utf8.count)}\r\n\(text)"
    }

    /// Answers with `script[command]`, which leaves out the tagged line, and signs in by itself.
    private static func body(
        _ script: [String: String],
        refusing refused: [String: String] = [:]
    ) async throws -> (body: MessageBody, commands: [String]) {
        let server = FakeIMAPServer { tag, command in
            if let status = refused[command] { return Data("\(tag) \(status)\r\n".utf8) }
            return script[command].map { Data("\($0)\(tag) OK done\r\n".utf8) }
        }
        let body = try await server.makeClient().loginAndFetchMessageBody(
            configuration: FakeIMAPServer.configuration, credential: FakeIMAPServer.credential(),
            messageID: "INBOX:43", folderPath: "INBOX", uid: 43
        )
        return (body, server.commands)
    }

    private static func expectComplete(_ body: MessageBody, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(body.plainText == "plain", sourceLocation: sourceLocation)
        #expect(body.html == "<p>html</p>", sourceLocation: sourceLocation)
        #expect(body.readReceiptRequest == ReadReceiptRequest(notificationTo: "ada@example.org"), sourceLocation: sourceLocation)
    }

    @Test("a message opens in two round trips, with contents matched by label and not by order")
    func matchesByLabel() async throws {
        let (body, commands) = try await Self.body([
            Self.combinedStructure: "* 9 FETCH (\(Self.literal("BODY[HEADER]", Self.header)) \(Self.structure) UID 43)\r\n",
            Self
                .combinedText: "* 9 FETCH (UID 43 \(Self.literal("BODY[2]", "<p>html</p>")) \(Self.literal("body[1]", "plain")))\r\n",
        ])
        Self.expectComplete(body)
        #expect(commands == [Self.combinedStructure, Self.combinedText])
    }

    @Test("several FETCH responses with other updates between them are put together")
    func splitResponses() async throws {
        let (body, commands) = try await Self.body([
            Self.combinedStructure: "* 9 FETCH (UID 43 \(Self.structure))\r\n* 24 EXISTS\r\n"
                + "* 3 FETCH (FLAGS (\\Seen))\r\n* 9 FETCH (UID 43 \(Self.literal("BODY[HEADER]", Self.header)))\r\n",
            Self.combinedText: "* 4 FETCH (UID 38 \(Self.literal("BODY[1]", "wrong")))\r\n"
                + "* 9 FETCH (UID 43 \(Self.literal("BODY[1]", "plain")))\r\n* 2 EXPUNGE\r\n"
                + "* 8 FETCH (UID 43 BODY[2] \"<p>html</p>\")\r\n",
        ])
        Self.expectComplete(body)
        #expect(commands.count == 2)
    }

    @Test("a NIL or empty section is an empty part and is not asked for again", arguments: ["NIL", "\"\"", "{0}\r\n"])
    func emptySection(_ value: String) async throws {
        let (body, commands) = try await Self.body([
            Self.combinedStructure: "* 9 FETCH (UID 43 \(Self.structure) \(Self.literal("BODY[HEADER]", Self.header)))\r\n",
            Self.combinedText: "* 9 FETCH (UID 43 BODY[1] \(value) \(Self.literal("BODY[2]", "<p>html</p>")))\r\n",
        ])
        #expect(body.plainText?.isEmpty != false)
        #expect(body.html == "<p>html</p>")
        #expect(commands.count == 2)
    }

    @Test("a server that refuses the combined form is asked for each part", arguments: ["BAD Too many items", "NO Not now"])
    func refusedForm(_ status: String) async throws {
        let (body, commands) = try await Self.body(
            [
                "UID FETCH 43 (BODYSTRUCTURE)": "* 9 FETCH (UID 43 \(Self.structure))\r\n",
                "UID FETCH 43 (BODY.PEEK[HEADER])": "* 9 FETCH (UID 43 \(Self.literal("BODY[HEADER]", Self.header)))\r\n",
                "UID FETCH 43 (BODY.PEEK[1])": "* 9 FETCH (UID 43 \(Self.literal("BODY[1]", "plain")))\r\n",
                "UID FETCH 43 (BODY.PEEK[2])": "* 9 FETCH (UID 43 \(Self.literal("BODY[2]", "<p>html</p>")))\r\n",
            ],
            refusing: [Self.combinedStructure: status, Self.combinedText: status]
        )
        Self.expectComplete(body)
        // BAD is about the command, so the client does not try the form again. NO is about this request.
        #expect(commands.contains(Self.combinedText) == status.hasPrefix("NO"))
    }

    @Test("only what the server left out is asked for again")
    func omittedParts() async throws {
        let (body, commands) = try await Self.body([
            Self.combinedStructure: "* 9 FETCH (UID 43 \(Self.structure))\r\n",
            "UID FETCH 43 (BODY.PEEK[HEADER])": "* 9 FETCH (UID 43 \(Self.literal("BODY[HEADER]", Self.header)))\r\n",
            Self.combinedText: "* 9 FETCH (UID 43 \(Self.literal("BODY[1]", "plain")))\r\n",
            "UID FETCH 43 (BODY.PEEK[2])": "* 9 FETCH (UID 43 \(Self.literal("BODY[2]", "<p>html</p>")))\r\n",
        ])
        Self.expectComplete(body)
        #expect(commands == [
            Self.combinedStructure, "UID FETCH 43 (BODY.PEEK[HEADER])", Self.combinedText, "UID FETCH 43 (BODY.PEEK[2])",
        ])
    }

    @Test("a file name sent as a literal is not taken for a section")
    func literalInsideStructure() async throws {
        let structure = #"BODYSTRUCTURE (("TEXT" "PLAIN" NIL NIL NIL "7BIT" 5 1)("APPLICATION" "PDF" ("NAME" "#
            + Self.literal("", "BODY[1] å.pdf").dropFirst() + #") NIL NIL "BASE64" 8) "MIXED")"#
        let (body, _) = try await Self.body([
            Self.combinedStructure: "* 9 FETCH (UID 43 \(structure) \(Self.literal("BODY[HEADER]", Self.header)))\r\n",
            "UID FETCH 43 (BODY.PEEK[1])": "* 9 FETCH (UID 43 \(Self.literal("BODY[1]", "plain")))\r\n",
        ])
        #expect(body.plainText == "plain")
        #expect(body.attachments.map(\.name) == ["BODY[1] å.pdf"])
    }
}
