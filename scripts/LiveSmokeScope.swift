import Foundation

// Shared by the generated executables and their offline, synthetic checks.
enum SmokeScopeError: LocalizedError {
    case unverifiedTarget
    case invitesGuests

    var errorDescription: String? {
        switch self {
        case .unverifiedTarget: "Refusing to mutate an object whose ownership by this run could not be verified."
        case .invitesGuests: "Refusing to save an event with guests."
        }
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

/// What the Google Calendar, Contacts, Tasks and Drive smoke may change. Every request of the run passes
/// `check` before it leaves the Mac, also the ones that Brev's own services send.
final class GooglePIMSmokeScope: @unchecked Sendable {
    private let lock = NSLock()
    private let tag: String
    private var owned = Set<String>()
    private var leftovers: [String: URL] = [:]

    init(tag: String) { self.tag = tag }

    /// The addresses that delete what this run created and has not deleted yet.
    var remaining: [URL] { lock.withLock { leftovers.sorted { $0.key < $1.key }.map(\.value) } }

    /// Lets through reads, creates that carry the run tag, and changes to items the run created.
    func check(_ request: URLRequest) throws {
        guard let url = request.url, url.scheme == "https", let host = url.host(),
              ["www.googleapis.com", "people.googleapis.com", "tasks.googleapis.com"].contains(host)
        else { throw SmokeScopeError.unverifiedTarget }
        let method = request.httpMethod ?? "GET"
        if method == "GET" { return }
        if let guests = Self.json(request.httpBody ?? Data())["attendees"] as? [Any], !guests.isEmpty {
            throw SmokeScopeError.invitesGuests
        }
        if Self.creates(url) {
            guard method == "POST", request.httpBody?.range(of: Data(tag.utf8)) != nil else {
                throw SmokeScopeError.unverifiedTarget
            }
        } else {
            guard let id = Self.item(url), lock.withLock({ owned.contains(Self.series(id)) }) else {
                throw SmokeScopeError.unverifiedTarget
            }
        }
    }

    /// Takes the IDs from Google's answer. Nothing else makes an item this run's own.
    func record(_ request: URLRequest, status: Int, answer: Data) {
        guard let url = request.url, let method = request.httpMethod, method != "GET" else { return }
        lock.withLock {
            if method == "DELETE" {
                guard let id = Self.item(url), !url.path().hasSuffix(":deleteContactPhoto"),
                      [200, 204, 404, 410].contains(status) else { return }
                leftovers[id] = nil
                return
            }
            let item = Self.json(answer)
            guard (200 ..< 300).contains(status), let id = (item["resourceName"] ?? item["id"]) as? String,
                  !id.isEmpty, id == Self.series(id), let address = Self.deletion(of: id, after: url) else { return }
            owned.insert(id)
            leftovers[id] = address
        }
    }

    private static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// One date of a repeating event has the ID of the series and the date.
    private static func series(_ id: String) -> String {
        id.replacing(#/_[0-9]{8}(T[0-9]{6}Z)?$/#, with: "")
    }

    private static func creates(_ url: URL) -> Bool {
        let path = url.path()
        return path.wholeMatch(of: #//calendar/v3/calendars/[^/]+/events|/tasks/v1/lists/[^/]+/tasks/#) != nil
            || ["/v1/people:createContact", "/v1/contactGroups", "/upload/drive/v3/files"].contains(path)
    }

    private static func item(_ url: URL) -> String? {
        let path = url.path()
        let event = path.wholeMatch(of: #//calendar/v3/calendars/[^/]+/events/([^/]+)(?:/move)?/#)?.1
        let task = path.wholeMatch(of: #//tasks/v1/lists/[^/]+/tasks/([^/]+)(?:/move)?/#)?.1
        let contact = path.wholeMatch(
            of: #//v1/(people/[^/:]+):(?:updateContact|deleteContact|updateContactPhoto|deleteContactPhoto)/#
        )?.1
        let group = path.wholeMatch(of: #//v1/(contactGroups/[^/:]+)/#)?.1
        let file = path.wholeMatch(of: #/(?:/upload)?/drive/v3/files/([^/]+)/#)?.1
        return (event ?? task ?? contact ?? group ?? file).flatMap { String($0).removingPercentEncoding }
    }

    private static func deletion(of id: String, after url: URL) -> URL? {
        if id.hasPrefix("people/") { return URL(string: "https://people.googleapis.com/v1/\(id):deleteContact") }
        if id.hasPrefix("contactGroups/") { return URL(string: "https://people.googleapis.com/v1/\(id)") }
        guard let id = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(["_", "-"])) else { return nil }
        let path = url.path()
        if let list = path.firstMatch(of: #/^/tasks/v1/lists/[^/]+/tasks/#)?.0 {
            return URL(string: "https://tasks.googleapis.com\(list)/\(id)")
        }
        if path.contains("/drive/v3/files") { return URL(string: "https://www.googleapis.com/drive/v3/files/\(id)") }
        // A moved event is in another calendar from now on.
        let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "destination" }?.value?.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        guard let calendar = target ?? path.firstMatch(of: #/^/calendar/v3/calendars/([^/]+)/#).map({ String($0.1) })
        else { return nil }
        return URL(string: "https://www.googleapis.com/calendar/v3/calendars/\(calendar)/events/\(id)")
    }
}
