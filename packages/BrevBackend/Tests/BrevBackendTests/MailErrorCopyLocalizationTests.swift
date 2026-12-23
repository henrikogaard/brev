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

/// Every `MailBackendError` leads with a sentence from the catalog. Provider
/// text only follows it as a detail.
@Suite("Mail error copy localization")
struct MailErrorCopyLocalizationTests {
    @Test("a refused action explains itself before the provider's own text")
    func permissionDeniedLeadsWithLocalizedMessage() {
        #expect(MailBackendError.permissionDenied(message: "[NOPERM] ACL denied").localizedDescription
            == "The mail server didn't allow this action. [NOPERM] ACL denied")
        #expect(MailBackendError.permissionDenied(message: "").localizedDescription
            == "The mail server didn't allow this action.")
    }

    @Test("an error without provider text still explains itself")
    func emptyBackendMessage() {
        #expect(MailBackendError.backendSpecific(message: "").localizedDescription
            == "The mail account couldn't complete this action.")
    }

    @Test("a refused mail rules command keeps the server's own words as detail")
    func manageSieveErrors() {
        #expect(ManageSieveClientError.commandRejected(command: "PUTSCRIPT", message: "quota").localizedDescription
            == "ManageSieve PUTSCRIPT was rejected: quota")
        #expect(ManageSieveClientError.commandRejected(command: "PUTSCRIPT", message: nil).localizedDescription
            == "ManageSieve PUTSCRIPT was rejected.")
        #expect(ManageSieveClientError.authenticationFailed(message: "try later").localizedDescription
            == "ManageSieve authentication failed: try later")
        #expect(ManageSieveClientError.authenticationFailed(message: nil).localizedDescription
            == "ManageSieve authentication failed.")
    }

    @Test("a queued flag color change names the color", arguments: FlagColor.allCases)
    func flagColorNames(color: FlagColor) throws {
        #expect(PendingMutation.Kind.setFlagColor(color).operationDescription == "Set flag color (\(color))")
        let nb = try Self.localization("nb", key: "\(color)")
        #expect((nb["stringUnit"] as? [String: Any])?["value"] is String)
    }

    private static let keys = [
        // One per `MailBackendError` case.
        "Mail backend is not connected.",
        "Sign in again to continue.",
        "This mail backend doesn't support that action.",
        "Couldn't find %@.",
        "The mail server didn't allow this action.",
        "The mail server didn't allow this action. %@",
        "Mailbox quota exceeded.",
        "Rate limited. Try again later.",
        "Network error: %@",
        "Couldn't read your saved sign-in yet (Keychain is locked). Try again in a moment.",
        "The mail account couldn't complete this action.",
        // Queued changes that need review.
        "The item no longer exists on the server (%@).",
        "The server rejected the change: quota exceeded.",
        "This account does not support the requested change.",
        "Mark read",
        "Move to %@",
        "Delete",
        // Mail rules on the server.
        "ManageSieve %@ was rejected.",
        "ManageSieve %@ was rejected: %@",
        "ManageSieve authentication failed.",
        "ManageSieve authentication failed: %@"
    ]

    @Test("error copy has a Norwegian translation", arguments: keys)
    func norwegian(key: String) throws {
        let nb = try Self.localization("nb", key: key)
        let value = (nb["stringUnit"] as? [String: Any])?["value"] as? String
        #expect(value?.isEmpty == false && value != key, "\(key)")
    }

    private static let plurals: [(key: String, one: String, other: String)] = [
        (
            "Rate limited. Try again in %lld seconds.",
            "Grensen for forespørsler er nådd. Prøv igjen om %lld sekund.",
            "Grensen for forespørsler er nådd. Prøv igjen om %lld sekunder."
        ),
        (
            "%lld queued mail changes needs review: %@",
            "%1$lld e-postendring i kø må gjennomgås: %2$@",
            "%1$lld e-postendringer i kø må gjennomgås: %2$@"
        ),
        (
            "%lld message bodies couldn't be cached during the index rebuild.",
            "%lld meldingstekst kunne ikke bufres da indeksen ble bygget på nytt.",
            "%lld meldingstekster kunne ikke bufres da indeksen ble bygget på nytt."
        )
    ]

    @Test("counted sync messages use Norwegian nouns", arguments: plurals)
    func norwegianPlurals(key: String, one: String, other: String) throws {
        let nb = try Self.localization("nb", key: key)
        let plural = try #require((nb["variations"] as? [String: Any])?["plural"] as? [String: Any])
        let forms = plural.compactMapValues { (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String }
        #expect(forms == ["one": one, "other": other], "\(key)")
    }

    /// Reads the catalog source, because the CI toolchain does not compile it.
    private static func localization(_ language: String, key: String) throws -> [String: Any] {
        let catalog = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrevBackend/Resources/Localizable.xcstrings")
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any]
        let entry = (root?["strings"] as? [String: Any])?[key] as? [String: Any]
        return try #require(
            (entry?["localizations"] as? [String: Any])?[language] as? [String: Any],
            "missing \(language): \(key)"
        )
    }
}
