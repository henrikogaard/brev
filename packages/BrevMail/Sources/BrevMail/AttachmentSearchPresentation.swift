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

import BrevBackend
import Foundation

enum AttachmentSearchFileType: Equatable, Sendable {
    case pdf
    case image
    case document
    case spreadsheet
    case archive
    case other
}

struct AttachmentSearchFilter: Equatable, Sendable {
    static let allAttachments = AttachmentSearchFilter()

    var query: String
    var fileType: AttachmentSearchFileType?
    var sender: String?
    var folderID: Folder.ID?
    var startDate: Date?
    var endDate: Date?
    /// Messages whose indexed attachment content matched `query` (ADR-0078).
    /// Populated by the view, not by filter controls.
    var attachmentContentMessageIDs: Set<SourceMessageID>

    init(
        query: String = "",
        fileType: AttachmentSearchFileType? = nil,
        sender: String? = nil,
        folderID: Folder.ID? = nil,
        startDate: Date? = nil,
        endDate: Date? = nil,
        attachmentContentMessageIDs: Set<SourceMessageID> = []
    ) {
        self.query = query
        self.fileType = fileType
        self.sender = sender
        self.folderID = folderID
        self.startDate = startDate
        self.endDate = endDate
        self.attachmentContentMessageIDs = attachmentContentMessageIDs
    }
}

enum AttachmentSearchBodyCacheState: Equatable, Sendable {
    case cached
    case headerOnly
}

struct AttachmentSearchRecord: Equatable, Sendable {
    var sourceMessageID: SourceMessageID { SourceMessageID(sourceID: sourceID, messageID: header.id) }
    var sourceID: MailSourceID
    var sourceName: String
    var header: MessageHeader
    var folderName: String
    var attachment: Attachment
    var bodyCacheState: AttachmentSearchBodyCacheState
}

struct AttachmentSearchRoute: Equatable, Hashable, Sendable {
    var sourceID: MailSourceID
    var folderID: Folder.ID
    var messageID: MessageHeader.ID
    var attachmentID: Attachment.ID
}

enum AttachmentSearchAvailability: Equatable, Sendable {
    case cached
    case downloadRequired
}

struct AttachmentSearchRow: Equatable, Sendable, Identifiable {
    var id: AttachmentSearchRoute { route }
    var filename: String
    var subject: String
    var sender: String
    var date: Date
    var sourceName: String
    var folderName: String
    var sizeBytes: Int?
    var attachmentID: Attachment.ID
    var route: AttachmentSearchRoute
    var availability: AttachmentSearchAvailability
}

/// The attachments that came in one month, newest first.
struct AttachmentMonth: Equatable, Sendable, Identifiable {
    /// The first moment of the month.
    let id: Date
    var rows: [AttachmentSearchRow]

    /// "December 2026", with a capital letter as in any other heading.
    func title(locale: Locale, calendar: Calendar, timeZone: TimeZone) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
        style = style.month(.wide).year()
        let text = id.formatted(style)
        return text.prefix(1).uppercased(with: locale) + text.dropFirst()
    }
}

enum AttachmentSearchPresentation {
    /// Run the potentially large filter and sort outside the UI actor for live queries.
    static func filteredMonths(
        records: [AttachmentSearchRecord],
        filter: AttachmentSearchFilter,
        calendar: Calendar
    ) async -> [AttachmentMonth] {
        guard !Task.isCancelled else { return [] }
        return months(rows(records: records, filter: filter), calendar: calendar)
    }

    /// Splits rows, newest first, into the months they came in.
    static func months(_ rows: [AttachmentSearchRow], calendar: Calendar) -> [AttachmentMonth] {
        var months: [AttachmentMonth] = []
        var current: DateInterval?
        for row in rows {
            // The interval includes its end, which already is the next month.
            if let current, current.contains(row.date), row.date < current.end {
                months[months.count - 1].rows.append(row)
            } else {
                let month = calendar.dateInterval(of: .month, for: row.date)
                current = month
                months.append(AttachmentMonth(id: month?.start ?? row.date, rows: [row]))
            }
        }
        return months
    }

