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

@Suite("IMAP transport reads")
struct IMAPTransportReadTests {
    @Test("a server that stalls in the middle of a response still times out", arguments: [
        "* 9 FETCH (UID 43 FLAGS ())\r\n* 10 FETCH (UID 44", "* 9 FETCH (UID 43 BODY[] {500}\r\nonly the start",
    ])
    func stalledResponse(_ partial: String) async {
        let server = FakeIMAPServer { _, command in
            command.hasPrefix("UID FETCH") ? Data(partial.utf8) : nil
        }
        let client = server.makeClient(responseTimeoutNanoseconds: 200_000_000)
        await #expect(throws: IMAPClientError.transport("Timed out waiting for IMAP UID FETCH response.")) {
            try await client.loginAndFetchMessageSource(
                configuration: FakeIMAPServer.configuration, credential: FakeIMAPServer.credential(),
                folderPath: "INBOX", uid: 43
            )
        }
    }

    @Test("a line that is not UTF-8 does not hide the lines behind it")
    func invalidUTF8() {
        var buffer = IMAPLineBuffer()
        buffer.append(Data("* caf".utf8) + Data([0xE9]) + Data("\r\nA0001 OK\r\n".utf8))
        #expect(buffer.takeLine() == "* caf\u{FFFD}")
        #expect(buffer.takeLine() == "A0001 OK")
    }

    @Test("lines and data stay intact when they are split over many reads and consumed bytes are dropped")
    func bufferCompaction() {
        let lines = (0 ..< 20000).map { "* \($0) FETCH (UID \($0) \(String(repeating: "x", count: $0 % 40)))" }
        let bytes = Data(lines.map { $0 + "\r\n" }.joined().utf8)
        var buffer = IMAPLineBuffer()
        var read: [String] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + 4099, bytes.count)
            buffer.append(bytes[offset ..< end])
            offset = end
            while let line = buffer.takeLine() {
                read.append(line)
            }
        }
        #expect(read == lines)
        #expect(buffer.pendingByteCount == 0)

        buffer.append(Data("ab\r".utf8))
        #expect(buffer.takeLine() == nil)
        buffer.append(Data("\ncdef".utf8))
        #expect(buffer.takeLine() == "ab")
        #expect(buffer.takeData(maxLength: 3) == Data("cde".utf8))
        #expect(buffer.pendingByteCount == 1)
    }
}
