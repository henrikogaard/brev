import BrevBackend
import BrevCalendar
import BrevGmail
import CoreGraphics
import Foundation
import ImageIO

// Built by google-pim-live-smoke.sh. Brev's own services make the changes. Every
// result is read back from Google, past the services. GooglePIMSmokeScope checks
// each request, so nothing that this run did not create can change.

typealias JSON = [String: Any]

/// The only way to Google's Calendar, People, Tasks and Drive APIs. A step can take the
/// network away, lose the answer to one change or spoil the access token. Stopping the run
/// takes the network away until the cleanup.
final class LiveNetwork: PIMDAVTransport, @unchecked Sendable {
    enum Mode { case online, offline, losesNextAnswer, rejectsToken }

    struct Entry {
        let method: String
        let url: URL
        let status: Int
        /// Google's own code for a refusal, such as `INVALID_ARGUMENT`.
        var code: String?
    }

    private let lock = NSLock()
    private let scope: GooglePIMSmokeScope
    private let reader = URLSessionPIMDAVTransport()
    /// Leaves no copy of the answers on the disk.
    private let writer = URLSession(configuration: .ephemeral)
    private var currentMode = Mode.online
    private var stopped = false
    private var entries: [Entry] = []
    private var refusals = 0

    init(scope: GooglePIMSmokeScope) { self.scope = scope }

    var mode: Mode {
        get { lock.withLock { currentMode } }
        set { lock.withLock { currentMode = newValue } }
    }

    var isStopped: Bool {
        get { lock.withLock { stopped } }
        set { lock.withLock { stopped = newValue } }
    }

    var log: [Entry] { lock.withLock { entries } }
    var refused: Int { lock.withLock { refusals } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await run(request) { try await self.reader.send($0) }
    }

