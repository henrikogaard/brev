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
import BrevMail
import Foundation
import Testing

@Suite("AppSession account permission grant")
@MainActor
struct AppSessionPermissionGrantTests {
    @Test("grants mail settings through the injected coordinator")
    func grantsThroughCoordinator() async throws {
        let recorder = GrantRecorder()
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: InMemoryTokenStore(),
            loginCoordinator: { AppSession.LoginResult(backend: MockBackend(), account: MockBackend().account) },
            googleMailSettingsEnablementCoordinator: { accountID in recorder.accounts.append(accountID) }
        )
        try await session.grantAccountPermission(accountID: "gmail-api:1", kind: .mailSettings)
        #expect(recorder.accounts == ["gmail-api:1"])
    }

    @Test("reports unavailability when no coordinator is wired")
    func unavailableWithoutCoordinator() async {
        let session = AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: InMemoryTokenStore(),
            loginCoordinator: { AppSession.LoginResult(backend: MockBackend(), account: MockBackend().account) }
        )
        await #expect(throws: (any Error).self) {
            try await session.grantAccountPermission(accountID: "gmail-api:1", kind: .mailSettings)
        }
    }

    private actor InMemoryTokenStore: TokenStore {
        func token(for accountID: String) -> Token? { nil }
        func setToken(_ token: Token, for accountID: String) {}
        func clearToken(for accountID: String) {}
    }

    @MainActor private final class GrantRecorder {
        var accounts: [String] = []
    }
}
