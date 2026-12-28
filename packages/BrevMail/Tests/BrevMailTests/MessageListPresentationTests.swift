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
@testable import BrevMail
import Foundation
import Testing

@Suite("MessageListPresentation")
struct MessageListPresentationTests {
    @Test("Reader focus and bulk selection highlight the correct message")
    func rowHighlight() {
        let policy = MessageListRowPresentationPolicy.self
        #expect(policy.isHighlighted(isSelected: true, isInSelectionMode: false, isChecked: false))
        #expect(!policy.isHighlighted(isSelected: false, isInSelectionMode: false, isChecked: true))
        #if os(iOS)
        #expect(!policy.isHighlighted(isSelected: true, isInSelectionMode: true, isChecked: false))
        #expect(policy.isHighlighted(isSelected: false, isInSelectionMode: true, isChecked: true))
        #else
        #expect(policy.isHighlighted(isSelected: true, isInSelectionMode: true, isChecked: false))
        #expect(!policy.isHighlighted(isSelected: false, isInSelectionMode: true, isChecked: true))
        #endif
    }

    @Test("Accessibility follows the visible reader row or the checked rows in bulk selection")
    func accessibilitySelection() {
        let policy = MessageListRowPresentationPolicy.self
        #expect(policy.isAccessibilitySelected(isSelected: true, isInSelectionMode: false, isChecked: false))
        #expect(!policy.isAccessibilitySelected(isSelected: false, isInSelectionMode: false, isChecked: true))
        #expect(!policy.isAccessibilitySelected(isSelected: true, isInSelectionMode: true, isChecked: false))
        #expect(policy.isAccessibilitySelected(isSelected: false, isInSelectionMode: true, isChecked: true))
    }

    @Test("message list selection chrome keeps calm inset pills on iOS without shifting macOS snapshots")
    func rowSelectionChromeMatchesPlatformGeometry() {
        let iosPhone = MessageListRowSelectionChrome.resolve(platform: .iPhone)
        let iosPad = MessageListRowSelectionChrome.resolve(platform: .iPad)
        let macOS = MessageListRowSelectionChrome.resolve(platform: .macOS)

        #expect(iosPhone == iosPad)
        #expect(iosPhone.cornerRadius == BrevRadius.md)
        #expect(iosPhone.horizontalInset == BrevSpacing.xs)
        #expect(iosPhone.verticalInset == BrevSpacing.xxs)

        #expect(macOS.cornerRadius == BrevRadius.md)
        #expect(macOS.horizontalInset == BrevSpacing.xxs)
        #expect(macOS.verticalInset == 0)
    }

    @Test("message list rows use 1-line subjects, 30 pt iOS avatars, and calm dividers")
    func rowPresentationPolicyMatchesPlatformRhythm() {
        #expect(MessageListRowPresentationPolicy.subjectLineLimit(usesAccessibilityLayout: false) == 1)
        #expect(MessageListRowPresentationPolicy.subjectLineLimit(usesAccessibilityLayout: true) == nil)

        for density in MailboxListDensity.allCases {
            #expect(MessageListRowPresentationPolicy.avatarSize(density: density, platform: .macOS) == density.avatarSize)
            #expect(MessageListRowPresentationPolicy.avatarSize(density: density, platform: .iPhone) <= 30)
            #expect(MessageListRowPresentationPolicy.avatarSize(density: density, platform: .iPad) <= 30)
            #expect(PhoneMailRowMetrics(density: density, size: .medium, accessible: false).padding >= 10)
        }
        #expect(MessageListPresentation.iOSRowSeparatorOpacity < 0.6)
        #expect(MessageListPresentation.iOSRowSeparatorOpacity > 0.2)
    }

