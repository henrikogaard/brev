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
@testable import BrevMail
import Testing

/// The last setup step of a new account with nothing connected yet.
@MainActor
enum AccountServicesSetupFixture {
    static func setup() throws -> AccountSourceSetup {
        let provider = BrevAccount.imapSMTPBackendIdentifier
        return try #require(AccountSourceSetup(
            session: AppSessionTests.organizerSession(provider: provider),
            account: BrevAccount(
                id: "test", displayName: "Maria Berg", emailAddress: "maria@example.org", backendIdentifier: provider
            ),
            canAuthorizeGoogle: false
        ))
    }
}
