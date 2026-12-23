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

/// Edits to a Google contact against a server with the rules that Google documents, in an account
/// that uses Norwegian.
@Suite("Google contact edits")
struct GoogleContactEditTests {
    private typealias Fixture = PIMContactPhotoTests.Fixture

    private static let myContacts = "contactGroups/myContacts"
    private static let friends = "contactGroups/f1"
    private static let family = "contactGroups/f2"

    /// A contact with the types that Google translates and with some that the user has written.
    private static let labels = #"""
    {"emailAddresses":[{"value":"kari@example.org","type":"work"},{"value":"kari2@example.org","type":"Hytta"}],
     "phoneNumbers":[{"value":"+47 555 0100","type":"homeFax"},{"value":"+47 555 0101"}],
     "addresses":[{"streetAddress":"Storgata 1","city":"Oslo","type":"home"}],
     "urls":[{"value":"https://kari.example.org","type":"homePage"}],
     "events":[{"date":{"month":6,"day":1},"type":"other"},{"date":{"month":7,"day":2},"type":"Navnedag"}]}
    """#
    private static let labelledFields = ["emailAddresses", "phoneNumbers", "addresses", "urls", "events"]

    private static func types(_ server: PIMContactPhotoTests.PeopleServer) async -> [[String]] {
        var types: [[String]] = []
        for field in labelledFields {
            await types.append(server.types(field))
        }
        return types
    }

    @Test("an edit sends the labels the user left alone as Google has them")
    func unchangedLabels() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }
        try await fixture.server.changeFields(Self.labels)
        try await fixture.sync()
        let before = await Self.types(fixture.server)

        try await fixture.edit {
            $0.note = "Met in Oslo"
            $0.emails[0].value = "new@example.org"
        }

        #expect(await fixture.server.note == "Met in Oslo")
        #expect(await Self.types(fixture.server) == before)
        #expect(before.first == ["work", "Hytta"])
    }

    @Test("an edit sends a label the user changed")
    func changedLabels() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }
        try await fixture.server.changeFields(Self.labels)
        try await fixture.sync()

        try await fixture.edit {
            $0.emails[0].label = "home"
            $0.phones.append(PIMContactField(label: "mobile", value: "+47 555 0102"))
            $0.dates[1].label = "Bryllupsdag"
        }

        #expect(await fixture.server.types("emailAddresses") == ["home", "Hytta"])
        #expect(await fixture.server.types("phoneNumbers") == ["homeFax", "mobile"])
        #expect(await fixture.server.types("events") == ["other", "Bryllupsdag"])
    }

    @Test("an edit leaves the groups of a contact alone", arguments: [[myContacts], [myContacts, friends], [friends]])
    func unchangedGroups(groups: [String]) async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }
        try await fixture.setGroups(groups)

        try await fixture.edit { $0.note = "Met in Oslo" }

        #expect(await fixture.server.note == "Met in Oslo")
        #expect(await fixture.server.groups() == groups)
        #expect(await !fixture.server.updatedFields.contains("memberships"))
    }

    @Test("changing the group of a contact sends its new groups and keeps it in My Contacts")
    func changedGroup() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }
        try await fixture.setGroups([Self.myContacts, Self.friends])

        try await fixture.edit { $0.groupKeys = [Self.myContacts, Self.family] }

        #expect(await fixture.server.groups() == [Self.myContacts, Self.family])

        // Brev has not synced since, so the cache must know what Google has now.
        try await fixture.edit { $0.groupKeys = [Self.myContacts, Self.friends] }
        #expect(await fixture.server.groups() == [Self.myContacts, Self.friends])
    }

    @Test("a contact that leaves its last group goes to My Contacts")
    func removedLastGroup() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }
        try await fixture.setGroups([Self.friends])

        try await fixture.edit { $0.groupKeys = [] }
        #expect(await fixture.server.groups() == [Self.myContacts])

        try await fixture.edit { $0.groupKeys.append(Self.family) }
        #expect(await fixture.server.groups() == [Self.myContacts, Self.family])
    }

    @Test("a group that was added and removed without a connection does not stay on the contact")
    func changedGroupsOffline() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }

        await fixture.server.goOffline(true)
        try await fixture.edit { $0.groupKeys.append(Self.friends) }
        try await fixture.edit { $0.groupKeys = [Self.myContacts] }
        await fixture.server.goOffline(false)
        #expect(await fixture.replay() == PIMOfflineWriteReplaySummary(succeededCount: 2))
        #expect(await fixture.server.groups() == [Self.myContacts])
        try await fixture.expectNothingWaiting()
    }

    @Test("an edit sends the groups that still wait from an earlier one", arguments: [false, true])
    func waitingGroups(isRefused: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }
        await fixture.server.failNextEdit(.refused(503))
        try await fixture.edit { $0.groupKeys.append(Self.friends) }
        if isRefused {
            await fixture.server.failNextEdit(.refused(400))
            #expect(await fixture.replay().conflictCount == 1)
        }

        try await fixture.edit { $0.note = "Met in Oslo" }
        #expect(await fixture.server.groups() == [Self.myContacts, Self.friends])

        _ = await fixture.replay()
        #expect(try await fixture.queue.allConflicts().count == 1)
        try await fixture.discardConflicts()
        #expect(await fixture.server.note == "Met in Oslo")
        #expect(await fixture.server.groups() == [Self.myContacts, Self.friends])
        #expect(try await fixture.cached().groupKeys == [Self.myContacts, Self.friends])
    }

    @Test("a group can be removed again while the edit that added it still waits")
    func removedWaitingGroup() async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }
        await fixture.server.failNextEdit(.refused(503))
        try await fixture.edit { $0.groupKeys.append(Self.friends) }

        try await fixture.edit { $0.note = "Met in Oslo" }
        #expect(await fixture.server.updatedFields.contains("memberships"))
        // Google has the group now, whatever the waiting edit says.
        try await fixture.edit { $0.note = "Met in Bergen" }
        #expect(await !fixture.server.updatedFields.contains("memberships"))

        try await fixture.edit { $0.groupKeys = [Self.myContacts] }
        #expect(await fixture.server.groups() == [Self.myContacts])
    }

    @Test("a group on a contact that Brev has just created keeps it in My Contacts", arguments: [true, false])
    func groupOnNewContact(isOnline: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.removeFiles() }
        await fixture.server.goOffline(!isOnline)
        let created = try await fixture.createContact(photo: nil)
        try await fixture.edit(created.providerItemKey) { $0.groupKeys.append(Self.friends) }
        await fixture.server.goOffline(false)
        _ = await fixture.replay()

        #expect(await Set(fixture.server.groups(of: "people/k-3")) == [Self.myContacts, Self.friends])
        try await fixture.expectNothingWaiting()
    }
}
