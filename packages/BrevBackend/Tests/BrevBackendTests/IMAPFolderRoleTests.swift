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

@Suite("IMAP folder role detection")
struct IMAPFolderRoleTests {
    @Test("the RFC 6154 special-use attribute wins regardless of folder name")
    func specialUseWins() {
        #expect(IMAPFolderListing.role(for: "Weird Name", flags: ["sent"]) == .sent)
        #expect(IMAPFolderListing.role(for: "X", flags: ["junk"]) == .spam)
        #expect(IMAPFolderListing.role(for: "X", flags: ["drafts"]) == .drafts)
    }

    @Test("provider Sent names are detected without special-use (#194)")
    func sentNamesDetected() {
        // Gmail: [Gmail]/Sent Mail  ·  Outlook: Sent Items  ·  iCloud: Sent Messages
        #expect(IMAPFolderListing.role(for: "[Gmail]/Sent Mail", flags: []) == .sent)
        #expect(IMAPFolderListing.role(for: "Sent Items", flags: []) == .sent)
        #expect(IMAPFolderListing.role(for: "Sent Messages", flags: []) == .sent)
        #expect(IMAPFolderListing.role(for: "Sent", flags: []) == .sent)
    }

    @Test("localized Gmail system folder names are detected without special-use (#282)")
    func localizedGmailSystemFolderNamesDetected() {
        // Norwegian Gmail UI localizes the [Gmail]/* leaf names while special-use
        // flags remain the primary signal. Keep name fallbacks so Sent/Drafts
        // still map when a provider omits \Sent/\Drafts.
        #expect(IMAPFolderListing.role(for: "[Gmail]/Sendt e-post", flags: []) == .sent)
        #expect(IMAPFolderListing.role(for: "[Gmail]/Utkast", flags: []) == .drafts)
    }

    @Test("provider names for other roles are detected")
    func otherRolesDetected() {
        #expect(IMAPFolderListing.role(for: "Deleted Items", flags: []) == .trash)
        #expect(IMAPFolderListing.role(for: "Junk E-mail", flags: []) == .spam)
        #expect(IMAPFolderListing.role(for: "Drafts", flags: []) == .drafts)
        #expect(IMAPFolderListing.role(for: "Archive", flags: []) == .archive)
        #expect(IMAPFolderListing.role(for: "INBOX", flags: []) == .inbox)
    }

    @Test("Norwegian, Swedish, Danish and German Trash names are detected without special-use", arguments: [
        "Papirkurv", "[Gmail]/Papirkurv", "INBOX.Papirkurv", "Slettede elementer", "Slettet", "Slettede meldinger",
        "Papperskorgen", "Borttaget", "Slettet post", "Papierkorb", "Gel\u{f6}schte Elemente", "GELO\u{308}SCHT",
    ])
    func localizedTrashNamesDetected(path: String) {
        #expect(IMAPFolderListing.role(for: path, flags: []) == .trash)
    }

    @Test("Norwegian, Swedish, Danish and German Junk names are detected without special-use", arguments: [
        "S\u{f8}ppelpost", "[Gmail]/S\u{f8}ppelpost", "S\u{f8}ppel-e-post", "Nettsøppel", "Skr\u{e4}ppost", "Uønsket post",
        "Uønsket mail", "Junk-E-Mail", "Spamverdacht",
    ])
    func localizedJunkNamesDetected(path: String) {
        #expect(IMAPFolderListing.role(for: path, flags: []) == .spam)
    }

    @Test("a modified UTF-7 Trash name keeps deletes recoverable")
    func encodedTrashNameDetected() {
        #expect(IMAPFolderListing.parse(#"* LIST (\HasNoChildren) "/" "Gel&APY-schte Elemente""#)?.role == .trash)
        #expect(IMAPFolderListing.role(for: "Kunder/Slettet", flags: []) == .custom)
    }

