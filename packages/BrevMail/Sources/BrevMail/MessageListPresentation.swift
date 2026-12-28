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
import BrevDesign
import Foundation

struct MessageListStatus: Equatable, Sendable {
    let title: String
    let icon: String
    let subtitle: String
    let actionTitle: String?
}

struct MessageListFooterStatus: Equatable, Sendable {
    let message: String
    let actionTitle: String
}

struct MessageListSectionHeaderPresentation: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case date
        case pinned
    }

    let title: String
    let icon: String?
    let style: Style
}

struct MessageListChromePresentation: Equatable, Sendable {
    let clearsSystemRowBackgrounds: Bool
    let rendersDateHeadersAsRows: Bool
}

/// Platform-specific selection-pill geometry for message list rows.
struct MessageListRowSelectionChrome: Equatable, Sendable {
    let cornerRadius: CGFloat
    let horizontalInset: CGFloat
    let verticalInset: CGFloat

    static func resolve(platform: MailPanePlatform) -> MessageListRowSelectionChrome {
        switch platform {
        case .iPhone, .iPad:
            MessageListRowSelectionChrome(
                cornerRadius: BrevRadius.md,
                horizontalInset: BrevSpacing.xs,
                verticalInset: BrevSpacing.xxs
            )
        case .macOS:
            MessageListRowSelectionChrome(
                cornerRadius: BrevRadius.md,
                horizontalInset: BrevSpacing.xxs,
                verticalInset: 0
            )
        }
    }
}

struct MessageListFolderStats: Equatable, Sendable {
    let folderName: String
    let totalCount: Int
    let unreadCount: Int
    let loadedCount: Int
    let visibleCount: Int
    let pinnedCount: Int
    let isThreaded: Bool
    let isConstrained: Bool
}

struct MessageListFolderStatsFooterPresentation: Equatable, Sendable {
    let text: String
    let accessibilityLabel: String
}

/// Platform-aware row density and typography rules for `MessageListRow` (#398).
enum MessageListRowPresentationPolicy {
    /// A checked row and the message open in the reader are independent selections.
    static func isHighlighted(isSelected: Bool, isInSelectionMode: Bool, isChecked: Bool) -> Bool {
        #if os(iOS)
        isInSelectionMode ? isChecked : isSelected
        #else
        isSelected
        #endif
    }

    /// VoiceOver follows checked rows during bulk selection on both platforms.
    static func isAccessibilitySelected(isSelected: Bool, isInSelectionMode: Bool, isChecked: Bool) -> Bool {
        isInSelectionMode ? isChecked : isSelected
    }

    /// Keeps every row at a uniform 1-line subject rhythm (Sender · Subject ·
    /// Snippet) across iPhone, iPad, and macOS while letting accessibility
    /// Dynamic Type sizes expand freely.
    static func subjectLineLimit(usesAccessibilityLayout: Bool) -> Int? {
        usesAccessibilityLayout ? nil : 1
    }

    /// Caps iOS/iPadOS row avatars at 30 pt so sender names and subjects lead
    /// the visual scan; macOS keeps `density.avatarSize` unchanged.
    static func avatarSize(density: MailboxListDensity, platform: MailPanePlatform) -> CGFloat {
        switch platform {
        case .macOS:
            density.avatarSize
        case .iPhone, .iPad:
            min(density.avatarSize, 30)
        }
    }
}

/// Unscaled iOS row measurements. Larger Dynamic Type keeps the standard reading layout.
struct PhoneMailRowMetrics {
    let density: MailboxListDensity
    let size: MailboxTextSize
    let accessible: Bool

    private var smallest: Bool { density == .compact && size == .small && !accessible }
    var sender: CGFloat { size.listTitlePointSize + (smallest ? 0 : 3) }
    var detail: CGFloat { size.listDetailPointSize + (smallest ? 0 : 2) }
    var childSender: CGFloat { size.listTitlePointSize + (smallest ? 0 : 2) }
    var childDetail: CGFloat { size.listDetailPointSize + (smallest ? 0 : 1.5) }
    var padding: CGFloat { smallest ? density.verticalPadding : max(10, density.verticalPadding) }
}

enum MessageListPresentation {
    private static let maximumPreviewLength = 240

    /// Subtle row divider opacity on iOS/iPadOS so rows separate cleanly
    /// without visual grid noise (#398).
    static let iOSRowSeparatorOpacity = 0.45

    static let listChrome = MessageListChromePresentation(
        clearsSystemRowBackgrounds: true,
        rendersDateHeadersAsRows: true
    )

