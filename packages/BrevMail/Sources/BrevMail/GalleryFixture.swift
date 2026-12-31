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

import BrevAI
import BrevAvatars
import BrevBackend
import BrevCalendar
import Foundation

/// Fictional mail, events, people and tasks for Brev's own pictures.
public enum GalleryFixture {
    /// Set by `BREV_GALLERY=1`.
    public static let isOn = ProcessInfo.processInfo.environment["BREV_GALLERY"] == "1"

    /// Set by `BREV_GALLERY_CHAT=1`. The panel beside a message starts with Ask Brev.
    static let startsInChat = ProcessInfo.processInfo.environment["BREV_GALLERY_CHAT"] == "1"

    static let me = Correspondent(name: "Alex Lund", email: "alex@lund.example")
    static let work = Correspondent(name: "Alex Lund", email: "alex@studionord.example")
    static let people: [String: Correspondent] = [
        "jonas": .init(name: "Jonas Ryland", email: "jonas.ryland@example.org"),
        "sigrid": .init(name: "Sigrid Moen", email: "sigrid.moen@example.org"),
        "anders": .init(name: "Anders Vik", email: "anders.vik@example.org"),
        "kari": .init(name: "Kari Nesheim", email: "kari@nesheim-architects.example"),
        "ingrid": .init(name: "Ingrid Halvorsen", email: "ingrid@studionord.example"),
        "marte": .init(name: "Marte Solheim", email: "marte@solheimwool.example"),
        "lars": .init(name: "Lars Bjørnstad", email: "lars@studionord.example"),
        "power": .init(name: "Westland Power", email: "no-reply@westland-power.example"),
        "photo": .init(name: "Bergen Photo Club", email: "no-reply@bergen-photo-club.example"),
        "bank": .init(name: "Coastal Bank", email: "no-reply@coastal-bank.example"),
        "rail": .init(name: "Fjord Rail", email: "no-reply@fjord-rail.example"),
        "books": .init(name: "Nordlys Books", email: "no-reply@nordlys-books.example"),
        "harbour": .init(name: "Harbour View Residents", email: "no-reply@harbourview.example"),
        "ledger": .init(name: "Ledger & Co", email: "accounts@ledger-co.example")
    ]

