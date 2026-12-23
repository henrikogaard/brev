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

import Foundation

/// Writes events to Google Calendar via the `events` REST resource
/// (ADR-0072 #7).
///
/// Insert, patch, and delete only — sync stays with
/// `GoogleCalendarEventSync`. Every call needs the
/// `calendar.events` scope the write-enablement flow grants
/// (`GooglePIMScopes.calendarEvents`); a missing grant surfaces as
/// `authenticationRequired` rather than a silent failure. All
/// three mutations send `sendUpdates=all` so guests are
/// notified — the parameter is a no-op on events without attendees.
public struct GoogleCalendarEventWriter: Sendable {
    /// Errors surfaced by the Google write path.
    public enum WriteError: Error, Sendable, Hashable, LocalizedError {
        /// The credential was rejected or lacks the write scope.
        case authenticationRequired
        /// The event changed remotely since the cached copy — the
        /// caller reloads and re-asks rather than overwriting.
        case conflict
        /// The provider answered with a status or body Brev cannot use.
        case invalidResponse
        /// The server could not be reached, so nothing was sent.
        case transportFailed

        public var errorDescription: String? {
            switch self {
            case .authenticationRequired:
                String(
                    localized:
                    "Editing needs a fresh Google grant. Reconnect the calendar in Settings.",
                    bundle: .module
                )
            case .conflict:
                String(
                    localized:
                    "This event changed on the server. Sync, then try again.",
                    bundle: .module
                )
            case .invalidResponse:
                String(
                    localized:
                    "Google Calendar returned a response Brev could not use.",
                    bundle: .module
                )
            case .transportFailed:
                String(
                    localized:
                    "Google Calendar could not be reached. Check the connection and try again.",
                    bundle: .module
                )
            }
        }
    }

    /// Outcome of a successful write — the provider's event ID, ETag,
    /// and the conference record when the response carried one (#13).
    public struct WriteResult: Sendable, Hashable {
        public let eventID: String
        public let etag: String?
        /// conferenceData mapped through the shared sync mapper, so a
        /// create response renders identically to a synced record.
        public let conference: PIMConference?
        /// Whether the event is deleted. Google remembers it for a while.
        var isCancelled = false

        public init(
            eventID: String,
            etag: String?,
            conference: PIMConference? = nil
        ) {
            self.eventID = eventID
            self.etag = etag
            self.conference = conference
        }
    }

    /// The transport seam — tests inject a stubbed sender.
    public typealias Transport =
        @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private static let baseURL =
        "https://www.googleapis.com/calendar/v3/calendars"

    private let transport: Transport
    private let localTimeZone: @Sendable () -> TimeZone

    /// - Parameters:
    ///   - transport: Sends one request; tests inject a stub.
    ///   - localTimeZone: The zone a "local" (floating) recurring event is
    ///     pinned to, because Google requires `timeZone` on recurring
    ///     events. Defaults to the device zone.
    public init(
        transport: @escaping Transport = { request in
            let (data, response) = try await URLSession.shared.data(
                for: request
            )
            guard let http = response as? HTTPURLResponse else {
                throw WriteError.invalidResponse
            }
            return (data, http)
        },
        localTimeZone: @escaping @Sendable () -> TimeZone = { .current }
    ) {
        self.transport = transport
        self.localTimeZone = localTimeZone
    }

    // MARK: - Writes

    /// Creates an event in the collection. Returns the provider's new
    /// event ID and ETag.
    public func insert(
        _ event: PIMEvent,
        into collection: PIMCollection,
        accessToken: String
    ) async throws -> WriteResult {
        let url = try eventsURL(
            collection: collection,
            notifyGuests: true,
            requestConference: event.conference?.isCreationRequest == true,
            supportsAttachments: !event.attachments.isEmpty
        )
        var request = try jsonRequest(url: url, method: "POST", accessToken: accessToken)
        request.httpBody = try body(for: event)
        let (data, response) = try await send(request)
        try requireSuccess(response, allowed: [200, 201])
        return try parseResult(data)
    }

