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
@testable import BrevMail
import Foundation
import Testing

/// Mail actions used to pass the English word "message" or "messages" into a
/// translated sentence, so Norwegian read "Slett 3 messages for godt?".
@Suite("Mail action plural localization")
struct MailActionPluralLocalizationTests {
    /// Key, then the Norwegian text for one and for several.
    private static let plurals: [(key: String, one: String, other: String)] = [
        ("Delete %lld messages?", "Slette denne meldingen?", "Slette %lld meldinger?"),
        ("Delete %lld messages for good?", "Slette denne meldingen for godt?", "Slette %lld meldinger for godt?"),
        // Deletes and moves that include drafts without a server copy.
        ("Delete %lld drafts for good?", "Slette dette utkastet for godt?", "Slette %lld utkast for godt?"),
        (
            "%lld drafts exist only on this device and will be deleted permanently.",
            "%lld utkast finnes bare på denne enheten og slettes for godt.",
            "%lld utkast finnes bare på denne enheten og slettes for godt."
        ),
        (
            "%lld messages will be deleted permanently.",
            "%lld melding slettes for godt.",
            "%lld meldinger slettes for godt."
        ),
        (
            "%lld of them are drafts that exist only on this device.",
            "%lld av dem er et utkast som bare finnes på denne enheten.",
            "%lld av dem er utkast som bare finnes på denne enheten."
        ),
        ("%lld messages will be moved to Trash.", "%lld melding flyttes til Papirkurv.", "%lld meldinger flyttes til Papirkurv."),
        (
            "%lld drafts exist only on this device. Open them and save them to the server before you move or archive them.",
            "%lld utkast finnes bare på denne enheten. Åpne det og lagre det på serveren før du flytter eller arkiverer det.",
            "%lld utkast finnes bare på denne enheten. Åpne dem og lagre dem på serveren før du flytter eller arkiverer dem."
        ),
        ("Moved %lld messages to %@.", "Flyttet %1$lld melding til %2$@.", "Flyttet %1$lld meldinger til %2$@."),
        ("Copied %lld messages to %@.", "Kopierte %1$lld melding til %2$@.", "Kopierte %1$lld meldinger til %2$@."),
        ("%lld hidden read messages", "%lld skjult lest melding", "%lld skjulte leste meldinger"),
        (
            "%@ %lld more files couldn't be added.",
            "%1$@ %2$lld fil til kunne ikke legges til.",
            "%1$@ %2$lld filer til kunne ikke legges til."
        ),
        // Mailbox assistant prompts.
        (
            "Move %lld messages from %@ to %@?",
            "Flytte %1$lld melding fra %2$@ til %3$@?",
            "Flytte %1$lld meldinger fra %2$@ til %3$@?"
        ),
        ("Archive %lld messages from %@?", "Arkivere %1$lld melding fra %2$@?", "Arkivere %1$lld meldinger fra %2$@?"),
        (
            "Mark %lld messages from %@ as read?",
            "Merke %1$lld melding fra %2$@ som lest?",
            "Merke %1$lld meldinger fra %2$@ som lest?"
        ),
        (
            "Mark %lld messages from %@ as unread?",
            "Merke %1$lld melding fra %2$@ som ulest?",
            "Merke %1$lld meldinger fra %2$@ som ulest?"
        ),
        ("Flag %lld messages from %@?", "Flagge %1$lld melding fra %2$@?", "Flagge %1$lld meldinger fra %2$@?"),
        (
            "Unflag %lld messages from %@?",
            "Fjerne flagg fra %1$lld melding fra %2$@?",
            "Fjerne flagg fra %1$lld meldinger fra %2$@?"
        )
    ]

    @Test("counted mail actions use Norwegian nouns", arguments: plurals)
    func norwegianPlurals(key: String, one: String, other: String) throws {
        let forms = try LocalizationCatalogTestSupport.pluralForms(key: key, language: "nb")
        #expect(forms == ["one": one, "other": other], "\(key)")
        let english = try LocalizationCatalogTestSupport.pluralForms(key: key, language: "en")
        #expect(Set(english.keys) == ["one", "other"], "\(key)")
    }
}
