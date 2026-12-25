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
import BrevCalendar
@testable import BrevMail
import Foundation
import Testing

/// Compose autocomplete over the shared PIM contact cache (#10):
/// every contacts source is searched, and results carry the source's
/// display name for provenance.
@Suite("PIMContactLookupAdapter")
struct PIMContactLookupAdapterTests {
    private actor SourceStore: PIMSourceStore {
        var records: [PIMSource] = []

        func allSources() async throws -> [PIMSource] { records }

        func save(_ source: PIMSource) async throws {
            records.append(source)
        }

        func deleteSource(id: PIMSource.ID) async throws {}
    }

    private actor CredentialStore: CalDAVCredentialStore {
        func credential(for account: String) async throws -> CalDAVCredential? {
            nil
        }

        func setCredential(
            _ credential: CalDAVCredential,
            for account: String
        ) async throws {}

        func deleteCredential(for account: String) async throws {}
    }

    private actor LocalDataStore: PIMSourceLocalDataStore {
        func deleteSyncAndDraftData(for sourceID: PIMSource.ID) async throws {}
        func deleteCachedContent(for sourceID: PIMSource.ID) async throws {}
        func markCacheDisconnected(for sourceID: PIMSource.ID) async throws {}
    }

    private actor CollectionStore: PIMCollectionStore {
        func collections(
            for sourceID: PIMSource.ID
        ) async throws -> [PIMCollection] { [] }

        func saveCollections(
            _ collections: [PIMCollection],
            for sourceID: PIMSource.ID
        ) async throws {}

        func deleteCollections(for sourceID: PIMSource.ID) async throws {}
    }

    private actor ContactStore: PIMContactStore {
        var records: [PIMSource.ID: [PIMContact]] = [:]

        func contacts(
            for sourceID: PIMSource.ID
        ) async throws -> [PIMContact] {
            records[sourceID] ?? []
        }

        func saveContacts(
            _ contacts: [PIMContact],
            for sourceID: PIMSource.ID
        ) async throws {
            records[sourceID] = contacts
        }

        func deleteContacts(for sourceID: PIMSource.ID) async throws {
            records[sourceID] = nil
        }
    }

    private actor CursorStore: PIMContactSyncCursorStore {
        func cursor(
            for sourceID: PIMSource.ID,
            scope: String
        ) async throws -> PIMContactSyncCursor? { nil }

        func saveCursor(
            _ cursor: PIMContactSyncCursor,
            for sourceID: PIMSource.ID
        ) async throws {}

        func deleteCursor(
            for sourceID: PIMSource.ID,
            scope: String
        ) async throws {}
    }

    private actor InMemoryTokenStore: TokenStore {
        func token(for accountID: String) -> Token? { nil }
        func setToken(_ token: Token, for accountID: String) {}
        func clearToken(for accountID: String) {}
    }

    private static let mailSourceID = MailSourceID(
        accountID: "acct-1",
        mailboxID: "acct-1"
    )

    private func source(id: String, name: String) -> PIMSource {
        PIMSource(
            id: id,
            kind: .contacts,
            provider: .google,
            displayName: name,
            status: .ready
        )
    }

    private func contact(
        sourceID: String,
        key: String,
        name: String,
        emails: [String]
    ) -> PIMContact {
        PIMContact(
            id: PIMContact.makeID(sourceID: sourceID, providerItemKey: key),
            sourceID: sourceID,
            providerItemKey: key,
            displayName: name,
            emails: emails.map { PIMContactField(value: $0) }
        )
    }

    private func makeServices(
        sources: [PIMSource],
        contacts: [PIMSource.ID: [PIMContact]]
    ) async throws -> (coordinator: PIMSourceCoordinator, syncService: PIMContactSyncService) {
        let sourceStore = SourceStore()
        for source in sources {
            try await sourceStore.save(source)
        }
        let coordinator = PIMSourceCoordinator(
            store: sourceStore,
            credentials: CredentialStore(),
            localData: LocalDataStore()
        )
        let contactStore = ContactStore()
        for (sourceID, list) in contacts {
            try await contactStore.saveContacts(list, for: sourceID)
        }
        let syncService = PIMContactSyncService(
            coordinator: coordinator,
            collectionStore: CollectionStore(),
            contactStore: contactStore,
            cursorStore: CursorStore(),
            credentials: CredentialStore()
        )
        return (coordinator, syncService)
    }

    private func makeAdapter(
        sources: [PIMSource],
        contacts: [PIMSource.ID: [PIMContact]]
    ) async throws -> PIMContactLookupAdapter {
        let services = try await makeServices(sources: sources, contacts: contacts)
        return PIMContactLookupAdapter(
            coordinator: services.coordinator,
            syncService: services.syncService
        )
    }