    /// Sends what the user changed in an existing event. The cached
    /// `providerVersion` (Google etag) rides along as an
    /// `If-Match` precondition so a stale edit never clobbers a newer
    /// remote change — a 412 maps to `conflict`.
    public func patch(
        _ event: PIMEvent,
        in collection: PIMCollection,
        accessToken: String
    ) async throws -> WriteResult {
        let fields = changedFields(of: event)
        let url = try eventURL(
            collection: collection,
            eventID: event.providerItemKey,
            notifyGuests: true,
            requestConference: event.conference?.isCreationRequest == true,
            supportsAttachments: fields["attachments"] != nil
        )
        var request = try jsonRequest(url: url, method: "PATCH", accessToken: accessToken)
        if let etag = event.providerVersion {
            request.setValue(etag, forHTTPHeaderField: "If-Match")
        }
        request.httpBody = try Self.json(fields)
        let (data, response) = try await send(request)
        try requireSuccess(response, allowed: 200 ..< 300)
        return try parseResult(data)
    }

    /// The answers to a delete that leave nothing to do. A 410 means that an earlier attempt got through.
    private static let deleted = [200, 204, 404, 410]

    /// Deletes an event. The cached etag rides as `If-Match` when
    /// present — a 412 means the remote changed first.
    public func delete(
        _ event: PIMEvent,
        in collection: PIMCollection,
        accessToken: String
    ) async throws {
        let url = try eventURL(
            collection: collection,
            eventID: event.providerItemKey,
            notifyGuests: true
        )
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(
            "Bearer \(accessToken)",
            forHTTPHeaderField: "Authorization"
        )
        if let etag = event.providerVersion {
            request.setValue(etag, forHTTPHeaderField: "If-Match")
        }
        let (_, response) = try await send(request)
        if response.statusCode == 412,
           try await isGone(event.providerItemKey, in: collection, accessToken: accessToken) { return }
        try requireSuccess(response, allowed: Self.deleted)
    }

    /// Whether another device deleted the event. Google then refuses a delete with the older ETag as a change (412).
    private func isGone(_ eventID: String, in collection: PIMCollection, accessToken: String) async throws -> Bool {
        try await fetchEvent(eventID: eventID, in: collection, accessToken: accessToken)?.isCancelled ?? true
    }

    /// Moves an event to another calendar of the same account. A repeating event moves with all its
    /// occurrences, and every ID stays the same.
    func move(
        eventID: String,
        from origin: PIMCollection,
        to target: PIMCollection,
        accessToken: String
    ) async throws -> WriteResult {
        let event = try eventURL(collection: origin, eventID: eventID, notifyGuests: true)
        var components = URLComponents(url: event, resolvingAgainstBaseURL: false)
        components?.percentEncodedPath += "/move"
        components?.queryItems?.append(URLQueryItem(name: "destination", value: target.providerKey))
        components?.encodePlusSigns()
        guard let url = components?.url else { throw WriteError.invalidResponse }
        let request = try jsonRequest(url: url, method: "POST", accessToken: accessToken)
        let (data, response) = try await send(request)
        try requireSuccess(response, allowed: [200])
        return try parseResult(data)
    }

    // MARK: - Single-occurrence instance writes

    /// Fetches one event or recurring instance by ID and returns its current
    /// provider identity and ETag, or `nil` when Google reports HTTP 404.
    public func fetchEvent(
        eventID: String,
        in collection: PIMCollection,
        accessToken: String
    ) async throws -> WriteResult? {
        let url = try eventURL(
            collection: collection,
            eventID: eventID,
            notifyGuests: false
        )
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(
            "Bearer \(accessToken)",
            forHTTPHeaderField: "Authorization"
        )
        let (data, response) = try await send(request)
        if response.statusCode == 404 {
            return nil
        }
        try requireSuccess(response, allowed: 200 ..< 300)
        return try parseResult(data)
    }

    /// Finds an event by its iCalendar UID, to learn whether an earlier insert got through.
    func findEvent(
        uid: String,
        in collection: PIMCollection,
        accessToken: String
    ) async throws -> WriteResult? {
        // Changed occurrences share the UID of their series.
        let event = try await listing(uid: uid, in: collection, accessToken: accessToken).items.first {
            $0["iCalUID"] as? String == uid && $0["recurringEventId"] == nil && $0["status"] as? String != "cancelled"
        }
        return try event.map { try parseResult(JSONSerialization.data(withJSONObject: $0)) }
    }

