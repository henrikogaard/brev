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
import Foundation
import Testing

// MARK: - Helpers

private final class RevocationMockURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeRevocationSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RevocationMockURLProtocol.self]
    return URLSession(configuration: config)
}

private func revocationBodyString(_ request: URLRequest) -> String {
    if let data = request.httpBody {
        return String(decoding: data, as: UTF8.self)
    }
    guard let stream = request.httpBodyStream else { return "" }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let bufferSize = 4096
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let read = stream.read(buffer, maxLength: bufferSize)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return String(decoding: data, as: UTF8.self)
}

private final class CapturedRevocationRequest: @unchecked Sendable {
    var method: String?
    var url: URL?
    var contentType: String?
    var body = ""
    var callCount = 0
}

// MARK: - Tests

@Suite("GoogleOAuthTokenRevoker", .serialized)
struct GoogleOAuthTokenRevokerTests {
    @Test("revocableCredential prefers refresh token and falls back to access token")
    func revocableCredentialPreference() {
        let both = Token(
            accessToken: "access-1",
            refreshToken: "refresh-1",
            expiresAt: .distantFuture
        )
        #expect(GoogleOAuthTokenRevoker.revocableCredential(from: both) == "refresh-1")

        let accessOnly = Token(
            accessToken: " access-only ",
            refreshToken: "   ",
            expiresAt: .distantFuture
        )
        #expect(GoogleOAuthTokenRevoker.revocableCredential(from: accessOnly) == "access-only")

        let empty = Token(accessToken: "", refreshToken: "\n", expiresAt: .distantFuture)
        #expect(GoogleOAuthTokenRevoker.revocableCredential(from: empty) == nil)
    }

    @Test("revocation request uses POST form body and keeps credentials out of URL")
    func requestUsesFormBodyAndOmitsURLQuery() throws {
        let revoker = GoogleOAuthTokenRevoker()
        let request = revoker.buildRevocationRequest(credential: "tok+en/with=chars")

        #expect(request.httpMethod == "POST")
        #expect(request.url == GoogleOAuthTokenRevoker.revocationEndpoint)
        #expect(request.url?.query == nil)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let body = try #require(request.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == "token=tok%2Ben%2Fwith%3Dchars")
    }

    @Test("revoke posts refresh token and returns revoked on HTTP 200")
    func revokePostsRefreshTokenOnSuccess() async {
        let captured = CapturedRevocationRequest()
        RevocationMockURLProtocol.handler = { request in
            captured.callCount += 1
            captured.method = request.httpMethod
            captured.url = request.url
            captured.contentType = request.value(forHTTPHeaderField: "Content-Type")
            captured.body = revocationBodyString(request)
            let response = HTTPURLResponse(
                url: GoogleOAuthTokenRevoker.revocationEndpoint,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }
        let revoker = GoogleOAuthTokenRevoker(urlSession: makeRevocationSession())
        let token = Token(
            accessToken: "access-abc",
            refreshToken: "refresh-xyz+1",
            expiresAt: .distantFuture
        )

        let result = await revoker.revoke(token: token)

        #expect(result == .revoked)
        #expect(captured.callCount == 1)
        #expect(captured.method == "POST")
        #expect(captured.url?.query == nil)
        #expect(captured.contentType == "application/x-www-form-urlencoded")
        #expect(captured.body == "token=refresh-xyz%2B1")
    }

    @Test("revoke reports non-200 HTTP status and transport errors without throwing")
    func revokeHandlesHTTPErrorAndTransportFailure() async {
        RevocationMockURLProtocol.handler = { _ in
            let response = HTTPURLResponse(
                url: GoogleOAuthTokenRevoker.revocationEndpoint,
                statusCode: 400,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"error":"invalid_token"}"#.utf8))
        }
        let revoker = GoogleOAuthTokenRevoker(urlSession: makeRevocationSession())
        let token = Token(accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture)

        #expect(await revoker.revoke(token: token) == .failed(statusCode: 400))

        RevocationMockURLProtocol.handler = { _ in
            throw URLError(.notConnectedToInternet)
        }
        #expect(await revoker.revoke(token: token) == .transportError)
    }

    @Test("revoke makes no network request when token has no revocable credential")
    func revokeSkipsNetworkWhenEmpty() async {
        let captured = CapturedRevocationRequest()
        RevocationMockURLProtocol.handler = { _ in
            captured.callCount += 1
            throw URLError(.cannotConnectToHost)
        }
        let revoker = GoogleOAuthTokenRevoker(urlSession: makeRevocationSession())
        let empty = Token(accessToken: " ", refreshToken: "", expiresAt: .distantFuture)

        #expect(await revoker.revoke(token: empty) == .nothingToRevoke)
        #expect(captured.callCount == 0)
    }
}
