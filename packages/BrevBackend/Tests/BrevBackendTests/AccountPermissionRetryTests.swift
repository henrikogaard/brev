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

@testable import BrevBackend
import Testing

@Suite("AccountPermissionRetry")
struct AccountPermissionRetryTests {
    private struct Boom: Error {}

    @Test("recognizes only the permission error")
    func recognizes() {
        let error = AccountPermissionRequiredError(kind: .mailSettings, accountID: "a")
        #expect(AccountPermissionRetry.requirement(in: error) == error)
        #expect(AccountPermissionRetry.requirement(in: Boom()) == nil)
        #expect(error.errorDescription?.isEmpty == false)
    }

    @Test("grants first, then retries once")
    func grantsThenRetries() async throws {
        let log = Log()
        let value = try await AccountPermissionRetry.grantThenRetry(
            grant: { await log.add("grant") },
            operation: { await log.add("op"); return 7 }
        )
        #expect(value == 7)
        #expect(await log.entries == ["grant", "op"])
    }

    @Test("a failed grant skips the retry")
    func failedGrantSkipsRetry() async {
        let log = Log()
        await #expect(throws: Boom.self) {
            try await AccountPermissionRetry.grantThenRetry(
                grant: { throw Boom() },
                operation: { await log.add("op") }
            )
        }
        #expect(await log.entries.isEmpty)
    }

    @Test("a second failure is thrown without another prompt")
    func secondFailureThrows() async {
        let again = AccountPermissionRequiredError(kind: .mailSettings, accountID: "a")
        await #expect(throws: AccountPermissionRequiredError.self) {
            try await AccountPermissionRetry.grantThenRetry(grant: {}, operation: { throw again })
        }
    }

    private actor Log {
        var entries: [String] = []
        func add(_ entry: String) { entries.append(entry) }
    }
}