    /// What a repeating event would lose if Brev rebuilt it elsewhere, or `nil` for nothing. Asks Google,
    /// since the cache leaves out changed occurrences far from today.
    func seriesLoss(
        of event: PIMEvent,
        in collection: PIMCollection,
        accessToken: String
    ) async throws -> PIMSeriesLoss? {
        guard let uid = event.uid else { return .details }
        let (items, isComplete) = try await listing(
            uid: uid, in: collection, accessToken: accessToken, showsDeleted: true
        )
        let key = event.providerItemKey
        guard isComplete, !items.contains(where: { $0["recurringEventId"] as? String == key }) else { return .occurrences }
        guard let series = items.first(where: { $0["id"] as? String == key }),
              series["etag"] as? String == event.providerVersion else { throw WriteError.conflict }
        return Self.hasOnlyPlainFields(series) ? nil : .details
    }

    /// Whether single dates of a series are changed or deleted, all through it or from `start` on.
    func hasSingleDates(
        in series: PIMEvent,
        from start: Date?,
        collection: PIMCollection,
        accessToken: String
    ) async throws -> Bool {
        guard let uid = series.uid else { return false }
        // The user waits for this answer, so a slow connection must not hold up the save.
        let (items, isComplete) = try await listing(
            uid: uid, in: collection, accessToken: accessToken, showsDeleted: true, timeout: 10
        )
        return !isComplete || items.contains { item in
            guard item["recurringEventId"] as? String == series.providerItemKey else { return false }
            let date = GoogleCalendarEventSync.parseGoogleStartEnd(item["originalStartTime"] as? [String: Any])
            return date ?? .distantFuture >= start ?? .distantPast
        }
    }