    static func sectionHeader(title: String) -> MessageListSectionHeaderPresentation {
        if title == "Pinned" {
            return MessageListSectionHeaderPresentation(
                title: "PINNED",
                icon: "pin.fill",
                style: .pinned
            )
        }
        return MessageListSectionHeaderPresentation(
            title: title,
            icon: nil,
            style: .date
        )
    }

    /// Accessibility hint for toggling a collapsible date section (#363).
    ///
    /// Uses two complete localized sentences rather than interpolating an
    /// English verb into a format string so Norwegian (`nb`) and other locales
    /// never receive untranslated verbs.
    static func sectionHeaderToggleHint(isCollapsed: Bool) -> String {
        if isCollapsed {
            String(localized: "Double-tap to expand this section", bundle: .module)
        } else {
            String(localized: "Double-tap to collapse this section", bundle: .module)
        }
    }

    /// Produces a short, human-readable line from potentially raw listing text.
    ///
    /// Snippets fetched by older builds were cached with MIME plumbing still
    /// in them (part headers, boundary params, CSS rules, template merge
    /// tags), and the cache never re-fetches a message's snippet — so those
    /// artifacts also have to be scrubbed here, at display time, where every
    /// row passes through regardless of when it was fetched.
    /// The scrub below is ~15 regex passes, and rows re-render on every
    /// list invalidation (selection, hover, new mail), so results are
    /// memoized on the raw inputs. Snippets are immutable once fetched;
    /// identical inputs always share an entry.
    private static let previewTextCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4096
        return cache
    }()

    // Snippet cleanup runs for each visible row. Compile the patterns once so
    // row re-renders only pay for matching and replacement, not ICU regex
    // construction as well.
    private static let mimeFragmentRegex = makeRegex(
        #"(?i)[\w.=-]*(content-(type|transfer-encoding|disposition|id)|mime-version)\s*:\s*\S+(\s*;\s*\S+)*"#
    )
    private static let boundaryParameterRegex = makeRegex(#"(?i)\b(boundary|charset)=("[^"]*"|\S+)"#)
    private static let contentDescriptionRegex = makeRegex(#"(?i)content-description\s*:"#)
    private static let multipartDescriptionRegex = makeRegex(
        #"(?i)this is a multi-?part message in mime format\.?"#
    )
    private static let mergeTagRegex = makeRegex(#"\*\|[A-Za-z0-9_:]+\|\*"#)
    private static let cssRuleRegex = makeRegex(#"(?:[#.@\w!:,%-]+\s+){0,4}[#.@\w!:,%-]*\{[^{}]*\}"#)
    private static let styleBlockRegex = makeRegex(#"(?is)<style[^>]*>.*?</style>"#)
    private static let scriptBlockRegex = makeRegex(#"(?is)<script[^>]*>.*?</script>"#)
    private static let tagRegex = makeRegex(#"</?[A-Za-z][^>]*>"#)
    private static let declarationRegex = makeRegex(#"(?s)<![^>]*>"#)
    private static let truncatedTagRegex = makeRegex(#"(?s)<[^>]*\z"#)
    private static let whitespaceRegex = makeRegex(#"\s+"#)
    private static let brandLinkRegex = makeRegex(#"^[\w.&'’-]{1,30}\s*\(\s*https?://[^)\s]*\s*\)\s*"#)
    private static let quotedPrintableRegex = makeRegex(#"(?:=[89A-F][0-9A-F])+"#)

    private static func makeRegex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Invalid snippet cleanup regex: \(pattern)")
        }
    }

    private static func replacing(
        _ text: String,
        using regex: NSRegularExpression,
        with template: String
    ) -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: template
        )
    }

    static func previewText(from snippet: String, subject: String = "") -> String {
        let key = "\(subject)\u{1F}\(snippet)" as NSString
        if let cached = previewTextCache.object(forKey: key) {
            return cached as String
        }
        let computed = computePreviewText(from: snippet, subject: subject)
        previewTextCache.setObject(computed as NSString, forKey: key)
        return computed
    }

    private static func computePreviewText(from snippet: String, subject: String) -> String {
        // Older builds cached snippets before quoted-printable decoding, so
        // escapes like "p=E5" ("på") survive in the cache.
        let decodedEscapes = decodingQuotedPrintableEscapes(in: snippet)
        // Base64 body runs (encoded parts captured by the peek, or cached by
        // older builds) decode into markup the steps below strip.
        let decodedRuns = SnippetBase64RunDecoder.decodingBase64Runs(in: decodedEscapes)
        // The MIME and CSS patterns can backtrack over every word in ordinary
        // prose. Check for mandatory ASCII delimiters after decoding, since
        // quoted-printable and base64 runs can introduce markup.
        var cleaned = decodedRuns
        let mayContainMIMEHeader = cleaned.utf8.contains(UInt8(ascii: ":")) && cleaned.utf8.contains(UInt8(ascii: "-"))
        if mayContainMIMEHeader {
            cleaned = replacing(cleaned, using: mimeFragmentRegex, with: " ")
        }
        if cleaned.utf8.contains(UInt8(ascii: "=")) {
            cleaned = replacing(cleaned, using: boundaryParameterRegex, with: " ")
        }
        if mayContainMIMEHeader {
            cleaned = replacing(cleaned, using: contentDescriptionRegex, with: " ")
        }
        cleaned = replacing(cleaned, using: multipartDescriptionRegex, with: " ")
        if cleaned.utf8.contains(UInt8(ascii: "|")) {
            cleaned = replacing(cleaned, using: mergeTagRegex, with: " ")
        }
        if cleaned.utf8.contains(UInt8(ascii: "{")) {
            cleaned = replacing(cleaned, using: cssRuleRegex, with: " ")
        }
        if cleaned.utf8.contains(UInt8(ascii: "<")) {
            cleaned = replacing(cleaned, using: styleBlockRegex, with: " ")
            cleaned = replacing(cleaned, using: scriptBlockRegex, with: " ")
            cleaned = replacing(cleaned, using: tagRegex, with: " ")
            cleaned = replacing(cleaned, using: declarationRegex, with: " ")
            cleaned = replacing(cleaned, using: truncatedTagRegex, with: " ")
        }
        if cleaned.utf8.contains(UInt8(ascii: "&")) {
            cleaned = cleaned
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
        }
        let collapsed = replacing(cleaned, using: whitespaceRegex, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Newsletters open with a brand link row and often repeat the
        // subject before any prose; the row already shows the subject.
        let withoutBrandLink = replacing(collapsed, using: brandLinkRegex, with: "")
        let withoutSubjectEcho = droppingSubjectEcho(from: withoutBrandLink, subject: subject)
        return String(withoutSubjectEcho.prefix(maximumPreviewLength))
    }

    /// Decodes runs of high-bit quoted-printable escape pairs (`=E5`,
    /// `=C3=A5`), keeping a run only when it decodes to letters — so
    /// hex-looking prose ("id=AB123") decodes to punctuation and stays
    /// untouched. UTF-8 is tried first, then Windows-1252 for legacy
    /// single-byte encodings.
    private static func decodingQuotedPrintableEscapes(in text: String) -> String {
        guard text.contains("=") else {
            return text
        }
        let nsText = text as NSString
        var result = ""
        var cursor = 0
        for match in quotedPrintableRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            result += nsText.substring(
                with: NSRange(location: cursor, length: match.range.location - cursor)
            )
            let run = nsText.substring(with: match.range)
            result += decodedEscapeRun(run) ?? run
            cursor = match.range.location + match.range.length
        }
        result += nsText.substring(from: cursor)
        return result
    }

    private static func decodedEscapeRun(_ run: String) -> String? {
        let bytes = run.split(separator: "=").compactMap { UInt8($0, radix: 16) }
        guard !bytes.isEmpty else { return nil }
        guard let decoded = String(bytes: bytes, encoding: .utf8)
            ?? String(bytes: bytes, encoding: .windowsCP1252),
            !decoded.isEmpty,
            decoded.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) })
        else {
            return nil
        }
        return decoded
    }

    private static func droppingSubjectEcho(from text: String, subject: String) -> String {
        let trimmedSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSubject.isEmpty,
              let range = text.range(of: trimmedSubject, options: [.caseInsensitive, .anchored])
        else {
            return text
        }
        let remainder = String(text[range.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \u{2013}\u{2014}-:|\u{2022}"))
        return remainder.isEmpty ? text : remainder
    }

    /// Why loading or searching failed. What failed is said by the text around it.
    static func errorReason(for error: any Error) -> String {
        localizedMessage(for: error, fallback: String(localized: "Try again in a moment.", bundle: .module))
    }

    /// Loading failed while the rows from before are still shown.
    static func refreshErrorStatus(for error: any Error) -> MessageListFooterStatus {
        MessageListFooterStatus(
            message: String(localized: "Couldn't load new messages.", bundle: .module).explained(by: error),
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    static func loadMoreErrorStatus(for error: any Error) -> MessageListFooterStatus {
        MessageListFooterStatus(
            message: String(localized: "Couldn't load more messages.", bundle: .module).explained(by: error),
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    static func partialLoadErrorStatus(for error: any Error) -> MessageListFooterStatus {
        MessageListFooterStatus(
            message: String(localized: "Some mailboxes couldn't load.", bundle: .module).explained(by: error),
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    static func mutationErrorStatus(for error: any Error) -> MessageListFooterStatus {
        MessageListFooterStatus(
            message: localizedMessage(
                for: error,
                fallback: String(localized: "Couldn't update message.", bundle: .module)
            ),
            actionTitle: String(localized: "Refresh", bundle: .module)
        )
    }

    static func noFolderStatus() -> MessageListStatus {
        MessageListStatus(
            title: String(localized: "No folder selected", bundle: .module),
            icon: "folder",
            subtitle: String(localized: "Choose a folder from the sidebar.", bundle: .module),
            actionTitle: nil
        )
    }

    /// Nothing can be shown: what failed, then the reason.
    static func errorStatus(_ reason: String, isSearching: Bool = false) -> MessageListStatus {
        MessageListStatus(
            title: isSearching
                ? String(localized: "Couldn't search your mail", bundle: .module)
                : String(localized: "couldntLoadMessages.title", defaultValue: "Couldn't load messages", bundle: .module),
            icon: "exclamationmark.triangle",
            subtitle: reason,
            actionTitle: String(localized: "Try Again", bundle: .module)
        )
    }

    /// Reachability and cache coverage take precedence over a misleading empty mailbox.
    static func unavailableStatus(isOnline: Bool, incomplete: Bool, paused: Bool) -> MessageListStatus? {
        guard isOnline else {
            return MessageListStatus(
                title: String(localized: "You're offline", bundle: .module),
                icon: "wifi.slash",
                subtitle: String(localized: "No messages are available here offline. Reconnect to refresh.", bundle: .module),
                actionTitle: nil
            )
        }
        guard incomplete else { return nil }
        return MessageListStatus(
            title: String(localized: "No mail on this device yet", bundle: .module),
            icon: paused ? "clock" : "arrow.triangle.2.circlepath",
            subtitle: paused
                ? String(localized: "This folder will refresh when syncing resumes.", bundle: .module)
                : String(localized: "Refresh to check for mail that hasn't downloaded yet.", bundle: .module),
            actionTitle: paused ? nil : String(localized: "Try Again", bundle: .module)
        )
    }

    static func emptyStatus(
        searchText: String,
        filtersActive: Bool = false,
        smartView: MailboxSmartView? = nil,
        folderRole: FolderRole? = nil,
        isSavedSearch: Bool = false
    ) -> MessageListStatus {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return MessageListStatus(
                title: String(localized: "No messages", bundle: .module),
                icon: "magnifyingglass",
                subtitle: String(localized: "No results for “\(query)”.", bundle: .module),
                actionTitle: String(localized: "Clear Search", bundle: .module)
            )
        }
        if filtersActive {
            return MessageListStatus(
                title: String(localized: "No matching messages", bundle: .module),
                icon: "line.3.horizontal.decrease.circle",
                subtitle: String(localized: "No messages match the current filters.", bundle: .module),
                actionTitle: String(localized: "Clear Filters", bundle: .module)
            )
        }
        if folderRole == .starred || smartView?.id == MailboxSmartView.flagged.id {
            return MessageListStatus(
                title: String(localized: "No flagged messages", bundle: .module),
                icon: "flag",
                subtitle: String(localized: "Flag a message to find it here.", bundle: .module),
                actionTitle: nil
            )
        }
        if let smartView {
            return smartViewEmptyStatus(for: smartView)
        }
        if isSavedSearch {
            return MessageListStatus(
                title: String(localized: "No matches", bundle: .module),
                icon: "magnifyingglass",
                subtitle: String(localized: "No messages match this Smart View.", bundle: .module),
                actionTitle: nil
            )
        }
        return folderEmptyStatus(for: folderRole ?? .inbox)
    }

    /// An empty folder says what belongs in it, with its own symbol.
    private static func folderEmptyStatus(for role: FolderRole) -> MessageListStatus {
        let subtitle: String
        switch role {
        case .sent:
            subtitle = String(localized: "Messages you send will appear here.", bundle: .module)
        case .drafts:
            subtitle = String(localized: "Messages you haven't finished will appear here.", bundle: .module)
        case .trash:
            subtitle = String(localized: "Messages you delete will appear here.", bundle: .module)
        case .spam:
            subtitle = String(localized: "Messages marked as spam will appear here.", bundle: .module)
        case .archive:
            subtitle = String(localized: "Messages you archive will appear here.", bundle: .module)
        case .snoozed:
            subtitle = String(localized: "Snooze a message to keep it here until the time you choose.", bundle: .module)
        case .scheduled:
            subtitle = String(localized: "Messages you schedule wait here until they are sent.", bundle: .module)
        case .custom:
            subtitle = String(localized: "Move a message here to find it again.", bundle: .module)
        case .inbox, .starred, .allMail:
            subtitle = String(localized: "Messages you receive will appear here.", bundle: .module)
        }
        return MessageListStatus(
            title: String(localized: "No messages", bundle: .module),
            icon: role.symbolName,
            subtitle: subtitle,
            actionTitle: nil
        )
    }

    /// Empty-state copy scoped to each built-in smart view, so an empty list
    /// explains what the view would have held rather than describing a
    /// generic inbox.
    private static func smartViewEmptyStatus(for smartView: MailboxSmartView) -> MessageListStatus {
        let subtitle: String
        switch smartView.id {
        case MailboxSmartView.today.id:
            subtitle = String(localized: "Messages received today will appear here.", bundle: .module)
        case MailboxSmartView.snoozed.id:
            subtitle = String(localized: "Snooze a message to keep it here until the time you choose.", bundle: .module)
        case MailboxSmartView.done.id:
            subtitle = String(localized: "Mark a message as done to find it here.", bundle: .module)
        case MailboxSmartView.vip.id:
            subtitle = String(localized: "Add a sender to VIP to see their messages here.", bundle: .module)
        case MailboxSmartView.waiting.id:
            subtitle = String(
                localized: "When you send a message, you can ask to be reminded if nobody replies. Those messages wait here.",
                bundle: .module
            )
        default:
            subtitle = String(localized: "Messages you receive will appear here.", bundle: .module)
        }
        return MessageListStatus(
            title: String(localized: "No messages", bundle: .module),
            icon: smartView.symbolName,
            subtitle: subtitle,
            actionTitle: nil
        )
    }

    static func folderStatsFooter(
        _ stats: MessageListFolderStats,
        detail: MailboxFolderStatsDetail
    ) -> MessageListFolderStatsFooterPresentation {
        let parts: [String]
        switch detail {
        case .compact:
            parts = compactFolderStatsParts(stats)
        case .detailed:
            parts = detailedFolderStatsParts(stats)
        }
        let accessibilityParts = parts.first == stats.folderName
            ? parts
            : [stats.folderName] + parts
        return MessageListFolderStatsFooterPresentation(
            text: parts.joined(separator: " · "),
            accessibilityLabel: accessibilityParts.joined(separator: ", ")
        )
    }

    private static func localizedMessage(for error: any Error, fallback: String) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? fallback : message
    }

    private static func compactFolderStatsParts(_ stats: MessageListFolderStats) -> [String] {
        if stats.isConstrained {
            return [
                String(localized: "\(stats.visibleCount) shown", bundle: .module),
                String(localized: "\(stats.totalCount) total", bundle: .module),
                String(localized: "\(stats.unreadCount) unread", bundle: .module)
            ]
        }
        return [
            stats.totalCount == 1
                ? String(localized: "\(stats.totalCount) message", bundle: .module)
                : String(localized: "\(stats.totalCount) messages", bundle: .module),
            String(localized: "\(stats.unreadCount) unread", bundle: .module)
        ]
    }

    private static func detailedFolderStatsParts(_ stats: MessageListFolderStats) -> [String] {
        [
            stats.folderName,
            shownPhrase(stats),
            String(localized: "\(stats.totalCount) total", bundle: .module),
            String(localized: "\(stats.unreadCount) unread", bundle: .module),
            String(localized: "\(stats.pinnedCount) pinned", bundle: .module),
            String(localized: "\(stats.loadedCount) loaded", bundle: .module)
        ]
    }

    private static func shownPhrase(_ stats: MessageListFolderStats) -> String {
        if stats.isThreaded {
            return stats.visibleCount == 1
                ? String(localized: "\(stats.visibleCount) conversation shown", bundle: .module)
                : String(localized: "\(stats.visibleCount) conversations shown", bundle: .module)
        }
        return stats.visibleCount == 1
            ? String(localized: "\(stats.visibleCount) message shown", bundle: .module)
            : String(localized: "\(stats.visibleCount) messages shown", bundle: .module)
    }
}
