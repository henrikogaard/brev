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

/// The PIM domain a source serves (ADR-0072).
public enum PIMSourceKind: String, Sendable, Hashable, Codable, CaseIterable {
    case calendar
    case contacts
    case tasks
}

/// The protocol family that owns a source. A Google account can own both a
/// Calendar and a Contacts source; DAV providers map one-to-one to kinds.
public enum PIMSourceProvider: String, Sendable, Hashable, Codable {
    case google
    case calDAV
    case cardDAV

    /// The PIM domain this provider serves.
    public var kind: PIMSourceKind {
        switch self {
        case .google, .calDAV:
            return .calendar
        case .cardDAV:
            return .contacts
        }
    }
}

/// Feature-level capability the user enabled on a source. Operation-level
/// limits (per-collection permission, item constraints) are resolved by the
/// services that consume the source (ADR-0072 capability model).
public enum PIMSourceCapability: String, Sendable, Hashable, Codable {
    case read
    case write
}

/// Lifecycle states reported by the shared settings presentation model.
/// Ordering is not meaningful; every state is entered through a serial
/// transition owned by PIMSourceCoordinator.
public enum PIMSourceStatus: String, Sendable, Hashable, Codable, CaseIterable {
    /// Source exists but is not connected; cached content may remain
    /// readable with freshness warnings.
    case disconnected
    /// A connect or reconnect attempt is in flight.
    case connecting
    /// Connected and validated; sync has not necessarily run.
    case ready
    /// A sync generation is in flight.
    case syncing
    /// Connected but the granted scopes or permissions cover only part of
    /// the requested feature set.
    case permissionLimited
    /// The stored credential was rejected or expired; reconnect required.
    case authenticationRequired
    /// The last lifecycle operation failed; statusDetail carries the cause.
    case failed
}

/// Provider-neutral PIM source record (ADR-0072).
///
/// A source is an independently enabled Calendar or Contacts connection. It
/// may link to a mail account (linkedAccountID) or stand alone for DAV
/// providers. Secrets never live on the record: credentialAccount is a
/// Keychain reference resolved by the credential store.
public struct PIMSource: Sendable, Hashable, Codable, Identifiable {
    public typealias ID = String

    public let id: ID
    public var kind: PIMSourceKind
    public var provider: PIMSourceProvider
    /// Mail account this source is attached to, if any. Standalone DAV
    /// sources leave this nil so account removal cannot orphan them.
    public var linkedAccountID: String?
    public var displayName: String
    /// The endpoint the source was validated against (manual or discovered).
    public var endpointURL: URL?
    /// The authenticated principal reported by the provider, when known.
    public var principalURL: URL?
    /// Keychain account key for the stored credential. Never the secret.
    public var credentialAccount: String?
    public var enabledCapabilities: Set<PIMSourceCapability>

    /// Background-sync consent, recorded during setup or changed in Settings.
    public var syncEnabled: Bool
    public var status: PIMSourceStatus
    /// Short diagnostic for .failed / .permissionLimited; not localized.
    public var statusDetail: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID,
        kind: PIMSourceKind,
        provider: PIMSourceProvider,
        linkedAccountID: String? = nil,
        displayName: String,
        endpointURL: URL? = nil,
        principalURL: URL? = nil,
        credentialAccount: String? = nil,
        enabledCapabilities: Set<PIMSourceCapability> = [.read],
        syncEnabled: Bool = false,
        status: PIMSourceStatus = .disconnected,
        statusDetail: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.provider = provider
        self.linkedAccountID = linkedAccountID
        self.displayName = displayName
        self.endpointURL = endpointURL
        self.principalURL = principalURL
        self.credentialAccount = credentialAccount
        self.enabledCapabilities = enabledCapabilities
        self.syncEnabled = syncEnabled
        self.status = status
        self.statusDetail = statusDetail
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Whether this connection can change its editing preference in Brev.
    public var canToggleEditing: Bool {
        guard [.ready, .syncing, .permissionLimited].contains(status) else { return false }
        switch provider {
        case .google: return linkedAccountID != nil
        case .calDAV: return kind == .calendar || kind == .tasks
        case .cardDAV: return kind == .contacts
        }
    }

    /// Whether editing consent is the only missing permission for this detail.
    public func canRequestEditing(in collection: PIMCollection?) -> Bool {
        guard canToggleEditing, enabledCapabilities.contains(.read),
              !enabledCapabilities.contains(.write), provider == .google || credentialAccount != nil
        else { return false }
        // Google contacts are account-wide, so no address book is required.
        guard let collection else { return provider == .google && kind == .contacts }
        guard collection.sourceID == id, collection.kind == kind else { return false }
        // Google system groups restrict membership, not edits to the underlying person.
        return (provider == .google && kind == .contacts) || !collection.isReadOnly
    }
}

/// Google API scopes requested when a PIM feature is enabled on a Google
/// mail account (ADR-0072 feature-triggered authorization).
///
/// A connection requests the access chosen for this service. A read-only
/// connection can request the additional scope later when enabling editing.
public enum GooglePIMScopes {
    /// Read-only Calendar scope for browsing connected calendars.
    public static let calendarReadOnly =
        "https://www.googleapis.com/auth/calendar.readonly"
    /// Read-only Contacts scope for browsing connected contacts.
    public static let contactsReadOnly =
        "https://www.googleapis.com/auth/contacts.readonly"
    /// Read/write Calendar scope for event authoring (#7). Requested
    /// only when the user enables editing on a Google calendar source.
    public static let calendarEvents =
        "https://www.googleapis.com/auth/calendar.events"
    /// Read/write Contacts scope for contact authoring (#9). Requested
    /// only when the user enables editing on a Google contacts source.
    public static let contacts =
        "https://www.googleapis.com/auth/contacts"

    /// Read-only Tasks scope for browsing synced tasklists (#12).
    /// Requested only when the user enables Tasks on a Google account.
    public static let tasksReadOnly =
        "https://www.googleapis.com/auth/tasks.readonly"

    /// Read/write Tasks scope for task authoring (#12). Requested only
    /// when the user enables editing on a Google tasks source.
    public static let tasks =
        "https://www.googleapis.com/auth/tasks"

    /// The scopes a source kind needs for initial read-only enablement.
    public static func scopes(for kind: PIMSourceKind) -> Set<String> {
        switch kind {
        case .calendar: return [calendarReadOnly]
        case .contacts: return [contactsReadOnly]
        case .tasks: return [tasksReadOnly]
        }
    }

    /// The scopes a source kind needs when editing is enabled — the
    /// read scope plus the write scope, so a re-ask never narrows the
    /// grant the browsing path already depends on.
    public static func scopes(
        for kind: PIMSourceKind,
        write: Bool
    ) -> Set<String> {
        var scopes = scopes(for: kind)
        if write {
            switch kind {
            case .calendar: scopes.insert(calendarEvents)
            case .contacts: scopes.insert(contacts)
            case .tasks: scopes.insert(tasks)
            }
        }
        return scopes
    }
}
