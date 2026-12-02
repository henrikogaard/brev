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
@testable import BrevMicrosoftGraph
import Foundation
import Testing

@Suite("MicrosoftGraphOAuthScopes")
struct MicrosoftGraphOAuthScopesTests {
    @Test("core Graph scopes include OIDC + User.Read + Mail.ReadWrite + Mail.Send without shared scopes")
    func coreMailScopesExcludeSharedByDefault() {
        let scopes = MicrosoftGraphOAuthScopes.scopes(includeSharedMailboxes: false)
        #expect(scopes == [
            "openid",
            "profile",
            "email",
            "offline_access",
            "User.Read",
            "Mail.ReadWrite",
            "Mail.Send"
        ])
        #expect(!scopes.contains(MicrosoftGraphOAuthScopes.mailReadWriteShared))
        #expect(!scopes.contains(MicrosoftGraphOAuthScopes.mailSendShared))
    }

    @Test("opt-in shared mailbox scopes append Mail.ReadWrite.Shared and Mail.Send.Shared")
    func incrementalSharedMailboxScopes() {
        let scopes = MicrosoftGraphOAuthScopes.scopes(includeSharedMailboxes: true)
        #expect(scopes.contains(MicrosoftGraphOAuthScopes.mailReadWriteShared))
        #expect(scopes.contains(MicrosoftGraphOAuthScopes.mailSendShared))
        #expect(MicrosoftGraphOAuthScopes.hasCoreMailAccess(Set(scopes)))
        #expect(MicrosoftGraphOAuthScopes.hasSharedMailboxAccess(Set(scopes)))
        #expect(MicrosoftGraphOAuthScopes.hasSharedMailboxSendAccess(Set(scopes)))
    }

    @Test("normalizes full Graph scope URIs and strips legacy Outlook IMAP/SMTP scopes")
    func normalizesURIsAndFiltersLegacyIMAPScopes() {
        let existing: Set<String> = [
            "https://graph.microsoft.com/Mail.ReadWrite",
            "https://outlook.office.com/IMAP.AccessAsUser.All",
            "https://outlook.office.com/SMTP.Send"
        ]
        let scopes = MicrosoftGraphOAuthScopes.scopes(
            includeSharedMailboxes: false,
            existingGranted: existing
        )
        #expect(!scopes.contains(where: { $0.contains("outlook.office.com") }))
        #expect(scopes.filter { $0.caseInsensitiveCompare("Mail.ReadWrite") == .orderedSame }.count == 1)
        #expect(
            MicrosoftGraphOAuthScopes.hasCoreMailAccess([
                "https://graph.microsoft.com/Mail.ReadWrite",
                "https://graph.microsoft.com/Mail.Send"
            ])
        )
    }

    @Test("preserves OutlookOAuthFlow default IMAP/SMTP scopes without regression")
    @MainActor
    func existingOutlookIMAPScopesRemainIntact() throws {
        // Default OutlookOAuthFlow must still request Outlook IMAP/SMTP scopes for legacy accounts.
        #expect(OutlookOAuthFlow.scopes.contains("https://outlook.office.com/IMAP.AccessAsUser.All"))
        #expect(OutlookOAuthFlow.scopes.contains("https://outlook.office.com/SMTP.Send"))

        let imapFlow = OutlookOAuthFlow(clientID: "cid-imap")
        let imapURL = imapFlow.buildAuthorizationURL(state: "s1")
        let imapComponents = try #require(URLComponents(url: imapURL, resolvingAgainstBaseURL: false))
        let imapScopeParam = imapComponents.queryItems?.first(where: { $0.name == "scope" })?.value ?? ""
        #expect(imapScopeParam.contains("IMAP.AccessAsUser.All"))
        #expect(imapScopeParam.contains("SMTP.Send"))
        #expect(!imapScopeParam.contains("Mail.ReadWrite"))

        // Graph flow requests Graph scopes only.
        let graphFlow = MicrosoftGraphOAuthScopes.makeOAuthFlow(
            clientID: "cid-graph",
            includeSharedMailboxes: true
        )
        let graphURL = graphFlow.buildAuthorizationURL(state: "s2")
        let graphComponents = try #require(URLComponents(url: graphURL, resolvingAgainstBaseURL: false))
        let graphScopeParam = graphComponents.queryItems?.first(where: { $0.name == "scope" })?.value ?? ""
        #expect(graphScopeParam.contains("Mail.ReadWrite"))
        #expect(graphScopeParam.contains("Mail.Send"))
        #expect(graphScopeParam.contains("Mail.ReadWrite.Shared"))
        #expect(!graphScopeParam.contains("IMAP.AccessAsUser.All"))
    }
}
