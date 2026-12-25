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

// MARK: - CalDAV configuration

/// Connection parameters for a CalDAV server.
///
/// Authentication is always OAuth2/Bearer for providers that expose DAV
/// services with XOAUTH2. Username/password and app-password are not
/// supported in this path — privacy-first design, no plaintext credentials
/// (see ADR-0028).
public struct CalDAVConfiguration: Sendable, Hashable, Codable {
    /// Authentication method for the CalDAV connection.
    public enum AuthMode: String, Sendable, Hashable, Codable {
        /// OAuth2 Bearer token (preferred).
        case oauth2
        /// HTTP Basic — only permitted for localhost dev servers.
        case httpBasicLocalOnly
    }

    /// Base URL for the CalDAV principal.
    public var principalURL: URL
    public var authMode: AuthMode
    /// Account email, used to derive paths and for display.
    public var email: String

    public init(principalURL: URL, authMode: AuthMode = .oauth2, email: String) {
        self.principalURL = principalURL
        self.authMode = authMode
        self.email = email
    }
}

// MARK: - Discovery

public enum CalDAVDiscoveryMethod: String, Sendable, Hashable, Codable {
    case wellKnown = "well-known"
    case srv
    case manual
}

// MARK: - CalDAV capabilities

/// Features advertised by a CalDAV server after successful discovery.
///
/// Populated from a `PROPFIND` or `OPTIONS` response. In v1 we stub
/// this as a model only — live probing is a v2 implementation task.
public struct CalDAVCapabilities: Sendable, Hashable {
    /// Server supports CalDAV scheduling (RFC 6638).
    public var scheduling: Bool
    /// Server supports free-busy queries (RFC 4791 §7.10).
    public var freeBusy: Bool
    /// Server supports sharing calendars with other principals.
    public var sharing: Bool
    /// Server supports CalDAV managed attachments (RFC 8607).
    public var managedAttachments: Bool

    public static let none = CalDAVCapabilities(
        scheduling: false,
        freeBusy: false,
        sharing: false,
        managedAttachments: false
    )

    public init(
        scheduling: Bool = false,
        freeBusy: Bool = false,
        sharing: Bool = false,
        managedAttachments: Bool = false
    ) {
        self.scheduling = scheduling
        self.freeBusy = freeBusy
        self.sharing = sharing
        self.managedAttachments = managedAttachments
    }
}
