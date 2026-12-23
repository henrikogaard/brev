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

/// A calendar, contact or task write that got no usable answer, or one that says more than the
/// writers' own errors do.
///
/// Their `transportFailed` means that the request never left. With `outcomeUnknown` and `serverError`
/// it may have been carried out, so a create must not simply be sent again.
public enum PIMWriteInterruption: Error, Sendable, Hashable, LocalizedError {
    /// The connection was lost after the request was sent. The server may have saved the change.
    case outcomeUnknown
    /// The server failed (5xx), possibly after it saved the change. `retryAfter` is in seconds.
    case serverError(retryAfter: TimeInterval?)
    /// The server turned the request away for now. Nothing was saved. `retryAfter` is in seconds.
    case rateLimited(retryAfter: TimeInterval?)
    /// The account is signed in but may not change this item.
    case notAllowed
    /// The server rejected the change. `reason` is the server's own code, never its free text,
    /// which can quote the item.
    case rejected(reason: String)

    public var errorDescription: String? {
        switch self {
        case .outcomeUnknown:
            String(
                localized:
                "The connection was lost before the server answered. The change may already be saved. Sync and check before you try again.",
                bundle: .module
            )
        case .serverError:
            String(
                localized:
                "The server had a problem and may already have saved the change. Sync and check before you try again.",
                bundle: .module
            )
        case .rateLimited:
            String(localized: "The server is busy. Try again in a few minutes.", bundle: .module)
        case .notAllowed:
            String(localized: "The server does not allow this change. The item may be read-only.", bundle: .module)
        case .rejected(let reason):
            String(localized: "The server rejected the change (\(reason)).", bundle: .module)
        }
    }

    /// Returns `nil` when `error` proves that the request never reached the server.
    init?(transportError error: any Error) {
        if let error = error as? URLError, Self.neverSent.contains(error.code) { return nil }
        self = .outcomeUnknown
    }

    /// Returns `nil` when the status has its usual meaning for the writer.
    init?(googleResponse response: HTTPURLResponse, body: Data) {
        if let temporary = Self(temporaryStatusOf: response) {
            self = temporary
            return
        }
        guard [400, 403].contains(response.statusCode),
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = object["error"] as? [String: Any]
        else { return nil }
        let details = [error["errors"], error["details"]].compactMap { $0 as? [[String: Any]] }.joined()
        let status = error["status"] as? String
        let reasons = details.compactMap { $0["reason"] as? String }
        if response.statusCode == 400 {
            // The People API reports a stale ETag this way.
            guard status != "FAILED_PRECONDITION", let reason = reasons.first ?? status, Self.isCode(reason)
            else { return nil }
            self = .rejected(reason: reason)
        } else if status == "RESOURCE_EXHAUSTED" || !Self.googleLimits.isDisjoint(with: reasons) {
            self = .rateLimited(retryAfter: Self.retryAfter(response))
        } else if !Self.googleReadOnly.isDisjoint(with: reasons) {
            self = .notAllowed
        } else if Self.googleSignIn.isDisjoint(with: reasons), let reason = reasons.first, Self.isCode(reason) {
            self = .rejected(reason: reason)
        } else {
            return nil
        }
    }

    /// Returns `nil` when the status has its usual meaning for the writer.
    init?(davResponse response: HTTPURLResponse, body: Data) {
        if let temporary = Self(temporaryStatusOf: response) {
            self = temporary
            return
        }
        guard (400 ..< 500).contains(response.statusCode), ![401, 404, 412].contains(response.statusCode) else { return nil }
        let text = String(decoding: body, as: UTF8.self)
        guard let condition = Self.davConditions.first(where: text.contains) else { return nil }
        self = condition == "need-privileges" ? .notAllowed : .rejected(reason: condition)
    }

    private init?(temporaryStatusOf response: HTTPURLResponse) {
        switch response.statusCode {
        case 429:
            self = .rateLimited(retryAfter: Self.retryAfter(response))
        case 501, 505, 507, 508:
            // Not supported, or out of storage. Waiting does not help.
            return nil
        case 500 ..< 600:
            self = .serverError(retryAfter: Self.retryAfter(response))
        default:
            return nil
        }
    }

    /// How long the server asks Brev to wait, when it does.
    var retryAfter: TimeInterval? {
        switch self {
        case .serverError(let retryAfter), .rateLimited(let retryAfter): retryAfter
        case .outcomeUnknown, .notAllowed, .rejected: nil
        }
    }

    /// Reads `Retry-After`, which holds seconds or a date (RFC 9110 §10.2.3).
    private static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = TimeInterval(value) { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)?.timeIntervalSinceNow
    }

    private static func isCode(_ reason: String) -> Bool {
        reason.count <= 60 && reason.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "_") }
    }

    private static let googleLimits: Set<String> = [
        "rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded", "dailyLimitExceeded",
        "calendarUsageLimitsExceeded", "RATE_LIMIT_EXCEEDED",
    ]
    private static let googleReadOnly: Set<String> = ["forbidden", "requiredAccessLevel", "forbiddenForNonOrganizer"]
    private static let googleSignIn: Set<String> = [
        "insufficientPermissions", "authError", "ACCESS_TOKEN_SCOPE_INSUFFICIENT", "ACCESS_TOKEN_EXPIRED",
    ]
    /// Preconditions of RFC 3744, 4791 and 6352 that explain why an object was not stored.
    private static let davConditions = [
        "need-privileges", "valid-calendar-data", "valid-calendar-object-resource", "supported-calendar-data",
        "supported-calendar-component", "no-uid-conflict", "max-resource-size", "max-instances",
        "max-attendees-per-instance", "min-date-time", "max-date-time", "valid-address-data", "supported-address-data",
    ]

    static let neverSent: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
        .internationalRoamingOff, .dataNotAllowed, .callIsActive, .appTransportSecurityRequiresSecureConnection,
        .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
        .serverCertificateNotYetValid,
    ]
}

/// What a create does when the server already has an item with the same identity.
enum PIMExistingItemPolicy {
    /// A first attempt under a new identity. An existing item belongs to someone else.
    case conflict
    /// A replay. An earlier attempt got through, so take over the item it saved.
    case adoptSameUID
    /// The user is waiting and nothing is queued. Take over only an item with the content just sent.
    case adoptSameContent
}