    static func at(_ day: Int, _ time: String) -> Date {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: Date()))!
        return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: start)!
    }

    private struct Mail {
        var id: String, thread: String, from: String, subject: String, day: Int, time: String
        var snippet: String, body: String
        var read = false, flagged = false, answered = false, files: [(String, String, Int)] = [], labels: [String] = []
    }

    private static let privateMail: [Mail] = [
        Mail(id: "g1", thread: "hemsedal", from: "jonas", subject: "Re: A weekend in Hemsedal", day: 0, time: "09:12",
             snippet: "I can drive on Friday. Let’s meet at the harbour at four.",
             body: """
             Hi Alex,

             I can drive on Friday. Let’s meet at the harbour at four, so we can pick up the key on the way.

             Sigrid found a trail above the lake. It’s about nine kilometres, and on a clear day you can see the whole valley.

             I’ll bring coffee. Could you pick up bread?

             Jonas
             """, flagged: true),
        Mail(id: "g2", thread: "hemsedal", from: "sigrid", subject: "Re: A weekend in Hemsedal", day: 0, time: "08:47",
             snippet: "Booked the cabin for two nights. The invite is attached.",
             body: "Booked the cabin for two nights. The invite is attached, so it lands in your calendar.\n\nThere is a sauna!\n\nSigrid", read: true),
        Mail(id: "g3", thread: "hemsedal", from: "sigrid", subject: "Re: A weekend in Hemsedal", day: 0, time: "08:20",
             snippet: "Added the packing list and the trail map to the shared album.",
             body: "Added the packing list and the trail map to the shared album. Bring skins if you have them.\n\nSigrid", read: true),
        Mail(id: "g4", thread: "hemsedal", from: "jonas", subject: "A weekend in Hemsedal", day: 0, time: "07:31",
             snippet: "The forecast says minus six and sun. Who’s in?",
             body: "The forecast says minus six and sun next weekend. Who’s in?\n\nJonas", read: true, answered: true),
        Mail(id: "g5", thread: "power", from: "power", subject: "Your December statement", day: 0, time: "08:58",
             snippet: "You used 12% less energy than last December. See the breakdown.",
             body: "Your statement for December is ready.\n\nYou used 612 kWh, which is 12% less than last December.\n\nAmount due: NOK 1,284 on 20 January."),
        Mail(id: "g6", thread: "tickets", from: "rail", subject: "Your tickets to Gol on Friday 22 January", day: 0, time: "08:31",
             snippet: "Bergen 15:43 to Gol 19:22. Coach 4, seats 31 and 32.",
             body: "Your tickets are attached.\n\nFriday 22 January, Bergen 15:43 to Gol 19:22. Coach 4, seats 31 and 32.\n\nHave a good trip!",
             files: [("Tickets.pdf", "application/pdf", 184_000)]),
        Mail(id: "g7", thread: "kitchen", from: "anders", subject: "Re: Kitchen drawings, final review", day: 0, time: "07:58",
             snippet: "Redrawn and ready for your sign-off when you have a minute.",
             body: "Redrawn and ready for your sign-off when you have a minute. The island is ten centimetres shorter, and the window sill lines up with the counter.\n\nAnders",
             flagged: true, files: [("Kitchen, final.pdf", "application/pdf", 2_400_000)]),
        Mail(id: "g8", thread: "kitchen", from: "kari", subject: "Kitchen drawings, final review", day: -1, time: "16:40",
             snippet: "Two changes before we order: the island and the window sill.",
             body: "Two changes before we order: the depth of the island and the height of the window sill.\n\nKari", read: true, answered: true),
        Mail(id: "g9", thread: "photo", from: "photo", subject: "Winter walks and darkroom slots", day: 0, time: "07:10",
             snippet: "Booking opens Monday. The night shoot on Fløyen filled up in a day last year.",
             body: "Booking opens Monday at noon.\n\nThe night shoot on Fløyen filled up in a day last year, so set a reminder.", read: true),
        Mail(id: "g10", thread: "snow", from: "harbour", subject: "Snow clearing on Saturday", day: -1, time: "18:05",
             snippet: "Meet by the bike shed at ten. There will be waffles.",
             body: "Meet by the bike shed at ten. Shovels are in the shed, and there will be waffles afterwards.", read: false),
        Mail(id: "g11", thread: "bank", from: "bank", subject: "Your yearly overview is ready", day: -1, time: "12:00",
             snippet: "See what came in and went out in 2026.",
             body: "Your yearly overview for 2026 is ready in the app.", read: true),
        Mail(id: "g12", thread: "boat", from: "jonas", subject: "Re: Boat share, dates for the season", day: -1, time: "10:22",
             snippet: "Weeks 27 and 31 work for us. I added them to the list.",
             body: "Weeks 27 and 31 work for us. I added them to the list.\n\nJonas", read: true, answered: true, files: [("Season list.xlsx", "application/vnd.ms-excel", 48000)]),
        Mail(id: "g13", thread: "books", from: "books", subject: "Your order is on its way", day: -2, time: "14:16",
             snippet: "“The Last Ferry” arrives Friday.",
             body: "“The Last Ferry” is on its way and arrives on Friday.", read: true),
        Mail(id: "g14", thread: "samples", from: "kari", subject: "Samples for the hallway", day: -3, time: "11:30",
             snippet: "Three greens and one blue. The second green is my favourite.",
             body: "Three greens and one blue. The second green is my favourite, but look at them in daylight first.\n\nKari", read: true, answered: true)
    ]

    private static let workMail: [Mail] = [
        Mail(id: "w1", thread: "winter", from: "marte", subject: "Winter collection, first photos", day: 0, time: "09:20",
             snippet: "The jumpers look great in the snow. Which three should lead?",
             body: "Hi Alex,\n\nThe jumpers look great in the snow. Which three should lead the catalogue? We send it to print on 25 January.\n\nMarte"),
        Mail(id: "w2", thread: "shots", from: "ingrid", subject: "Shot list for Tuesday", day: 0, time: "08:05",
             snippet: "Moved the lighthouse to the morning, so we get the light.",
             body: "Moved the lighthouse to the morning, so we get the light.\n\nIngrid", read: false),
        Mail(id: "w3", thread: "invoice", from: "ledger", subject: "Two invoices without a project", day: -1, time: "15:12",
             snippet: "2026-0184 and 2026-0191. Which project do they belong to?",
             body: "Invoices 2026-0184 and 2026-0191 have no project. Which one do they belong to?", read: true),
        Mail(id: "w4", thread: "site", from: "lars", subject: "New front page, second try", day: -1, time: "13:48",
             snippet: "Less text, bigger pictures. Have a look on your phone too.",
             body: "Less text, bigger pictures. Have a look on your phone too.\n\nLars", read: true, answered: true)
    ]

    private static func headers(_ mail: [Mail], to: Correspondent) -> [MessageHeader] {
        mail.map {
            MessageHeader(id: $0.id, threadID: $0.thread, folderID: "inbox", from: people[$0.from]!, to: [to], subject: $0.subject, snippet: $0.snippet,
                          date: at($0.day, $0.time), isRead: $0.read, isFlagged: $0.flagged, isAnswered: $0.answered, hasAttachments: !$0.files.isEmpty,
                          labels: $0.labels)
        }
    }

    static let folders: [Folder] = [
        Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 5, totalCount: 14),
        Folder(id: "drafts", name: "Drafts", role: .drafts, unreadCount: 0, totalCount: 1),
        Folder(id: "sent", name: "Sent", role: .sent), Folder(id: "archive", name: "Archive", role: .archive),
        Folder(id: "home", name: "Home", role: .custom), Folder(id: "travel", name: "Travel", role: .custom), Folder(id: "receipts", name: "Receipts", role: .custom),
        Folder(id: "spam", name: "Spam", role: .spam), Folder(id: "trash", name: "Trash", role: .trash)
    ]

    /// Two mailboxes, private and work.
    public static func makeBackend() -> MockBackend {
        for mail in privateMail + workMail {
            MockBackend.galleryBodies[mail.id] = MessageBody(messageID: mail.id, plainText: mail.body, attachments: mail.files.map {
                Attachment(id: mail.id + $0.0, name: $0.0, mimeType: $0.1, sizeBytes: $0.2, resource: mail.id + $0.0)
            })
        }
        MockBackend.galleryWork = headers(workMail, to: work)
        MockBackend.galleryWorkFolders = folders.filter { !["home", "travel", "receipts"].contains($0.id) } + [Folder(id: "clients", name: "Clients", role: .custom)]
        for (name, person) in people {
            if let text = GalleryPictures.base64[name], let data = Data(base64Encoded: text) { AvatarResolver.galleryImages[person.email] = data }
        }
        let account = BrevAccount(id: "alex", displayName: "Alex Lund", emailAddress: me.email, backendIdentifier: BrevAccount.demoBackendIdentifier, backendDisplayName: "Demo")
        return MockBackend(
            account: account, capabilities: .full.union(.smtpOAuth), folders: folders,
            messagesByFolder: ["inbox": headers(privateMail, to: me), "sent": [], "drafts": [], "archive": []],
            mailboxes: [Mailbox(id: "alex", email: me.email, displayName: "Private", isPrimary: true), Mailbox(id: "alex-work", email: work.email, displayName: "Studio Nord")],
            contacts: ["jonas", "sigrid", "anders", "kari", "ingrid", "marte"].map {
                ContactLookupResult(id: $0, displayName: people[$0]!.name ?? "", email: people[$0]!.email, sourceID: MailSourceID(accountID: "alex", mailboxID: "alex"))
            }
        )
    }

    // MARK: - Calendar, Contacts and Tasks

    /// Writes the organizer data where the app's own stores read it.
    public static func seed(brevDirectory: URL) async throws {
        let local = FilePIMSourceLocalDataStore(rootURL: brevDirectory.appendingPathComponent("PIMSources", isDirectory: true))
        let sources = JSONPIMSourceStore(fileURL: brevDirectory.appendingPathComponent("pim-sources.json"))
        let collections = JSONPIMCollectionStore(localDataStore: local)
        for (id, kind, provider) in [("cal", PIMSourceKind.calendar, PIMSourceProvider.calDAV), ("con", .contacts, .cardDAV), ("tsk", .tasks, .calDAV)] {
            try await sources.save(PIMSource(id: id, kind: kind, provider: provider, displayName: "Alex Lund", enabledCapabilities: [.read, .write], status: .ready))
        }
        func collection(_ id: String, _ source: String, _ kind: PIMSourceKind, _ name: String, _ color: String? = nil, primary: Bool = false) -> PIMCollection {
            PIMCollection(id: id, sourceID: source, kind: kind, displayName: name, colorHex: color, isPrimary: primary, providerKey: id)
        }
        try await collections.saveCollections([
            collection("work", "cal", .calendar, "Studio Nord", "#2F6FDB", primary: true), collection("home", "cal", .calendar, "Private", "#1F9D6B"),
            collection("family", "cal", .calendar, "Family", "#D9822B"), collection("train", "cal", .calendar, "Training", "#B05CC6")
        ], for: "cal")
        try await collections.saveCollections([collection("book", "con", .contacts, "Contacts", primary: true)], for: "con")
        try await collections.saveCollections([collection("todo", "tsk", .tasks, "Private", "#1F9D6B", primary: true), collection("studio", "tsk", .tasks, "Studio Nord", "#2F6FDB")], for: "tsk")
        try await saveEvents(JSONPIMEventStore(localDataStore: local))
        try await saveContacts(JSONPIMContactStore(localDataStore: local))
        try await saveTasks(JSONPIMTaskStore(localDataStore: local))
    }

    private static func saveEvents(_ store: JSONPIMEventStore) async throws {
        // Day 0 is a Thursday, so Monday is -3.
        typealias Row = (String, Int, String, String, String, String?)
        let rows: [Row] = [
            ("work", -3, "09:00", "09:30", "Week plan", "Studio"), ("work", -3, "11:00", "12:30", "Catalogue, page by page", "Meeting room 2"), ("train", -3, "17:30", "18:30", "Swimming", "Swimming hall"),
            ("work", -2, "10:00", "11:30", "Photos with Marte", "Lighthouse"), ("family", -2, "16:00", "17:00", "Parents’ evening", "School"),
            ("work", -1, "09:00", "10:00", "Print proofs", "Studio"), ("home", -1, "12:00", "13:00", "Lunch with Kari", "Café Lyng"), ("train", -1, "18:00", "19:15", "Climbing", "Climbing hall"),
            ("work", 0, "10:30", "11:30", "Winter collection, final pick", "Meeting room 2"), ("home", 0, "12:30", "13:15", "Kitchen, call Anders", nil), ("work", 0, "14:00", "15:00", "Front page with Lars", "Studio"),
            ("family", 0, "17:00", "18:00", "Piano lesson", "Sandviken"),
            ("work", 1, "09:30", "10:30", "Invoices with Ledger & Co", nil), ("home", 1, "13:00", "14:00", "Dentist", "Lyngveien 4"), ("family", 1, "18:00", "21:00", "Dinner at Sigrid’s", "Nordnes"),
            ("home", 2, "10:00", "12:00", "Snow clearing", "Bike shed"), ("train", 3, "11:00", "13:30", "Long run", "Fløyen"),
            ("work", 4, "09:00", "09:30", "Week plan", "Studio"), ("work", 5, "09:00", "12:00", "Photos at the lighthouse", "Fedje"), ("home", 6, "19:00", "20:30", "Photo club", "Darkroom"), ("work", 7, "10:00", "11:00", "Catalogue to print", nil),
            ("work", -10, "09:00", "09:30", "Week plan", "Studio"), ("home", -8, "18:00", "19:30", "Photo club", "Darkroom"), ("family", -6, "12:00", "14:00", "Birthday lunch", "Nordnes"),
            ("work", 11, "09:00", "10:00", "Catalogue leaves for print", nil), ("train", 12, "17:30", "18:30", "Swimming", "Swimming hall"), ("home", 14, "18:00", "19:00", "Choose hallway colour", nil), ("work", 15, "13:00", "14:00", "Spring ideas", "Studio")
        ]
        let team = [PIMEventPerson(name: "Marte Solheim", email: people["marte"]!.email, rsvp: .accepted), PIMEventPerson(name: "Ingrid Halvorsen", email: people["ingrid"]!.email, rsvp: .accepted),
                    PIMEventPerson(name: "Lars Bjørnstad", email: people["lars"]!.email, rsvp: .tentative)]
        var events = rows.enumerated().map { index, row in
            let isPick = row.4.hasPrefix("Winter collection")
            return PIMEvent(id: "e\(index)", sourceID: "cal", collectionID: row.0, providerItemKey: "e\(index)", uid: "e\(index)", summary: row.4,
                            eventDescription: isPick ? "Choose the three jumpers that lead the catalogue. Marte has sent the first photos." : nil, location: row.5,
                            start: at(row.1, row.2), end: at(row.1, row.3), organizer: isPick ? PIMEventPerson(name: "Alex Lund", email: work.email, rsvp: .accepted) : nil,
                            attendees: isPick ? team : [], reminders: isPick ? [PIMEventReminder(minutesBefore: 10)] : [])
        }
        events.append(PIMEvent(id: "cabin", sourceID: "cal", collectionID: "home", providerItemKey: "cabin", uid: "cabin", summary: "Hemsedal", location: "Hemsedal",
                               start: at(8, "00:00"), end: at(11, "00:00"), isAllDay: true))
        events.append(PIMEvent(id: "ski", sourceID: "cal", collectionID: "family", providerItemKey: "ski", uid: "ski", summary: "Ski week at school", start: at(-3, "00:00"), end: at(-1, "00:00"), isAllDay: true))
        for (id, list) in Dictionary(grouping: events, by: \.collectionID) { try await store.saveEvents(list, for: "cal", collectionID: id) }
    }

    private static func saveContacts(_ store: JSONPIMContactStore) async throws {
        typealias Row = (String, String, String?, String?, String, String, String?)
        let rows: [Row] = [
            ("Jonas", "Ryland", "Bryggen Boats", "Boatbuilder", "jonas.ryland@example.org", "+47 010 22 021", "jonas"), ("Sigrid", "Moen", nil, nil, "sigrid.moen@example.org", "+47 010 22 032", nil),
            ("Anders", "Vik", "Vik Joinery", "Joiner", "anders.vik@example.org", "+47 010 22 044", "anders"), ("Kari", "Nesheim", "Nesheim Architects", "Architect", "kari@nesheim-architects.example", "+47 010 22 058", "kari"),
            ("Ingrid", "Halvorsen", "Studio Nord", "Photographer", "ingrid@studionord.example", "+47 010 22 063", "ingrid"), ("Marte", "Solheim", "Solheim Wool", "Founder", "marte@solheimwool.example", "+47 010 22 070", "marte"),
            ("Lars", "Bjørnstad", "Studio Nord", "Web designer", "lars@studionord.example", "+47 010 22 077", nil), ("Astrid", "Berge", nil, nil, "astrid.berge@example.org", "+47 010 22 081", nil),
            ("Daniel", "Eide", "School", "Teacher", "daniel.eide@example.org", "+47 010 22 085", nil), ("Emma", "Fosse", nil, nil, "emma.fosse@example.org", "+47 010 22 088", nil),
            ("Henning", "Aas", "Bergen Photo Club", nil, "henning.aas@example.org", "+47 010 22 090", nil), ("Nora", "Dale", nil, nil, "nora.dale@example.org", "+47 010 22 093", nil),
            ("Oskar", "Lien", "Fjord Rail", nil, "oskar.lien@example.org", "+47 010 22 095", nil), ("Tuva", "Strand", nil, nil, "tuva.strand@example.org", "+47 010 22 097", nil)
        ]
        try await store.saveContacts(rows.map { row in
            PIMContact(id: "con|\(row.0)", sourceID: "con", collectionID: "book", providerItemKey: row.0, displayName: "\(row.0) \(row.1)", givenName: row.0, familyName: row.1, organization: row.2,
                       jobTitle: row.3, note: row.0 == "Kari" ? "Prefers calls before ten." : nil, emails: [PIMContactField(label: "work", value: row.4)], phones: [PIMContactField(label: "mobile", value: row.5)],
                       addresses: row.0 == "Kari" ? [PIMContactAddress(label: "work", street: "Lyngveien 12", city: "Bergen", postalCode: "5035", country: "Norway")] : [],
                       dates: row.0 == "Kari" ? [PIMContactDate(label: "birthday", month: 1, day: 18)] : [], photoData: row.6.flatMap { GalleryPictures.base64[$0] }.flatMap { Data(base64Encoded: $0) })
        }, for: "con")
    }

    private static func saveTasks(_ store: JSONPIMTaskStore) async throws {
        typealias Row = (String, String, Int?, String?)
        let rows: [Row] = [
            ("todo", "Buy bread for the cabin", 7, nil), ("todo", "Sign off the kitchen drawings", 0, "Check that the sill lines up with the counter."), ("studio", "Choose three jumpers for the catalogue", 0, "Ask Ingrid about the lighthouse photos."),
            ("studio", "Send the shot list to Marte", 1, nil), ("todo", "Pay the electricity bill", 6, "NOK 1,284, due 20 January."), ("todo", "Book a darkroom slot", 4, "Opens Monday at noon."),
            ("studio", "Find the project for two invoices", 1, nil), ("todo", "Choose a colour for the hallway", nil, nil), ("studio", "Collect ideas for spring", nil, nil), ("todo", "Wax the skis", -1, nil)
        ]
        let byList = Dictionary(grouping: rows.enumerated().map { index, row in
            PIMTask(id: "t\(index)", sourceID: "tsk", collectionID: row.0, providerItemKey: "t\(index)", uid: "t\(index)", title: row.1, notes: row.3, due: row.2.map { at($0, "00:00") }, dueIsDateOnly: true)
        }, by: \.collectionID)
        for (id, list) in byList { try await store.saveTasks(list, for: "tsk", collectionID: id) }
    }
}

/// Writes the example answers in Brev's own pictures. It reads and sends nothing.
public struct GalleryAI: AIBackend {
    public let identifier = "gallery", displayName = "On-device AI", transparencyLabel = "On this device"
    public init() {}

    public func generateReply(to messages: [AIMessage], instruction _: String?) async throws -> AIResponse {
        let asked = messages.map(\.content).joined(separator: " ").lowercased()
        if asked.contains("draft") || asked.contains("write a reply") {
            return AIResponse(text: "Hi Jonas,\n\nFriday at four works. I’ll be at the harbour, and I’ll bring bread for all three of us.\n\nAlex")
        }
        return AIResponse(text: """
        You leave on **Friday at 16:00**. Jonas drives, and you meet at the harbour.

        - Sigrid booked the cabin for two nights
        - The forecast says minus six and sun
        - Jonas asked you to bring bread
        """)
    }

    public func shortcut(_: AIShortcutAction, on text: String) async throws -> AIResponse { AIResponse(text: text) }
}