    static func rows(
        records: [AttachmentSearchRecord],
        filter: AttachmentSearchFilter
    ) -> [AttachmentSearchRow] {
        records
            .filter { record in
                matches(filter: filter, record: record)
            }
            .sorted { lhs, rhs in
                if lhs.header.date != rhs.header.date {
                    return lhs.header.date > rhs.header.date
                }
                if lhs.attachment.name != rhs.attachment.name {
                    return lhs.attachment.name.localizedStandardCompare(rhs.attachment.name) == .orderedAscending
                }
                return lhs.attachment.id < rhs.attachment.id
            }
            .map(row(for:))
    }

    private static func matches(
        filter: AttachmentSearchFilter,
        record: AttachmentSearchRecord
    ) -> Bool {
        if let folderID = filter.folderID, record.header.folderID != folderID {
            return false
        }

        if let startDate = filter.startDate, record.header.date < startDate {
            return false
        }

        if let endDate = filter.endDate, record.header.date > endDate {
            return false
        }

        if let sender = filter.sender,
           record.header.from.email.localizedCaseInsensitiveCompare(sender) != .orderedSame {
            return false
        }

        if let fileType = filter.fileType, !fileType.matches(record.attachment) {
            return false
        }

        let query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }

        let haystacks = [
            record.attachment.name,
            record.attachment.mimeType,
            record.header.subject,
            record.header.from.email,
            record.header.from.name ?? "",
            record.sourceName,
            record.folderName
        ]

        return haystacks.contains { value in
            value.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        } || filter.attachmentContentMessageIDs.contains(record.sourceMessageID)
    }

    private static func row(for record: AttachmentSearchRecord) -> AttachmentSearchRow {
        let route = AttachmentSearchRoute(
            sourceID: record.sourceID,
            folderID: record.header.folderID,
            messageID: record.header.id,
            attachmentID: record.attachment.id
        )

        return AttachmentSearchRow(
            filename: record.attachment.name,
            subject: record.header.subject,
            sender: senderName(record.header.from),
            date: record.header.date,
            sourceName: record.sourceName,
            folderName: record.folderName,
            sizeBytes: record.attachment.sizeBytes,
            attachmentID: record.attachment.id,
            route: route,
            availability: availability(for: record)
        )
    }

    private static func senderName(_ sender: Correspondent) -> String {
        let name = sender.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? sender.email : name
    }

    private static func availability(for record: AttachmentSearchRecord) -> AttachmentSearchAvailability {
        guard record.bodyCacheState == .cached,
              record.attachment.resource != nil
        else {
            return .downloadRequired
        }

        return .cached
    }
}

extension AttachmentSearchFileType {
    func matches(_ attachment: Attachment) -> Bool {
        let mimeType = attachment.mimeType.lowercased()
        let fileExtension = (attachment.name as NSString).pathExtension.lowercased()

        switch self {
        case .pdf:
            return mimeType == "application/pdf" || fileExtension == "pdf"
        case .image:
            return mimeType.hasPrefix("image/")
        case .document:
            return [
                "doc",
                "docx",
                "odt",
                "pages",
                "rtf",
                "txt"
            ].contains(fileExtension)
        case .spreadsheet:
            return [
                "csv",
                "numbers",
                "ods",
                "xls",
                "xlsx"
            ].contains(fileExtension)
        case .archive:
            return [
                "7z",
                "gz",
                "rar",
                "tar",
                "zip"
            ].contains(fileExtension)
        case .other:
            return !AttachmentSearchFileType.pdf.matches(attachment)
                && !AttachmentSearchFileType.image.matches(attachment)
                && !AttachmentSearchFileType.document.matches(attachment)
                && !AttachmentSearchFileType.spreadsheet.matches(attachment)
                && !AttachmentSearchFileType.archive.matches(attachment)
        }
    }
}