    @Test("Only Compact with Small text tightens the phone message list")
    func smallestPhoneRows() {
        let compact = PhoneMailRowMetrics(density: .compact, size: .small, accessible: false)
        #expect(compact.sender == 13)
        #expect(compact.detail == 12)
        #expect(compact.padding == 4)
        #expect(compact.childSender <= compact.sender)
        #expect(compact.childDetail <= compact.detail)
        for regular in [
            PhoneMailRowMetrics(density: .compact, size: .small, accessible: true),
            PhoneMailRowMetrics(density: .comfortable, size: .small, accessible: false),
            PhoneMailRowMetrics(density: .compact, size: .medium, accessible: false),
        ] {
            #expect(regular.sender >= 16)
            #expect(regular.detail >= 14)
            #expect(regular.padding == 10)
        }
    }

    @Test("an unverified empty cache never claims the remote mailbox is empty")
    func emptyCacheCoverage() {
        let offline = MessageListPresentation.unavailableStatus(isOnline: false, incomplete: true, paused: false)
        #expect(offline?.icon == "wifi.slash")
        #expect(offline?.actionTitle == nil)
        let partial = MessageListPresentation.unavailableStatus(isOnline: true, incomplete: true, paused: false)
        #expect(partial?.actionTitle == "Try Again")
        let paused = MessageListPresentation.unavailableStatus(isOnline: true, incomplete: true, paused: true)
        #expect(paused?.icon == "clock")
        #expect(paused?.actionTitle == nil)
        #expect(MessageListPresentation.unavailableStatus(isOnline: true, incomplete: false, paused: false) == nil)
    }