    @Test("a restored IMAP account searches the shared contact cache")
    @MainActor
    func restoredIMAPAccountSearchesTheCache() async throws {
        let services = try await makeServices(
            sources: [source(id: "g1", name: "Google Contacts")],
            contacts: ["g1": [contact(sourceID: "g1", key: "a", name: "Ada", emails: ["ada@example.org"])]]
        )
        let account = BrevAccount(
            id: Self.mailSourceID.accountID, displayName: "User", emailAddress: "me@example.org"
        )
        let backend = IMAPSMTPBackend(
            account: account,
            configuration: IMAPAccountConfiguration(
                accountID: account.id,
                emailAddress: account.emailAddress,
                displayName: account.displayName,
                incoming: MailServerSettings(
                    kind: .imap, host: "imap.example.org", port: 993, tlsMode: .implicit, authentication: .password
                ),
                outgoing: MailServerSettings(
                    kind: .smtp, host: "smtp.example.org", port: 465, tlsMode: .implicit, authentication: .password
                ),
                credentialID: account.id
            ),
            credential: MailAccountCredential(
                incomingUsername: account.emailAddress,
                outgoingUsername: account.emailAddress,
                secret: "unused",
                authentication: .password
            ),
            listFolders: { _, _ in [] }
        )
        let session = AppSession(
            accountStore: InMemoryAccountStore(accounts: [account], current: account),
            tokenStore: InMemoryTokenStore(),
            restoreCoordinator: { _ in AppSession.LoginResult(backend: backend, account: account) },
            pimSourceCoordinator: services.coordinator,
            pimContactSyncService: services.syncService
        )

        await session.restoreAllAccounts()

        let provider = try #require(backend.contactLookupProvider)
        let matches = try await provider.contacts(
            matching: ContactLookupQuery(text: "Ada", sourceID: Self.mailSourceID)
        )
        #expect(matches.map(\.email) == ["ada@example.org"])
    }

    @Test("compose finds a local contact for a Gmail account, and none in the demo")
    func composeSuggestions() async throws {
        let adapter = try await makeAdapter(
            sources: [source(id: "g1", name: "Google Contacts")],
            contacts: ["g1": [contact(sourceID: "g1", key: "a", name: "Ada", emails: ["ada@example.org"])]]
        )
        func backend(_ identifier: String) -> BoundedHeaderTrackingBackend {
            let account = BrevAccount(id: Self.mailSourceID.accountID, displayName: "User",
                                      emailAddress: "me@example.org", backendIdentifier: identifier)
            return BoundedHeaderTrackingBackend(account: account, headersByFolderID: [:])
        }
        #expect(ComposeRecipientAutocomplete
            .contactLookup(backend: backend(BrevAccount.demoBackendIdentifier), session: adapter) == nil)
        let provider = try #require(ComposeRecipientAutocomplete.contactLookup(
            backend: backend(BrevAccount.gmailAPIBackendIdentifier), session: adapter
        ))
        let matches = try await provider.contacts(matching: ContactLookupQuery(
            text: "Ada",
            sourceID: Self.mailSourceID,
            limit: 8
        ))
        #expect(matches.map(\.email) == ["ada@example.org"])
    }

    @Test("matches across every contacts source carry the source name")
    func matchesAcrossSources() async throws {
        let adapter = try await makeAdapter(
            sources: [
                source(id: "g1", name: "Google Contacts"),
                source(id: "d1", name: "CardDAV Book")
            ],
            contacts: [
                "g1": [
                    contact(
                        sourceID: "g1",
                        key: "people/c1",
                        name: "Ada Lovelace",
                        emails: ["ada@example.org"]
                    )
                ],
                "d1": [
                    contact(
                        sourceID: "d1",
                        key: "/book/ada.vcf",
                        name: "Ada L.",
                        emails: ["ada@work.example"]
                    )
                ]
            ]
        )
        let results = try await adapter.contacts(
            matching: ContactLookupQuery(
                text: "ada",
                sourceID: Self.mailSourceID
            )
        )
        #expect(results.count == 2)
        #expect(
            Set(results.map(\.sourceLabel))
                == ["Google Contacts", "CardDAV Book"]
        )
        #expect(
            Set(results.map(\.email))
                == ["ada@example.org", "ada@work.example"]
        )
    }

    @Test("a source with no contacts kind is skipped")
    func skipsNonContactsSources() async throws {
        let calendarSource = PIMSource(
            id: "cal1",
            kind: .calendar,
            provider: .calDAV,
            displayName: "Cal",
            status: .ready
        )
        let adapter = try await makeAdapter(
            sources: [calendarSource],
            contacts: [:]
        )
        let results = try await adapter.contacts(
            matching: ContactLookupQuery(
                text: "ada",
                sourceID: Self.mailSourceID
            )
        )
        #expect(results.isEmpty)
    }
}
