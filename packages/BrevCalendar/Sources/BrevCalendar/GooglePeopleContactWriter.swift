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

import Foundation

/// Writes contacts to Google via the People API (ADR-0072 #9).
///
/// createContact / updateContact / deleteContact plus the contacts
/// photo endpoints — sync stays with GooglePeopleContactSync. Every
/// call needs the `contacts` scope the write-enablement flow grants; a
/// missing grant surfaces as authenticationRequired rather than a
/// silent failure. updateContact carries the cached etag in the body
/// plus an `updatePersonFields` mask listing exactly the fields Brev
/// owns, so provider fields the model does not read are preserved
/// server-side. Photo bytes never ride updatePersonFields —
/// updateContactPhoto/deleteContactPhoto handle them. Group membership
/// is written through the memberships field when the user changed it —
/// the contactGroups resource is untouched.
public struct GooglePeopleContactWriter: Sendable {
    /// Errors surfaced by the Google write path.
    public enum WriteError: Error, Sendable, Hashable, LocalizedError {
        /// The credential was rejected or lacks the write scope.
        case authenticationRequired
        /// The contact changed remotely since the cached copy — the
        /// caller reloads and re-asks rather than overwriting.
        case conflict
        /// The provider answered with a status or body Brev cannot use.
        case invalidResponse
        /// The server could not be reached, so nothing was sent.
        case transportFailed

        public var errorDescription: String? {
            switch self {
            case .authenticationRequired:
                String(
                    localized:
                    "Brev no longer has permission to change your Google contacts. Connect the account again in Settings → Accounts.",
                    bundle: .module
                )
            case .conflict:
                String(
                    localized:
                    "This contact changed on the server. Sync, then try again.",
                    bundle: .module
                )
            case .invalidResponse:
                String(
                    localized:
                    "Google Contacts sent an answer Brev couldn't use.",
                    bundle: .module
                )
            case .transportFailed:
                String(
                    localized:
                    "Brev couldn't reach Google Contacts. Check the connection and try again.",
                    bundle: .module
                )
            }
        }
    }

    /// Outcome of a successful write — the provider's resourceName and
    /// new etag.
    public struct WriteResult: Sendable, Hashable {
        public let resourceName: String
        public let etag: String?

        public init(resourceName: String, etag: String?) {
            self.resourceName = resourceName
            self.etag = etag
        }
    }

    /// The transport seam — tests inject a stubbed sender.
    public typealias Transport =
        @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private static let baseURL = "https://people.googleapis.com/v1"

    /// Fields Brev owns on a Person — the update mask and the create
    /// body both draw from this list so a write never claims a field
    /// the model does not read.
    private static let writableFields = [
        "names", "nicknames", "emailAddresses", "phoneNumbers",
        "organizations", "addresses", "biographies", "memberships",
        "birthdays", "events", "urls",
    ]

    private let transport: Transport

    public init(
        transport: @escaping Transport = { request in
            let (data, response) = try await URLSession.shared.data(
                for: request
            )
            guard let http = response as? HTTPURLResponse else {
                throw WriteError.invalidResponse
            }
            return (data, http)
        }
    ) {
        self.transport = transport
    }

    // MARK: - Writes

    /// Creates a contact in the user's people container. Returns the
    /// provider's resourceName and etag.
    public func create(
        _ contact: PIMContact,
        accessToken: String
    ) async throws -> WriteResult {
        let url = URL(string: Self.baseURL + "/people:createContact")!
        var request = try jsonRequest(
            url: url,
            method: "POST",
            accessToken: accessToken
        )
        request.httpBody = try body(for: contact, includeEtag: false)
        let (data, response) = try await send(request)
        try requireSuccess(response, data: data, allowed: 200 ..< 300)
        return try parseResult(data)
    }

    /// Replaces the fields Brev owns on a person. The cached etag rides
    /// in the body — a stale copy answers FAILED_PRECONDITION (400) or
    /// 412, both mapped to conflict.
    public func update(
        _ contact: PIMContact,
        accessToken: String
    ) async throws -> WriteResult {
        let resourceName = contact.providerItemKey
        guard !resourceName.isEmpty,
              let encoded = resourceName.addingPercentEncoding(
                  withAllowedCharacters: .urlPathAllowed
              ),
              var components = URLComponents(
                  string: Self.baseURL + "/" + encoded + ":updateContact"
              )
        else {
            throw WriteError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(
                name: "updatePersonFields",
                value: Self.writableFields
                    .filter { $0 != "memberships" || Self.changedGroups(of: contact) != nil }
                    .joined(separator: ",")
            ),
        ]
        guard let url = components.url else {
            throw WriteError.invalidResponse
        }
        var request = try jsonRequest(
            url: url,
            method: "PATCH",
            accessToken: accessToken
        )
        request.httpBody = try body(for: contact, includeEtag: true)
        let (data, response) = try await send(request)
        try requireSuccess(response, data: data, allowed: 200 ..< 300)
        return try parseResult(data)
    }

