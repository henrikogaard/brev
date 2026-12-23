import Foundation

// Shared by the generated live runners. Foundation only, so the offline checks
// can exercise the output rules and the verdicts without building a package.

struct SmokeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Strips anything a server or an error may repeat back to us.
enum SmokeRedaction {
    private static let rules: [(pattern: String, replacement: String)] = [
        (#"[A-Za-z][A-Za-z0-9+.\-]*://\S+"#, "<link>"),
        (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+"#, "<email>"),
        // Any long token, except the one common MIME type of that length.
        (#"(?!application/octet-stream\b)[A-Za-z0-9+/_\-]{24,}={0,2}"#, "<redacted>"),
        (#"(?<![\w.])[0-9]{4,8}(?![\w.])"#, "<number>")
    ]

    static func clean(_ text: String, secrets: [String] = []) -> String {
        var output = text
        // Longest first, so a secret that contains another one is removed whole.
        for secret in secrets.sorted(by: { $0.count > $1.count }) where secret.count >= 3 {
            output = output.replacingOccurrences(of: secret, with: "<redacted>")
            let encoded = Data(secret.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
            output = output.replacingOccurrences(of: encoded, with: "<redacted>")
        }
        for rule in rules {
            output = output.replacingOccurrences(of: rule.pattern, with: rule.replacement, options: .regularExpression)
        }
        return output.components(separatedBy: .newlines).joined(separator: " ")
    }
}

/// Prints step results and keeps credentials and addresses out of the output.
final class Reporter: @unchecked Sendable {
    private let lock = NSLock()
    private var failureCount = 0
    private var skipCount = 0
    private var secretValues: [String] = []

    var failures: Int { lock.withLock { failureCount } }
    var skips: Int { lock.withLock { skipCount } }

    func protect(_ values: [String]) {
        lock.withLock { secretValues += values.filter { !$0.isEmpty } }
    }

    func sanitize(_ text: String) -> String {
        SmokeRedaction.clean(text, secrets: lock.withLock { secretValues })
    }

    func pass(_ step: String) { print("PASS \(step)") }

    func skip(_ step: String, _ reason: String) {
        lock.withLock { skipCount += 1 }
        print("SKIP \(step): \(sanitize(reason))")
    }

    func fail(_ step: String, _ message: String) {
        lock.withLock { failureCount += 1 }
        print("FAIL \(step): \(sanitize(message))")
    }

    func fail(_ step: String, _ error: Error) {
        let detail = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        fail(step, "\(type(of: error)): \(detail)")
    }

    /// Something the code depends on that only a live server can answer. Never pass content or IDs.
    func fact(_ text: String) { print("FACT \(sanitize(text))") }

    @discardableResult
    func step(_ name: String, _ body: () async throws -> Void) async -> Bool {
        do {
            try await body()
            pass(name)
            return true
        } catch {
            fail(name, error)
            return false
        }
    }
}

func poll(_ seconds: TimeInterval, every interval: TimeInterval = 3, _ check: () async throws -> Bool) async throws -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
        if try await check() { return true }
        if Date() >= deadline { return false }
        try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
    }
}

/// Takes this process's connections through `URLSession.shared` down, like a Mac without network,
/// so the app's own wiring can be tested offline. Register it once with `URLProtocol.registerClass`.
final class NetworkSwitch: URLProtocol {
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var off = false
        var isOff: Bool {
            get { lock.withLock { off } }
            set { lock.withLock { off = newValue } }
        }
    }

    private static let state = State()

    static var isOff: Bool {
        get { state.isOff }
        set { state.isOff = newValue }
    }

    override static func canInit(with _: URLRequest) -> Bool { state.isOff }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

/// Counts the messages a run submits and stops it at its limit. Call `spend` right before every send.
final class SendBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var spent = 0

    init(limit: Int) { self.limit = limit }

    func spend() throws {
        try lock.withLock {
            guard spent < limit else { throw SmokeError("this run may send at most \(limit) messages") }
            spent += 1
        }
    }

    var summary: String { "INFO messages sent: \(lock.withLock { spent }) of at most \(limit)" }
}

/// The types and nesting of a MIME message, without names, IDs or text.
struct MIMEShape {
    let type: String
    var hasFilename = false
    var hasAttachmentID = false
    var hasData = false
    var parts: [MIMEShape] = []

    var description: String {
        let traits = [("filename", hasFilename), ("attachmentId", hasAttachmentID), ("data", hasData)].filter(\.1).map(\.0)
        let own = traits.isEmpty ? type : "\(type){\(traits.joined(separator: ","))}"
        return parts.isEmpty ? own : "\(own)(\(parts.map(\.description).joined(separator: ", ")))"
    }

    /// The first part of `type`, depth first.
    func part(ofType type: String) -> MIMEShape? {
        if self.type == type { return self }
        return parts.lazy.compactMap { $0.part(ofType: type) }.first
    }
}

/// What the servers show for one message after a send, a schedule or a cancel.
struct DeliveryObservation {
    var warnings: [String] = []
    /// Copies with this run's Message-ID in the recipient's Inbox and Junk.
    var delivered = 0
    /// Copies with this run's Message-ID in the sender's Sent folder.
    var sent = 0
    /// Copies with this run's Message-ID in the sender's Drafts folder.
    var drafts = 0
    /// Content, attachment or threading differences at the recipient.
    var damage: [String] = []

    /// Every way the observation differs from exactly `copies` clean deliveries.
    func problems(expecting copies: Int) -> [String] {
        var problems = warnings.map { "the send returned the warning \($0)" }
        if delivered != copies { problems.append("the recipient has \(delivered) copies, expected \(copies)") }
        if sent != copies { problems.append("Sent has \(sent) copies, expected \(copies)") }
        if drafts != 0 { problems.append("\(drafts) draft copies are left on the server") }
        return problems + damage
    }

    func require(copies: Int) throws {
        let problems = problems(expecting: copies)
        guard problems.isEmpty else { throw SmokeError(problems.joined(separator: "; ")) }
    }
}
