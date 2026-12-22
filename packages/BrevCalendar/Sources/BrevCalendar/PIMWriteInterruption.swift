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

/// A calendar, contact or task write that ended without a clear answer from the server.
///
/// The `transportFailed` errors of the writers mean that the request never left. This error means
/// that it may have, so a create must not simply be sent again.
public enum PIMWriteInterruption: Error, Sendable, Hashable, LocalizedError {
    /// The connection was lost after the request was sent. The server may have saved the change.
    case outcomeUnknown

    public var errorDescription: String? {
        switch self {
        case .outcomeUnknown:
            String(
                localized:
                "The connection was lost before the server answered. The change may already be saved. Sync and check before you try again.",
                bundle: .module
            )
        }
    }

    /// Returns `nil` when `error` proves that the request never reached the server.
    init?(transportError error: any Error) {
        if let error = error as? URLError, Self.neverSent.contains(error.code) { return nil }
        self = .outcomeUnknown
    }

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
