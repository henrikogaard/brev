import BrevBackend
import Foundation

// What Google's sign-in would hand over, made from the refresh token in
// BREV_LIVE_GMAIL_*. Shared by the Gmail API runner and the IMAP runner.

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

struct LiveGoogleSignIn {
    let clientID: String
    let clientSecret: String
    let refreshToken: String
    let accessToken: String
    let expiresAt: Date
    let grantedScopes: Set<String>
    let subject: String
    let email: String

    /// Values that must never reach the output.
    var secrets: [String] { [refreshToken, clientSecret, accessToken, email, subject] }

    /// Exchanges the refresh token and asks Google whose it is. Errors carry no server text.
    static func fromEnvironment() async throws -> LiveGoogleSignIn {
        let environment = ProcessInfo.processInfo.environment
        let clientID = environment["BREV_LIVE_GMAIL_CLIENT_ID"] ?? ""
        let clientSecret = environment["BREV_LIVE_GMAIL_CLIENT_SECRET"] ?? ""
        let refreshToken = environment["BREV_LIVE_GMAIL_REFRESH_TOKEN"] ?? ""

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

        var infoRequest = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        infoRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let info = try await http(infoRequest)
        guard info.status == 200, let subject = info.json["sub"] as? String,
              let address = info.json["email"] as? String
        else { throw SmokeError("Google user info failed (HTTP \(info.status))") }

        return LiveGoogleSignIn(
            clientID: clientID,
            clientSecret: clientSecret,
            refreshToken: refreshToken,
            accessToken: token,
            expiresAt: Date().addingTimeInterval(TimeInterval(refreshed.json["expires_in"] as? Int ?? 3000)),
            grantedScopes: Set((refreshed.json["scope"] as? String ?? "").split(separator: " ").map(String.init)),
            subject: subject,
            email: address
        )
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