    @Test("a flagged Trash or Junk folder is the only one with that role", arguments: [false, true])
    func specialUseFolderIsTheOnlyTrashAndJunk(flaggedFirst: Bool) async throws {
        // Outlook can add its own localized folders beside the ones the server flags.
        let localized = [#"* LIST (\HasNoChildren) "/" "Slettede elementer""#, #"* LIST (\HasNoChildren) "/" "Nettsøppel""#]
        let flagged = [#"* LIST (\HasNoChildren \Trash) "/" "Trash""#, #"* LIST (\HasNoChildren \Junk) "/" "Spam""#]
        let roles = try await Self.installedRoles(flaggedFirst ? flagged + localized : localized + flagged)
        #expect(roles == ["Trash": .trash, "Spam": .spam, "Slettede elementer": .custom, "Nettsøppel": .custom])
    }

    @Test("without flags, the names Brev knew first keep Trash and Junk")
    func unflaggedNamesGiveOneTrashAndJunk() async throws {
        let both = try await Self.installedRoles([
            #"* LIST (\HasNoChildren) "/" "Papirkurv""#, #"* LIST (\HasNoChildren) "/" "Trash""#,
            #"* LIST (\HasNoChildren) "/" "Søppelpost""#, #"* LIST (\HasNoChildren) "/" "Junk""#,
        ])
        #expect(both == ["Papirkurv": .custom, "Trash": .trash, "Søppelpost": .custom, "Junk": .spam])
        let localized = try await Self.installedRoles([
            #"* LIST (\HasNoChildren) "/" "Papirkurv""#, #"* LIST (\HasNoChildren) "/" "Slettede elementer""#,
        ])
        #expect(localized == ["Papirkurv": .trash, "Slettede elementer": .custom])
        // A folder that cannot hold mail does not take the role from one that can.
        let container = try await Self.installedRoles([
            #"* LIST (\Noselect \Trash) "/" "Bin""#, #"* LIST (\HasNoChildren) "/" "Papirkurv""#,
        ])
        #expect(container == ["Papirkurv": .trash])
    }

    /// The roles the rest of Brev sees after connecting to a server with these folders.
    private static func installedRoles(_ lines: [String]) async throws -> [String: FolderRole] {
        let accountID = "imap-smtp:roles@example.org"
        let backend = IMAPSMTPBackend(
            account: BrevAccount(id: accountID, displayName: "Person", emailAddress: "roles@example.org"),
            configuration: IMAPAccountConfiguration(
                accountID: accountID, emailAddress: "roles@example.org", displayName: "Person",
                incoming: MailServerSettings(
                    kind: .imap, host: "imap.example.org", port: 993, tlsMode: .implicit, authentication: .password
                ),
                outgoing: MailServerSettings(
                    kind: .smtp, host: "smtp.example.org", port: 587, tlsMode: .startTLS, authentication: .password
                ),
                credentialID: accountID
            ),
            credential: MailAccountCredential(
                incomingUsername: "roles", outgoingUsername: "roles", secret: "secret", authentication: .password
            ),
            listFolders: { _, _ in lines.compactMap(IMAPFolderListing.parse) }
        )
        try await backend.connect()
        let folders = try await backend.folders()
        return Dictionary(folders.map { ($0.id, $0.role) }, uniquingKeysWith: { first, _ in first })
    }

    @Test("Gmail special-use folders map to existing semantic roles")
    func gmailSpecialUseRolesDetected() {
        #expect(IMAPFolderListing.role(for: "[Gmail]/All Mail", flags: ["all"]) == .allMail)
        #expect(IMAPFolderListing.role(for: "[Gmail]/Starred", flags: ["starred"]) == .starred)
    }

    @Test("Gmail All Mail name is detected when LIST omits special-use flags")
    func gmailAllMailNameDetected() {
        #expect(IMAPFolderListing.role(for: "[Gmail]/All Mail", flags: []) == .allMail)
    }

    @Test("Gmail Important remains custom because no dedicated folder role exists")
    func gmailImportantRemainsCustom() {
        #expect(IMAPFolderListing.role(for: "[Gmail]/Important", flags: ["important"]) == .custom)
    }

    @Test("an ordinary folder stays custom")
    func customFolder() {
        #expect(IMAPFolderListing.role(for: "Receipts", flags: []) == .custom)
        #expect(IMAPFolderListing.role(for: "Work/Clients", flags: []) == .custom)
        #expect(IMAPFolderListing.role(for: "Arkiv/Archive", flags: []) == .custom)
        #expect(IMAPFolderListing.role(for: "Arkiv/Archive/Bolig", flags: []) == .custom)
    }

    @Test("Correspondent unquotes RFC 5322 display names on init and Codable decode")
    func correspondentUnquotesRFC5322DisplayNames() throws {
        let porkbun = Correspondent(name: "\"Porkbun Support Dept.\"", email: "support@porkbun.com")
        #expect(porkbun.name == "Porkbun Support Dept.")
        #expect(porkbun.displayName == "Porkbun Support Dept.")

        let escaped = Correspondent(name: "\"O\\\"Connor, Pat\"", email: "pat@example.org")
        #expect(escaped.name == "O\"Connor, Pat")

        let emptyQuoted = Correspondent(name: "\"   \"", email: "nobody@example.org")
        #expect(emptyQuoted.name == nil)
        #expect(emptyQuoted.displayName == "nobody@example.org")

        let cachedJSON = Data(#"{"name":"\"Porkbun Support Dept.\"","email":"support@porkbun.com"}"#.utf8)
        let decoded = try JSONDecoder().decode(Correspondent.self, from: cachedJSON)
        #expect(decoded.name == "Porkbun Support Dept.")
        #expect(decoded.displayName == "Porkbun Support Dept.")
    }
}
