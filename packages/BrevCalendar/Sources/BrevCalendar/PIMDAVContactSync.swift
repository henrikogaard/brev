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
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Syncs contacts for one CardDAV address book collection (ADR-0072
/// sync rule 3).
///
/// Collections that advertise sync-token support use the RFC 6578
/// `sync-collection` REPORT requesting `address-data` inline;
/// servers without it fall back to an `addressbook-query` href+ETag
/// listing diffed against the cached versions, with changed items
/// fetched by `addressbook-multiget`. Hrefs missing from a complete
/// listing are treated as deletions.
///
/// Raw vCard payloads are kept verbatim in `PIMContact.rawPayload` (R4).
public struct PIMDAVContactSync: Sendable {
    private let transport: any PIMDAVTransport
    private static let maxRedirectHops = 2

    public init(transport: any PIMDAVTransport = URLSessionPIMDAVTransport()) {
        self.transport = transport
    }

    /// Syncs one address book collection. `cursorToken` is the stored
    /// sync-token; `cachedVersions` maps provider item key → ETag for
    /// the fallback diff.
    public func syncCollection(
        _ collection: PIMCollection,
        source: PIMSource,
        cursorToken: String?,
        cachedVersions: [String: String],
        credential: CalDAVCredential
    ) async throws -> PIMContactSyncResult {
        guard let collectionURL = URL(string: collection.providerKey) else {
            throw PIMContactSyncError.invalidResponse
        }
        if collection.supportsSyncToken {
            do {
                return try await syncCollectionReport(
                    collection: collection,
                    collectionURL: collectionURL,
                    source: source,
                    cursorToken: cursorToken,
                    credential: credential
                )
            } catch PIMContactSyncError.unsupportedServer {
                // Advertised but not implemented — degrade to the
                // listing path rather than failing the source.
            }
        }
        return try await addressbookQuerySync(
            collection: collection,
            collectionURL: collectionURL,
            source: source,
            cachedVersions: cachedVersions,
            credential: credential
        )
    }

    // MARK: - RFC 6578 sync-collection

    private func syncCollectionReport(
        collection: PIMCollection,
        collectionURL: URL,
        source: PIMSource,
        cursorToken: String?,
        credential: CalDAVCredential
    ) async throws -> PIMContactSyncResult {
        let (data, response) = try await send(
            Self.syncCollectionRequest(
                collectionURL,
                cursorToken: cursorToken
            ),
            credential: credential
        )
        switch response.statusCode {
        case 207:
            break
        case 401, 403:
            // RFC 6578 answers an invalid token with 403 + a
            // DAV:valid-sync-token error body.
            if let body = String(data: data, encoding: .utf8),
               body.contains("valid-sync-token") {
                throw PIMContactSyncError.cursorExpired
            }
            throw PIMContactSyncError.authenticationRequired
        case 404, 405, 501:
            throw PIMContactSyncError.unsupportedServer
        case 412:
            throw PIMContactSyncError.cursorExpired
        default:
            throw PIMContactSyncError.invalidResponse
        }

        guard let report = PIMDAVSyncReportParser.parse(
            data, relativeTo: collectionURL, kind: .address
        ) else { throw PIMContactSyncError.invalidResponse }
        var result = PIMContactSyncResult(
            removedItemKeys: report.removedHrefs,
            nextCursorToken: report.syncToken ?? cursorToken,
            isFullSnapshot: cursorToken == nil
        )

        var needsFetch: [String] = []
        for member in report.members {
            let href = member.href
            if let addressData = member.payload {
                guard let contact = Self.record(
                    from: addressData,
                    href: href,
                    etag: member.etag,
                    collection: collection,
                    source: source
                ) else { throw PIMContactSyncError.invalidResponse }
                result.contacts.append(contact)
            } else {
                needsFetch.append(href)
            }
        }
        if !needsFetch.isEmpty {
            let fetched = try await multiget(
                hrefs: needsFetch,
                collectionURL: collectionURL,
                collection: collection,
                source: source,
                credential: credential
            )
            result.contacts.append(contentsOf: fetched)
        }
        return result
    }

    // MARK: - addressbook-query fallback

    /// Full listing for collections without sync-token support. Diffs
    /// href→ETag against cached versions, fetches changed items, and
    /// treats hrefs missing from the complete listing as deletions.
    private func addressbookQuerySync(
        collection: PIMCollection,
        collectionURL: URL,
        source: PIMSource,
        cachedVersions: [String: String],
        credential: CalDAVCredential
    ) async throws -> PIMContactSyncResult {
        let (data, response) = try await send(
            Self.addressbookQueryRequest(collectionURL),
            credential: credential
        )
        switch response.statusCode {
        case 207:
            break
        case 401, 403:
            throw PIMContactSyncError.authenticationRequired
        case 404, 405, 501:
            throw PIMContactSyncError.unsupportedServer
        default:
            throw PIMContactSyncError.invalidResponse
        }

        guard let report = PIMDAVSyncReportParser.parse(
            data, relativeTo: collectionURL, kind: .address
        ) else { throw PIMContactSyncError.invalidResponse }
        var listed: [String: String] = [:]
        for member in report.members {
            let href = member.href
            listed[href] = member.etag ?? ""
        }

        var kept: [String] = []
        var fetch: [String] = []
        for (href, etag) in listed {
            if let cached = cachedVersions[href], cached == etag, !etag.isEmpty {
                kept.append(href)
            } else {
                fetch.append(href)
            }
        }
        let removed = cachedVersions.keys.filter { listed[$0] == nil }

        var contacts: [PIMContact] = []
        if !fetch.isEmpty {
            contacts = try await multiget(
                hrefs: fetch,
                collectionURL: collectionURL,
                collection: collection,
                source: source,
                credential: credential
            )
        }
        return PIMContactSyncResult(
            contacts: contacts,
            removedItemKeys: removed,
            keptItemKeys: kept,
            nextCursorToken: nil,
            isFullSnapshot: true
        )
    }

    // MARK: - addressbook-multiget

    private func multiget(
        hrefs: [String],
        collectionURL: URL,
        collection: PIMCollection,
        source: PIMSource,
        credential: CalDAVCredential
    ) async throws -> [PIMContact] {
        var contacts: [PIMContact] = []
        for chunk in hrefs.chunked(into: 50) {
            let (data, response) = try await send(
                Self.multigetRequest(collectionURL, hrefs: chunk),
                credential: credential
            )
            switch response.statusCode {
            case 207:
                guard let report = PIMDAVSyncReportParser.parse(
                    data, relativeTo: collectionURL, kind: .address, requestedHrefs: chunk
                ) else { throw PIMContactSyncError.invalidResponse }
                for member in report.members {
                    let href = member.href
                    guard let addressData = member.payload,
                          let contact = Self.record(
                              from: addressData,
                              href: href,
                              etag: member.etag,
                              collection: collection,
                              source: source
                          )
                    else { throw PIMContactSyncError.invalidResponse }
                    contacts.append(contact)
                }
            case 401, 403:
                throw PIMContactSyncError.authenticationRequired
            default:
                throw PIMContactSyncError.invalidResponse
            }
        }
        return contacts
    }

    // MARK: - Mapping

    /// A malformed card prevents the calling collection from advancing its cursor.
    static func record(
        from addressData: String,
        href: String,
        etag: String?,
        collection: PIMCollection,
        source: PIMSource
    ) -> PIMContact? {
        guard let parsed = PIMVCardParser.parse(addressData) else {
            return nil
        }
        return PIMContact(
            id: PIMContact.makeID(
                sourceID: source.id,
                providerItemKey: href
            ),
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: href,
            providerVersion: etag,
            uid: parsed.uid,
            displayName: parsed.displayName ?? href,
            givenName: parsed.givenName,
            familyName: parsed.familyName,
            nickname: parsed.nickname,
            organization: parsed.organization,
            jobTitle: parsed.jobTitle,
            note: parsed.note,
            emails: parsed.emails,
            phones: parsed.phones,
            addresses: parsed.addresses,
            dates: parsed.dates,
            urls: parsed.urls,
            photoURL: parsed.photoURL,
            photoData: parsed.photoData,
            groupKeys: parsed.groupKeys,
            rawPayload: addressData,
            providerUpdatedAt: parsed.revisedAt
        )
    }

    // MARK: - Requests

    private func send(
        _ request: URLRequest,
        credential: CalDAVCredential
    ) async throws -> (Data, HTTPURLResponse) {
        var current = request
        current.setValue(
            PIMDAVClient.authorizationHeader(for: credential),
            forHTTPHeaderField: "Authorization"
        )
        for attempt in 0 ... Self.maxRedirectHops {
            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await transport.send(current)
            } catch let error as PIMContactSyncError {
                throw error
            } catch let error as URLError {
                throw PIMDAVClient.mapTransportError(error).asContactSyncError
            } catch {
                throw PIMContactSyncError.transportFailed
            }
            if (300 ..< 400).contains(response.statusCode),
               attempt < Self.maxRedirectHops,
               let location = response.value(forHTTPHeaderField: "Location"),
               let next = URL(string: location, relativeTo: current.url) {
                try PIMDAVClient.requireHTTPS(next)
                guard PIMDAVClient.isSameOrigin(current.url!, next) else {
                    throw PIMContactSyncError.invalidResponse
                }
                var redirected = URLRequest(url: next)
                redirected.httpMethod = current.httpMethod
                redirected.httpBody = current.httpBody
                for (field, value) in current.allHTTPHeaderFields ?? [:] {
                    redirected.setValue(value, forHTTPHeaderField: field)
                }
                current = redirected
                continue
            }
            return (data, response)
        }
        throw PIMContactSyncError.invalidResponse
    }

    private static func syncCollectionRequest(
        _ url: URL,
        cursorToken: String?
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "REPORT"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue(
            "application/xml; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = Data(
            """
            <?xml version="1.0" encoding="utf-8"?>
            <d:sync-collection xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:carddav">
              <d:sync-token>\(cursorToken ?? "")</d:sync-token>
              <d:sync-level>1</d:sync-level>
              <d:prop>
                <d:getetag/>
                <c:address-data/>
              </d:prop>
            </d:sync-collection>
            """.utf8
        )
        return request
    }

    private static func addressbookQueryRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "REPORT"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue(
            "application/xml; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = Data(
            """
            <?xml version="1.0" encoding="utf-8"?>
            <c:addressbook-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:carddav">
              <d:prop>
                <d:getetag/>
              </d:prop>
            </c:addressbook-query>
            """.utf8
        )
        return request
    }

    private static func multigetRequest(
        _ url: URL,
        hrefs: [String]
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "REPORT"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue(
            "application/xml; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        let hrefElements = hrefs
            .map { "  <d:href>\($0)</d:href>" }
            .joined(separator: "\n")
        request.httpBody = Data(
            """
            <?xml version="1.0" encoding="utf-8"?>
            <c:addressbook-multiget xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:carddav">
              <d:prop>
                <d:getetag/>
                <c:address-data/>
              </d:prop>
            \(hrefElements)
            </c:addressbook-multiget>
            """.utf8
        )
        return request
    }
}

private extension PIMDAVConnectError {
    /// Projects setup errors onto the contacts-sync taxonomy.
    var asContactSyncError: PIMContactSyncError {
        switch self {
        case .authenticationRequired:
            return .authenticationRequired
        case .transportFailed, .tlsValidationFailed,
             .httpsRequired, .crossOriginRedirect:
            return .transportFailed
        case .unsupportedServer:
            return .unsupportedServer
        case .invalidEndpoint, .discoveryFailed:
            return .invalidResponse
        }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map {
            Array(self[$0 ..< Swift.min($0 + size, count)])
        }
    }
}
