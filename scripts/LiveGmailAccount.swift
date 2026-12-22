import BrevBackend
import BrevGmail
import Foundation

// The Google test account from BREV_LIVE_GMAIL_*. Shared by the Gmail smoke, the
// sign-in evidence runner and the Calendar, Contacts, Tasks and Drive smoke.

actor MemoryTokenStore: TokenStore {
    private var tokens: [String: Token] = [:]

    func token(for accountID: String) async -> Token? { tokens[accountID] }
    func setToken(_ token: Token, for accountID: String) async throws { tokens[accountID] = token }
    func clearToken(for accountID: String) async { tokens[accountID] = nil }
}

struct HTTPResult {
    let status: Int
    let data: Data

    var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

func http(_ request: URLRequest) async throws -> HTTPResult {
    let (data, response) = try await URLSession.shared.data(for: request)
    return HTTPResult(status: (response as? HTTPURLResponse)?.statusCode ?? -1, data: data)
}

struct LiveGmailAccount {
    let accessToken: String
    let email: String
    let grantedScopes: Set<String>
    let connector: GmailAccountConnector
    /// Holds the cache of this run only. The caller removes it.
    let storeURL: URL
    let tokenStore: MemoryTokenStore
    let oauthResult: GoogleOAuthResult

    /// Exchanges the refresh token for what the sign-in flow would hand over, and
    /// builds the app's connector with stores that end with this run.
    static func signIn(reporter: Reporter, workDirectory: URL) async throws -> LiveGmailAccount {
        let environment = ProcessInfo.processInfo.environment
        let clientID = environment["BREV_LIVE_GMAIL_CLIENT_ID"] ?? ""
        let clientSecret = environment["BREV_LIVE_GMAIL_CLIENT_SECRET"] ?? ""
        let refreshToken = environment["BREV_LIVE_GMAIL_REFRESH_TOKEN"] ?? ""
        reporter.protect([refreshToken, clientSecret])

        var form = ["grant_type": "refresh_token", "client_id": clientID, "refresh_token": refreshToken]
        if !clientSecret.isEmpty { form["client_secret"] = clientSecret }
        var tokenRequest = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        tokenRequest.httpMethod = "POST"
        tokenRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenRequest.httpBody = formEncode(form)
        let refreshed = try await http(tokenRequest)
        guard refreshed.status == 200, let token = refreshed.json["access_token"] as? String else {
            let code = refreshed.json["error"] as? String ?? "unknown"
            throw SmokeError("Google rejected the refresh token (HTTP \(refreshed.status), \(code))")
        }
        reporter.protect([token])

        var infoRequest = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        infoRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let info = try await http(infoRequest)
        guard info.status == 200, let subject = info.json["sub"] as? String,
              let address = info.json["email"] as? String
        else { throw SmokeError("Google user info failed (HTTP \(info.status))") }
        reporter.protect([address, subject])

        let tokenStore = MemoryTokenStore()
        let scopes = Set((refreshed.json["scope"] as? String ?? "").split(separator: " ").map(String.init))
        return LiveGmailAccount(
            accessToken: token,
            email: address,
            grantedScopes: scopes,
            connector: GmailAccountConnector.standard(
                applicationSupportURL: workDirectory,
                configurationStore: InMemoryGmailAccountConfigurationStore(),
                tokenStore: tokenStore,
                googleClientID: clientID,
                relatedConversationConsent: nil,
                attachmentIndexConsent: nil,
                storeCipher: .processEphemeral
            ),
            storeURL: GmailAccountConnector.defaultStoreURL(applicationSupportURL: workDirectory),
            tokenStore: tokenStore,
            oauthResult: GoogleOAuthResult(
                accessToken: token,
                refreshToken: refreshToken,
                email: address,
                expiresAt: Date().addingTimeInterval(TimeInterval(refreshed.json["expires_in"] as? Int ?? 3000)),
                subject: subject,
                grantedScopes: scopes
            )
        )
    }

    func connect() async throws -> GmailConnectedAccount {
        try await connector.provision(oauthResult)
    }

    private static func formEncode(_ items: [String: String]) -> Data {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        let pairs = items.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }
}
