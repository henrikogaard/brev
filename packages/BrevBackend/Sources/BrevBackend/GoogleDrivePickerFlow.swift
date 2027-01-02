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

import AuthenticationServices
import Foundation

/// What the user chooses on Google's page: files to use, or a folder to save in.
public enum GoogleDrivePickerMode: Sendable {
    case files
    case folder
}

/// One visit to Google's page for choosing Drive files.
public struct GoogleDrivePickerRequest: Sendable, Hashable {
    /// The Google account whose Drive is opened.
    public let accountEmail: String
    public let mode: GoogleDrivePickerMode
    /// The only files to show, or empty to show the whole Drive.
    public let fileIDs: [String]

    public init(accountEmail: String, mode: GoogleDrivePickerMode, fileIDs: [String] = []) {
        self.accountEmail = accountEmail
        self.mode = mode
        self.fileIDs = fileIDs
    }
}

/// What the user chose, with the short-lived access Google gave for it.
public struct GoogleDriveSelection: Sendable, Hashable {
    public let fileIDs: [String]
    /// Covers `drive.file` only. Brev keeps it in memory and never stores it.
    public let accessToken: String
    public let expiresAt: Date

    public init(fileIDs: [String], accessToken: String, expiresAt: Date) {
        self.fileIDs = fileIDs
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }
}

/// Why Google's page gave Brev nothing to work with.
public enum GoogleDrivePickerError: Error, Sendable, Equatable, LocalizedError {
    /// The user closed the page or declined.
    case cancelled
    case nothingChosen
    case accessNotGranted
    /// The user chose from the Drive of another Google account.
    case otherAccount(expected: String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            String(localized: "Nothing was chosen in Google Drive.", bundle: .module)
        case .nothingChosen:
            String(localized: "Google Drive didn't say what you chose. Try again.", bundle: .module)
        case .accessNotGranted:
            String(localized: "Google Drive didn't give Brev access to what you chose. Try again.", bundle: .module)
        case .otherAccount(let expected):
            String(localized: "That was another Google account. Choose \(expected) on Google's page.", bundle: .module)
        }
    }
}

/// Google's picker for desktop and mobile apps. It is part of the sign-in page,
/// so it runs in the system browser sheet with `drive.file` as its only scope.
/// https://developers.google.com/workspace/drive/picker/guides/overview-desktop
public extension GoogleOAuthFlow {
    /// Lets the user choose Drive files or a folder on Google's own page.
    /// - Parameters:
    ///   - request: The account and what to choose.
    ///   - presentationContext: The window to anchor the web sheet on.
    /// - Returns: The IDs of what was chosen and access to exactly that.
    func chooseDriveFiles(
        _ request: GoogleDrivePickerRequest,
        presentationContext: ASPresentationAnchor
    ) async throws -> GoogleDriveSelection {
        let authorization: Authorization
        let selected: (fileIDs: [String], code: String)
        do {
            authorization = try await authorize(presentationContext: presentationContext) { state, pkce, redirectURI in
                self.buildDrivePickerURL(request, state: state, pkce: pkce, redirectURI: redirectURI)
            }
            selected = try Self.extractDriveSelection(from: authorization.callbackURL, expectedState: authorization.state)
        } catch GoogleOAuthFlowError.userCancelled {
            throw GoogleDrivePickerError.cancelled
        } catch GoogleOAuthFlowError.authorizationFailed(error: "access_denied", description: _) {
            throw GoogleDrivePickerError.cancelled
        }
        let data = try await exchangeCode(
            selected.code, codeVerifier: authorization.pkce.verifier, redirectURI: authorization.redirectURI
        )
        let access = try Self.decodeDriveAccess(from: data)
        let email = try await GoogleDriveClient().accountEmail(accessToken: access.token)
        guard email.caseInsensitiveCompare(request.accountEmail) == .orderedSame else {
            throw GoogleDrivePickerError.otherAccount(expected: request.accountEmail)
        }
        return GoogleDriveSelection(fileIDs: selected.fileIDs, accessToken: access.token, expiresAt: access.expiresAt)
    }
}

extension GoogleOAuthFlow {
    func buildDrivePickerURL(
        _ request: GoogleDrivePickerRequest,
        state: String,
        pkce: PKCECodePair,
        redirectURI: String
    ) -> URL {
        var items = authorizationQueryItems(
            scope: GoogleDriveClient.scope, state: state, pkce: pkce, redirectURI: redirectURI
        )
        items += [
            // Google shows the file chooser only together with a fresh consent.
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "trigger_onepick", value: "true"),
            URLQueryItem(name: "login_hint", value: request.accountEmail),
        ]
        if request.mode == .folder {
            items += [
                URLQueryItem(name: "allow_folder_selection", value: "true"),
                URLQueryItem(name: "mimetypes", value: GoogleDriveClient.folderMimeType),
            ]
        }
        if !request.fileIDs.isEmpty {
            items.append(URLQueryItem(name: "file_ids", value: request.fileIDs.joined(separator: ",")))
        }
        return authorizationURL(queryItems: items)
    }

    /// Reads the chosen IDs and the code from Google's callback.
    nonisolated static func extractDriveSelection(
        from url: URL,
        expectedState: String
    ) throws -> (fileIDs: [String], code: String) {
        let code = try extractAuthorizationCode(from: url, expectedState: expectedState)
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "picked_file_ids" }?.value ?? ""
        let fileIDs = value.split(separator: ",").map(String.init).filter(GoogleDriveClient.isValidFileID)
        guard !fileIDs.isEmpty else { throw GoogleDrivePickerError.nothingChosen }
        return (fileIDs, code)
    }

    nonisolated static func decodeDriveAccess(
        from data: Data,
        now: Date = Date()
    ) throws -> (token: String, expiresAt: Date) {
        struct Response: Decodable {
            let access_token: String
            let expires_in: Int?
            let scope: String?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), !response.access_token.isEmpty else {
            throw GoogleOAuthFlowError.malformedTokenResponse(reason: "missing access_token")
        }
        // Google names the scopes only when they differ from the request.
        if let scope = response.scope, !scope.split(separator: " ").contains(Substring(GoogleDriveClient.scope)) {
            throw GoogleDrivePickerError.accessNotGranted
        }
        return (response.access_token, now.addingTimeInterval(TimeInterval(response.expires_in ?? 3600)))
    }
}