    /// Deletes a person. A remote 404 counts as deleted — the desired
    /// end state already holds.
    public func delete(
        _ contact: PIMContact,
        accessToken: String
    ) async throws {
        let resourceName = contact.providerItemKey
        guard !resourceName.isEmpty,
              let encoded = resourceName.addingPercentEncoding(
                  withAllowedCharacters: .urlPathAllowed
              ),
              let url = URL(
                  string:
                  Self.baseURL + "/" + encoded + ":deleteContact"
              )
        else {
            throw WriteError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(
            "Bearer " + accessToken,
            forHTTPHeaderField: "Authorization"
        )
        let (_, response) = try await send(request)
        try requireSuccess(response, data: nil, allowed: [200, 204, 404])
    }

    /// Uploads contact photo bytes — never part of updatePersonFields.
    /// Returns the contact as Google has it afterwards, or nil when the
    /// answer does not say.
    public func updatePhoto(
        _ contact: PIMContact,
        photoData: Data,
        accessToken: String
    ) async throws -> PIMContact? {
        var request = try jsonRequest(
            url: photoActionURL(for: contact, action: "updateContactPhoto"),
            method: "PATCH",
            accessToken: accessToken
        )
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "photoBytes": photoData.base64EncodedString(),
            "personFields": GooglePeopleContactSync.personFields,
        ])
        let (data, response) = try await send(request)
        try requireSuccess(response, data: data, allowed: 200 ..< 300)
        return try parsePhotoAnswer(data, for: contact)
    }

    /// Removes the contact photo. A remote 404 counts as done — the
    /// photo-less end state already holds. Returns the contact as Google
    /// has it afterwards, or nil when the answer does not say.
    public func deletePhoto(
        _ contact: PIMContact,
        accessToken: String
    ) async throws -> PIMContact? {
        var url = try photoActionURL(for: contact, action: "deleteContactPhoto")
        url.append(queryItems: [URLQueryItem(name: "personFields", value: GooglePeopleContactSync.personFields)])
        let request = try jsonRequest(url: url, method: "DELETE", accessToken: accessToken)
        let (data, response) = try await send(request)
        try requireSuccess(response, data: data, allowed: [200, 204, 404])
        return response.statusCode == 404 ? nil : try parsePhotoAnswer(data, for: contact)
    }

    /// The address of one of the two contacts photo actions.
    private func photoActionURL(for contact: PIMContact, action: String) throws -> URL {
        let resourceName = contact.providerItemKey
        guard !resourceName.isEmpty,
              let encoded = resourceName.addingPercentEncoding(
                  withAllowedCharacters: .urlPathAllowed
              ),
              let url = URL(
                  string: Self.baseURL + "/" + encoded + ":" + action
              )
        else {
            throw WriteError.invalidResponse
        }
        return url
    }

    /// Reads the nested `person` from a photo action's response. Google
    /// leaves it out unless the request names `personFields`, so a success
    /// without it is still a success.
    private func parsePhotoAnswer(_ data: Data, for contact: PIMContact) throws -> PIMContact? {
        guard !data.isEmpty else { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WriteError.invalidResponse
        }
        let saved = (json["person"] as? [String: Any]).flatMap {
            GooglePeopleContactSync.contact(from: $0, sourceID: contact.sourceID)
        }
        // Google can give a contact a new resource name. The next sync sorts that out.
        return saved?.providerItemKey == contact.providerItemKey ? saved : nil
    }

    // MARK: - Body mapping

    /// The Person resource body for a shared contact. Only the fields
    /// Brev owns are emitted; on update the updatePersonFields mask
    /// matches so untouched provider fields survive server-side.
    /// includeEtag adds the cached etag precondition (updates only).
    public func body(
        for contact: PIMContact,
        includeEtag: Bool
    ) throws -> Data {
        let saved = Self.savedPerson(of: contact)
        var dict: [String: Any] = [:]
        if includeEtag, let etag = contact.providerVersion {
            dict["etag"] = etag
        }
        // displayName is read-only on Google — when the model has no
        // split names, the display string lands in givenName so the
        // record keeps a usable identity.
        var name: [String: Any] = [:]
        if let given = contact.givenName, !given.isEmpty {
            name["givenName"] = given
        } else if contact.familyName?.isEmpty != false,
                  !contact.displayName.isEmpty {
            name["givenName"] = contact.displayName
        }
        if let family = contact.familyName, !family.isEmpty {
            name["familyName"] = family
        }
        if !name.isEmpty {
            dict["names"] = [name]
        }
        if let nickname = contact.nickname, !nickname.isEmpty {
            dict["nicknames"] = [["value": nickname]]
        }
        dict["emailAddresses"] = contact.emails.map { field in
            labeledField(field, in: saved["emailAddresses"])
        }
        dict["phoneNumbers"] = contact.phones.map { field in
            labeledField(field, in: saved["phoneNumbers"])
        }
        if let organization = contact.organization,
           !organization.isEmpty {
            var org: [String: Any] = ["name": organization]
            if let title = contact.jobTitle, !title.isEmpty {
                org["title"] = title
            }
            dict["organizations"] = [org]
        }
        dict["addresses"] = contact.addresses
            .filter { !$0.isEmpty }
            .map { address -> [String: Any] in
                var entry: [String: Any] = [:]
                entry["type"] = Self.type(for: address.label, in: saved["addresses"]) {
                    $0["streetAddress"] as? String == address.street
                }
                if let street = address.street {
                    entry["streetAddress"] = street
                }
                if let city = address.city {
                    entry["city"] = city
                }
                if let region = address.region {
                    entry["region"] = region
                }
                if let postal = address.postalCode {
                    entry["postalCode"] = postal
                }
                if let country = address.country {
                    entry["country"] = country
                }
                return entry
            }
        if let note = contact.note, !note.isEmpty {
            dict["biographies"] = [[
                "value": note,
                "contentType": "TEXT_PLAIN",
            ]]
        }
        // Birthdays keep the year-less flag as an omitted year; every
        // other labeled date lands in events with a matching type.
        let birthdays = contact.dates.filter {
            let label = $0.label?.lowercased()
            return label == nil || label == "birthday"
        }
        if !birthdays.isEmpty {
            dict["birthdays"] = birthdays.map { date in
                ["date": googleDate(date)] as [String: Any]
            }
        }
        let events = contact.dates.filter {
            let label = $0.label?.lowercased()
            return label != nil && label != "birthday"
        }
        if !events.isEmpty {
            dict["events"] = events.map { date -> [String: Any] in
                var entry: [String: Any] = ["date": googleDate(date)]
                entry["type"] = Self.type(for: date.label, in: saved["events"])
                return entry
            }
        }
        if !contact.urls.isEmpty {
            dict["urls"] = contact.urls
                .filter { !$0.value.isEmpty }
                .map { labeledField($0, in: saved["urls"]) }
        }
        // Google puts a new contact in My Contacts itself. An edit
        // replaces the whole list, so it carries the system groups too.
        let groups = includeEtag
            ? Self.changedGroups(of: contact)
            : contact.groupKeys.filter { $0 != Self.myContacts }
        dict["memberships"] = groups.map(Self.memberships)
        do {
            return try JSONSerialization.data(withJSONObject: dict)
        } catch {
            throw WriteError.invalidResponse
        }
    }

    private func labeledField(_ field: PIMContactField, in saved: Any?) -> [String: Any] {
        var entry: [String: Any] = ["value": field.value]
        entry["type"] = Self.type(for: field.label, in: saved) { $0["value"] as? String == field.value }
        return entry
    }

    // MARK: - What Google has

    private static let myContacts = "contactGroups/myContacts"

    /// The person that Google last sent for a contact.
    private static func savedPerson(of contact: PIMContact) -> [String: Any] {
        contact.rawPayload.flatMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        } ?? [:]
    }

    /// The type to send for a label. The label can be Google's translation of the type, in lowercase, so one that
    /// is in `saved` goes back as the type Google has there. `isSame` picks the entry when several have the label.
    private static func type(
        for label: String?,
        in saved: Any?,
        isSame: ([String: Any]) -> Bool = { _ in true }
    ) -> String? {
        guard let label, !label.isEmpty else { return nil }
        let entries = (saved as? [[String: Any]] ?? []).filter { entry in
            ["type", "formattedType"].contains { (entry[$0] as? String)?.lowercased() == label.lowercased() }
        }
        return (entries.first(where: isSame) ?? entries.first)?["type"] as? String ?? label
    }

    /// The groups an edit sends, or nil when they are the ones Google has. Google refuses a contact without a group.
    private static func changedGroups(of contact: PIMContact) -> [String]? {
        let saved = GooglePeopleContactSync.groupKeys(in: savedPerson(of: contact))
        guard Set(contact.groupKeys) != Set(saved) else { return nil }
        // A contact that Brev created is in My Contacts, also before a sync has said so.
        let needsMyContacts = contact.groupKeys.isEmpty || saved.isEmpty && !contact.groupKeys.contains(myContacts)
        return contact.groupKeys + (needsMyContacts ? [myContacts] : [])
    }

    private static func memberships(_ groups: [String]) -> [[String: Any]] {
        groups.map { ["contactGroupMembership": ["contactGroupResourceName": $0]] }
    }

    /// A contact after its groups were sent or queued. The next edit then only sends groups that change after this.
    static func savingGroups(of contact: PIMContact) -> PIMContact {
        guard let groups = changedGroups(of: contact) else { return contact }
        var saved = replacingSavedGroups(of: contact, with: memberships(groups))
        saved.groupKeys = groups
        return saved
    }

    /// The contact with the groups that Google had when `waiting` was made, or nil when they are the same as its own.
    static func unsavingGroups(of contact: PIMContact, waitingIn waiting: PIMContact) -> PIMContact? {
        let unsaved = replacingSavedGroups(of: contact, with: savedPerson(of: waiting)["memberships"])
        return changedGroups(of: unsaved) == nil ? nil : unsaved
    }

    private static func replacingSavedGroups(of contact: PIMContact, with memberships: Any?) -> PIMContact {
        var person = savedPerson(of: contact)
        person["memberships"] = memberships
        guard let data = try? JSONSerialization.data(withJSONObject: person, options: [.sortedKeys]) else { return contact }
        var saved = contact
        saved.rawPayload = String(data: data, encoding: .utf8)
        return saved
    }

    /// google.type.Date — year omitted for year-less dates.
    private func googleDate(_ date: PIMContactDate) -> [String: Any] {
        var dict: [String: Any] = [
            "month": date.month,
            "day": date.day,
        ]
        if let year = date.year {
            dict["year"] = year
        }
        return dict
    }

    // MARK: - Helpers

    private func jsonRequest(
        url: URL,
        method: String,
        accessToken: String
    ) throws -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 30
        )
        request.httpMethod = method
        request.setValue(
            "Bearer " + accessToken,
            forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            "application/json; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        return request
    }

    private func parseResult(_ data: Data) throws -> WriteResult {
        guard let json = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any],
            let resourceName = json["resourceName"] as? String
        else {
            throw WriteError.invalidResponse
        }
        return WriteResult(
            resourceName: resourceName,
            etag: json["etag"] as? String
        )
    }

    private func send(
        _ request: URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await transport(request)
        } catch let error as WriteError {
            throw error
        } catch {
            if let interruption = PIMWriteInterruption(transportError: error) { throw interruption }
            throw WriteError.transportFailed
        }
        if let interruption = PIMWriteInterruption(googleResponse: response, body: data) { throw interruption }
        return (data, response)
    }

    private func requireSuccess(
        _ response: HTTPURLResponse,
        data: Data?,
        allowed: some Sequence<Int> & Sendable
    ) throws {
        if allowed.contains(response.statusCode) { return }
        switch response.statusCode {
        case 401, 403:
            throw WriteError.authenticationRequired
        case 400:
            // updateContact answers etag mismatches with 400
            // FAILED_PRECONDITION; a plain bad request stays an
            // invalidResponse so a body bug never reads as a conflict.
            if let data,
               let text = String(data: data, encoding: .utf8),
               text.contains("FAILED_PRECONDITION") {
                throw WriteError.conflict
            }
            throw WriteError.invalidResponse
        case 409, 412:
            throw WriteError.conflict
        default:
            throw WriteError.invalidResponse
        }
    }
}
