import BrevBackend
import BrevGmail
import Foundation

// The Google test account from BREV_LIVE_GMAIL_*. Shared by the Gmail smoke, the
// sign-in evidence runner and the Calendar, Contacts, Tasks and Drive smoke.

struct LiveGmailAccount {
    let google: LiveGoogleSignIn
    let connector: GmailAccountConnector
    /// The stores the connector was built on. A relaunch builds a new connector on the same ones.
    let configurationStore: InMemoryGmailAccountConfigurationStore
    let tokenStore: MemoryTokenStore
    let supportURL: URL

    var accessToken: String { google.accessToken }
    var email: String { google.email }
    var grantedScopes: Set<String> { google.grantedScopes }
    /// Holds the cache of this run only. The caller removes it.
    var storeURL: URL { GmailAccountConnector.defaultStoreURL(applicationSupportURL: supportURL) }

    /// Exchanges the refresh token for what the sign-in flow would hand over, and
    /// builds the app's connector with stores that end with this run.
    static func signIn(reporter: Reporter, workDirectory: URL) async throws -> LiveGmailAccount {
        let google = try await LiveGoogleSignIn.fromEnvironment()
        reporter.protect(google.secrets)
        return LiveGmailAccount(google: google, supportURL: workDirectory)
    }

    /// Without `configurationStore` and `tokenStore` this is a device that has never seen the account.
    init(
        google: LiveGoogleSignIn,
        supportURL: URL,
        configurationStore: InMemoryGmailAccountConfigurationStore = InMemoryGmailAccountConfigurationStore(),
        tokenStore: MemoryTokenStore = MemoryTokenStore()
    ) {
        self.google = google
        self.supportURL = supportURL
        self.configurationStore = configurationStore
        self.tokenStore = tokenStore
        connector = GmailAccountConnector.standard(
            applicationSupportURL: supportURL,
            configurationStore: configurationStore,
            tokenStore: tokenStore,
            googleClientID: google.clientID,
            relatedConversationConsent: nil,
            attachmentIndexConsent: nil,
            storeCipher: .processEphemeral
        )
    }

    var oauthResult: GoogleOAuthResult {
        GoogleOAuthResult(
            accessToken: google.accessToken,
            refreshToken: google.refreshToken,
            email: google.email,
            expiresAt: google.expiresAt,
            subject: google.subject,
            grantedScopes: google.grantedScopes
        )
    }

    func connect() async throws -> GmailConnectedAccount {
        try await connector.provision(oauthResult)
    }
}
