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

    // Block Sender can succeed without creating anything if the filter already exists.
    static func newBlockID(existing: Set<String>, matching: [String]) throws -> String {
        guard matching.count == 1, let id = matching.first, !id.isEmpty, !existing.contains(id) else {
            throw SmokeScopeError.unverifiedTarget
        }
        return id
    }
}

struct IMAPSmokeFixture {
    let subject: String
    let messageID = "<brev-live-\(UUID().uuidString)@brev.local>"

    func matchingUID(in listings: [(uid: Int, subject: String, messageID: String)]) throws -> Int? {
        let candidates = listings.filter { $0.subject == subject }
        guard !candidates.isEmpty else { return nil }
        let matches = candidates.filter { $0.messageID == messageID }
        guard matches.count == 1, let uid = matches.first?.uid else { throw SmokeScopeError.unverifiedTarget }
        return uid
    }
}

// Check every batch at the transport boundary, including later pages of a folder flush.
actor IMAPSmokeScope {
    private var allowed: [String: Set<Int>] = [:]
    private var createdFolders = Set<String>()

    func created(_ folder: String) {
        createdFolders.insert(folder)
    }

    func retire(_ folder: String, isEmpty: Bool) throws {
        guard isEmpty, createdFolders.remove(folder) != nil else { throw SmokeScopeError.unverifiedTarget }
        allowed[folder] = nil
    }

    func record(folder: String, uid: Int) {
        allowed[folder, default: []].insert(uid)
    }

    func validate(folder: String, uids: [Int]) throws {
        guard let known = allowed[folder], !uids.isEmpty, known.isSuperset(of: uids) else {
            throw SmokeScopeError.unverifiedTarget
        }
    }

    func consume(folder: String, uids: [Int]) throws {
        try validate(folder: folder, uids: uids)
        allowed[folder]?.subtract(uids)
    }
}
