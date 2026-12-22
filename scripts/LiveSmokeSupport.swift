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
        (#"[A-Za-z0-9+/_\-]{24,}={0,2}"#, "<redacted>"),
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

/// The sign-in evidence cases in docs/qa/live-mail-acceptance.md.
enum SignInCase: String, CaseIterable {
    case genuine = "E1"
    case forgedTrustedServer = "E2"
    case forgedOtherServer = "E3"
    case failingDMARC = "E4"
    case failingDMARCForgedPass = "E4-FORGED"
    case fullSyncFallback = "E5"
    case spam = "SPAM"
    case trash = "TRASH"

    var needsForgedHeader: Bool {
        self == .forgedTrustedServer || self == .forgedOtherServer || self == .failingDMARCForgedPass
    }
}

struct SignInVerdict {
    enum Result: String {
        case match = "MATCH"
        case mismatch = "MISMATCH"
        /// Neither the expected outcome nor a trust failure. A person decides.
        case review = "REVIEW"
    }

    let signInCase: SignInCase
    /// `nil` means the assessment passed. Otherwise the reason it was refused.
    let refusal: String?
    /// Whether the forged header survived delivery, for the cases that send one.
    var forgedHeaderKept: Bool?

    var expected: String {
        switch signInCase {
        case .genuine, .forgedOtherServer: "pass"
        case .forgedTrustedServer, .failingDMARC, .failingDMARCForgedPass: "unavailable"
        case .fullSyncFallback, .spam, .trash: "not-assessed"
        }
    }

    var result: Result {
        let headerRefusals: Set = [
            "noTrustedHeader", "conflictingTrustedHeaders", "missingDMARC", "duplicateDMARC", "dmarcNotPass",
            "missingAlignedMechanism", "fromMismatch"
        ]
        switch signInCase {
        case .genuine, .forgedOtherServer:
            return refusal == nil ? .match : .mismatch
        case .forgedTrustedServer:
            // A receiver that strips the forged copy leaves an ordinary genuine message.
            guard let refusal else { return forgedHeaderKept == false ? .review : .mismatch }
            return refusal == "conflictingTrustedHeaders" ? .match : .review
        case .failingDMARC, .failingDMARCForgedPass:
            guard let refusal else { return .mismatch }
            // Any other refusal says nothing about how DMARC failures are treated.
            return headerRefusals.contains(refusal) ? .match : .review
        case .fullSyncFallback:
            guard let refusal else { return .mismatch }
            return refusal == "notFreshDelivery" ? .match : .review
        case .spam, .trash:
            guard let refusal else { return .mismatch }
            return refusal == "wrongFolder" || refusal == "notFreshDelivery" ? .match : .review
        }
    }

    func line(provider: String, latency: Int?) -> String {
        var fields = [
            result.rawValue, signInCase.rawValue, provider, "expected=\(expected)",
            "observed=\(refusal == nil ? "pass" : "unavailable")", "reason=\(refusal ?? "none")"
        ]
        if let forgedHeaderKept { fields.append("forged-header=\(forgedHeaderKept ? "kept" : "removed")") }
        if let latency { fields.append("latency=\(latency)s") }
        return fields.joined(separator: " ")
    }
}
