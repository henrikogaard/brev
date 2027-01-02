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
import Foundation
import Testing

/// Feature-gating coverage for Google Drive attachments (#14):
/// eligibility by backend, scope presence from the stored grant,
/// picker readiness, and the opt-in coordinator.
@Suite("GoogleDriveFeature")
@MainActor
struct GoogleDriveFeatureTests {
    private nonisolated static func account(
        backendIdentifier: String =
            BrevAccount.gmailAPIBackendIdentifier
    ) -> BrevAccount {
        BrevAccount(
            id: "acct1",
            displayName: "User",
            emailAddress: "user@gmail.com",
            backendIdentifier: backendIdentifier
        )
    }

    @Test("only Gmail API accounts are eligible")
    func eligibility() {
        let feature = GoogleDriveFeature { _ in nil }
        #expect(feature.isEligible(account: Self.account()))
        #expect(
            !feature.isEligible(
                account: Self.account(
                    backendIdentifier:
                    BrevAccount.imapSMTPBackendIdentifier
                )
            )
        )
    }

    /// Answers a file's metadata and records which access was used.
    private actor Drive {
        private(set) var authorizations: [String?] = []
        private let status: Int

        init(status: Int = 200) { self.status = status }

        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            authorizations.append(request.value(forHTTPHeaderField: "Authorization"))
            let json = #"{"id":"f1","name":"Plan","mimeType":"application/vnd.google-apps.folder","webViewLink":"https://drive.google.com/f1"}"#
            let response = HTTPURLResponse(
                url: request.url ?? URL(fileURLWithPath: "/"), statusCode: status, httpVersion: nil, headerFields: nil
            )
            return try (Data(json.utf8), #require(response))
        }
    }

    private func feature(drive: Drive, picker: @escaping GoogleDriveFeature.Picker) -> GoogleDriveFeature {
        GoogleDriveFeature(
            configuration: { $0 == "acct1" ? GoogleDriveSaveTestAccount.configuration : nil },
            client: GoogleDriveClient(transport: { try await drive.answer($0) }),
            picker: picker
        )
    }

    @Test("a choice opens the account's own Drive and reads the file with the access Google gave")
    func pick() async throws {
        let drive = Drive()
        var requests: [GoogleDrivePickerRequest] = []
        let feature = feature(drive: drive) { request in
            requests.append(request)
            return GoogleDriveSelection(fileIDs: ["f1"], accessToken: "drive-only", expiresAt: .distantFuture)
        }

        let pick = try await feature.pick(accountID: "acct1", mode: .folder, fileIDs: ["f1"])

        #expect(requests == [GoogleDrivePickerRequest(accountEmail: "user@gmail.com", mode: .folder, fileIDs: ["f1"])])
        #expect(pick == GoogleDrivePick(
            id: "f1", name: "Plan", mimeType: "application/vnd.google-apps.folder",
            url: "https://drive.google.com/f1", isFolder: true
        ))
        #expect(await drive.authorizations == ["Bearer drive-only"])
    }

    @Test("expired access and other accounts never reach Google Drive")
    func accessIsLimited() async {
        let drive = Drive()
        let feature = feature(drive: drive) { _ in
            GoogleDriveSelection(fileIDs: ["f1"], accessToken: "old", expiresAt: .distantPast)
        }

        await #expect(throws: GoogleDriveClient.DriveError.authenticationRequired) {
            try await feature.pick(accountID: "acct1", mode: .files)
        }
        await #expect(throws: GoogleDriveClient.DriveError.authenticationRequired) {
            try await feature.files.download(fileID: "f1", accountID: "acct2")
        }
        await #expect(throws: MailBackendError.self) {
            try await feature.pick(accountID: "acct2", mode: .files)
        }
        #expect(await drive.authorizations.isEmpty)
    }

    @Test("a closed page and an empty answer are told apart", arguments: [true, false])
    func nothingChosen(isCancelled: Bool) async {
        let drive = Drive()
        let feature = feature(drive: drive) { _ in
            if isCancelled { throw GoogleDrivePickerError.cancelled }
            return GoogleDriveSelection(fileIDs: [], accessToken: "token", expiresAt: .distantFuture)
        }

        await #expect(throws: isCancelled ? GoogleDrivePickerError.cancelled : .nothingChosen) {
            try await feature.pick(accountID: "acct1", mode: .files)
        }
        #expect(await drive.authorizations.isEmpty)
    }

    @Test("cancellation during token lookup prevents the client request")
    func cancellationWhileResolvingToken() async {
        final class Requests: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [URLRequest] = []

            func append(_ request: URLRequest) {
                lock.lock()
                storage.append(request)
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return storage.count
            }
        }

        let gate = GoogleDriveSaveTestGate()
        let requests = Requests()
        let client = GoogleDriveClient(transport: { request in
            requests.append(request)
            return (
                Data(#"{"id":"f1","name":"File.pdf","mimeType":"application/pdf"}"#.utf8),
                HTTPURLResponse(
                    url: URL(string: "https://www.googleapis.com")!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
            )
        })
        let service = GoogleDriveFileService(
            client: client,
            accessToken: { _ in
                await gate.pause()
                return "token"
            }
        )
        let pending = Task {
            try await service.metadata(fileID: "f1", accountID: "acct1")
        }
        await gate.waitUntilEntered()
        pending.cancel()
        await gate.release()
        await #expect(throws: CancellationError.self) {
            _ = try await pending.value
        }
        #expect(requests.count == 0)
    }
}