    @Sendable func write(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await run(request) {
            let (data, response) = try await self.writer.data(for: $0)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }

    func run(
        _ request: URLRequest,
        _ sender: (URLRequest) async throws -> (Data, HTTPURLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        do { try scope.check(request) } catch {
            // Brev's services report this as a lost connection, so it is counted here.
            lock.withLock { refusals += 1 }
            throw error
        }
        let mode = mode
        if mode == .offline || isStopped { throw URLError(.notConnectedToInternet) }
        var sent = request
        if mode == .rejectsToken { sent.setValue("Bearer rejected", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await sender(sent)
        scope.record(request, status: response.statusCode, answer: data)
        let method = request.httpMethod ?? "GET"
        if let url = request.url {
            let answer = try? JSONSerialization.jsonObject(with: data) as? JSON
            let code = (answer?["error"] as? JSON)?["status"] as? String
            lock.withLock { entries.append(Entry(method: method, url: url, status: response.statusCode, code: code)) }
        }
        if mode == .losesNextAnswer, method != "GET" {
            self.mode = .online
            throw URLError(.networkConnectionLost)
        }
        return (data, response)
    }
}

/// Brev's services, wired as in `AppSessionFactory.makeDefault`. A second value on the same
/// directory is what the app has after a restart.
struct PIMServices {
    let localData: FilePIMSourceLocalDataStore
    let queue: PIMOfflineWriteQueue
    let coordinator: PIMSourceCoordinator
    let collections: PIMCollectionService
    let syncCursors: JSONPIMSyncCursorStore
    let contactCursors: JSONPIMContactSyncCursorStore
    let eventSync: PIMEventSyncService
    let contactSync: PIMContactSyncService
    let taskSync: PIMTaskSyncService
    let events: PIMEventWriteService
    let contacts: PIMContactWriteService
    let tasks: PIMTaskWriteService
    let replayer: PIMOfflineWriteReplayer

    init(directory: URL, network: LiveNetwork, accessToken: @escaping @Sendable (String) async throws -> String) {
        localData = FilePIMSourceLocalDataStore(rootURL: directory.appendingPathComponent("PIMSources"))
        queue = PIMOfflineWriteQueue(localDataStore: localData)
        let credentials = InMemoryCalDAVCredentialStore()
        coordinator = PIMSourceCoordinator(
            store: JSONPIMSourceStore(fileURL: directory.appendingPathComponent("pim-sources.json")),
            credentials: credentials, localData: localData, offlineWriteQueue: queue
        )
        let collectionStore = JSONPIMCollectionStore(localDataStore: localData)
        let eventStore = JSONPIMEventStore(localDataStore: localData)
        let contactStore = JSONPIMContactStore(localDataStore: localData)
        let taskStore = JSONPIMTaskStore(localDataStore: localData)
        syncCursors = JSONPIMSyncCursorStore(localDataStore: localData)
        contactCursors = JSONPIMContactSyncCursorStore(localDataStore: localData)
        collections = PIMCollectionService(
            coordinator: coordinator, store: collectionStore, credentials: credentials,
            googleDiscovery: GooglePIMCollectionDiscovery(transport: network), googleAccessToken: accessToken
        )
        eventSync = PIMEventSyncService(
            coordinator: coordinator, collectionStore: collectionStore, eventStore: eventStore, cursorStore: syncCursors,
            credentials: credentials, googleSync: GoogleCalendarEventSync(transport: network), googleAccessToken: accessToken
        )
        contactSync = PIMContactSyncService(
            coordinator: coordinator, collectionStore: collectionStore, contactStore: contactStore,
            cursorStore: contactCursors, credentials: credentials,
            googleSync: GooglePeopleContactSync(transport: network), googleAccessToken: accessToken
        )
        taskSync = PIMTaskSyncService(
            coordinator: coordinator, collectionStore: collectionStore, taskStore: taskStore, cursorStore: syncCursors,
            credentials: credentials, googleSync: GoogleTaskSync(transport: network), googleAccessToken: accessToken
        )
        events = PIMEventWriteService(
            coordinator: coordinator, collectionStore: collectionStore, eventStore: eventStore, credentials: credentials,
            googleWriter: GoogleCalendarEventWriter(transport: network.write), offlineQueue: queue,
            googleAccessToken: accessToken
        )
        contacts = PIMContactWriteService(
            coordinator: coordinator, contactStore: contactStore, credentials: credentials,
            googleWriter: GooglePeopleContactWriter(transport: network.write), offlineQueue: queue,
            googleAccessToken: accessToken
        )
        tasks = PIMTaskWriteService(
            coordinator: coordinator, collectionStore: collectionStore, taskStore: taskStore, credentials: credentials,
            googleWriter: GoogleTaskWriter(transport: network.write), offlineQueue: queue, googleAccessToken: accessToken
        )
        replayer = PIMOfflineWriteReplayer(
            queue: queue, coordinator: coordinator, eventWriteService: events, contactWriteService: contacts,
            taskWriteService: tasks
        )
    }
}

func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    guard condition else { throw SmokeError(message()) }
}

func expect<E: Error & Equatable>(_ expected: E, _ what: String, _ body: () async throws -> Void) async throws {
    do { try await body() } catch let error as E where error == expected { return }
    throw SmokeError("\(what) was not refused")
}

/// The names of the fields that differ. Google's own notes about a field do not count.
func changedFields(_ before: JSON, _ after: JSON, _ names: [String]) -> [String] {
    func plain(_ value: Any?) -> NSObject {
        let entries = (value as? [JSON])?.map { $0.filter { $0.key != "metadata" } }
        return (entries as NSObject?) ?? (value as? NSObject) ?? NSNull()
    }
    return names.filter { plain(before[$0]) != plain(after[$0]) }
}

final class GooglePIMSmoke {
    let tag: String
    let reporter: Reporter
    let directory: URL
    let scope: GooglePIMSmokeScope
    let network: LiveNetwork
    let account: LiveGmailAccount
    let accountID: String
    var services: PIMServices
    var sources: [PIMSourceKind: PIMSource] = [:]
    var homes: [PIMSourceKind: PIMCollection] = [:]
    /// The calendar named "Brev Smoke" that a series moves to.
    var otherCalendar: PIMCollection?
    /// The items that stay until the source removal has been checked: their address and their local key.
    var keepers: [PIMSourceKind: (url: String, key: String)] = [:]
    var mainEvent: PIMEvent?
    /// Fixed, so a run past midnight keeps its dates.
    private let today = Date()

    private static let zone = TimeZone(identifier: "Europe/Oslo")!
    private static let personFields = "names,nicknames,emailAddresses,phoneNumbers,organizations,addresses,biographies,"
        + "photos,memberships,metadata,birthdays,events,urls,userDefined"

    init(tag: String, reporter: Reporter, directory: URL, account: LiveGmailAccount, accountID: String) {
        self.tag = tag
        self.reporter = reporter
        self.directory = directory
        self.account = account
        self.accountID = accountID
        scope = GooglePIMSmokeScope(tag: tag)
        network = LiveNetwork(scope: scope)
        services = Self.services(directory, network, account)
    }

    private static func services(_ directory: URL, _ network: LiveNetwork, _ account: LiveGmailAccount) -> PIMServices {
        let connector = account.connector
        return PIMServices(directory: directory, network: network) { try await connector.accessToken(for: $0) }
    }

    /// Forgets everything in memory, like a restart of the app.
    func restart() { services = Self.services(directory, network, account) }

    // MARK: - Helpers

    /// `ready` is false once a step that this one builds on has failed.
    @discardableResult
    func step(_ name: String, if ready: Bool = true, _ body: () async throws -> Void) async -> Bool {
        guard ready, !network.isStopped else {
            reporter.skip(name, ready ? "the run was stopped" : "a step it builds on did not pass")
            return false
        }
        let mark = network.log.count
        let passed = await reporter.step(name, body)
        network.mode = .online
        if !passed {
            for call in network.log[mark...] where !(200 ..< 300).contains(call.status) {
                note("\(name): \(call.method) \(call.url.host ?? "") gave HTTP \(call.status) \(call.code ?? "")")
            }
            // Changes that a failed step left behind must not reach Google later, or fail the next steps.
            for source in sources.values {
                try? await services.replayer.clearPendingWrites(for: source.id)
            }
        }
        return passed
    }

    func note(_ text: String) { print("NOTE \(reporter.sanitize(text))") }

    func server(_ method: String, _ url: String, _ body: JSON? = nil) async throws -> HTTPResult {
        guard let url = URL(string: url) else { throw SmokeError("an address could not be built") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        try await request.setValue("Bearer \(account.connector.accessToken(for: accountID))", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var (data, response) = try await network.write(request)
        // Google can be busy for a moment. Only a read can be sent again.
        for pause in [5, 20] where method == "GET" && (response.statusCode == 429 || response.statusCode >= 500) {
            try await Task.sleep(nanoseconds: UInt64(pause) * 1_000_000_000)
            (data, response) = try await network.write(request)
        }
        return HTTPResult(status: response.statusCode, data: data)
    }

    /// A read or change past Brev, as another app or device would make it.
    @discardableResult
    func elsewhere(_ method: String, _ url: String, _ body: JSON? = nil) async throws -> JSON {
        let answer = try await server(method, url, body)
        try require((200 ..< 300).contains(answer.status), "Google answered HTTP \(answer.status) to a direct \(method)")
        return answer.json
    }

    func elsewhere(url: String) async throws -> JSON { try await elsewhere("GET", url) }

    func isGone(_ url: String, within seconds: TimeInterval = 0) async throws -> Bool {
        try await poll(seconds) {
            let answer = try await server("GET", url)
            return [404, 410].contains(answer.status) || answer.json["status"] as? String == "cancelled"
                || answer.json["deleted"] as? Bool == true
        }
    }

    /// Google's answer to the last request of a kind since `mark`.
    func status(_ method: String, since mark: Int) -> String {
        network.log[mark...].last { $0.method == method }.map { "HTTP \($0.status)" } ?? "not sent"
    }

    func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }

    func source(_ kind: PIMSourceKind) throws -> PIMSource {
        guard let source = sources[kind] else { throw SmokeError("no \(kind.rawValue) source") }
        return source
    }

    func sync(_ kind: PIMSourceKind) async throws {
        let id = try source(kind).id
        let failures: [String]
        switch kind {
        case .calendar: failures = try await services.eventSync.syncNow(sourceID: id).failures.map(\.message)
        case .contacts: failures = try await services.contactSync.syncNow(sourceID: id).failures.map(\.message)
        case .tasks: failures = try await services.taskSync.syncNow(sourceID: id).failures.map(\.message)
        }
        try require(failures.isEmpty, "sync failed: \(failures.joined(separator: "; "))")
    }

    /// A sync that asks only for what changed since the last one.
    func incrementalSync(_ kind: PIMSourceKind) async throws {
        let mark = network.log.count
        try await sync(kind)
        try require(network.log[mark...].contains { entry in
            let query = entry.url.query() ?? ""
            return query.contains("syncToken=") || query.contains("updatedMin=")
        }, "the sync read everything again")
    }

    func settled(_ kind: PIMSourceKind) async throws {
        let id = try source(kind).id
        let waiting = try await services.queue.pendingWrites(for: id).count
        let refused = try await services.queue.conflicts(for: id)
        try require(waiting == 0 && refused.isEmpty, "\(waiting) changes wait and \(refused.count) were refused. "
            + refused.map { "\($0.reason.rawValue): \($0.message)" }.joined(separator: "; "))
    }

    func goOffline(_ kind: PIMSourceKind, _ changes: () async throws -> Void) async throws {
        network.mode = .offline
        try await changes()
        let waiting = try await services.queue.pendingWrites(for: source(kind).id).count
        try require(waiting > 0, "nothing waits after a change without a network")
        restart()
        network.mode = .online
    }

    @discardableResult
    func replay(_ kind: PIMSourceKind) async throws -> PIMOfflineWriteReplaySummary {
        try await services.replayer.replayPendingWrites(for: source(kind).id)
    }

    /// How many items Google created since `mark`.
    func created(_ kind: PIMSourceKind, since mark: Int) -> Int {
        let path = switch kind {
        case .calendar: "/events"
        case .contacts: "/people:createContact"
        case .tasks: "/tasks"
        }
        return network.log[mark...].filter {
            $0.method == "POST" && $0.url.path().hasSuffix(path) && (200 ..< 300).contains($0.status)
        }.count
    }

    /// Google has no way to look up a new contact or task, so Brev may not send it again by itself.
    func lostCreate(_ kind: PIMSourceKind, if ready: Bool, _ create: () async throws -> Void) async {
        await step("\(kind.rawValue): a create whose answer was lost is held, not sent again", if: ready) {
            let id = try source(kind).id
            let mark = network.log.count
            network.mode = .losesNextAnswer
            try await create()
            try await replay(kind)
            let held = try await services.queue.conflicts(for: id)
            for item in held {
                try await services.replayer.discardConflict(id: item.id, for: id)
            }
            try require(created(kind, since: mark) == 1, "Google created \(created(kind, since: mark)) items, expected 1")
            try require(held.map(\.reason) == [.outcomeUnknown], "Brev did not hold the create for the user")
        }
    }

    /// Checks the grant, adds the source as the app does and runs the first sync.
    func connect(_ kind: PIMSourceKind) async -> Bool {
        let name = kind.rawValue
        let grant = account.oauthResult
        let granted = await step("\(name): the account granted what Brev asks for") {
            _ = try await account.connector.enablePIMFeature(
                accountID: accountID, additionalScopes: GooglePIMScopes.scopes(for: kind, write: true)
            ) { _ in grant }
        }
        return await step("\(name): connect and first sync", if: granted) {
            let source = try await services.coordinator.connectGoogleSource(
                kind: kind, accountID: accountID, displayName: account.email, syncEnabled: true, writeEnabled: true
            )
            sources[kind] = source
            let collections = try await services.collections.refreshCollections(for: source.id)
            // Google names the main calendar after the address, and others can carry a name.
            if kind == .calendar { reporter.protect(collections.map(\.displayName).filter { $0 != "Brev Smoke" }) }
            guard let home = collections.first(where: { $0.isPrimary && (kind == .contacts || !$0.isReadOnly) }) else {
                throw SmokeError("Google lists no primary collection")
            }
            homes[kind] = home
            try await sync(kind)
            let token = kind == .contacts
                ? try await services.contactCursors.cursor(for: source.id, scope: source.id)?.token
                : try await services.syncCursors.cursor(for: source.id, collectionID: home.id)?.token
            try require(token?.isEmpty == false, "the first sync saved no cursor")
            let status = try await services.coordinator.source(id: source.id)?.status
            try require(status == .ready, "the source is \(status?.rawValue ?? "missing") after the first sync")
        }
    }

    // MARK: - Calendar

    /// One date of a repeating event, as the server or the cache shows it.
    struct SeriesDate {
        let original: Date
        var start: Date?
        var title: String?
        var location: String?
        var isDeleted = false
    }

    func eventURL(_ key: String, in collection: PIMCollection) -> String {
        "https://www.googleapis.com/calendar/v3/calendars/\(encoded(collection.providerKey))/events/\(key)"
    }

    func date(_ value: Any?) -> Date? {
        ((value as? JSON)?["dateTime"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    /// Far away, at a fixed local time, and inside the two years that Brev syncs.
    func day(_ offset: Int, hour: Int = 10) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.zone
        guard let day = calendar.date(byAdding: .day, value: 400 + offset, to: today),
              let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)
        else { throw SmokeError("no such date") }
        return date
    }

    func eventDraft(_ name: String, start: Date, end: Date? = nil, isAllDay: Bool = false) throws -> PIMEvent {
        let home = homes[.calendar]
        return try PIMEvent(
            id: "draft", sourceID: source(.calendar).id, collectionID: home?.id ?? "", providerItemKey: "draft",
            summary: "Brev Smoke \(tag) \(name)", eventDescription: "Made by the live test.", location: "Room 1",
            start: start, end: end ?? start.addingTimeInterval(3600), isAllDay: isAllDay,
            timeZoneIdentifier: isAllDay ? nil : Self.zone.identifier
        )
    }

    func cachedEvents(in collection: PIMCollection) async throws -> [PIMEvent] {
        try await services.eventSync.events(for: source(.calendar).id, collectionID: collection.id)
    }

    /// The cached event itself, not one of its changed dates.
    func cachedEvent(_ key: String, in collection: PIMCollection) async throws -> PIMEvent {
        guard let event = try await cachedEvents(in: collection).first(where: {
            $0.providerItemKey == key && $0.recurrenceID == nil
        }) else { throw SmokeError("Brev does not show the event") }
        return event
    }

    func serverEvents(uid: String?, in collection: PIMCollection) async throws -> [JSON] {
        guard let uid else { throw SmokeError("the event has no UID") }
        let list = "https://www.googleapis.com/calendar/v3/calendars/\(encoded(collection.providerKey))/events"
        return try await elsewhere(url: "\(list)?iCalUID=\(encoded(uid))")["items"] as? [JSON] ?? []
    }

    func calendar() async {
        guard await connect(.calendar), let source = sources[.calendar], let home = homes[.calendar] else { return }
        var url = ""
        var event: PIMEvent?

        func stored() throws -> PIMEvent {
            guard let event else { throw SmokeError("no event") }
            return event
        }

        let made = await step("calendar: create an event") {
            let draft = try eventDraft("event", start: day(0))
            let saved = try await services.events.create(draft, in: home, source: source)
            event = saved
            mainEvent = saved
            url = eventURL(saved.providerItemKey, in: home)
            keepers[.calendar] = (url, saved.providerItemKey)
            let copy = try await elsewhere(url: url)
            try require(copy["summary"] as? String == draft.summary && copy["location"] as? String == draft.location
                && copy["description"] as? String == draft.eventDescription, "the texts differ on the server")
            try require(date(copy["start"]) == draft.start && date(copy["end"]) == draft.end, "the times differ on the server")
            let reminders = copy["reminders"] as? JSON
            try require((reminders?["overrides"] as? [Any] ?? []).isEmpty, "the event has reminders of its own")
            // An event without a chosen reminder follows its calendar, as in Google's own apps.
            note("a new event without a reminder uses the calendar's default: \(reminders?["useDefault"] as? Bool == true)")
            try await settled(.calendar)
        }
        let synced = await step("calendar: a change made elsewhere arrives with an incremental sync", if: made) {
            try await elsewhere("PATCH", url, [
                "location": "Room 2", "colorId": "5", "extendedProperties": ["private": ["brevSmoke": tag]]
            ])
            let key = try stored().providerItemKey
            let arrived = try await poll(60, every: 5) {
                try await incrementalSync(.calendar)
                event = try await cachedEvent(key, in: home)
                return event?.location == "Room 2"
            }
            try require(arrived, "Brev shows the old location")
        }
        let edited = await step("calendar: an edit keeps what Brev does not show", if: synced) {
            let before = try await elsewhere(url: url)
            var draft = try stored()
            draft.eventDescription = "Edited in Brev."
            event = try await services.events.update(draft, in: home, source: source)
            let after = try await elsewhere(url: url)
            try require(after["description"] as? String == "Edited in Brev.", "the edit is not on the server")
            let lost = changedFields(before, after, [
                "summary", "location", "start", "end", "colorId", "extendedProperties", "reminders", "iCalUID"
            ])
            try require(lost.isEmpty, "the edit also changed \(lost.joined(separator: ", "))")
        }
        await step("calendar: a save over a newer version is refused, and works after a sync", if: edited) {
            try await elsewhere("PATCH", url, ["description": "Changed elsewhere."])
            var draft = try stored()
            draft.summary = "Brev Smoke \(tag) renamed"
            try await expect(PIMEventWriteService.WriteError.conflict, "the save") {
                _ = try await services.events.update(draft, in: home, source: source)
            }
            var copy = try await elsewhere(url: url)
            try require(copy["description"] as? String == "Changed elsewhere." && copy["summary"] as? String != draft.summary,
                        "the newer version was overwritten")
            try await sync(.calendar)
            draft = try await cachedEvent(draft.providerItemKey, in: home)
            draft.summary = "Brev Smoke \(tag) renamed"
            event = try await services.events.update(draft, in: home, source: source)
            mainEvent = event
            copy = try await elsewhere(url: url)
            try require(copy["description"] as? String == "Changed elsewhere." && copy["summary"] as? String == draft.summary,
                        "one of the two changes is lost")
        }
        await step("calendar: an event deleted elsewhere is not brought back", if: made) {
            let gone = try await services.events.create(eventDraft("deleted", start: day(1)), in: home, source: source)
            let address = eventURL(gone.providerItemKey, in: home)
            try await elsewhere("DELETE", address)
            // Only what Brev sends from here on counts.
            let mark = network.log.count
            var draft = gone
            draft.location = "Room 3"
            var outcome = "it worked"
            do { _ = try await services.events.update(draft, in: home, source: source) } catch {
                outcome = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
            let read = try await server("GET", address)
            note("a deleted event: read HTTP \(read.status) (\(read.json["status"] as? String ?? "no status")), "
                + "edit \(status("PATCH", since: mark)), Brev says: \(outcome)")
            try await require(isGone(address), "the edit brought the event back")
            // Also when Brev reports an error, since the answer is what the step asks for.
            defer { note("a deleted event: delete \(status("DELETE", since: mark))") }
            try await services.events.delete(gone, in: home, source: source)
            try await require(!cachedKeys(.calendar).contains(gone.providerItemKey), "Brev still shows the event")
            try await settled(.calendar)
        }
        await allDayEvent(home, source, if: made)
        await series(home, source, if: made)
        await offlineEvents(home, source, if: made)
    }

    func allDayEvent(_ home: PIMCollection, _ source: PIMSource, if ready: Bool) async {
        await step("calendar: create, move and delete an all-day event", if: ready) {
            // Brev keeps whole days at midnight UTC, with the day after the last one as the end.
            func midnight(_ offset: Int) throws -> Date {
                try Date(timeIntervalSince1970: (day(offset, hour: 12).timeIntervalSince1970 / 86400).rounded(.down) * 86400)
            }
            func name(_ date: Date) -> String { String(ISO8601DateFormatter().string(from: date).prefix(10)) }
            let draft = try eventDraft("all day", start: midnight(2), end: midnight(4), isAllDay: true)
            var event = try await services.events.create(draft, in: home, source: source)
            let url = eventURL(event.providerItemKey, in: home)
            for offset in [2, 3] {
                let copy = try await elsewhere(url: url)
                try require((copy["start"] as? JSON)?["date"] as? String == name(midnight(offset))
                    && (copy["end"] as? JSON)?["date"] as? String == name(midnight(offset + 2)), "the days differ on the server")
                guard offset == 2 else { break }
                event.start = try midnight(3)
                event.end = try midnight(5)
                event = try await services.events.update(event, in: home, source: source)
            }
            try await sync(.calendar)
            event = try await cachedEvent(event.providerItemKey, in: home)
            try require(event.isAllDay && event.start == midnight(3) && event.end == midnight(5), "Brev shows other days")
            try await services.events.delete(event, in: home, source: source)
            try await require(isGone(url), "the event is still on the server")
        }
    }

    func serverDates(_ key: String, in collection: PIMCollection) async throws -> [SeriesDate] {
        let page = try await elsewhere(url: eventURL(key, in: collection) + "/instances?showDeleted=true&maxResults=100")
        return try (page["items"] as? [JSON] ?? []).map { item in
            guard let original = date(item["originalStartTime"]) else { throw SmokeError("a date has no original start") }
            return SeriesDate(
                original: original, start: date(item["start"]), title: item["summary"] as? String,
                location: item["location"] as? String, isDeleted: item["status"] as? String == "cancelled"
            )
        }.sorted { $0.original < $1.original }
    }

    /// The rows of the calendar view must be the dates that the server has.
    func requireSameDates(_ key: String, in collection: PIMCollection) async throws {
        let projection = try await shownDates(key, in: collection)
        let shown = projection.occurrences.map { "\($0.start?.description ?? "-") \($0.event.summary ?? "-")" }.sorted()
        let real = try await serverDates(key, in: collection).filter { !$0.isDeleted }
            .map { "\($0.start?.description ?? "-") \($0.title ?? "-")" }.sorted()
        try require(projection.incompleteSeries.isEmpty, "Brev marks the dates of the series as incomplete")
        try require(shown == real, "Brev shows \(shown.count) dates and the server has \(real.count), or times or titles differ")
    }

    /// The rows that the calendar view gets for a repeating event. Its dates have IDs that start with its own.
    func shownDates(_ key: String, in collection: PIMCollection) async throws -> PIMOccurrenceProjection {
        let records = try await cachedEvents(in: collection).filter { $0.providerItemKey.hasPrefix(key) }
        return try PIMOccurrenceProjector.project(records, in: DateInterval(start: day(-10), end: day(100)))
    }

    func series(_ home: PIMCollection, _ source: PIMSource, if ready: Bool) async {
        var calendar = home
        var key = ""
        let changedTitle = "Brev Smoke \(tag) changed date"

        /// Six dates, of which one is deleted and one is changed.
        func requireKept(changedStart: Date?) async throws -> [SeriesDate] {
            let dates = try await serverDates(key, in: calendar)
            try require(dates.filter(\.isDeleted).count == 1 && dates.count == 6,
                        "the server has \(dates.count) dates, \(dates.filter(\.isDeleted).count) of them deleted")
            let changed = dates.filter { $0.title == changedTitle }
            try require(changed.count == 1, "\(changed.count) dates have the title of the changed date")
            if let changedStart { try require(changed.first?.start == changedStart, "the changed date has another time") }
            return dates
        }
        func changeDate(_ original: Date, _ change: (inout PIMEvent) -> Void) async throws {
            let master = try await cachedEvent(key, in: calendar)
            let row = try await shownDates(key, in: calendar).occurrences.first { ($0.originalStart ?? $0.start) == original }
            guard let row else {
                throw SmokeError("Brev does not show the date")
            }
            var date = row.event
            date.start = row.start
            date.end = row.end
            date.recurrenceRule = nil
            date.recurrenceDescriptor = nil
            date.recurrenceID = original
            change(&date)
            _ = try await services.events.updateOccurrence(
                date, originalStart: original, master: master, in: calendar, source: source
            )
        }

        let made = await step("calendar: create a repeating event", if: ready) {
            var draft = try eventDraft("series", start: day(7))
            draft.recurrenceRule = ICSParser.RecurrenceRule(frequency: .weekly, count: 6)
            key = try await services.events.create(draft, in: home, source: source).providerItemKey
            let dates = try await serverDates(key, in: home)
            // Counted in the time zone of the event, so the hour stays the same in summer and winter.
            try require(dates.map(\.start) == (0 ..< 6).map { try Optional(day(7 + 7 * $0)) }, "the server has other dates")
        }
        let excepted = await step("calendar: change one date and delete another", if: made) {
            let url = eventURL(key, in: home)
            let version = try await elsewhere(url: url)["etag"] as? String
            try await changeDate(day(14)) {
                $0.summary = changedTitle
                $0.start = $0.start?.addingTimeInterval(3600)
                $0.end = $0.end?.addingTimeInterval(3600)
            }
            try await services.events.deleteOccurrence(
                originalStart: day(21), master: cachedEvent(key, in: home), in: home, source: source
            )
            let dates = try await requireKept(changedStart: day(14, hour: 11))
            try require(dates[2].isDeleted && dates[2].original == day(21), "another date was deleted")
            try await requireSameDates(key, in: home)
            let isSame = try await elsewhere(url: url)["etag"] as? String == version
            note("a change to one date \(isSame ? "keeps" : "replaces") the ETag of the series")
            try await sync(.calendar)
            try await requireSameDates(key, in: home)
        }
        let edited = await step("calendar: an edit of the whole series keeps the changed and the deleted date", if: excepted) {
            var draft = try await cachedEvent(key, in: home)
            draft.summary = "Brev Smoke \(tag) series renamed"
            draft.location = "Room 9"
            _ = try await services.events.update(draft, in: home, source: source)
            // Google gives a new title to every date, also to one that had a title of its own.
            let dates = try await serverDates(key, in: home).filter { !$0.isDeleted }
            try require(dates.count == 5, "the server has \(dates.count) dates")
            try require(
                dates.allSatisfy { $0.title == draft.summary && $0.location == "Room 9" },
                "the edit did not reach every date"
            )
            try require(
                dates.contains { try $0.original == day(14) && $0.start == day(14, hour: 11) },
                "the changed date lost its time"
            )
            try await sync(.calendar)
            try await requireSameDates(key, in: home)
        }
        await step("calendar: the changed date can be changed again", if: edited) {
            try await changeDate(day(14)) {
                $0.summary = changedTitle
                $0.location = "Room 4"
            }
            let date = try await requireKept(changedStart: day(14, hour: 11)).first { $0.title == changedTitle }
            try require(date?.location == "Room 4", "the change is not on the server")
            try await sync(.calendar)
        }
        otherCalendar = try? await services.collections.collections(for: source.id)
            .first { $0.displayName == "Brev Smoke" && !$0.isReadOnly && !$0.isPrimary }
        if let other = otherCalendar {
            await step("calendar: a series moved to another calendar keeps its changed and deleted dates", if: edited) {
                let master = try await cachedEvent(key, in: home)
                _ = try await services.events.move(master, from: home, source: source, to: other, targetSource: source)
                calendar = other
                _ = try await requireKept(changedStart: day(14, hour: 11))
                try await require(isGone(eventURL(key, in: home)), "the series is still in the old calendar")
                // The cache has no version of the dates after a move, so Brev has to ask for it.
                guard let last = try await serverDates(key, in: other).last?.original else { throw SmokeError("no dates") }
                try await changeDate(last) { $0.location = "Room 5" }
                let dates = try await requireKept(changedStart: day(14, hour: 11))
                try require(dates.last?.location == "Room 5", "a date cannot be changed after the move")
                try await sync(.calendar)
                try await requireSameDates(key, in: other)
            }
        } else {
            reporter.skip("calendar: a series moved to another calendar keeps its changed and deleted dates",
                          "the account has no calendar named Brev Smoke")
        }
        let shifted = await step("calendar: a new time for the whole series reaches the dates without changes", if: edited) {
            try await sync(.calendar)
            var draft = try await cachedEvent(key, in: calendar)
            draft.start = draft.start?.addingTimeInterval(1800)
            draft.end = draft.end?.addingTimeInterval(1800)
            _ = try await services.events.update(draft, in: calendar, source: source)
            let dates = try await serverDates(key, in: calendar)
            let starts = dates.filter { !$0.isDeleted }.compactMap(\.start)
            try require([7, 28, 35].allSatisfy { try starts.contains(day($0).addingTimeInterval(1800)) },
                        "the other dates do not have the new time")
            let keepsChange = dates.contains { $0.title == changedTitle }
            let keepsDeletion = try !starts.contains(day(21).addingTimeInterval(1800))
            note("after a new time for the whole series, Google \(keepsChange ? "keeps" : "drops") the change to one date "
                + "and \(keepsDeletion ? "keeps the other date deleted" : "brings the deleted date back")")
        }
        await step("calendar: Brev shows every date of a series with a new time", if: shifted) {
            try await sync(.calendar)
            try await requireSameDates(key, in: calendar)
        }
        await step("calendar: delete the series", if: made) {
            try await sync(.calendar)
            try await services.events.delete(cachedEvent(key, in: calendar), in: calendar, source: source)
            try await require(isGone(eventURL(key, in: calendar)), "the series is still on the server")
            let left = try await cachedEvents(in: calendar)
                .filter { $0.providerItemKey.hasPrefix(key) && $0.status != .cancelled }
            try require(left.isEmpty, "Brev still shows \(left.count) dates")
        }
    }

    func offlineEvents(_ home: PIMCollection, _ source: PIMSource, if ready: Bool) async {
        var uid: String?
        let title = "Brev Smoke \(tag) edited offline"

        func shown() async throws -> PIMEvent {
            guard let event = try await cachedEvents(in: home).first(where: { $0.uid == uid }) else {
                throw SmokeError("Brev does not show the event")
            }
            return event
        }

        let made = await step("calendar: an offline create and edit survive a restart and give one event", if: ready) {
            let mark = network.log.count
            try await goOffline(.calendar) {
                var event = try await services.events.create(eventDraft("offline", start: day(3)), in: home, source: source)
                uid = event.uid
                event.summary = title
                _ = try await services.events.update(event, in: home, source: source)
            }
            try await require(shown().summary == title, "the event is not in the cache after the restart")
            try await replay(.calendar)
            try await replay(.calendar)
            try await settled(.calendar)
            let copies = try await serverEvents(uid: uid, in: home)
            try require(copies.count == 1 && created(.calendar, since: mark) == 1, "the server has \(copies.count) events")
            try require(copies.first?["summary"] as? String == title, "the edit is not on the server")
        }
        await step("calendar: an offline edit does not overwrite a newer version, and Retry saves it", if: made) {
            try await sync(.calendar)
            var event = try await shown()
            let url = eventURL(event.providerItemKey, in: home)
            try await goOffline(.calendar) {
                event.summary = title + " again"
                _ = try await services.events.update(event, in: home, source: source)
            }
            try await elsewhere("PATCH", url, ["location": "Room 6"])
            try await replay(.calendar)
            guard let conflict = try await services.queue.conflicts(for: source.id).first else {
                throw SmokeError("Brev did not report a conflict")
            }
            var copy = try await elsewhere(url: url)
            try require(copy["summary"] as? String == title && copy["location"] as? String == "Room 6",
                        "the newer version was overwritten")
            try await sync(.calendar)
            _ = await services.replayer.retryConflict(id: conflict.id, for: source.id)
            try await settled(.calendar)
            copy = try await elsewhere(url: url)
            try require(copy["summary"] as? String == title + " again", "Retry did not save the edit")
            note("Retry \(copy["location"] as? String == "Room 6" ? "keeps" : "overwrites") the change made elsewhere")
        }
        await step("calendar: an offline delete reaches the server", if: made) {
            let event = try await shown()
            try await goOffline(.calendar) { try await services.events.delete(event, in: home, source: source) }
            try await replay(.calendar)
            try await settled(.calendar)
            try await require(isGone(eventURL(event.providerItemKey, in: home)), "the event is still on the server")
        }
        await step("calendar: a create whose answer was lost gives one event", if: ready) {
            let mark = network.log.count
            network.mode = .losesNextAnswer
            let event = try await services.events.create(eventDraft("lost answer", start: day(4)), in: home, source: source)
            try await replay(.calendar)
            try await settled(.calendar)
            let copies = try await serverEvents(uid: event.uid, in: home)
            try require(copies.count == 1 && created(.calendar, since: mark) == 1, "the server has \(copies.count) events")
        }
    }

    // MARK: - Contacts

    func contactDraft(_ name: String) throws -> PIMContact {
        try PIMContact(
            id: "draft", sourceID: source(.contacts).id, providerItemKey: "", displayName: "\(name) Smoke \(tag)",
            givenName: name, familyName: "Smoke \(tag)"
        )
    }

    func personURL(_ key: String) -> String {
        "https://people.googleapis.com/v1/\(key)?personFields=\(Self.personFields)"
    }

    func hasPhoto(_ person: JSON) -> Bool {
        (person["photos"] as? [JSON] ?? []).contains { $0["default"] as? Bool != true }
    }

    func groups(_ person: JSON) -> [String] {
        (person["memberships"] as? [JSON] ?? []).compactMap {
            ($0["contactGroupMembership"] as? JSON)?["contactGroupResourceName"] as? String
        }
    }

    static func photo() throws -> Data {
        let context = CGContext(
            data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
        context?.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        context?.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        let data = NSMutableData()
        guard let image = context?.makeImage(),
              let file = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
        else { throw SmokeError("could not draw the test photo") }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw SmokeError("could not draw the test photo") }
        return data as Data
    }

    func contacts() async {
        guard await connect(.contacts), let source = sources[.contacts] else { return }
        let kept = ["names", "nicknames", "emailAddresses", "phoneNumbers", "addresses", "birthdays", "events", "urls",
                    "userDefined", "biographies"]
        var url = ""
        var contact: PIMContact?

        func stored() throws -> PIMContact {
            guard let contact else { throw SmokeError("no contact") }
            return contact
        }
        /// Creates the contact that `stored` and `save` use from now on. The photo, group and delete steps have one
        /// each, so a slow feed or an earlier failure does not stop them.
        func begin(_ draft: PIMContact) async throws -> String {
            let saved = try await services.contacts.create(draft, in: nil, source: source)
            contact = saved
            url = personURL(saved.providerItemKey)
            return saved.providerItemKey
        }
        /// Saves the contact and returns it as the server has it. A refused photo only shows up in the queue.
        func save(_ change: (inout PIMContact) throws -> Void) async throws -> JSON {
            var draft = try stored()
            try change(&draft)
            contact = try await services.contacts.update(draft, source: source)
            try await settled(.contacts)
            return try await elsewhere(url: url)
        }
        /// Google can show a photo a little later than it answers.
        func shows(_ expected: (JSON) -> Bool) async throws -> Bool {
            try await poll(60, every: 5) { try await expected(elsewhere(url: url)) }
        }

        let made = await step("contacts: create a contact") {
            var draft = try contactDraft("Main")
            draft.nickname = "Smokey"
            draft.organization = "Brev Test"
            draft.jobTitle = "Tester"
            draft.note = "Made by the live test."
            draft.emails = [PIMContactField(label: "work", value: "brev-smoke-\(tag)@example.invalid")]
            draft.phones = [PIMContactField(label: "mobile", value: "+47 00 00 00 00")]
            draft.addresses = [PIMContactAddress(label: "home", street: "Test Street 1", city: "Oslo", postalCode: "0001")]
            draft.dates = [PIMContactDate(label: "birthday", month: 5, day: 17)]
            draft.urls = [PIMContactField(label: "work", value: "https://example.invalid/smoke")]
            let key = try await begin(draft)
            keepers[.contacts] = (url, key)
            let person = try await elsewhere(url: url)
            let missing = (kept.filter { !["events", "userDefined"].contains($0) } + ["organizations"])
                .filter { person[$0] == nil }
            try require(missing.isEmpty, "the server lacks \(missing.joined(separator: ", "))")
            try await settled(.contacts)
        }
        let refused = await step("contacts: a save over a newer version is refused", if: made) {
            let person = try await elsewhere(url: url)
            let address = url.replacing(
                "?personFields",
                with: ":updateContact?updatePersonFields=biographies,userDefined&personFields"
            )
            try await elsewhere("PATCH", address, [
                // The reference asks for the sources, the guide only for the ETag.
                "etag": person["etag"] ?? "", "metadata": person["metadata"] ?? [:] as JSON,
                "biographies": [["value": "Changed elsewhere.", "contentType": "TEXT_PLAIN"]],
                "userDefined": [["key": "brevSmoke", "value": tag]]
            ])
            var draft = try stored()
            draft.jobTitle = "Overwriter"
            try await expect(PIMContactWriteService.WriteError.conflict, "the save") {
                _ = try await services.contacts.update(draft, source: source)
            }
            let after = try await elsewhere(url: url)
            try require((after["biographies"] as? [JSON])?.first?["value"] as? String == "Changed elsewhere.",
                        "the newer version was overwritten")
        }
        if refused { print("     Google's contact feed can take several minutes; waiting up to 10") }
        let synced = await step("contacts: a change made elsewhere arrives with an incremental sync", if: refused) {
            let key = try stored().providerItemKey
            let arrived = try await poll(600, every: 20) {
                try await incrementalSync(.contacts)
                contact = try await services.contactSync.contacts(for: source.id).first { $0.providerItemKey == key }
                return contact?.note == "Changed elsewhere."
            }
            try require(arrived, "Brev still shows the old note after 10 minutes")
        }
        await step("contacts: an edit keeps what Brev does not show", if: synced) {
            let before = try await elsewhere(url: url)
            let after = try await save { $0.jobTitle = "Lead tester" }
            try require((after["organizations"] as? [JSON])?.first?["title"] as? String == "Lead tester",
                        "the edit is not on the server")
            let lost = changedFields(before, after, kept)
            try require(lost.isEmpty, "the edit also changed \(lost.joined(separator: ", "))")
        }
        let shown = await step("contacts: set a photo, then edit without a sync", if: made) {
            _ = try await begin(contactDraft("Photo"))
            let photo = try Self.photo()
            _ = try await save { $0.photoData = photo }
            try await require(shows(hasPhoto), "the photo is not on the server")
            // The photo gives the contact a new ETag. Brev must have it, or this edit is refused.
            let person = try await save { $0.nickname = "Pictured" }
            try require(hasPhoto(person), "the edit removed the photo")
        }
        await step("contacts: remove the photo, then edit without a sync", if: shown) {
            _ = try await save {
                $0.photoData = nil
                $0.photoURL = nil
            }
            try await require(shows { !hasPhoto($0) }, "the photo is still on the server")
            let person = try await save { $0.nickname = "Plain" }
            try require((person["nicknames"] as? [JSON])?.first?["value"] as? String == "Plain", "the edit is not on the server")
        }
        await step("contacts: put a contact in a group and take it out", if: made) {
            _ = try await begin(contactDraft("Grouped"))
            let mark = network.log.count
            let made = try await elsewhere(
                "POST", "https://people.googleapis.com/v1/contactGroups", ["contactGroup": ["name": "Brev Smoke \(tag)"]]
            )
            guard let group = made["resourceName"] as? String else { throw SmokeError("Google created no group") }
            let listed = try await poll(120, every: 10) {
                try await services.collections.refreshCollections(for: source.id).contains { $0.providerKey == group }
            }
            try require(listed, "Brev does not list the new group")
            // Google lists a new group some seconds before it accepts contacts in it.
            var added: JSON?
            _ = try await poll(60, every: 10) {
                do {
                    added = try await save { if !$0.groupKeys.contains(group) { $0.groupKeys.append(group) } }
                } catch PIMContactWriteService.WriteError.invalidResponse {
                    note("Google refused a contact in a new group (\(status("PATCH", since: mark)))")
                }
                return added != nil
            }
            guard var person = added else { throw SmokeError("Google does not accept a contact in the new group") }
            try require(groups(person).contains(group), "the contact is not in the group")
            person = try await save { $0.groupKeys.removeAll { $0 == group } }
            try require(!groups(person).contains(group) && groups(person).contains("contactGroups/myContacts"),
                        "the contact did not go back to only My Contacts")
        }
        await step("contacts: an offline create and edit survive a restart and give one contact", if: made) {
            let mark = network.log.count
            try await goOffline(.contacts) {
                var draft = try await services.contacts.create(contactDraft("Offline"), in: nil, source: source)
                draft.nickname = "Edited offline"
                _ = try await services.contacts.update(draft, source: source)
            }
            try await replay(.contacts)
            try await replay(.contacts)
            try await settled(.contacts)
            try require(created(.contacts, since: mark) == 1, "Google created \(created(.contacts, since: mark)) contacts")
            let found = try await services.contactSync.contacts(for: source.id)
                .filter { $0.givenName == "Offline" && $0.familyName == "Smoke \(tag)" }
            try require(found.count == 1, "Brev shows \(found.count) contacts")
            let person = try await elsewhere(url: personURL(found[0].providerItemKey))
            try require((person["nicknames"] as? [JSON])?.first?["value"] as? String == "Edited offline",
                        "the edit is not on the server")
        }
        await step("contacts: delete a contact", if: made) {
            let key = try await begin(contactDraft("Deleted"))
            try await services.contacts.delete(stored(), source: source)
            try await settled(.contacts)
            try await require(isGone(url, within: 30), "the contact is still on the server")
            try await require(!cachedKeys(.contacts).contains(key), "Brev still shows the contact")
        }
        await lostCreate(.contacts, if: made) {
            _ = try await services.contacts.create(contactDraft("Lost"), in: nil, source: source)
        }
    }

    // MARK: - Tasks

    func tasks() async {
        guard await connect(.tasks), let source = sources[.tasks], let home = homes[.tasks] else { return }
        let kept = ["notes", "due", "status", "parent", "position", "completed"]
        let list = "https://tasks.googleapis.com/tasks/v1/lists/\(encoded(home.providerKey))/tasks/"
        let due = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 86400).rounded(.down) * 86400 + 400 * 86400)
        var parent: PIMTask?
        var child: PIMTask?

        func draft(_ name: String) -> PIMTask {
            PIMTask(
                id: "draft", sourceID: source.id, collectionID: home.id, providerItemKey: "draft",
                title: "Brev Smoke \(tag) \(name)", notes: "Made by the live test.", due: due, dueIsDateOnly: true
            )
        }
        func key(_ task: PIMTask?) throws -> String {
            guard let task else { throw SmokeError("no task") }
            return task.providerItemKey
        }
        func cached(_ key: String) async throws -> PIMTask {
            guard let task = try await services.taskSync.tasks(for: source.id, collectionID: home.id)
                .first(where: { $0.providerItemKey == key }) else { throw SmokeError("Brev does not show the task") }
            return task
        }
        /// Saves a change to the subtask and returns it as the server had it before and has it after.
        func save(_ change: (inout PIMTask) -> Void) async throws -> (before: JSON, after: JSON) {
            guard var draft = child else { throw SmokeError("no task") }
            let url = list + draft.providerItemKey
            let before = try await elsewhere(url: url)
            change(&draft)
            child = try await services.tasks.update(draft, in: home, source: source)
            return try await (before, elsewhere(url: url))
        }

        let made = await step("tasks: create a task and a subtask") {
            parent = try await services.tasks.create(draft("task"), in: home, source: source)
            keepers[.tasks] = try (list + key(parent), key(parent))
            let copy = try await elsewhere(url: list + key(parent))
            try require(copy["title"] as? String == parent?.title && copy["notes"] as? String == "Made by the live test.",
                        "the texts differ on the server")
            try require((copy["due"] as? String)?.prefix(10) == ISO8601DateFormatter().string(from: due).prefix(10),
                        "the due date differs on the server")
            let subtask = try await services.tasks.create(draft("subtask"), in: home, source: source)
            child = try await services.tasks.move(subtask, in: home, source: source, parent: key(parent), previous: nil)
            try await require(elsewhere(url: list + key(child))["parent"] as? String == key(parent), "the subtask has no parent")
            try await settled(.tasks)
        }
        let edited = await step("tasks: an edit of the title keeps the other fields", if: made) {
            let title = "Brev Smoke \(tag) subtask renamed"
            let (before, after) = try await save { $0.title = title }
            try require(after["title"] as? String == title, "the edit is not on the server")
            let lost = changedFields(before, after, kept)
            try require(lost.isEmpty, "the edit also changed \(lost.joined(separator: ", "))")
        }
        await step("tasks: a save over a newer version is refused", if: edited) {
            guard var draft = child else { throw SmokeError("no task") }
            try await elsewhere("PATCH", list + key(child), ["notes": "Changed elsewhere."])
            draft.title = "Brev Smoke \(tag) overwritten"
            try await expect(PIMTaskWriteService.WriteError.conflict, "the save") {
                _ = try await services.tasks.update(draft, in: home, source: source)
            }
            try await require(elsewhere(url: list + key(child))["notes"] as? String == "Changed elsewhere.",
                              "the newer version was overwritten")
        }
        let synced = await step("tasks: a change made elsewhere arrives with an incremental sync", if: made) {
            try await elsewhere("PATCH", list + key(child), ["notes": "Changed elsewhere again."])
            let arrived = try await poll(60, every: 5) {
                try await incrementalSync(.tasks)
                child = try await cached(key(child))
                return child?.notes == "Changed elsewhere again."
            }
            try require(arrived, "Brev shows the old notes")
        }
        await step("tasks: check off and reopen", if: synced) {
            var (before, after) = try await save {
                $0.status = .completed
                $0.completedAt = Date()
            }
            try require(after["status"] as? String == "completed" && after["completed"] != nil, "the task is still open")
            var lost = changedFields(before, after, ["title", "notes", "due", "parent"])
            try require(lost.isEmpty, "checking off also changed \(lost.joined(separator: ", "))")
            try await sync(.tasks)
            child = try await cached(key(child))
            try require(child?.status == .completed, "Brev shows the task as open")
            (before, after) = try await save {
                $0.status = .needsAction
                $0.completedAt = nil
            }
            try require(after["status"] as? String == "needsAction" && after["completed"] == nil, "the task is still done")
            lost = changedFields(before, after, ["title", "notes", "due", "parent"])
            try require(lost.isEmpty, "reopening also changed \(lost.joined(separator: ", "))")
        }
        await step("tasks: an offline create and check-off survive a restart and give one task", if: made) {
            let mark = network.log.count
            try await goOffline(.tasks) {
                var task = try await services.tasks.create(draft("offline"), in: home, source: source)
                task.status = .completed
                task.completedAt = Date()
                _ = try await services.tasks.update(task, in: home, source: source)
            }
            try await replay(.tasks)
            try await replay(.tasks)
            try await settled(.tasks)
            try require(created(.tasks, since: mark) == 1, "Google created \(created(.tasks, since: mark)) tasks, expected 1")
            let found = try await services.taskSync.tasks(for: source.id).filter { $0.title == draft("offline").title }
            try require(found.count == 1, "Brev shows \(found.count) tasks")
            try await require(elsewhere(url: list + found[0].providerItemKey)["status"] as? String == "completed",
                              "the task is open on the server")
        }
        await step("tasks: delete a task", if: synced) {
            guard let task = child else { throw SmokeError("no task") }
            try await services.tasks.delete(task, in: home, source: source)
            try await settled(.tasks)
            try await require(isGone(list + key(task)), "the task is still on the server")
            try await require(!cachedKeys(.tasks).contains(task.providerItemKey), "Brev still shows the task")
        }
        await lostCreate(.tasks, if: made) {
            _ = try await services.tasks.create(draft("lost answer"), in: home, source: source)
        }
    }

    // MARK: - Drive

    func drive() async {
        guard account.grantedScopes.contains(GoogleDriveClient.scope) else {
            reporter.fail("drive: the account granted what Brev asks for", "the drive.file scope is missing")
            return
        }
        let network = network
        let upload = GoogleDriveClient.makeUploadTransport()
        let client = GoogleDriveClient(transport: network.write, uploadTransport: { request, onProgress in
            try await network.run(request) { try await upload($0, onProgress) }
        })
        let name = "Brev Smoke \(tag).txt"
        let first = Data(String(repeating: "Brev live test. ", count: 20000).utf8)
        let second = Data("Replaced by the live test.".utf8)
        var file: GoogleDriveClient.File?

        func id() throws -> String {
            guard let file else { throw SmokeError("no file") }
            return file.id
        }
        func token() async throws -> String { try await account.connector.accessToken(for: accountID) }

        let made = await step("drive: upload a small file with progress") {
            let (progress, sending) = AsyncStream<Bool>.makeStream()
            let saved = try await client.create(
                name: name, mimeType: "text/plain", data: first, parentFolderID: nil, accessToken: token()
            ) { sent, total in sending.yield(sent == total) }
            sending.finish()
            file = saved
            var isComplete = false
            for await isLast in progress {
                isComplete = isComplete || isLast
            }
            try require(isComplete, "the progress never reached the end")
            let copy = try await client.metadata(fileID: saved.id, accessToken: token())
            try require(copy.name == name && copy.sizeBytes == Int64(first.count), "the server has another name or size")
        }
        await step("drive: download the same bytes", if: made) {
            let data = try await client.download(fileID: id(), accessToken: token())
            try require(data == first, "the bytes differ")
        }
        let found = await step("drive: an existing name is found before saving", if: made) {
            let seen = try await poll(60, every: 5) {
                try await client.existingFile(named: name, inFolderID: nil, accessToken: token())?.id == id()
            }
            try require(seen, "Brev does not find the file by name")
            let other = try await client.existingFile(named: "Brev Smoke \(tag) other.txt", inFolderID: nil, accessToken: token())
            try require(other == nil, "Brev finds a file that does not exist")
        }
        await step("drive: Replace keeps one file", if: found) {
            _ = try await client.update(fileID: id(), mimeType: "text/plain", data: second, accessToken: token())
            let data = try await client.download(fileID: id(), accessToken: token())
            try require(data == second, "the bytes were not replaced")
            let query = encoded("name = '\(name)' and trashed = false")
            let files = try await elsewhere(url: "https://www.googleapis.com/drive/v3/files?q=\(query)")["files"] as? [JSON]
            try require(files?.count == 1, "Drive has \(files?.count ?? 0) files with the name")
        }
        await step("drive: an upload without a network fails", if: made) {
            network.mode = .offline
            let access = try await token()
            try await expect(GoogleDriveClient.DriveError.transportFailed, "the upload") {
                _ = try await client.create(
                    name: name, mimeType: "text/plain", data: second, parentFolderID: nil, accessToken: access
                )
            }
        }
        await step("drive: a file linked to an event stays through an edit", if: made && mainEvent != nil) {
            guard let file, let link = file.webViewLink, var event = mainEvent, let home = homes[.calendar],
                  let address = keepers[.calendar]?.url else { throw SmokeError("Drive gave no link") }
            event = try await cachedEvent(event.providerItemKey, in: home)
            event.attachments = [PIMEventAttachment(url: link, title: name, mimeType: "text/plain")]
            event = try await services.events.update(event, in: home, source: source(.calendar))
            event.location = "Room 7"
            mainEvent = try await services.events.update(event, in: home, source: source(.calendar))
            let copy = try await elsewhere(url: address)
            let files = (copy["attachments"] as? [JSON] ?? []).compactMap { $0["fileId"] as? String }
            try require(files == [file.id] && copy["location"] as? String == "Room 7", "the event lost the file or the edit")
        }
        await step("drive: a deleted file is reported as gone", if: made) {
            try await elsewhere("DELETE", "https://www.googleapis.com/drive/v3/files/\(id())")
            let access = try await token()
            let fileID = try id()
            try await expect(GoogleDriveClient.DriveError.notFound, "reading the deleted file") {
                _ = try await client.metadata(fileID: fileID, accessToken: access)
            }
        }
    }

    // MARK: - Sign-in, sync state and removal

    /// The Google IDs of everything Brev shows.
    func cachedKeys(_ kind: PIMSourceKind) async throws -> Set<String> {
        let id = try source(kind).id
        let keys: [String]
        switch kind {
        case .calendar:
            keys = try await services.eventSync.events(for: id).filter { $0.status != .cancelled }.map(\.providerItemKey)
        case .contacts: keys = try await services.contactSync.contacts(for: id).map(\.providerItemKey)
        case .tasks: keys = try await services.taskSync.tasks(for: id).map(\.providerItemKey)
        }
        return Set(keys.filter { !PIMOfflineWriteOperation.isOfflinePendingKey($0) })
    }

    func signInAndSyncState() async {
        guard let kind = [.calendar, .tasks, .contacts].first(where: { keepers[$0] != nil }) else {
            reporter.skip("sign-in: an expired access token is renewed", "no source is connected")
            return
        }
        let tokens = account.tokenStore
        let valid = await tokens.token(for: accountID)
        let renewed = await step("sign-in: an expired access token is renewed") {
            guard let old = valid else { throw SmokeError("no token is stored") }
            try await tokens.setToken(Token(
                accessToken: "expired", refreshToken: old.refreshToken, expiresAt: Date(timeIntervalSinceNow: -60),
                refreshTokenExpiresAt: old.refreshTokenExpiresAt, oauthMetadata: old.oauthMetadata
            ), for: accountID)
            try await sync(kind)
            let new = await tokens.token(for: accountID)
            reporter.protect([new?.accessToken ?? ""])
            try require(new?.accessToken != "expired" && new?.isExpired == false, "the access token was not renewed")
            try require(new?.refreshToken.isEmpty == false, "the refresh token is lost")
        }
        // Without this, a failed renewal would also stop the cleanup.
        if !renewed, let valid { try? await tokens.setToken(valid, for: accountID) }
        await step("sign-in: a rejected access token keeps the cache and asks for a new sign-in") {
            let before = try await cachedKeys(kind)
            network.mode = .rejectsToken
            _ = try? await sync(kind)
            network.mode = .online
            let status = try await services.coordinator.source(id: source(kind).id)?.status
            try require(status == .authenticationRequired, "the source is \(status?.rawValue ?? "missing")")
            try await require(cachedKeys(kind) == before, "the cache changed")
        }
        // Reconnect belongs to AppSession, which this runner does not have. The next steps need the source.
        if let id = sources[kind]?.id { _ = try? await services.coordinator.markStatus(.ready, for: id) }
        for kind in PIMSourceKind.allCases where keepers[kind] != nil {
            await step("\(kind.rawValue): a full sync after a lost cursor keeps every item") {
                let id = try source(kind).id
                let before = try await cachedKeys(kind)
                for collection in try await services.collections.collections(for: id) {
                    try await services.syncCursors.deleteCursor(for: id, collectionID: collection.id)
                }
                if kind == .contacts { try await services.contactCursors.deleteCursor(for: id, scope: id) }
                // Google's contact feed can miss a new contact for some minutes. It can also still have a deleted one,
                // so only losses count.
                var lost = before
                _ = try await poll(kind == .contacts ? 300 : 0, every: 20) {
                    try await sync(kind)
                    lost = try await before.subtracting(cachedKeys(kind))
                    return lost.isEmpty
                }
                try require(lost.isEmpty, "\(lost.count) items are gone")
            }
        }
    }

    func removal() async {
        for kind in PIMSourceKind.allCases {
            guard let keeper = keepers[kind], let source = sources[kind] else { continue }
            let removed = await step("\(kind.rawValue): removing the source leaves the data at Google") {
                let mark = network.log.count
                try await services.coordinator.removeSource(id: source.id, deleteCachedContent: true)
                let changes = network.log[mark...].filter { $0.method != "GET" }.count
                try require(changes == 0, "removing the source sent \(changes) changes to Google")
                try require(!FileManager.default.fileExists(atPath: services.localData.directory(for: source.id).path),
                            "local data is left")
                try await require(services.coordinator.source(id: source.id) == nil, "the source is still there")
                try await require(!isGone(keeper.url), "the item is gone from Google")
            }
            await step("\(kind.rawValue): connecting again brings the data back", if: removed) {
                restart()
                let again = try await services.coordinator.connectGoogleSource(
                    kind: kind, accountID: accountID, displayName: account.email, syncEnabled: true, writeEnabled: true
                )
                sources[kind] = again
                _ = try await services.collections.refreshCollections(for: again.id)
                let back = try await poll(kind == .contacts ? 300 : 30, every: 10) {
                    try await sync(kind)
                    return try await cachedKeys(kind).contains(keeper.key)
                }
                try require(back, "Brev does not show the item")
            }
        }
    }

    /// How many items at Google carry the run tag. This also finds one whose ID never reached the run. It is only
    /// counted, since the ID did not come from a create.
    func taggedItems() async throws -> Int {
        let people = "https://people.googleapis.com/v1/"
        var lists: [(url: String, field: String)] = []
        for calendar in [homes[.calendar], otherCalendar].compactMap({ $0 }) {
            let start = try encoded(ISO8601DateFormatter().string(from: day(-10)))
            lists.append((eventURL("", in: calendar).dropLast() + "?maxResults=2500&timeMin=\(start)", "items"))
        }
        if homes[.contacts] != nil {
            lists.append((people + "people/me/connections?personFields=names&pageSize=1000", "connections"))
            lists.append((people + "contactGroups?pageSize=1000", "contactGroups"))
        }
        if let list = homes[.tasks].map({ encoded($0.providerKey) }) {
            lists.append(("https://tasks.googleapis.com/tasks/v1/lists/\(list)/tasks?maxResults=100&showHidden=true", "items"))
        }
        if account.grantedScopes.contains(GoogleDriveClient.scope) {
            let query = encoded("trashed = false")
            lists.append(("https://www.googleapis.com/drive/v3/files?pageSize=1000&q=\(query)", "files"))
        }
        var count = 0
        for list in lists {
            for item in try await elsewhere(url: list.url)[list.field] as? [JSON] ?? [] {
                guard try JSONSerialization.data(withJSONObject: item).range(of: Data(tag.utf8)) != nil else { continue }
                // The feed can still list a contact that is deleted.
                if list.field == "connections", let name = item["resourceName"] as? String,
                   try await isGone("\(people)\(name)?personFields=names") { continue }
                count += 1
            }
        }
        return count
    }

    /// Deletes by the IDs that Google gave this run. The scope refuses anything else.
    func cleanUp() async {
        if network.isStopped { reporter.fail("run every step", "the run was stopped") }
        network.isStopped = false
        await step("clean up what this run created") {
            // The later rounds are for a busy server.
            for round in 0 ..< 3 where !scope.remaining.isEmpty {
                if round > 0 { try await Task.sleep(nanoseconds: 10_000_000_000) }
                for url in scope.remaining {
                    _ = try? await server("DELETE", url.absoluteString)
                }
            }
            let left = scope.remaining.count
            try require(left == 0, "\(left) items are left; look for the run tag")
        }
        await step("nothing at Google carries the run tag") {
            var count = 0
            _ = try await poll(60, every: 10) {
                count = try await taggedItems()
                return count == 0
            }
            try require(count == 0, "\(count) items are left; look for the run tag")
        }
        await step("every change was to something this run created") {
            try require(network.refused == 0, "\(network.refused) requests were stopped before they were sent")
        }
    }
}

func run() async -> Int32 {
    // Shows each line at once, also in a file. The run tag must not be lost.
    setvbuf(stdout, nil, _IOLBF, 0)
    let reporter = Reporter()
    let tag = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("brev-google-pim-live-smoke-run-\(tag)")
    // The connector keeps its offline mail changes in the defaults of this process.
    let defaultsDomain = ProcessInfo.processInfo.processName
    UserDefaults.standard.removePersistentDomain(forName: defaultsDomain)
    defer {
        UserDefaults.standard.removePersistentDomain(forName: defaultsDomain)
        try? FileManager.default.removeItem(at: directory)
    }
    print("Run tag: Brev Smoke \(tag)")

    let smoke: GooglePIMSmoke
    do {
        let account = try await LiveGmailAccount.signIn(reporter: reporter, workDirectory: directory)
        let connected = try await account.connect()
        // Mail has its own live test.
        await connected.backend.disconnect()
        smoke = GooglePIMSmoke(
            tag: tag, reporter: reporter, directory: directory, account: account, accountID: connected.account.id
        )
        reporter.pass("sign in through GmailAccountConnector")
    } catch {
        reporter.fail("sign in through GmailAccountConnector", error)
        return 1
    }
    // Ctrl-C and a time limit stop the steps, not the cleanup.
    let network = smoke.network
    let signals = [SIGINT, SIGTERM].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { network.isStopped = true }
        source.resume()
        return source
    }
    defer { signals.forEach { $0.cancel() } }
    await smoke.calendar()
    if ProcessInfo.processInfo.environment["BREV_LIVE_PIM_CALENDAR_ONLY"] == nil {
        await smoke.contacts()
        await smoke.tasks()
        await smoke.drive()
    }
    await smoke.signInAndSyncState()
    await smoke.removal()
    await smoke.cleanUp()

    print("google-pim-live-smoke: \(reporter.failures) failed, \(reporter.skips) skipped")
    return reporter.failures == 0 ? 0 : 1
}

await exit(run())
