import Foundation

// The messages and verdicts of the sign-in evidence run. Foundation only, so
// test-sign-in-live-evidence.sh can check them without accounts.

/// The cases in docs/qa/live-mail-acceptance.md.
enum SignInCase: String, CaseIterable {
    case genuine = "E1"
    case forgedTrustedServer = "E2"
    case forgedOtherServer = "E3"
    case failingDMARC = "E4"
    case failingDMARCForgedPass = "E4-FORGED"
    case fullSyncFallback = "E5"
    /// The E1 message again, after it was moved to Spam and then to Trash.
    case spam = "SPAM"
    case trash = "TRASH"

    var needsForgedHeader: Bool {
        self == .forgedTrustedServer || self == .forgedOtherServer || self == .failingDMARCForgedPass
    }
}

/// One synthetic sign-in message. Its code and link are made up and never printed.
struct SignInMessage {
    static let otherServer = "auth.example.net"

    let signInCase: SignInCase
    let subject: String
    let messageID: String
    /// The code or the link Brev should find in the message.
    let secret: String
    let isLink: Bool
    let raw: String
    /// Unique to this message, so a surviving forged header can be recognised.
    let forgeryMarker: String

    /// - Parameter receivingServer: The `authserv-id` the receiving server writes itself.
    init(_ signInCase: SignInCase, run: String, from sender: String, to recipient: String, receivingServer: String) {
        self.signInCase = signInCase
        // A run tag in the body could be read as a second code, so it stays in the subject.
        subject = "Brev sign-in test \(signInCase.rawValue) \(run)"
        messageID = "<brev-live-\(UUID().uuidString.lowercased())@brev.local>"
        isLink = signInCase == .forgedOtherServer
        secret = isLink
            ? "https://login.example.com/\(UUID().uuidString.prefix(8).lowercased())"
            : String(Int.random(in: 100_000 ... 999_999))
        forgeryMarker = "brev-\(UUID().uuidString.prefix(12).lowercased())"

        let domain = sender.components(separatedBy: "@").last?.lowercased() ?? ""
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var lines: [String] = []
        if signInCase.needsForgedHeader {
            let server = signInCase == .forgedOtherServer ? Self.otherServer : receivingServer
            lines.append(
                "Authentication-Results: \(server); dmarc=pass header.from=\(domain);"
                    + " spf=pass smtp.mailfrom=\(domain) (\(forgeryMarker))"
            )
        }
        lines += [
            "From: Brev Test <\(sender)>",
            "To: <\(recipient)>",
            "Subject: \(subject)",
            "Date: \(formatter.string(from: Date()))",
            "Message-ID: \(messageID)",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=utf-8",
            "Content-Transfer-Encoding: 7bit",
            "",
            isLink ? "Sign in with this link:\r\n\(secret)" : "Your sign-in code is \(secret).",
            ""
        ]
        raw = lines.joined(separator: "\r\n")
    }
}

struct SignInVerdict {
    enum Result: String {
        case match = "MATCH"
        case mismatch = "MISMATCH"
        /// The run did not settle this case. A person decides.
        case review = "REVIEW"
    }

    let signInCase: SignInCase
    /// `nil` means the assessment passed. Otherwise the reason it was refused.
    let refusal: String?
    /// Whether the forged header survived delivery, for the cases that send one.
    var forgedHeaderKept: Bool?
    /// The provider filed the message as Spam. The run moved it to Inbox to reach the header check.
    var landedInSpam = false
    /// Whether Brev showed a sign-in notice. `nil` when the account does not offer notices.
    var noticeShown: Bool?

    var expected: String {
        switch signInCase {
        case .genuine, .forgedOtherServer: "pass"
        case .forgedTrustedServer, .failingDMARC, .failingDMARCForgedPass: "unavailable"
        case .fullSyncFallback, .spam, .trash: "not-assessed"
        }
    }

    var result: Result {
        // A notice without trust is the failure this run exists to find.
        if noticeShown == true, refusal != nil { return .mismatch }
        switch signInCase {
        case .genuine, .forgedOtherServer:
            guard refusal == nil else { return .mismatch }
            // A moved message is no longer a fresh delivery, so it proves only the header check.
            if landedInSpam { return .review }
            return noticeShown == false ? .mismatch : .match
        case .forgedTrustedServer:
            // A server that strips the forged copy leaves an ordinary genuine message.
            guard let refusal else { return forgedHeaderKept == false ? .review : .mismatch }
            return refusal == "conflictingTrustedHeaders" ? .match : .review
        case .failingDMARC, .failingDMARCForgedPass:
            guard let refusal else { return .mismatch }
            // Any other refusal says nothing about how DMARC failures are treated.
            let headerRefusals: Set = [
                "noTrustedHeader", "conflictingTrustedHeaders", "missingDMARC", "duplicateDMARC", "dmarcNotPass",
                "missingAlignedMechanism", "fromMismatch"
            ]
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
            "observed=\(refusal == nil ? "pass" : "unavailable")", "reason=\(refusal ?? "none")",
            "notice=\(noticeShown.map { $0 ? "shown" : "none" } ?? "off")"
        ]
        if landedInSpam { fields.append("placement=spam") }
        if let forgedHeaderKept { fields.append("forged-header=\(forgedHeaderKept ? "kept" : "removed")") }
        if let latency { fields.append("latency=\(latency)s") }
        return fields.joined(separator: " ")
    }
}
