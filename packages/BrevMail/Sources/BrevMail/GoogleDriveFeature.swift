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
import BrevDesign
import Foundation
import Observation

/// The file operations the Drive attachment flows need (#14).
/// `GoogleDriveClient` conforms; tests substitute a recording
/// double so the view layer never touches the network.
public protocol DriveFileServing: Sendable {
    /// Metadata for one file the account's grant covers.
    func metadata(
        fileID: String,
        accountID: BrevAccount.ID
    ) async throws -> GoogleDriveClient.File
    /// Downloads a binary file's bytes.
    func download(
        fileID: String,
        accountID: BrevAccount.ID
    ) async throws -> Data
    /// Exports a workspace document into a concrete MIME type.
    func export(
        fileID: String,
        mimeType: String,
        accountID: BrevAccount.ID
    ) async throws -> Data
    /// Uploads bytes into the chosen folder as a new file.
    @discardableResult
    func create(
        name: String,
        mimeType: String,
        data: Data,
        parentFolderID: String?,
        accountID: BrevAccount.ID,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> GoogleDriveClient.File
    /// Looks for a visible file with this name in the selected folder.
    /// A name match does not identify the creator.
    func existingFile(
        named name: String,
        inFolderID folderID: String?,
        accountID: BrevAccount.ID
    ) async throws -> GoogleDriveClient.File?
    /// Overwrites the chosen file's bytes through the save flow's
    /// "Replace existing" path.
    @discardableResult
    func update(
        fileID: String,
        mimeType: String,
        data: Data,
        accountID: BrevAccount.ID,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> GoogleDriveClient.File
}

/// Adapts the stateless `GoogleDriveClient` to the account-scoped
/// seam by resolving the account's Drive access per call.
public struct GoogleDriveFileService: DriveFileServing {
    private let client: GoogleDriveClient
    private let accessToken: @Sendable (BrevAccount.ID) async throws -> String

    public init(
        client: GoogleDriveClient = GoogleDriveClient(),
        accessToken: @escaping @Sendable (BrevAccount.ID) async throws -> String
    ) {
        self.client = client
        self.accessToken = accessToken
    }

    public func metadata(
        fileID: String,
        accountID: BrevAccount.ID
    ) async throws -> GoogleDriveClient.File {
        try await withAccessToken(accountID) { token in
            try await client.metadata(fileID: fileID, accessToken: token)
        }
    }

    public func download(
        fileID: String,
        accountID: BrevAccount.ID
    ) async throws -> Data {
        try await withAccessToken(accountID) { token in
            try await client.download(fileID: fileID, accessToken: token)
        }
    }

    public func export(
        fileID: String,
        mimeType: String,
        accountID: BrevAccount.ID
    ) async throws -> Data {
        try await withAccessToken(accountID) { token in
            try await client.export(
                fileID: fileID,
                mimeType: mimeType,
                accessToken: token
            )
        }
    }

    @discardableResult
    public func create(
        name: String,
        mimeType: String,
        data: Data,
        parentFolderID: String?,
        accountID: BrevAccount.ID,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> GoogleDriveClient.File {
        try await withAccessToken(accountID) { token in
            try await client.create(
                name: name,
                mimeType: mimeType,
                data: data,
                parentFolderID: parentFolderID,
                accessToken: token,
                onProgress: onProgress
            )
        }
    }

    public func existingFile(
        named name: String,
        inFolderID folderID: String?,
        accountID: BrevAccount.ID
    ) async throws -> GoogleDriveClient.File? {
        try await withAccessToken(accountID) { token in
            try await client.existingFile(
                named: name,
                inFolderID: folderID,
                accessToken: token
            )
        }
    }

    @discardableResult
    public func update(
        fileID: String,
        mimeType: String,
        data: Data,
        accountID: BrevAccount.ID,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> GoogleDriveClient.File {
        try await withAccessToken(accountID) { token in
            try await client.update(
                fileID: fileID,
                mimeType: mimeType,
                data: data,
                accessToken: token,
                onProgress: onProgress
            )
        }
    }

    private func withAccessToken<Value>(
        _ accountID: BrevAccount.ID,
        operation: (String) async throws -> Value
    ) async throws -> Value {
        let token = try await accessToken(accountID)
        try Task.checkCancellation()
        let result = try await operation(token)
        try Task.checkCancellation()
        return result
    }
}

/// The access Google gave with the user's last choice, per account. It lives
/// in memory only and is gone when it expires or Brev quits.
actor GoogleDriveAccessStore {
    private var access: [BrevAccount.ID: (token: String, expiresAt: Date)] = [:]

    func set(_ selection: GoogleDriveSelection, for accountID: BrevAccount.ID) {
        access[accountID] = (selection.accessToken, selection.expiresAt)
    }

    func token(for accountID: BrevAccount.ID, now: Date = Date()) throws -> String {
        guard let current = access[accountID], current.expiresAt > now else {
            throw GoogleDriveClient.DriveError.authenticationRequired
        }
        return current.token
    }
}

/// Observable owner of the Google Drive attachment feature (#14).
///
/// Nothing goes to Google Drive until the user agrees in Brev. Each choice
/// then opens Google's own page, which asks for `drive.file` alone and gives
/// Brev short-lived access to what was chosen. That access is separate from
/// the account's stored mail grant and never changes it.
@Observable
@MainActor
public final class GoogleDriveFeature {
    /// Opens Google's page and returns what the user chose.
    public typealias Picker = @MainActor (GoogleDrivePickerRequest) async throws -> GoogleDriveSelection

    private let configuration:
        @Sendable (BrevAccount.ID) async -> GoogleOAuthAccountConfiguration?
    private let picker: Picker?
    private let access: GoogleDriveAccessStore
    /// The file operations on what the user chose.
    public let files: any DriveFileServing
    /// The accounts the user has agreed to use Drive with since Brev started.
    private var enabledAccountIDs: Set<BrevAccount.ID> = []

    /// - Parameters:
    ///   - configuration: The stored Google sign-in of an account.
    ///   - client: Talks to Google Drive.
    ///   - picker: Opens Google's page; nil where Brev can't show it.
    public convenience init(
        configuration: @escaping @Sendable (BrevAccount.ID) async -> GoogleOAuthAccountConfiguration?,
        client: GoogleDriveClient = GoogleDriveClient(),
        picker: Picker? = nil
    ) {
        let access = GoogleDriveAccessStore()
        self.init(
            configuration: configuration,
            files: GoogleDriveFileService(client: client) { try await access.token(for: $0) },
            access: access,
            picker: picker
        )
    }

    init(
        configuration: @escaping @Sendable (BrevAccount.ID) async -> GoogleOAuthAccountConfiguration?,
        files: any DriveFileServing,
        access: GoogleDriveAccessStore = GoogleDriveAccessStore(),
        picker: Picker? = nil
    ) {
        self.configuration = configuration
        self.files = files
        self.access = access
        self.picker = picker
    }

    /// Whether the account is a Gmail API account — the only accounts
    /// Drive can attach to. Non-Google accounts never see the actions.
    public func isEligible(account: BrevAccount) -> Bool {
        account.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier
    }

    /// Whether the account ID belongs to a Gmail API account — used
    /// where only the identity is known (calendar sources link by
    /// account ID). A stored Google OAuth configuration exists only
    /// for Gmail API accounts.
    public func isEligible(accountID: BrevAccount.ID) async -> Bool {
        await configuration(accountID) != nil
    }

    /// Whether the user has agreed to open Google Drive for the account.
    public func isEnabled(accountID: BrevAccount.ID) -> Bool {
        enabledAccountIDs.contains(accountID)
    }

    /// Records that the user agreed. Google asks for its own permission next.
    public func enable(accountID: BrevAccount.ID) {
        enabledAccountIDs.insert(accountID)
    }

    /// Asks again next time, because Google no longer accepts Brev's access.
    public func disable(accountID: BrevAccount.ID) {
        enabledAccountIDs.remove(accountID)
    }

    /// Opens Google's page and returns the file or folder the user chose.
    /// - Parameter fileIDs: The only files to show, or empty to show the whole Drive.
    public func pick(
        accountID: BrevAccount.ID,
        mode: GoogleDrivePickerMode,
        fileIDs: [String] = []
    ) async throws -> GoogleDrivePick {
        guard let picker, let account = await configuration(accountID) else {
            throw MailBackendError.backendSpecific(
                message: String(
                    localized: "Google Drive isn't available right now. Restart Brev and try again.",
                    bundle: .module
                )
            )
        }
        let selection = try await picker(
            GoogleDrivePickerRequest(accountEmail: account.email, mode: mode, fileIDs: fileIDs)
        )
        try Task.checkCancellation()
        guard let fileID = selection.fileIDs.first else { throw GoogleDrivePickerError.nothingChosen }
        await access.set(selection, for: accountID)
        return try await GoogleDrivePick(files.metadata(fileID: fileID, accountID: accountID))
    }
}
