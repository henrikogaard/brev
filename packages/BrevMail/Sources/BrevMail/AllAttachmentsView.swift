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
import BrevThemes
import SwiftUI

/// The All Attachments surface: every cached attachment across the mailbox,
/// month by month, with a search field and a file type filter. Records are supplied read-only by an
/// `AttachmentSearchRecordProviding`; tapping a row routes to the owning
/// message via `onOpen`.
struct AllAttachmentsView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    let provider: any AttachmentSearchRecordProviding
    @Bindable var navigation: MailNavigationState
    let onOpen: (AttachmentSearchRoute) -> Void
    /// The day dates are shown relative to; nil means now. Tests pin it.
    private var referenceDate: Date?

    @State private var records: [AttachmentSearchRecord] = []
    @State private var filter = AttachmentSearchFilter.allAttachments
    /// The filter `months` is actually derived from. It lags `filter` by a short
    /// debounce so the filter+sort over every cached attachment runs at most a
    /// few times a second while typing, not on every keystroke.
    @State private var appliedFilter = AttachmentSearchFilter.allAttachments
    @State private var isLoaded = false
    @State private var months: [AttachmentMonth] = []
    @State private var hasResults = false
    @State private var appliedCount = 0

    private struct FilterRequest: Equatable {
        let filter: AttachmentSearchFilter
        let isLoaded: Bool
        let count: Int
    }

    init(
        provider: any AttachmentSearchRecordProviding,
        navigation: MailNavigationState,
        initialFilter: AttachmentSearchFilter = .allAttachments,
        onOpen: @escaping (AttachmentSearchRoute) -> Void
    ) {
        self.provider = provider
        _navigation = Bindable(wrappedValue: navigation)
        self.onOpen = onOpen
        _filter = State(initialValue: initialFilter)
        _appliedFilter = State(initialValue: initialFilter)
    }

    /// Seeds records and filter synchronously, for SwiftUI previews and
    /// snapshot tests where the asynchronous `.task` load would not complete
    /// before the view is rendered.
    init(
        previewRecords: [AttachmentSearchRecord],
        navigation: MailNavigationState,
        filter: AttachmentSearchFilter = .allAttachments,
        referenceDate: Date? = nil,
        calendar: Calendar = .current,
        onOpen: @escaping (AttachmentSearchRoute) -> Void
    ) {
        self.referenceDate = referenceDate
        provider = StubAttachmentSearchRecordProvider(records: previewRecords)
        _navigation = Bindable(wrappedValue: navigation)
        self.onOpen = onOpen
        _records = State(initialValue: previewRecords)
        _filter = State(initialValue: filter)
        _appliedFilter = State(initialValue: filter)
        _isLoaded = State(initialValue: true)
        _hasResults = State(initialValue: true)
        _appliedCount = State(initialValue: previewRecords.count)
        _months = State(initialValue: AttachmentSearchPresentation.months(
            AttachmentSearchPresentation.rows(records: previewRecords, filter: filter),
            calendar: calendar
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            AttachmentSearchFilterBar(filter: $filter, focusRequestID: navigation.searchFocusRequestID)
            if !hasResults || (!isLoaded && months.isEmpty) {
                ProgressView(String(localized: "Loading attachments…", bundle: .module))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if months.isEmpty && !records.isEmpty {
                MessageListEmptyStateView(status: MessageListStatus(
                    title: String(localized: "No matching attachments", bundle: .module),
                    icon: "magnifyingglass",
                    subtitle: String(localized: "Try a different search or clear your filters.", bundle: .module),
                    actionTitle: String(localized: "Clear Filters", bundle: .module)
                ), onAction: { filter = .allAttachments })
            } else if months.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .background(theme.bgPrimary.color)
        .task {
            guard !isLoaded, !Task.isCancelled else { return }
            // A cancelled scan can restart with different files but the same batch size.
            hasResults = false
            months = []
            records = []
            await provider.visitRecords { batch in
                guard !Task.isCancelled else { return }
                records.append(contentsOf: batch)
            }
            guard !Task.isCancelled else { return }
            isLoaded = true
        }
        .task(id: FilterRequest(filter: filter, isLoaded: isLoaded, count: records.count)) {
            guard isLoaded || !records.isEmpty else { return }
            let requested = filter
            let count = records.count
            if hasResults, requested == appliedFilter, appliedCount == count { return }
            if hasResults, requested != appliedFilter || !isLoaded {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            var applied = requested
            // Attachment-content hits come from the local index, not record
            // fields; the provider resolves them cache-only (ADR-0078 §5).
            let query = requested.query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty {
                applied.attachmentContentMessageIDs = await provider
                    .attachmentContentMatchedMessageIDs(
                        query: query,
                        candidates: records
                    )
            }
            guard !Task.isCancelled, requested == filter else { return }
            let result = await AttachmentSearchPresentation.filteredMonths(
                records: records,
                filter: applied,
                calendar: calendar
            )
            guard !Task.isCancelled, requested == filter else { return }
            months = result
            appliedCount = count
            appliedFilter = requested
            hasResults = true
        }
    }

    private var list: some View {
        List {
            ForEach(months) { month in
                Text(verbatim: month.title(locale: locale, calendar: calendar, timeZone: timeZone))
                    .brevFont(.footnote, desktopSize: 12)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, month.id == months.first?.id ? 0 : BrevSpacing.md)
                #if os(macOS)
                    // In line with the search field above the list.
                    .padding(.horizontal, BrevSpacing.sm)
                #endif
                    .listRowSeparator(.hidden)
                    .messageListThemedRowBackground()
                ForEach(month.rows) { row in
                    Button { onOpen(row.route) } label: {
                        AttachmentSearchRowView(row: row, referenceDate: referenceDate)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowSeparatorTint(theme.separator.color)
                    .messageListThemedRowBackground()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // The headings are lower than a row with a button in it.
        .environment(\.defaultMinListRowHeight, 28)
    }

    private var emptyState: some View {
        MessageListEmptyStateView(
            status: MessageListStatus(
                title: String(localized: "No attachments", bundle: .module),
                icon: "paperclip",
                subtitle: String(
                    localized: "Files from mail on this device appear here.",
                    bundle: .module
                ),
                actionTitle: nil
            )
        )
    }
}

/// Query + file-type filter controls for the All Attachments surface.
struct AttachmentSearchFilterBar: View {
    @Environment(\.brevTheme) private var theme
    @Binding var filter: AttachmentSearchFilter
    let focusRequestID: Int
    @FocusState private var isQueryFocused: Bool

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            #if os(macOS)
            BrevSearchField(
                text: $filter.query,
                prompt: String(localized: "Search attachments", bundle: .module),
                focusRequestID: focusRequestID
            )
            #else
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.textSecondary.color)
                TextField(String(localized: "Search attachments", bundle: .module), text: $filter.query)
                    .textFieldStyle(.plain)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .focused($isQueryFocused)
                    .onChange(of: focusRequestID) { isQueryFocused = true }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .frame(minHeight: 36)
            }
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, BrevSpacing.xs)
            .background(
                RoundedRectangle(cornerRadius: BrevRadius.sm)
                    .fill(theme.bgSecondary.color)
            )
            #endif

            Menu {
                Picker(String(localized: "File type", bundle: .module), selection: $filter.fileType) {
                    Text("All", bundle: .module).tag(AttachmentSearchFileType?.none)
                    Text("PDF", bundle: .module).tag(AttachmentSearchFileType?.some(.pdf))
                    Text("Images", bundle: .module).tag(AttachmentSearchFileType?.some(.image))
                    Text("Documents", bundle: .module).tag(AttachmentSearchFileType?.some(.document))
                    Text("Spreadsheets", bundle: .module).tag(AttachmentSearchFileType?.some(.spreadsheet))
                    Text("Archives", bundle: .module).tag(AttachmentSearchFileType?.some(.archive))
                    Text("Other", bundle: .module).tag(AttachmentSearchFileType?.some(.other))
                }
            } label: {
                HStack(spacing: BrevSpacing.xs) {
                    Image(systemName: "line.3.horizontal.decrease")
                    Text(Self.label(for: filter.fileType))
                        .brevFont(.subheadline)
                }
                .brevChip(selected: filter.fileType != nil)
                #if os(iOS)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                #endif
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            #endif
            .accessibilityLabel(String(localized: "Filter by file type", bundle: .module))
            .accessibilityValue(Self.label(for: filter.fileType))
        }
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.vertical, BrevSpacing.sm)
    }

    private static func label(for fileType: AttachmentSearchFileType?) -> String {
        switch fileType {
        case .none: return String(localized: "All", bundle: .module)
        case .pdf: return String(localized: "PDF", bundle: .module)
        case .image: return String(localized: "Images", bundle: .module)
        case .document: return String(localized: "Documents", bundle: .module)
        case .spreadsheet: return String(localized: "Spreadsheets", bundle: .module)
        case .archive: return String(localized: "Archives", bundle: .module)
        case .other: return String(localized: "Other", bundle: .module)
        }
    }
}

/// One attachment: what kind of file it is, its name, who sent it in which
/// message, and when. Its size stands under the date.
struct AttachmentSearchRowView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.dynamicTypeSize) private var typeSize
    let row: AttachmentSearchRow
    /// The day dates are shown relative to; nil means now.
    var referenceDate: Date?

    var body: some View {
        HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: BrevSpacing.md) {
            AttachmentTypeTile(filename: row.filename)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    filename.lineLimit(3)
                    context.lineLimit(2)
                    detail(Text(verbatim: [date, size].compactMap { $0 }.joined(separator: " · ")))
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                        filename.lineLimit(1)
                        Spacer(minLength: BrevSpacing.sm)
                        detail(Text(verbatim: date))
                    }
                    HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                        context.lineLimit(1)
                        Spacer(minLength: BrevSpacing.sm)
                        if let size { detail(Text(verbatim: size)) }
                    }
                }
            }
            if row.availability == .downloadRequired {
                Image(systemName: "icloud.and.arrow.down")
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(String(localized: "Not downloaded yet", bundle: .module))
            }
        }
        .padding(.vertical, BrevSpacing.xs)
        #if os(macOS)
            // In line with the search field above the list.
            .padding(.horizontal, BrevSpacing.sm)
        #endif
    }

    private var filename: some View {
        Text(verbatim: MessageDetailPresentation.attachmentDisplayName(row.filename))
            .brevFont(.callout, desktopSize: 14)
            .fontWeight(.medium)
            .foregroundStyle(theme.textPrimary.color)
            .truncationMode(.middle)
    }

    /// "Ada Lovelace · Numbers for Q3"
    private var context: some View {
        Text(verbatim: [row.sender, row.subject].filter { !$0.isEmpty }.joined(separator: " · "))
            .brevFont(.footnote, desktopSize: 12)
            .foregroundStyle(theme.textSecondary.color)
    }

    private func detail(_ text: Text) -> some View {
        text
            .brevFont(.footnote, desktopSize: 12)
            .monospacedDigit()
            .foregroundStyle(theme.textSecondary.color)
            .lineLimit(1)
            .fixedSize()
    }

    private var date: String {
        MessageListDatePresentation.label(
            for: row.date,
            showsAbsoluteArrivalTime: false,
            relativeStyle: MessageListDatePresentation.rowStyle,
            referenceDate: referenceDate ?? Date(),
            calendar: calendar,
            locale: locale,
            timeZone: timeZone
        )
    }

    private var size: String? {
        row.sizeBytes.map(MessageAttachmentsSection.formatSize)
    }
}