    @Test("load errors say what failed, why, and offer another try")
    func loadErrorsIncludeRetryAction() {
        #expect(MessageListPresentation.errorStatus("The connection was lost.") == MessageListStatus(
            title: String(localized: "couldntLoadMessages.title", defaultValue: "Couldn't load messages", bundle: .module),
            icon: "exclamationmark.triangle",
            subtitle: "The connection was lost.",
            actionTitle: "Try Again"
        ))
        #expect(MessageListPresentation.errorStatus("The connection was lost.", isSearching: true).title
            == "Couldn't search your mail")
    }

    @Test("the reason is the one the mail service gave")
    func loadErrorsKeepLocalizedBackendMessages() {
        #expect(MessageListPresentation.errorReason(
            for: MailBackendError.rateLimited(retryAfter: 12)
        ) == "The mail server asked Brev to wait. Try again in 12 seconds.")
        let silent = NSError(domain: "BrevTests", code: 1, userInfo: [NSLocalizedDescriptionKey: " "])
        #expect(MessageListPresentation.errorReason(for: silent) == "Try again in a moment.")
    }

    @Test("a failed refresh keeps the list and says so below it")
    func refreshErrorsKeepTheList() {
        #expect(MessageListPresentation.refreshErrorStatus(
            for: MailBackendError.network(underlying: "The connection was lost.")
        ) == MessageListFooterStatus(
            message: "Couldn't load new messages. The connection was lost.",
            actionTitle: "Try Again"
        ))
    }

    @Test("load more errors include a retry action and localized message")
    func loadMoreErrorsIncludeRetryActionAndLocalizedMessage() {
        #expect(MessageListPresentation.loadMoreErrorStatus(
            for: MailBackendError.network(underlying: "The connection was lost.")
        ) == MessageListFooterStatus(
            message: "Couldn't load more messages. The connection was lost.",
            actionTitle: "Try Again"
        ))
    }

    @Test("partial unified inbox errors keep loaded messages visible with retry")
    func partialUnifiedInboxErrorsKeepLoadedMessagesVisibleWithRetry() {
        #expect(MessageListPresentation.partialLoadErrorStatus(
            for: MailBackendError.network(underlying: "The connection was lost.")
        ) == MessageListFooterStatus(
            message: "Some mailboxes couldn't load. The connection was lost.",
            actionTitle: "Try Again"
        ))
    }

    @Test("mutation errors include a refresh action and localized message")
    func mutationErrorsIncludeRefreshActionAndLocalizedMessage() {
        #expect(MessageListPresentation.mutationErrorStatus(
            for: MailBackendError.network(underlying: "The connection was lost.")
        ) == MessageListFooterStatus(
            message: "The connection was lost.",
            actionTitle: "Refresh"
        ))
    }

    @Test("empty folder state has no retry action")
    func emptyFolderStateHasNoRetryAction() {
        #expect(MessageListPresentation.emptyStatus(
            searchText: ""
        ) == MessageListStatus(
            title: "No messages",
            icon: "tray",
            subtitle: "Messages you receive will appear here.",
            actionTitle: nil
        ))
    }

    @Test("missing folder selection has no retry action")
    func missingFolderSelectionHasNoRetryAction() {
        #expect(MessageListPresentation.noFolderStatus() == MessageListStatus(
            title: "No folder selected",
            icon: "folder",
            subtitle: "Choose a folder from the sidebar.",
            actionTitle: nil
        ))
    }

    @Test("empty search state offers clear search action")
    func emptySearchStateOffersClearSearchAction() {
        #expect(MessageListPresentation.emptyStatus(
            searchText: "budget"
        ) == MessageListStatus(
            title: "No messages",
            icon: "magnifyingglass",
            subtitle: "No results for “budget”.",
            actionTitle: "Clear Search"
        ))
    }

    @Test("filtered empty state offers a clear filters action")
    func filteredEmptyStateOffersClearFiltersAction() {
        #expect(MessageListPresentation.emptyStatus(
            searchText: "",
            filtersActive: true
        ) == MessageListStatus(
            title: "No matching messages",
            icon: "line.3.horizontal.decrease.circle",
            subtitle: "No messages match the current filters.",
            actionTitle: "Clear Filters"
        ))
    }

    @Test("search takes precedence over filters in the empty state")
    func searchEmptyStateWinsOverFilters() {
        #expect(MessageListPresentation.emptyStatus(
            searchText: "budget",
            filtersActive: true
        ) == MessageListStatus(
            title: "No messages",
            icon: "magnifyingglass",
            subtitle: "No results for “budget”.",
            actionTitle: "Clear Search"
        ))
    }

    @Test("smart views get scoped empty-state copy")
    func smartViewEmptyStatusUsesViewCopy() {
        #expect(MessageListPresentation.emptyStatus(
            searchText: "",
            smartView: .vip
        ) == MessageListStatus(
            title: "No messages",
            icon: "star",
            subtitle: "Add a sender to VIP to see their messages here.",
            actionTitle: nil
        ))
        #expect(MessageListPresentation.emptyStatus(
            searchText: "",
            smartView: .flagged
        ) == MessageListStatus(
            title: "No flagged messages",
            icon: "flag",
            subtitle: "Flag a message to find it here.",
            actionTitle: nil
        ))
    }

    @Test("empty workflow lists explain how to put mail there")
    func workflowGuidance() {
        #expect(MessageListPresentation.emptyStatus(searchText: "", smartView: .snoozed).subtitle
            == "Snooze a message to keep it here until the time you choose.")
        #expect(MessageListPresentation.emptyStatus(searchText: "", smartView: .done).subtitle
            == "Mark a message as done to find it here.")
        #expect(MessageListPresentation.emptyStatus(searchText: "", smartView: .waiting).subtitle
            == "When you send a message, you can ask to be reminded if nobody replies. Those messages wait here.")
    }

    @Test("the account Flagged folder uses the same empty state as the smart view")
    func starredFolderEmptyState() {
        #expect(MessageListPresentation.emptyStatus(searchText: "", folderRole: .starred)
            == MessageListPresentation.emptyStatus(searchText: "", smartView: .flagged))
        #expect(MessageListPresentation.emptyStatus(searchText: "train", folderRole: .starred)
            == MessageListPresentation.emptyStatus(searchText: "train"))
    }

    @Test("an empty folder says what belongs in it, with its own symbol", arguments: [
        (FolderRole.inbox, "tray", "Messages you receive will appear here."),
        (.sent, "paperplane", "Messages you send will appear here."),
        (.drafts, "doc.text", "Messages you haven't finished will appear here."),
        (.trash, "trash", "Messages you delete will appear here."),
        (.spam, "exclamationmark.octagon", "Messages marked as spam will appear here."),
        (.archive, "archivebox", "Messages you archive will appear here."),
        (.scheduled, "calendar.badge.clock", "Messages you schedule wait here until they are sent."),
        (.custom, "folder", "Move a message here to find it again.")
    ])
    func emptyFolderNamesItsPurpose(role: FolderRole, symbol: String, text: String) {
        let status = MessageListPresentation.emptyStatus(searchText: "", folderRole: role)
        #expect(status.title == "No messages")
        #expect(status.icon == symbol)
        #expect(status.subtitle == text)
        #expect(status.actionTitle == nil)
    }

    @Test("saved searches get their own empty-state copy")
    func savedSearchEmptyStatusUsesSearchCopy() {
        #expect(MessageListPresentation.emptyStatus(
            searchText: "",
            isSavedSearch: true
        ) == MessageListStatus(
            title: "No matches",
            icon: "magnifyingglass",
            subtitle: "No messages match this Smart View.",
            actionTitle: nil
        ))
    }

    @Test("active filters win over smart-view copy in the empty state")
    func filteredSmartViewEmptyStateWinsOverViewCopy() {
        #expect(MessageListPresentation.emptyStatus(
            searchText: "",
            filtersActive: true,
            smartView: .vip
        ) == MessageListStatus(
            title: "No matching messages",
            icon: "line.3.horizontal.decrease.circle",
            subtitle: "No messages match the current filters.",
            actionTitle: "Clear Filters"
        ))
    }

    @Test("pinned section header uses standout presentation")
    func pinnedSectionHeaderUsesStandoutPresentation() {
        #expect(MessageListPresentation.sectionHeader(
            title: "Pinned"
        ) == MessageListSectionHeaderPresentation(
            title: "PINNED",
            icon: "pin.fill",
            style: .pinned
        ))
    }

    @Test("date section headers stay quiet")
    func dateSectionHeadersStayQuiet() {
        #expect(MessageListPresentation.sectionHeader(
            title: "Today"
        ) == MessageListSectionHeaderPresentation(
            title: "Today",
            icon: nil,
            style: .date
        ))
    }

    @Test("listing previews discard markup and collapse whitespace")
    func listingPreviewsDiscardMarkupAndCollapseWhitespace() {
        #expect(MessageListPresentation.previewText(
            from: "<style>.receipt { color: red; }</style>\n<table class=\"receipt\"><tr><td>  Purchase&nbsp; confirmed </td></tr></table>"
        ) == "Purchase confirmed")
    }

    @Test("listing previews scrub cached MIME fragments left by the old fetch cleaner")
    func listingPreviewsScrubCachedMIMEFragments() {
        #expect(MessageListPresentation.previewText(
            from: "57916730746491120=Content-Type: multipart/alternative; boundary=\"xyz\" Til kunde hos AutoPASS,"
        ) == "Til kunde hos AutoPASS,")
        #expect(MessageListPresentation.previewText(
            from: "Mime-Version: 1.0 Oppdag de største film- og seriehøydepunktene akkurat nå"
        ) == "Oppdag de største film- og seriehøydepunktene akkurat nå")
        #expect(MessageListPresentation.previewText(
            from: "This is a multi-part message in MIME format View this email in your browser"
        ) == "View this email in your browser")
    }

    @Test("listing previews scrub CSS rules and merge tags from cached snippets")
    func listingPreviewsScrubCSSRulesAndMergeTags() {
        #expect(MessageListPresentation.previewText(
            from: "#outlook a { padding:0; } body { margin:0;padding:0;-webkit-text-size-adjust:100% } Dear customer, your order shipped."
        ) == "Dear customer, your order shipped.")
        #expect(MessageListPresentation.previewText(
            from: "*|SUBJECT|* Hello there, Your 2FA code is ready."
        ) == "Hello there, Your 2FA code is ready.")
        #expect(MessageListPresentation.previewText(
            from: "96 *|SUBJECT|* <td al"
        ) == "96")
    }

    @Test("listing previews decode cached base64 body runs into prose")
    func listingPreviewsDecodeCachedBase64Runs() {
        let html = "<!doctype html><html lang=\"no\"><head><title>AutoPASS</title></head>"
            + "<body><p>Til kunde hos AutoPASS, Fra 1. januar 2027 innf\u{00F8}res reviderte retningslinjer.</p></body></html>"
        let encoded = Data(html.utf8).base64EncodedString()
        #expect(MessageListPresentation.previewText(from: encoded)
            == "AutoPASS Til kunde hos AutoPASS, Fra 1. januar 2027 innføres reviderte retningslinjer.")

        // Base64 bodies arrive line-wrapped; cached snippets joined the
        // wrapped lines with spaces.
        let wrapped = stride(from: 0, to: encoded.count, by: 76).map { offset in
            let start = encoded.index(encoded.startIndex, offsetBy: offset)
            let end = encoded.index(start, offsetBy: 76, limitedBy: encoded.endIndex) ?? encoded.endIndex
            return String(encoded[start ..< end])
        }.joined(separator: " ")
        #expect(MessageListPresentation.previewText(from: wrapped)
            == "AutoPASS Til kunde hos AutoPASS, Fra 1. januar 2027 innføres reviderte retningslinjer.")
    }

    @Test("listing previews scrub Content-Description headers and QP escapes")
    func listingPreviewsScrubContentDescriptionAndQPEscapes() {
        #expect(MessageListPresentation.previewText(
            from: "Content-Description: Utsendingsbekreftelse 6008432247 fra Skittfiske.no "
                + "Varene er n=E5 pakket p=E5 v=E5rt lager i Sandefjord.",
            subject: "Utsendingsbekreftelse 6008432247 fra Skittfiske.no"
        ) == "Varene er nå pakket på vårt lager i Sandefjord.")

        // UTF-8 quoted-printable pairs decode as one character.
        #expect(MessageListPresentation.previewText(
            from: "Se v=C3=A5re nye varer"
        ) == "Se våre nye varer")

        // Hex-looking tokens in prose stay untouched: =AB decodes to
        // punctuation, not a letter, so the escape heuristic skips it.
        #expect(MessageListPresentation.previewText(
            from: "Order id=AB123 shipped."
        ) == "Order id=AB123 shipped.")
    }

    @Test("Preview cleanup checks for markup and MIME delimiters after decoding")
    func decodedPreviewDelimiters() {
        let message = "Content-Type: text/html; charset=utf-8 <style>.box { color: red; }</style>"
            + "<p>News &amp; updates *|NAME|*</p> <script>hidden</script>"
        let encoded = Data(message.utf8).base64EncodedString()
        #expect(MessageListPresentation.previewText(from: encoded) == "News & updates")
        #expect(MessageListPresentation.previewText(from: "Update: 12:00 – meet at A&B") == "Update: 12:00 – meet at A&B")
        #expect(MessageListPresentation.previewText(from: "charset=utf-8 Just a note") == "Just a note")
    }

    @Test("listing previews keep hex digests and short tokens untouched")
    func listingPreviewsKeepHexDigestsUntouched() {
        let digest = "3f786850e387550fdab836ed7e6dc881de23001b"
        #expect(MessageListPresentation.previewText(
            from: "Deployed commit \(digest) to production."
        ) == "Deployed commit \(digest) to production.")
    }

    @Test("listing previews drop a leading brand link and subject echo")
    func listingPreviewsDropLeadingBrandLinkAndSubjectEcho() {
        #expect(MessageListPresentation.previewText(
            from: "Resend (https://resend.com) $20.00 payment to Resend was unsuccessful We weren't able to charge the credit card you provided.",
            subject: "$20.00 payment to Resend was unsuccessful"
        ) == "We weren't able to charge the credit card you provided.")
    }

    @Test("expanded thread selections indent past the vertical connector rail")
    func expandedThreadSelectionsIndentPastConnectorRail() {
        #expect(ThreadInlineChildRowPresentation.selectionCornerRadius == BrevRadius.md)
        #expect(ThreadInlineChildRowPresentation.selectionTrailingInset == BrevSpacing.xs)
        let avatarRail = ThreadInlineChildRowPresentation.railX(
            showAvatar: true,
            textSize: .medium,
            density: .compact,
            platform: .macOS
        )
        let avatarCardInset = ThreadInlineChildRowPresentation.cardLeadingInset(
            showAvatar: true,
            textSize: .medium,
            density: .compact,
            platform: .macOS
        )
        #expect(avatarCardInset > avatarRail)
        #expect(avatarCardInset > BrevSpacing.xl)

        let textOnlyRail = ThreadInlineChildRowPresentation.railX(
            showAvatar: false,
            textSize: .medium,
            density: .compact,
            platform: .macOS
        )
        let textOnlyCardInset = ThreadInlineChildRowPresentation.cardLeadingInset(
            showAvatar: false,
            textSize: .medium,
            density: .compact,
            platform: .macOS
        )
        #expect(textOnlyCardInset > textOnlyRail)
        #expect(avatarRail > textOnlyRail)
    }

    @Test("list chrome avoids system row backgrounds")
    func listChromeAvoidsSystemRowBackgrounds() {
        #expect(MessageListPresentation.listChrome.clearsSystemRowBackgrounds)
        #expect(MessageListPresentation.listChrome.rendersDateHeadersAsRows)
    }

    @Test("compact folder stats stay terse")
    func compactFolderStatsStayTerse() {
        let presentation = MessageListPresentation.folderStatsFooter(
            MessageListFolderStats(
                folderName: "Inbox",
                totalCount: 229,
                unreadCount: 15,
                loadedCount: 64,
                visibleCount: 64,
                pinnedCount: 2,
                isThreaded: false,
                isConstrained: false
            ),
            detail: .compact
        )

        #expect(presentation.text == "229 messages · 15 unread")
        #expect(presentation.accessibilityLabel == "Inbox, 229 messages, 15 unread")
    }

    @Test("detailed folder stats include current view context")
    func detailedFolderStatsIncludeCurrentViewContext() {
        let presentation = MessageListPresentation.folderStatsFooter(
            MessageListFolderStats(
                folderName: "Inbox",
                totalCount: 229,
                unreadCount: 15,
                loadedCount: 64,
                visibleCount: 18,
                pinnedCount: 2,
                isThreaded: true,
                isConstrained: true
            ),
            detail: .detailed
        )

        #expect(presentation.text == "Inbox · 18 conversations shown · 229 total · 15 unread · 2 pinned · 64 loaded")
        #expect(presentation.accessibilityLabel == "Inbox, 18 conversations shown, 229 total, 15 unread, 2 pinned, 64 loaded")
    }

    @Test("section header toggle hints use complete localized sentences with Norwegian nb copy (#363)")
    func sectionHeaderToggleHintsAreFullyLocalizedInEnglishAndNorwegian() throws {
        #expect(MessageListPresentation.sectionHeaderToggleHint(isCollapsed: true) == "Double-tap to expand this section")
        #expect(MessageListPresentation.sectionHeaderToggleHint(isCollapsed: false) == "Double-tap to collapse this section")

        let strings = try LocalizationCatalogTestSupport.loadCatalogStrings()
        #expect(strings["Double-tap to %@ this section"] == nil)

        for (key, expectedNB) in [
            ("Double-tap to expand this section", "Dobbelttrykk for å utvide denne delen"),
            ("Double-tap to collapse this section", "Dobbelttrykk for å skjule denne delen")
        ] {
            let entry = try #require(strings[key] as? [String: Any])
            let localizations = try #require(entry["localizations"] as? [String: Any])
            let enValue = ((localizations["en"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            let nbValue = ((localizations["nb"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            #expect(enValue == key)
            #expect(nbValue == expectedNB)
            #expect(nbValue?.localizedCaseInsensitiveContains("expand") == false)
            #expect(nbValue?.localizedCaseInsensitiveContains("collapse") == false)
        }
    }
}
