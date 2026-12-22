import Foundation

// Shared by the generated executables and their offline, synthetic checks.
enum SmokeScopeError: LocalizedError {
    case unverifiedTarget

    var errorDescription: String? {
        "Refusing to mutate an object whose ownership by this run could not be verified."
    }
}

enum GmailSmokeScope {
    static func isDelivery(id: String, subject: String, sentID: String, expectedSubject: String) -> Bool {
        !sentID.isEmpty && id == sentID && subject == expectedSubject
    }

    // A concurrent matching filter must never become a cleanup target.
    static func newBlockID(saved: String, existing: Set<String>, matching: [String]) throws -> String {
        guard !saved.isEmpty, !existing.contains(saved), matching == [saved] else {
            throw SmokeScopeError.unverifiedTarget
        }
        return saved
    }
}

struct IMAPSmokeFixture {
    let subject: String
    let messageID: String

    init(subject: String, messageID: String = "<brev-live-\(UUID().uuidString)@brev.local>") {
        self.subject = subject
        self.messageID = messageID
    }

    func matchingUID(in listings: [(uid: Int, subject: String, messageID: String)]) throws -> Int? {
        let candidates = listings.filter { $0.subject == subject }
        guard !candidates.isEmpty else { return nil }
        let matches = candidates.filter { $0.messageID == messageID }
        guard matches.count == 1, let uid = matches.first?.uid else { throw SmokeScopeError.unverifiedTarget }
        return uid
    }

    /// Every copy of a message this run submitted. A duplicate delivery repeats the
    /// Message-ID, so all exact matches belong to the run and a near match never does.
    func ownedUIDs(in listings: [(uid: Int, subject: String, messageID: String)]) -> [Int] {
        listings.filter { $0.subject == subject && $0.messageID == messageID }.map(\.uid)
    }
}

// Check every batch at the transport boundary, including later pages of a folder flush.
actor IMAPSmokeScope {
    private var generations: [String: Int] = [:]
    private var allowed: [String: Set<Int>] = [:]
    private var createdFolders = Set<String>()

    // Pin the first generation even after all its UIDs have been consumed.
    // A later cleanup search must not reauthorize a replacement mailbox.
    private func bind(_ folder: String, uidValidity: Int?) throws {
        guard let uidValidity, uidValidity > 0, UInt32(exactly: uidValidity) != nil,
              generations[folder] == nil || generations[folder] == uidValidity
        else { throw SmokeScopeError.unverifiedTarget }
        generations[folder] = uidValidity
    }

    func created(_ folder: String, uidValidity: Int) throws {
        try bind(folder, uidValidity: uidValidity)
        createdFolders.insert(folder)
    }

    func retire(_ folder: String) throws -> Int {
        guard let validity = generations[folder], createdFolders.remove(folder) != nil else {
            throw SmokeScopeError.unverifiedTarget
        }
        allowed[folder] = nil
        return validity
    }

    func record(folder: String, uid: Int, uidValidity: Int?) throws {
        guard uid > 0, UInt32(exactly: uid) != nil else { throw SmokeScopeError.unverifiedTarget }
        try bind(folder, uidValidity: uidValidity)
        allowed[folder, default: []].insert(uid)
    }

    func validate(folder: String, uids: [Int]) throws -> Int {
        guard let validity = generations[folder], let known = allowed[folder],
              !uids.isEmpty, known.isSuperset(of: uids)
        else { throw SmokeScopeError.unverifiedTarget }
        return validity
    }

    func consume(folder: String, uids: [Int]) throws -> Int {
        let validity = try validate(folder: folder, uids: uids)
        allowed[folder]?.subtract(uids)
        return validity
    }
}
