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

@testable import BrevCalendar
import Foundation
import Testing

/// Moving an event to another calendar deletes the original, so the other calendar must have all of it first.
@Suite("PIMEventMove")
struct PIMEventMoveTests {
    /// A weekly series with a cancelled date, an extra one, a changed one and properties Brev does not read.
    private static let choir = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//Vendor//Calendar 4.2//EN",
        "BEGIN:VTIMEZONE",
        "TZID:Europe/Oslo",
        "BEGIN:STANDARD",
        "TZOFFSETFROM:+0200",
        "TZOFFSETTO:+0100",
        "DTSTART:19701025T030000",
        "END:STANDARD",
        "END:VTIMEZONE",
        "BEGIN:VEVENT",
        "UID:choir@example.com",
        "DTSTAMP:20261001T080000Z",
        "SUMMARY:Choir",
        "DTSTART;TZID=Europe/Oslo:20261103T180000",
        "DTEND;TZID=Europe/Oslo:20261103T200000",
        "RRULE:FREQ=WEEKLY;WKST=MO",
        "EXDATE;TZID=Europe/Oslo:20261117T180000",
        "RDATE;TZID=Europe/Oslo:20261119T180000",
        "X-VENDOR-ROOM;X-FLOOR=\"2;3\":A room that another client folded at",
        "  its own width",
        "END:VEVENT",
        "BEGIN:VEVENT",
        "UID:choir@example.com",
        "DTSTAMP:20261001T080000Z",
        "RECURRENCE-ID;TZID=Europe/Oslo:20261110T180000",
        "SUMMARY:Choir with cake",
        "DTSTART;TZID=Europe/Oslo:20261110T190000",
        "DTEND;TZID=Europe/Oslo:20261110T210000",
        "X-VENDOR-CAKE:Carrot",
        "END:VEVENT",
        "END:VCALENDAR",
    ]

    /// A series that Brev can rebuild for Google without losing anything.
    private static let plain = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "BEGIN:VEVENT",
        "UID:choir@example.com",
        "DTSTAMP:20261001T080000Z",
        "SEQUENCE:2",
        "SUMMARY:Choir",
        "DTSTART;TZID=Europe/Oslo:20261103T180000",
        "DTEND;TZID=Europe/Oslo:20261103T200000",
        "RRULE:FREQ=WEEKLY;WKST=MO",
        "EXDATE;TZID=Europe/Oslo:20261117T180000",
        "TRANSP:OPAQUE",
        "BEGIN:VALARM",
        "ACTION:DISPLAY",
        "DESCRIPTION:Choir",
        "TRIGGER:-PT15M",
        "END:VALARM",
        "END:VEVENT",
        "END:VCALENDAR",
    ]

    private static let now = Date(timeIntervalSince1970: 1_792_500_000) // 2026-10-20T12:40:00Z

    // MARK: - CalDAV to CalDAV

    @Test("a CalDAV event moves with everything that is stored for it", arguments: [false, true])
    func copiesObject(toOtherAccount: Bool) async throws {
        let fixture = try await Fixture(dav: Self.choir)
        var event = try await fixture.cached(in: fixture.home)
        event.summary = "Rehearsal"
        let target = toOtherAccount ? fixture.shared : fixture.work
        let moved = try await fixture.move(event, from: fixture.home, to: target)

        #expect(moved.summary == "Rehearsal")
        #expect(moved.collectionID == target.id)
        #expect(await fixture.dav.resources.keys.map(\.self) == [target.providerKey + "choir-example.com.ics"])
        #expect(try await fixture.lastBody() == Self.choir.map {
            $0 == "SUMMARY:Choir" ? "SUMMARY:Rehearsal" : $0
        }.enumerated().map { $0.offset == 13 ? "DTSTAMP:20261020T124000Z" : $0.element })
        // The changed occurrence follows its series in the cache too.
        #expect(try await fixture.titles(in: fixture.home).isEmpty)
        #expect(try await fixture.titles(in: target) == ["Rehearsal", "Choir with cake"])
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    @Test("a CalDAV event stays when its copy is not confirmed", arguments: [false, true])
    func unconfirmedCopy(offline: Bool) async throws {
        let fixture = try await Fixture(dav: Self.choir)
        let event = try await fixture.cached(in: fixture.home)
        await fixture.dav.goOffline(offline)
        if !offline { await fixture.dav.refuseNext(ServerRefusal(status: 403)) }
        await #expect(throws: (any Error).self) {
            try await fixture.move(event, from: fixture.home, to: fixture.work)
        }
        try await fixture.expectUntouched(Self.choir, titles: ["Choir", "Choir with cake"])
    }

    @Test("a move takes over only a complete copy", arguments: [false, true])
    func existingCopy(isComplete: Bool) async throws {
        let fixture = try await Fixture(dav: Self.choir)
        let event = try await fixture.cached(in: fixture.home)
        // An earlier move left this, and an older Brev did not copy what it could not read.
        let left = isComplete ? Self.choir : Self.choir.filter { !$0.hasPrefix("EXDATE") }
        let href = fixture.work.providerKey + "choir-example.com.ics"
        _ = await fixture.dav.store(left.joined(separator: "\r\n") + "\r\n", at: href)
        if isComplete {
            _ = try await fixture.move(event, from: fixture.home, to: fixture.work)
            #expect(await fixture.dav.resources.keys.map(\.self) == [href])
        } else {
            await #expect(throws: PIMEventWriteService.WriteError.conflict) {
                try await fixture.move(event, from: fixture.home, to: fixture.work)
            }
            #expect(await fixture.dav.resources.count == 2)
            #expect(try await fixture.titles(in: fixture.home) == ["Choir", "Choir with cake"])
        }
        #expect(await fixture.dav.bodies.isEmpty)
    }

    @Test("a lost answer to the copy does not leave the event in both calendars")
    func lostAnswer() async throws {
        let fixture = try await Fixture(dav: Self.choir)
        let event = try await fixture.cached(in: fixture.home)
        await fixture.dav.dropNextResponse()
        _ = try await fixture.move(event, from: fixture.home, to: fixture.work)
        #expect(await fixture.dav.resources.keys.map(\.self) == [fixture.work.providerKey + "choir-example.com.ics"])
        #expect(await fixture.dav.bodies.count == 1)
    }

    @Test("two addresses of one calendar never make a move delete the only copy")
    func sameCalendarTwice() async throws {
        let fixture = try await Fixture(dav: Self.choir)
        let event = try await fixture.cached(in: fixture.home)
        let alias = fixture.collection("alias", in: fixture.otherAccount)
        await #expect(throws: PIMEventWriteService.WriteError.conflict) {
            try await fixture.move(event, from: fixture.home, to: alias)
        }
        try await fixture.expectUntouched(Self.choir, titles: ["Choir", "Choir with cake"])
    }

    @Test("the delete of the original waits for the connection, and spares a newer original", arguments: [false, true])
    func queuedDelete(changedOnServer: Bool) async throws {
        let fixture = try await Fixture(dav: Self.choir)
        let event = try await fixture.cached(in: fixture.home)
        await fixture.dav.refuse(after: 1, ServerRefusal(status: 503))
        _ = try await fixture.move(event, from: fixture.home, to: fixture.work)
        #expect(try await fixture.titles(in: fixture.home).isEmpty)
        #expect(await fixture.dav.resources.count == 2)
        guard changedOnServer else {
            #expect(await fixture.service.replayPendingWrites(for: fixture.account.id).succeededCount == 1)
            #expect(await fixture.dav.resources.keys.map(\.self) == [fixture.work.providerKey + "choir-example.com.ics"])
            return
        }
        try await fixture.serverChanged(Self.choir)
        #expect(await fixture.service.replayPendingWrites(for: fixture.account.id).conflictCount == 1)
        // The copy does not have the newer changes, so Retry must not delete them either.
        let conflict = try #require(await fixture.queue.allConflicts().first)
        _ = try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.account.id)
        #expect(await fixture.service.replayPendingWrites(for: fixture.account.id).conflictCount == 1)
        #expect(await fixture.dav.resources.count == 2)
    }

    @Test("an original that changed after the copy is kept, and the user is told")
    func changedOriginal() async throws {
        let fixture = try await Fixture(dav: Self.choir)
        let event = try await fixture.cached(in: fixture.home)
        try await fixture.serverChanged(Self.choir, sync: false)
        await #expect(throws: PIMEventWriteService.WriteError.originalKept) {
            try await fixture.move(event, from: fixture.home, to: fixture.work)
        }
        #expect(await fixture.dav.resources.count == 2)
        #expect(try await fixture.titles(in: fixture.home) == ["Choir", "Choir with cake"])
    }

    @Test("an event with changes that are not sent stays until they are", arguments: [false, true], [false, true])
    func unsentChanges(rejected: Bool, toOccurrence: Bool) async throws {
        let fixture = try await Fixture(dav: Self.choir)
        var event = try await fixture.cached(in: fixture.home)
        await fixture.dav.goOffline(true)
        if toOccurrence {
            try await fixture.service.deleteOccurrence(
                originalStart: #require(event.start), master: event, in: fixture.home, source: fixture.account
            )
            event = try await fixture.cached(in: fixture.home)
        } else {
            event.summary = "Rehearsal"
            event = try await fixture.service.update(event, in: fixture.home, source: fixture.account)
        }
        await fixture.dav.goOffline(false)
        if rejected {
            try await fixture.serverChanged(Self.choir, sync: false)
            #expect(await fixture.service.replayPendingWrites(for: fixture.account.id).conflictCount == 1)
        }
        await #expect(throws: PIMEventWriteService.WriteError.unsentChanges) {
            try await fixture.move(event, from: fixture.home, to: fixture.work)
        }
        #expect(await fixture.dav.bodies.isEmpty)
        #expect(await fixture.dav.resources.count == 1)
    }

    @Test("an event does not move back while its old original waits to be deleted", arguments: [false, true])
    func movedBack(refused: Bool) async throws {
        let fixture = try await Fixture(google: [])
        let draft = PIMEvent(
            id: "draft", sourceID: fixture.account.id, collectionID: fixture.home.id, providerItemKey: "draft",
            uid: "lunch@example.com", summary: "Lunch", start: Self.now, end: Self.now + 1800
        )
        let event = try await fixture.service.create(draft, in: fixture.home, source: fixture.account)
        await fixture.dav.refuse(after: 1, ServerRefusal(status: 503))
        let moved = try await fixture.move(event, from: fixture.home, to: fixture.work)
        if refused {
            await fixture.dav.refuseNext(ServerRefusal(status: 412))
            #expect(await fixture.service.replayPendingWrites(for: fixture.account.id).conflictCount == 1)
        }
        await #expect(throws: PIMEventWriteService.WriteError.unsentChanges) {
            try await fixture.move(moved, from: fixture.work, to: fixture.home)
        }
        for conflict in try await fixture.queue.allConflicts() {
            _ = try await fixture.queue.requeueConflict(id: conflict.id, for: fixture.account.id)
        }
        _ = await fixture.service.replayPendingWrites(for: fixture.account.id)
        #expect(await fixture.dav.resources.keys.map(\.self) == [fixture.work.providerKey + "lunch-example.com.ics"])
        #expect(try await fixture.titles(in: fixture.work) == ["Lunch"])
        _ = try await fixture.move(moved, from: fixture.work, to: fixture.home)
        #expect(await fixture.dav.resources.keys.map(\.self) == [fixture.home.providerKey + "lunch-example.com.ics"])
    }

    // MARK: - Within one Google account

    @Test("Google moves the event itself within an account", arguments: [false, true], [false, true])
    func withinGoogleAccount(edited: Bool, answerIsLost: Bool) async throws {
        let fixture = try await Fixture(google: [Self.googleSeries, Self.googleException, Self.googleDeleted])
        var event = try await fixture.cached(in: fixture.primary)
        if edited { event.summary = "Rehearsal" }
        if answerIsLost { await fixture.google.dropResponse(to: "move") }
        let moved = try await fixture.move(event, from: fixture.primary, to: fixture.team)

        let title = edited ? "Rehearsal" : "Choir"
        #expect(moved.providerItemKey == "g1")
        #expect(moved.collectionID == fixture.team.id)
        let steps = await fixture.google.changes
        #expect(steps == (edited ? ["PATCH primary/g1"] : []) + ["MOVE primary/g1 to team@group.calendar.google.com"])
        #expect(await fixture.google.calendars["primary"]?.isEmpty == true)
        let stored = await fixture.google.titles(in: "team@group.calendar.google.com")
        #expect(stored == ["g1": title, "g1_20261110T170000Z": "Choir with cake", "g1_20261124T170000Z": ""])

        #expect(try await fixture.cachedEvents(in: fixture.primary).isEmpty)
        let cached = try await fixture.cachedEvents(in: fixture.team)
        #expect(cached.map(\.summary) == [title, "Choir with cake", nil])
        // An edit right after the move carries the ETag that the event has now.
        var again = moved
        again.location = "Church"
        _ = try await fixture.service.update(again, in: fixture.team, source: fixture.googleAccount)
        #expect(await fixture.google.changes.last == "PATCH team@group.calendar.google.com/g1")
    }

    @Test("a refused Google move leaves the event where it is", arguments: [false, true])
    func refusedByGoogle(offline: Bool) async throws {
        let fixture = try await Fixture(google: [Self.googleSeries, Self.googleException])
        let event = try await fixture.cached(in: fixture.primary)
        if offline {
            await fixture.google.goOffline(true)
        } else {
            await fixture.google.refuse("move", .google(403, reason: "cannotChangeOrganizer"))
        }
        await #expect(throws: (any Error).self) {
            try await fixture.move(event, from: fixture.primary, to: fixture.team)
        }
        #expect(await fixture.google.titles(in: "primary").count == 2)
        #expect(try await fixture.cachedEvents(in: fixture.primary).count == 2)
        #expect(try await fixture.cachedEvents(in: fixture.team).isEmpty)
        #expect(try await fixture.queue.allPendingWrites().isEmpty)
    }

    // MARK: - Between providers and accounts

    /// What a series can hold that Google would not get from Brev, and what the user is told.
    private static let losses: [(add: String, error: PIMEventWriteService.WriteError)] = [
        ("RDATE;TZID=Europe/Oslo:20261119T180000", .moveLosesOccurrences),
        ("X-VENDOR-ROOM:Attic", .moveLosesDetails),
        ("ATTENDEE;ROLE=CHAIR:mailto:kari@example.com", .moveLosesDetails),
        ("CATEGORIES:Music", .moveLosesDetails),
        ("CLASS:PRIVATE", .moveLosesDetails),
        ("EXDATE:20261124T170000Z", .moveLosesDetails),
        ("BEGIN:VALARM\r\nACTION:AUDIO\r\nTRIGGER:-PT5M\r\nEND:VALARM", .moveLosesDetails),
    ]

    @Test("a CalDAV series that Google cannot get in full stays where it is", arguments: losses.indices)
    func lossyToGoogle(index: Int) async throws {
        let loss = Self.losses[index]
        var lines = Self.plain
        lines.insert(contentsOf: loss.add.components(separatedBy: "\r\n"), at: 8)
        let fixture = try await Fixture(dav: lines)
        let event = try await fixture.cached(in: fixture.home)
        await #expect(throws: loss.error) {
            try await fixture.move(event, from: fixture.home, to: fixture.primary)
        }
        try await fixture.expectUntouched(lines, titles: ["Choir"])
        #expect(await fixture.google.changes.isEmpty)
    }

    @Test("a CalDAV series with changed occurrences, or on UTC, does not go to Google", arguments: [false, true])
    func lossyShapes(onUTC: Bool) async throws {
        let lines = onUTC ? Self.plain.map { line in
            line.replacingOccurrences(of: ";TZID=Europe/Oslo", with: "") + (line.contains(";TZID=") ? "Z" : "")
        } : Self.choir
        let fixture = try await Fixture(dav: lines)
        let event = try await fixture.cached(in: fixture.home)
        await #expect(throws: onUTC ? PIMEventWriteService.WriteError.moveLosesDetails : .moveLosesOccurrences) {
            try await fixture.move(event, from: fixture.home, to: fixture.primary)
        }
        #expect(await fixture.dav.resources.count == 1)
        #expect(await fixture.google.changes.isEmpty)
    }

    @Test("a CalDAV series that Google can hold moves there, with its excluded dates")
    func plainToGoogle() async throws {
        let fixture = try await Fixture(dav: Self.plain)
        var event = try await fixture.cached(in: fixture.home)
        event.start = event.start?.addingTimeInterval(3600)
        event.end = event.end?.addingTimeInterval(3600)
        let moved = try await fixture.move(event, from: fixture.home, to: fixture.primary)
        #expect(await fixture.dav.resources.isEmpty)
        let sent = await fixture.google.calendars["primary"]?[moved.providerItemKey]
        #expect(sent?["recurrence"] as? [String] == [
            "RRULE:FREQ=WEEKLY;WKST=MO", "EXDATE;TZID=Europe/Oslo:20261117T190000",
        ])
        #expect((sent?["start"] as? [String: Any])?["dateTime"] as? String == "2026-11-03T18:00:00Z")
        #expect(((sent?["reminders"] as? [String: Any])?["overrides"] as? [[String: Any]])?.count == 1)
    }

    @Test("a series whose repeat is turned off in the same save has no occurrences to lose")
    func repeatTurnedOff() async throws {
        let fixture = try await Fixture(dav: Self.choir)
        var event = try await fixture.cached(in: fixture.home)
        event.recurrenceRule = nil
        let moved = try await fixture.move(event, from: fixture.home, to: fixture.primary)
        #expect(await fixture.dav.resources.isEmpty)
        #expect(await fixture.google.calendars["primary"]?[moved.providerItemKey]?["recurrence"] == nil)
        #expect(try await fixture.cachedEvents(in: fixture.home).isEmpty)
    }

    @Test("a Google series with more than Brev reads stays in its account", arguments: [
        "exception", "deleted", "colorId", "attendees", "conferenceData", "RDATE",
    ], [false, true])
    func lossyFromGoogle(extra: String, toCalDAV: Bool) async throws {
        var series = Self.googleSeries
        switch extra {
        case "colorId": series[extra] = "7"
        case "attendees": series[extra] = [["email": "kari@example.com"]]
        case "conferenceData": series[extra] = ["conferenceId": "abc"]
        case "RDATE": series["recurrence"] = ["RRULE:FREQ=WEEKLY", "RDATE:20261119T170000Z"]
        default: break
        }
        let fixture = try await Fixture(google: [series])
        // Too far from today for the cache.
        if extra == "exception" { await fixture.google.save(Self.googleException, in: "primary") }
        if extra == "deleted" { await fixture.google.save(Self.googleDeleted, in: "primary") }
        let event = try await fixture.cached(in: fixture.primary)
        let isAboutDates = ["exception", "deleted"].contains(extra)
        await #expect(throws: isAboutDates
            ? PIMEventWriteService.WriteError.moveLosesOccurrences : .moveLosesDetails) {
            try await fixture.move(event, from: fixture.primary, to: toCalDAV ? fixture.home : fixture.otherPrimary)
        }
        #expect(await fixture.google.changes.isEmpty)
        #expect(await fixture.dav.bodies.isEmpty)
        #expect(try await fixture.cachedEvents(in: fixture.primary).count == 1)
    }

    @Test("a plain Google series can move to another account", arguments: [false, true])
    func plainFromGoogle(toCalDAV: Bool) async throws {
        let fixture = try await Fixture(google: [Self.googleSeries])
        let event = try await fixture.cached(in: fixture.primary)
        let moved = try await fixture.move(
            event, from: fixture.primary, to: toCalDAV ? fixture.home : fixture.otherPrimary
        )
        #expect(moved.recurrenceDescriptor?.rrules == ["FREQ=WEEKLY"])
        #expect(await fixture.google.calendars["primary"]?.isEmpty == true)
        if toCalDAV {
            #expect(try await fixture.lastBody().contains("DTSTART;TZID=Europe/Oslo:20261103T180000"))
        } else {
            #expect(await fixture.google.titles(in: "other@example.com").values.sorted() == ["Choir"])
            let copy = await fixture.google.calendars["other@example.com"]?.values.first
            #expect((copy?["reminders"] as? [String: Any])?["useDefault"] as? Bool == true)
        }
    }

    @Test("a single event can still move to Google, and asks for a new video call")
    func singleToGoogle() async throws {
        var lines = Self.plain.filter { !$0.hasPrefix("RRULE") && !$0.hasPrefix("EXDATE") }
        lines.insert("CONFERENCE;VALUE=URI:https://meet.google.com/old", at: 8)
        let fixture = try await Fixture(dav: lines)
        let event = try await fixture.cached(in: fixture.home)
        #expect(event.conference?.joinURL == "https://meet.google.com/old")
        let moved = try await fixture.move(event, from: fixture.home, to: fixture.primary)
        #expect(await fixture.dav.resources.isEmpty)
        let sent = await fixture.google.calendars["primary"]?[moved.providerItemKey]
        #expect((sent?["conferenceData"] as? [String: Any])?["createRequest"] != nil)
    }

    // MARK: - Single dates that a save undoes

    /// What the user changes in a series before saving it.
    enum Edit: CaseIterable {
        case title, start, end, zone, repeatOff

        func apply(to event: inout PIMEvent) {
            switch self {
            case .title: event.summary = "Rehearsal"
            case .start: (event.start, event.end) = (event.start?.addingTimeInterval(3600), event.end?.addingTimeInterval(3600))
            case .end: event.end = event.end?.addingTimeInterval(3600)
            case .zone: event.timeZoneIdentifier = "Europe/London"
            case .repeatOff: (event.recurrenceRule, event.start) = (nil, event.start?.addingTimeInterval(3600))
            }
        }
    }

    /// The choir sings on Tuesdays. The date with cake is November 10, and November 24 is deleted.
    private static func tuesday(_ day: Int) -> Date {
        Date(timeIntervalSince1970: 1_793_725_200 + Double(day - 3) * 86400) // 2026-11-03T17:00:00Z
    }

    @Test("a save of a whole Google series undoes single dates only with a new time", arguments: Edit.allCases, [
        [], [googleException], [googleDeleted],
    ])
    func undoneInGoogle(edit: Edit, dates: [[String: any Sendable]]) async throws {
        let fixture = try await Fixture(google: [Self.googleSeries] + dates)
        let isUndone = !dates.isEmpty && [.start, .end, .zone].contains(edit)
        #expect(try await fixture.undoesSingleDates(edit, in: fixture.primary) == isUndone)
        // Dates far from today are not in the cache.
        let series = try await fixture.cached(in: fixture.primary)
        try await fixture.store.saveEvents([series], for: fixture.googleAccount.id, collectionID: fixture.primary.id)
        #expect(try await fixture.undoesSingleDates(edit, in: fixture.primary) == isUndone)
        await fixture.google.goOffline(true)
        #expect(try await !fixture.undoesSingleDates(edit, in: fixture.primary))
        #expect(await fixture.google.changes.isEmpty)
    }

    @Test("Google can hold up a save only for a while", arguments: [false, true])
    func slowGoogle(hasToken: Bool) async throws {
        let fixture = try await Fixture(google: [Self.googleSeries, Self.googleException], answerLimit: .milliseconds(50))
        let series = try await fixture.cached(in: fixture.primary)
        try await fixture.store.saveEvents([series], for: fixture.googleAccount.id, collectionID: fixture.primary.id)
        let gate = hasToken ? fixture.googleGate : fixture.tokenGate
        await gate.close()
        let check = Task { try await fixture.undoesSingleDates(.start, in: fixture.primary) }
        try await gate.waitForVisitor()
        #expect(try await !check.value)
        await gate.open()
    }

    @Test("a new Google series from a later date undoes the single dates after it", arguments: [Edit.title, .start, .repeatOff], [
        (10, true), (17, true), (24, true), (31, false)
    ])
    func undoneFromDateInGoogle(edit: Edit, split: (day: Int, isUndone: Bool)) async throws {
        let fixture = try await Fixture(google: [Self.googleSeries, Self.googleException, Self.googleDeleted])
        let isUndone = split.isUndone && edit != .repeatOff
        #expect(try await fixture.undoesSingleDates(edit, from: Self.tuesday(split.day), in: fixture.primary) == isUndone)
        let series = try await fixture.cached(in: fixture.primary)
        try await fixture.store.saveEvents([series], for: fixture.googleAccount.id, collectionID: fixture.primary.id)
        #expect(try await fixture.undoesSingleDates(edit, from: Self.tuesday(split.day), in: fixture.primary) == isUndone)
    }

    @Test("a CalDAV object keeps its single dates, and a new series only the excluded ones with the same time", arguments: [
        // A changed date on November 10.
        (choir.filter { !$0.hasPrefix("RDATE") && !$0.hasPrefix("EXDATE") }, Edit.start, nil, false),
        (choir.filter { !$0.hasPrefix("RDATE") && !$0.hasPrefix("EXDATE") }, .title, 10, true),
        (choir.filter { !$0.hasPrefix("RDATE") && !$0.hasPrefix("EXDATE") }, .repeatOff, 10, false),
        (choir.filter { !$0.hasPrefix("RDATE") && !$0.hasPrefix("EXDATE") }, .start, 17, false),
        // An excluded date on November 17.
        (plain, .start, nil, false),
        (plain, .title, 10, false),
        (plain, .end, 10, false),
        (plain, .start, 10, true),
        (plain, .zone, 10, true),
        (plain, .start, 24, false),
        (plain.filter { !$0.hasPrefix("EXDATE") }, .start, 10, false),
    ] as [([String], Edit, Int?, Bool)])
    func undoneInCalDAV(lines: [String], edit: Edit, split: Int?, isUndone: Bool) async throws {
        let fixture = try await Fixture(dav: lines)
        #expect(try await fixture.undoesSingleDates(edit, from: split.map(Self.tuesday), in: fixture.home) == isUndone)
        #expect(await fixture.dav.bodies.isEmpty)
    }

    // MARK: - Google records

    private static let googleSeries: [String: any Sendable] = [
        "kind": "calendar#event", "id": "g1", "status": "confirmed", "iCalUID": "g1@google.com", "sequence": 0,
        "summary": "Choir", "eventType": "default",
        "creator": ["email": "me@example.com", "self": true] as [String: any Sendable],
        "organizer": ["email": "me@example.com", "self": true] as [String: any Sendable],
        "start": ["dateTime": "2026-11-03T18:00:00+01:00", "timeZone": "Europe/Oslo"],
        "end": ["dateTime": "2026-11-03T20:00:00+01:00", "timeZone": "Europe/Oslo"],
        "recurrence": ["RRULE:FREQ=WEEKLY"],
        "reminders": ["useDefault": true],
    ]

    private static let googleException: [String: any Sendable] = [
        "id": "g1_20261110T170000Z", "status": "confirmed", "iCalUID": "g1@google.com", "recurringEventId": "g1",
        "summary": "Choir with cake",
        "originalStartTime": ["dateTime": "2026-11-10T18:00:00+01:00", "timeZone": "Europe/Oslo"],
        "start": ["dateTime": "2026-11-10T19:00:00+01:00", "timeZone": "Europe/Oslo"],
        "end": ["dateTime": "2026-11-10T21:00:00+01:00", "timeZone": "Europe/Oslo"],
    ]

    /// Google keeps an occurrence that was deleted as a record of its own.
    private static let googleDeleted: [String: any Sendable] = [
        "id": "g1_20261124T170000Z", "status": "cancelled", "iCalUID": "g1@google.com", "recurringEventId": "g1",
        "originalStartTime": ["dateTime": "2026-11-24T18:00:00+01:00", "timeZone": "Europe/Oslo"],
    ]

    /// The calendars of Google accounts, by calendar and event ID.
    private actor GoogleServer: PIMDAVTransport {
        private(set) var calendars: [String: [String: [String: any Sendable]]] = [:]
        /// Every request that changed something, in order.
        private(set) var changes: [String] = []
        private var revision = 0
        private var offline = false
        private var refusals: [String: ServerRefusal] = [:]
        private var droppedAction: String?

        func goOffline(_ value: Bool) { offline = value }
        /// Refuses the next request whose path ends with `action`.
        func refuse(_ action: String, _ refusal: ServerRefusal) { refusals[action] = refusal }
        /// Carries out the next request whose path ends with `action`, and loses the answer.
        func dropResponse(to action: String) { droppedAction = action }

        func save(_ event: [String: any Sendable], in calendar: String) {
            guard let id = event["id"] as? String else { return }
            revision += 1
            calendars[calendar, default: [:]][id] = event.merging(["etag": "\"r\(revision)\""]) { $1 }
        }

        func titles(in calendar: String) -> [String: String] {
            (calendars[calendar] ?? [:]).mapValues { $0["summary"] as? String ?? "" }
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if offline { throw URLError(.notConnectedToInternet) }
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let path = components.path.components(separatedBy: "/").dropFirst(4).map(\.self) // /calendar/v3/calendars
            let action = path.last ?? ""
            if let refusal = refusals.removeValue(forKey: action) { return refusal.answer(to: request) }
            func query(_ name: String) -> String? { components.queryItems?.first { $0.name == name }?.value }
            let (status, object) = answer(request, calendar: path[0], id: path.count > 2 ? path[2] : nil,
                                          moves: path.count > 3 && action == "move", query: query)
            if droppedAction == action {
                droppedAction = nil
                throw URLError(.timedOut)
            }
            return try (JSONSerialization.data(withJSONObject: object), HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
            )!)
        }

        private func answer(
            _ request: URLRequest, calendar: String, id: String?, moves: Bool, query: (String) -> String?
        ) -> (Int, [String: any Sendable]) {
            let json = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }
            let body = json as? [String: any Sendable] ?? [:]
            let events = calendars[calendar] ?? [:]
            guard let id else {
                guard request.httpMethod == "POST" else {
                    // Without a filter, this is the listing of a sync.
                    let items = events.values.filter { event in
                        query("iCalUID").map { event["iCalUID"] as? String == $0 } ?? true
                    }
                    return (200, ["items": items.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }])
                }
                if events.values.contains(where: { $0["iCalUID"] as? String == body["iCalUID"] as? String }) {
                    return (409, [:])
                }
                let new = "new\(revision)"
                changes.append("POST \(calendar)")
                save(body.merging(["id": new]) { $1 }, in: calendar)
                return (200, calendars[calendar]?[new] ?? [:])
            }
            guard let event = events[id] else { return (404, [:]) }
            if let match = request.value(forHTTPHeaderField: "If-Match"), match != event["etag"] as? String {
                return (412, [:])
            }
            if moves {
                guard let target = query("destination"), event["recurringEventId"] == nil else { return (400, [:]) }
                changes.append("MOVE \(calendar)/\(id) to \(target)")
                for (key, record) in events where key == id || record["recurringEventId"] as? String == id {
                    calendars[calendar]?[key] = nil
                    save(record, in: target)
                }
                return (200, calendars[target]?[id] ?? [:])
            }
            switch request.httpMethod {
            case "PATCH":
                changes.append("PATCH \(calendar)/\(id)")
                save(event.merging(body) { $1 }, in: calendar)
                return (200, calendars[calendar]?[id] ?? [:])
            case "DELETE":
                changes.append("DELETE \(calendar)/\(id)")
                for (key, record) in events where key == id || record["recurringEventId"] as? String == id {
                    calendars[calendar]?[key] = nil
                }
                return (204, [:])
            default:
                return (200, event)
            }
        }
    }

    // MARK: - Fixture

    /// Holds everyone who passes while it is closed, also when they are cancelled.
    private actor Gate {
        private var isClosed = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func close() { isClosed = true }

        func open() {
            isClosed = false
            held.forEach { $0.resume() }
            held = []
        }

        func pass() async {
            if isClosed { await withCheckedContinuation { held.append($0) } }
        }

        func waitForVisitor() async throws {
            while held.isEmpty {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    private struct Fixture {
        let dav = DAVMemoryServer()
        let google = GoogleServer()
        let tokenGate = Gate()
        let googleGate = Gate()
        let queue = PIMOfflineWriteQueue.inMemory()
        let store: JSONPIMEventStore
        let service: PIMEventWriteService
        let account = Self.source("dav", .calDAV)
        let otherAccount = Self.source("dav2", .calDAV)
        let googleAccount = Self.source("google", .google)
        let otherGoogleAccount = Self.source("google2", .google)

        var home: PIMCollection { collection("home", in: account) }
        var work: PIMCollection { collection("work", in: account) }
        var shared: PIMCollection { collection("shared", in: otherAccount) }
        var primary: PIMCollection { collection("primary", in: googleAccount) }
        var team: PIMCollection { collection("team@group.calendar.google.com", in: googleAccount) }
        var otherPrimary: PIMCollection { collection("other@example.com", in: otherGoogleAccount) }
        private var href: String { home.providerKey + "stored-elsewhere.ics" }

        init(dav lines: [String]) async throws {
            try await self.init()
            try await serverChanged(lines)
        }

        init(google events: [[String: any Sendable]], answerLimit: Duration = .seconds(10)) async throws {
            try await self.init(answerLimit: answerLimit)
            for event in events {
                await google.save(event, in: "primary")
            }
            let synced = try await GoogleCalendarEventSync(transport: google).syncCollection(
                primary, source: googleAccount, cursorToken: nil, windowStart: .distantPast, windowEnd: .distantFuture,
                accessToken: "synthetic"
            )
            try await store.saveEvents(synced.events, for: googleAccount.id, collectionID: primary.id)
        }

        private init(answerLimit: Duration = .seconds(10)) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let localData = FilePIMSourceLocalDataStore(rootURL: root)
            store = JSONPIMEventStore(localDataStore: localData)
            let sources = JSONPIMSourceStore(fileURL: root.appendingPathComponent("sources.json"))
            for source in [account, otherAccount, googleAccount, otherGoogleAccount] {
                try await sources.save(source)
            }
            let (dav, google, tokenGate, googleGate) = (dav, google, tokenGate, googleGate)
            service = PIMEventWriteService(
                coordinator: PIMSourceCoordinator(
                    store: sources, credentials: SyntheticDAVCredentials(), localData: localData
                ),
                collectionStore: JSONPIMCollectionStore(localDataStore: localData),
                eventStore: store,
                credentials: SyntheticDAVCredentials(),
                googleWriter: GoogleCalendarEventWriter(transport: { request in
                    await googleGate.pass()
                    return try await google.send(request)
                }),
                davWriter: PIMDAVEventWriter(transport: { request in
                    // The calendar "alias" is another address of "home", where every object has one name.
                    var request = request
                    if request.url!.absoluteString.contains("/alias/") {
                        request.url = URL(string: "https://dav.example.com/calendars/home/stored-elsewhere.ics")
                    }
                    return try await dav.send(request)
                }),
                offlineQueue: queue,
                googleAccessToken: { _ in
                    await tokenGate.pass()
                    return "synthetic"
                },
                now: { PIMEventMoveTests.now },
                answerLimit: answerLimit
            )
        }

        private static func source(_ id: String, _ provider: PIMSourceProvider) -> PIMSource {
            PIMSource(
                id: id, kind: .calendar, provider: provider, linkedAccountID: id, displayName: id,
                credentialAccount: id, enabledCapabilities: [.read, .write], status: .ready
            )
        }

        func collection(_ name: String, in source: PIMSource) -> PIMCollection {
            let key = source.provider == .google ? name : "https://dav.example.com/calendars/\(name)/"
            return PIMCollection(
                id: PIMCollection.makeID(sourceID: source.id, providerKey: key),
                sourceID: source.id, kind: .calendar, displayName: name, providerKey: key
            )
        }

        func move(_ event: PIMEvent, from origin: PIMCollection, to target: PIMCollection) async throws -> PIMEvent {
            func source(of collection: PIMCollection) throws -> PIMSource {
                try #require([account, otherAccount, googleAccount, otherGoogleAccount].first {
                    $0.id == collection.sourceID
                })
            }
            return try await service.move(
                event, from: origin, source: source(of: origin), to: target, targetSource: source(of: target)
            )
        }

        /// Whether saving the edited series puts single dates back to match it.
        func undoesSingleDates(_ edit: Edit, from split: Date? = nil, in collection: PIMCollection) async throws -> Bool {
            var event = try await cached(in: collection)
            edit.apply(to: &event)
            return await service.undoesSingleDates(
                saving: event, from: split, in: collection, source: collection.sourceID == account.id ? account : googleAccount
            )
        }

        /// Another client saves the event at home, and Brev syncs it.
        func serverChanged(_ lines: [String], sync: Bool = true) async throws {
            let etag = await dav.store(lines.joined(separator: "\r\n") + "\r\n", at: href)
            guard sync else { return }
            // XML drops the CR of each line on the way through a sync.
            let records = PIMEventWriteService.mapDAVCalendarData(
                lines.joined(separator: "\n"), href: href, etag: etag, collection: home, source: account, syncedAt: now
            )
            try await store.saveEvents(records, for: account.id, collectionID: home.id)
        }

        func cachedEvents(in collection: PIMCollection) async throws -> [PIMEvent] {
            try await store.events(for: collection.sourceID, collectionID: collection.id)
        }

        /// The event itself, not one of its changed occurrences.
        func cached(in collection: PIMCollection) async throws -> PIMEvent {
            try #require(await cachedEvents(in: collection).first { $0.recurrenceID == nil })
        }

        func titles(in collection: PIMCollection) async throws -> [String?] {
            try await cachedEvents(in: collection).map(\.summary)
        }

        func lastBody() async throws -> [String] {
            try #require(await dav.bodies.last).components(separatedBy: "\r\n").dropLast()
        }

        /// The original is on the server and in the cache as before, and nothing else was sent.
        func expectUntouched(_ lines: [String], titles expected: [String]) async throws {
            #expect(await dav.resources.keys.map(\.self) == [href])
            #expect(await dav.resources[href]?.body == lines.joined(separator: "\r\n") + "\r\n")
            #expect(await dav.bodies.isEmpty)
            #expect(try await titles(in: home) == expected)
            #expect(try await queue.allPendingWrites().isEmpty)
        }
    }
}

private let now = Date(timeIntervalSince1970: 1_792_500_000)