    /// The events with an iCalendar UID, and whether all of them fit in one answer.
    private func listing(
        uid: String,
        in collection: PIMCollection,
        accessToken: String,
        showsDeleted: Bool = false,
        timeout: TimeInterval? = nil
    ) async throws -> (items: [[String: Any]], isComplete: Bool) {
        let events = try eventsURL(collection: collection, notifyGuests: false)
        var components = URLComponents(url: events, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "iCalUID", value: uid)]
            + (showsDeleted ? [URLQueryItem(name: "showDeleted", value: "true")] : [])
        components?.encodePlusSigns()
        guard let url = components?.url else { throw WriteError.invalidResponse }
        var request = URLRequest(url: url)
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await send(request)
        try requireSuccess(response, allowed: [200])
        guard let page = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw WriteError.invalidResponse
        }
        return (page["items"] as? [[String: Any]] ?? [], page["nextPageToken"] == nil)
    }

    /// Computes Google Calendar's deterministic recurring instance ID for an
    /// occurrence of `masterEventID`: `<masterEventId>_<YYYYMMDDTHHMMSSZ>` for
    /// timed series and `<masterEventId>_<YYYYMMDD>` for all-day series.
    public static func recurringInstanceID(
        masterEventID: String,
        originalStart: Date,
        isAllDay: Bool
    ) -> String {
        let suffix = isAllDay
            ? utcDayStamp(originalStart)
            : utcStamp(originalStart)
        return "\(masterEventID)_\(suffix)"
    }

    /// Patches a single recurring event instance via Google Calendar's
    /// concrete instance ID endpoint with an `If-Match` ETag precondition.
    public func patchInstance(
        _ exception: PIMEvent,
        instanceID: String,
        originalStart: Date,
        masterIsAllDay: Bool,
        masterTimeZoneIdentifier: String?,
        etag: String?,
        in collection: PIMCollection,
        accessToken: String
    ) async throws -> WriteResult {
        let fields = instanceFields(
            for: exception,
            originalStart: originalStart,
            masterIsAllDay: masterIsAllDay,
            masterTimeZoneIdentifier: masterTimeZoneIdentifier
        )
        let url = try eventURL(
            collection: collection,
            eventID: instanceID,
            notifyGuests: true,
            requestConference: exception.conference?.isCreationRequest == true,
            supportsAttachments: fields["attachments"] != nil
        )
        var request = try jsonRequest(url: url, method: "PATCH", accessToken: accessToken)
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-Match")
        }
        request.httpBody = try Self.json(fields)
        let (data, response) = try await send(request)
        try requireSuccess(response, allowed: 200 ..< 300)
        return try parseResult(data)
    }

    /// Deletes a single recurring event instance via Google Calendar's
    /// concrete instance ID endpoint with an `If-Match` ETag precondition.
    /// Google records the deletion as a cancelled instance marker on the
    /// series; a 404 or 410 counts as already deleted.
    public func deleteInstance(
        instanceID: String,
        etag: String?,
        in collection: PIMCollection,
        accessToken: String
    ) async throws {
        let url = try eventURL(
            collection: collection,
            eventID: instanceID,
            notifyGuests: true
        )
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(
            "Bearer \(accessToken)",
            forHTTPHeaderField: "Authorization"
        )
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-Match")
        }
        let (_, response) = try await send(request)
        if response.statusCode == 412, try await isGone(instanceID, in: collection, accessToken: accessToken) { return }
        try requireSuccess(response, allowed: Self.deleted)
    }

    // MARK: - Body mapping

    /// The Google `events` resource body for a shared event. Fields the
    /// model does not own (conferenceData, guestsCanModify, …) are left
    /// out — a PATCH only touches the keys it carries, and the cached
    /// rawPayload keeps the full provider record for the next sync.
    public func body(for event: PIMEvent) throws -> Data {
        try Self.json(fields(for: event))
    }

    /// The fields of an event with everything that Brev knows about it.
    func fields(for event: PIMEvent) -> [String: Any] {
        var dict: [String: Any] = [:]
        dict["summary"] = event.summary ?? ""
        if let description = event.eventDescription {
            dict["description"] = description
        }
        if let location = event.location {
            dict["location"] = location
        }
        dict["status"] = googleStatus(event.status)
        // Google rejects a timed recurring event without `timeZone`
        // (HTTP 400), so a floating series is pinned to the device zone;
        // the wall-clock time then repeats in that zone (ADR-0089).
        let timeZoneIdentifier = event.timeZoneIdentifier
            ?? (event.recurrenceRule != nil && !event.isAllDay
                ? localTimeZone().identifier : nil)
        dict["start"] = startEndDict(
            date: event.start,
            isAllDay: event.isAllDay,
            timeZoneIdentifier: timeZoneIdentifier
        )
        dict["end"] = startEndDict(
            date: event.end,
            isAllDay: event.isAllDay,
            timeZoneIdentifier: timeZoneIdentifier
        )
        let recurrence = recurrenceEntries(for: event)
        if !recurrence.isEmpty { dict["recurrence"] = recurrence }
        if !event.attendees.isEmpty {
            dict["attendees"] = event.attendees.map(Self.entry(for:))
        }
        if let organizer = event.organizer {
            dict["organizer"] = [
                "email": organizer.email,
                "displayName": organizer.name ?? "",
            ]
        }
        if !event.reminders.isEmpty {
            dict["reminders"] = Self.remindersEntry(for: event)
        }
        if let uid = event.uid {
            dict["iCalUID"] = uid
        }
        // #14: Drive link attachments. Google only accepts Drive file
        // links and requires supportsAttachments=true on the request;
        // the drive.file grant covers the picked file IDs.
        if !event.attachments.isEmpty {
            dict["attachments"] = event.attachments.map(Self.entry(for:))
        }
        // Meet creation (#13): each request carries a fresh requestId
        // so retried writes can never reuse a code across events.
        if event.conference?.isCreationRequest == true {
            dict["conferenceData"] = [
                "createRequest": [
                    "requestId": UUID().uuidString,
                    "conferenceSolutionKey": ["type": "hangoutsMeet"],
                ],
            ]
        }
        return dict
    }

    private static func json(_ fields: [String: Any]) throws -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: fields)
        } catch {
            throw WriteError.invalidResponse
        }
    }

    static func entry(for person: PIMEventPerson) -> [String: Any] {
        var entry: [String: Any] = ["email": person.email]
        if let name = person.name { entry["displayName"] = name }
        if let response = googleRSVP(person.rsvp) {
            entry["responseStatus"] = response
        }
        return entry
    }

    static func entry(for attachment: PIMEventAttachment) -> [String: Any] {
        var entry: [String: Any] = ["fileUrl": attachment.url]
        if let title = attachment.title {
            entry["title"] = title
        }
        if let mimeType = attachment.mimeType {
            entry["mimeType"] = mimeType
        }
        if let iconURL = attachment.iconURL {
            entry["iconLink"] = iconURL
        }
        return entry
    }

    /// A reminder without a time stands for the default reminders of the calendar. Google does not
    /// accept both kinds.
    static func remindersEntry(for event: PIMEvent) -> [String: Any] {
        let minutes = event.reminders.compactMap(\.minutesBefore)
        return [
            "useDefault": minutes.isEmpty && !event.reminders.isEmpty,
            "overrides": minutes.map { ["method": "popup", "minutes": $0] as [String: Any] },
        ]
    }

    /// The Google `events` resource body for patching a single recurring
    /// instance: carries `originalStartTime` and never emits `recurrence`.
    public func instanceBody(
        for exception: PIMEvent,
        originalStart: Date,
        masterIsAllDay: Bool,
        masterTimeZoneIdentifier: String?
    ) throws -> Data {
        try Self.json(instanceFields(
            for: exception,
            originalStart: originalStart,
            masterIsAllDay: masterIsAllDay,
            masterTimeZoneIdentifier: masterTimeZoneIdentifier
        ))
    }

    private func instanceFields(
        for exception: PIMEvent,
        originalStart: Date,
        masterIsAllDay: Bool,
        masterTimeZoneIdentifier: String?
    ) -> [String: Any] {
        var dict = changedFields(of: exception, originalStart: originalStart)
        dict["originalStartTime"] = startEndDict(
            date: originalStart,
            isAllDay: masterIsAllDay,
            timeZoneIdentifier: masterIsAllDay ? nil : masterTimeZoneIdentifier
        )
        return dict
    }

    // MARK: - Helpers

    private func eventsURL(
        collection: PIMCollection,
        notifyGuests: Bool,
        requestConference: Bool = false,
        supportsAttachments: Bool = false
    ) throws -> URL {
        guard let encoded = collection.providerKey.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed
        ), let url = URL(
            string:
            "\(Self.baseURL)/\(encoded)/events"
                + Self.query(
                    notifyGuests: notifyGuests,
                    requestConference: requestConference,
                    supportsAttachments: supportsAttachments
                )
        ) else {
            throw WriteError.invalidResponse
        }
        return url
    }

    private func eventURL(
        collection: PIMCollection,
        eventID: String,
        notifyGuests: Bool,
        requestConference: Bool = false,
        supportsAttachments: Bool = false
    ) throws -> URL {
        guard let encodedCollection = collection.providerKey
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
            let encodedEvent = eventID.addingPercentEncoding(
                withAllowedCharacters: .urlPathAllowed
            ),
            let url = URL(
                string:
                "\(Self.baseURL)/\(encodedCollection)/events/\(encodedEvent)"
                    + Self.query(
                        notifyGuests: notifyGuests,
                        requestConference: requestConference,
                        supportsAttachments: supportsAttachments
                    )
            )
        else {
            throw WriteError.invalidResponse
        }
        return url
    }

    /// Query parameters for a mutation URL. `conferenceDataVersion=1`
    /// is required for conferenceData.createRequest to be honored —
    /// without it Google silently ignores the request.
    private static func query(
        notifyGuests: Bool,
        requestConference: Bool,
        supportsAttachments: Bool = false
    ) -> String {
        var params: [String] = []
        if notifyGuests { params.append("sendUpdates=all") }
        if requestConference { params.append("conferenceDataVersion=1") }
        if supportsAttachments { params.append("supportsAttachments=true") }
        return params.isEmpty ? "" : "?" + params.joined(separator: "&")
    }

    private func jsonRequest(
        url: URL,
        method: String,
        accessToken: String
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(
            "Bearer \(accessToken)",
            forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            "application/json",
            forHTTPHeaderField: "Content-Type"
        )
        return request
    }

    private func send(
        _ request: URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await transport(request)
        } catch let error as WriteError {
            throw error
        } catch {
            if let interruption = PIMWriteInterruption(transportError: error) { throw interruption }
            throw WriteError.transportFailed
        }
        if let interruption = PIMWriteInterruption(googleResponse: response, body: data) { throw interruption }
        return (data, response)
    }

    private func requireSuccess(
        _ response: HTTPURLResponse,
        allowed: some Sequence<Int> & Sendable
    ) throws {
        if allowed.contains(response.statusCode) { return }
        switch response.statusCode {
        case 401, 403:
            throw WriteError.authenticationRequired
        case 409, 412:
            throw WriteError.conflict
        default:
            throw WriteError.invalidResponse
        }
    }

    private func parseResult(_ data: Data) throws -> WriteResult {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let id = dict["id"] as? String, !id.isEmpty
        else {
            throw WriteError.invalidResponse
        }
        var result = WriteResult(
            eventID: id,
            etag: dict["etag"] as? String,
            conference: GoogleConferenceMapping.conference(from: dict)
        )
        result.isCancelled = dict["status"] as? String == "cancelled"
        return result
    }

    // MARK: - Field mapping

    /// Google start/end shape: all-day uses `date` (yyyy-mm-dd, the
    /// stored exclusive end), timed uses `dateTime` RFC 3339 plus the
    /// event's zone when known.
    private func startEndDict(
        date: Date?,
        isAllDay: Bool,
        timeZoneIdentifier: String?
    ) -> [String: Any] {
        guard let date else { return [:] }
        if isAllDay {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            let c = utc.dateComponents(
                [.year, .month, .day],
                from: date
            )
            return [
                "date": String(
                    format: "%04d-%02d-%02d",
                    c.year ?? 0, c.month ?? 0, c.day ?? 0
                ),
            ]
        }
        var dict: [String: Any] = [
            "dateTime": Self.rfc3339.string(from: date)
        ]
        if let timeZoneIdentifier {
            dict["timeZone"] = timeZoneIdentifier
        }
        return dict
    }

    private func googleStatus(_ status: PIMEventStatus) -> String {
        switch status {
        case .confirmed: "confirmed"
        case .tentative: "tentative"
        case .cancelled: "cancelled"
        }
    }

    private static func googleRSVP(_ rsvp: PIMEventPerson.RSVP) -> String? {
        switch rsvp {
        case .accepted: "accepted"
        case .declined: "declined"
        case .tentative: "tentative"
        case .needsAction: "needsAction"
        case .delegated, .unknown: nil
        }
    }

    /// The `recurrence` list to store: the rules, then the added and removed dates, which Brev
    /// does not edit. Dates it cannot show come from the provider's own record.
    func recurrenceEntries(for event: PIMEvent) -> [String] {
        let rules = event.rruleValues.map { "RRULE:" + $0 }
        guard !rules.isEmpty else { return [] }
        let stored = event.rawPayload.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
        if let entries = (stored as? [String: Any])?["recurrence"] as? [String] {
            return rules + entries.filter { !$0.uppercased().hasPrefix("RRULE") }
        }
        return rules + (event.recurrenceDescriptor?.exdates ?? []).map { ($0.hasPrefix(":") ? "EXDATE" : "EXDATE;") + $0 }
    }

    private static let rfc3339: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// "yyyyMMddTHHmmssZ" in UTC for Google timed recurring instance IDs.
    private static func utcStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    /// "yyyyMMdd" in UTC for Google all-day recurring instance IDs.
    private static func utcDayStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents(
            [.year, .month, .day],
            from: date
        )
        return String(
            format: "%04d%02d%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0
        )
    }
}

extension URLComponents {
    /// Encodes "+" in the query. `queryItems` leaves it alone, and Google would read it as a space.
    mutating func encodePlusSigns() {
        percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
}
