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

#if os(macOS)
import BrevAgentKit
import Foundation

/// What the AI page can do with AI apps on this Mac.
public struct LocalAssistantActions: Sendable {
    /// Lists AI apps, including those the sandboxed app can't see by itself.
    public let findClients: @Sendable () async throws -> [AgentClientStatus]
    /// Starts an app and opens a conversation without asking anything. Throws if the app can't be used.
    public let tryOut: @Sendable (_ clientID: String) async throws -> Void
    /// Downloads the connector an app needs. `progress` gets the number of bytes so far.
    public let installConnector: @Sendable (
        _ clientID: String, _ progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> Void
    /// Removes a downloaded connector.
    public let removeConnector: @Sendable (_ clientID: String) async throws -> Void

    /// Creates the actions.
    public init(
        findClients: @escaping @Sendable () async throws -> [AgentClientStatus],
        tryOut: @escaping @Sendable (String) async throws -> Void,
        installConnector: @escaping @Sendable (String, @escaping @Sendable (Int64) -> Void) async throws -> Void,
        removeConnector: @escaping @Sendable (String) async throws -> Void
    ) {
        self.findClients = findClients
        self.tryOut = tryOut
        self.installConnector = installConnector
        self.removeConnector = removeConnector
    }
}
#endif
