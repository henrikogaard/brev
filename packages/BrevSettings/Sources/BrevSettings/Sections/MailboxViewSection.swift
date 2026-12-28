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
#if os(iOS)
import UIKit
#endif

struct MailboxViewSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var mailboxSettings: MailboxViewSettings
    #if os(macOS)
    @AppStorage(MailKeyboardPreferences.singleKeyShortcuts) private var singleKeyShortcuts = true
    #endif
    #if os(iOS)
    @SectionFontFamily(.reader) private var readerFamily
    #endif
    @State private var inboxClassificationSettings: InboxClassificationSettings
    @State private var folderPreferences: FolderPreferences

    private let settingsStore: SettingsPersistenceStore

    init(settingsStore: SettingsPersistenceStore = .standard) {
        self.settingsStore = settingsStore
        _mailboxSettings = State(initialValue: settingsStore.mailboxViewSettings())
        _inboxClassificationSettings = State(initialValue: settingsStore.inboxClassificationSettings())
        _folderPreferences = State(initialValue: settingsStore.folderPreferences())
    }

    var body: some View {
        SectionScaffold(title: String(localized: "Mailbox View", bundle: .module)) {
            // One scroll instead of a segmented control nested inside a tabbed
            // pane: the groups are short enough to read together, and settings
            // search scrolls straight to the group it names.
            SettingsGroupStack {
                listGroup
                sortingGroup
                readingGroup
                folderVisibilityGroup
                BrowserSettingsGroup(settingsStore: settingsStore)
                #if os(macOS)
                keyboardGroup
                #endif
            }
        }
    }

    private var folderVisibilityGroup: some View {
        SettingsGroup(
            title: String(localized: "Sidebar", bundle: .module),
            subtitle: String(localized: "The standard folders to show for every mailbox.", bundle: .module),
            symbolName: "sidebar.left"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                folderRow(
                    .starred, symbolName: "flag",
                    title: String(localized: "Starred", bundle: .module),
                    hint: String(localized: "Show the starred shortcut folder.", bundle: .module),
                    isOn: folderBinding(for: \.showStarred)
                )
                folderRow(
                    .snoozed, symbolName: "clock",
                    title: String(localized: "Snoozed", bundle: .module),
                    hint: String(localized: "Show the snoozed messages folder.", bundle: .module),
                    isOn: folderBinding(for: \.showSnoozed)
                )
                folderRow(
                    .scheduled, symbolName: "calendar.badge.clock",
                    title: String(localized: "Scheduled", bundle: .module),
                    hint: String(localized: "Show the scheduled send/recall folder.", bundle: .module),
                    isOn: folderBinding(for: \.showScheduled)
                )
                folderRow(
                    .allMail, symbolName: "tray.full",
                    title: String(localized: "All mail", bundle: .module),
                    hint: String(localized: "Show the all-mail aggregate folder.", bundle: .module),
                    isOn: folderBinding(for: \.showAllMail)
                )
                folderRow(
                    .spam, symbolName: "exclamationmark.octagon",
                    title: String(localized: "Spam", bundle: .module),
                    hint: String(localized: "Show the spam folder.", bundle: .module),
                    isOn: folderBinding(for: \.showSpam)
                )
                folderRow(
                    .trash, symbolName: "trash",
                    title: String(localized: "Trash", bundle: .module),
                    hint: String(localized: "Show the trash folder.", bundle: .module),
                    isOn: folderBinding(for: \.showTrash)
                )
                folderRow(
                    .archive, symbolName: "archivebox",
                    title: String(localized: "archiveFolder.title", defaultValue: "Archive", bundle: .module),
                    hint: String(localized: "Show the archive folder.", bundle: .module),
                    isOn: folderBinding(for: \.showArchive)
                )

                SettingsToggleRow(
                    symbolName: "sidebar.left",
                    title: String(localized: "Sidebar icons", bundle: .module),
                    subtitle: "",
                    isOn: folderBinding(for: \.showIcons)
                )
            }
        }
    }

    /// One mailbox type, with the symbol and colour it has in the sidebar.
    /// macOS leaves out the explanation, which only repeated the title.
    private func folderRow(
        _ role: FolderRole,
        symbolName: String,
        title: String,
        hint: String,
        isOn: Binding<Bool>
    ) -> some View {
        #if os(macOS)
        SettingsToggleRow(
            symbolName: symbolName, title: title, subtitle: "", isOn: isOn,
            category: MailIdentityColorPolicy.category(for: role)
        )
        .accessibilityHint(hint)
        #else
        SettingsToggleRow(symbolName: symbolName, title: title, subtitle: hint, isOn: isOn)
        #endif
    }

    private var listGroup: some View {
        SettingsGroup(
            title: String(localized: "Message list", bundle: .module),
            subtitle: "",
            symbolName: "list.bullet.rectangle"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                SettingsMailPreview(settings: mailboxSettings)
                previewLinesRow
                #if os(iOS)
                listDensityRow
                #endif
                senderImagesRow
                arrivalTimeRow
                folderStatsRow
                if mailboxSettings.showFolderStats { statsDetailRow }
            }
        }
    }

    private var sortingGroup: some View {
        SettingsGroup(
            title: String(localized: "Sorting and grouping", bundle: .module),
            subtitle: "",
            symbolName: "arrow.up.arrow.down"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                sortOrderRow
                groupConversationsRow
                groupByDateRow
                inboxClassificationRow
            }
        }
    }

    private var readingGroup: some View {
        SettingsGroup(
            title: String(localized: "Reading", bundle: .module),
            subtitle: "",
            symbolName: "text.alignleft"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                SettingsToggleRow(
                    symbolName: "doc.richtext",
                    title: String(localized: "Show message formatting", bundle: .module),
                    subtitle: String(
                        localized: "Colors, tables and layout as the sender made them. Turn off to read plain text.",
                        bundle: .module
                    ),
                    isOn: mailboxBinding(for: \.useRichRenderer)
                )

                SettingsPickerRow(
                    symbolName: "arrow.up.arrow.down.square",
                    title: String(localized: "Conversation order", bundle: .module),
                    subtitle: "",
                    selection: mailboxBinding(for: \.threadMessageOrder)
                ) {
                    ForEach(MailboxThreadOrder.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }

                if Self.hasReadingPane { readingPaneRow }

                #if os(iOS)
                SettingsSegmentedRow(
                    symbolName: "textformat.size",
                    title: String(localized: "Text size", bundle: .module),
                    subtitle: String(localized: "Applies to reading and composing message text.", bundle: .module),
                    selection: mailboxBinding(for: \.textSize),
                    segments: MailboxTextSize.allCases.map { BrevSegment($0.title, value: $0) }
                )

                fontPreview
                #endif
            }
        }
    }

    /// The phone always opens a message over the list, so it has no pane to place.
    private static let hasReadingPane: Bool = {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom != .phone
        #else
        true
        #endif
    }()

    #if os(macOS)
    private var keyboardGroup: some View {
        SettingsGroup(
            title: String(localized: "Keyboard", bundle: .module),
            subtitle: "",
            symbolName: "keyboard"
        ) {
            SettingsToggleRow(
                symbolName: "keyboard",
                title: String(localized: "Single-key shortcuts", bundle: .module),
                subtitle: String(
                    localized: "Such as E to archive. They pause while you type.",
                    bundle: .module
                ),
                isOn: $singleKeyShortcuts
            )
        }
    }
    #else
    private var listDensityRow: some View {
        SettingsSegmentedRow(
            symbolName: "rectangle.compress.vertical",
            title: String(localized: "List density", bundle: .module),
            subtitle: "",
            selection: mailboxBinding(for: \.listDensity),
            segments: MailboxListDensity.allCases.map { BrevSegment($0.title, value: $0) }
        )
    }
    #endif

    private var groupConversationsRow: some View {
        SettingsToggleRow(
            symbolName: "rectangle.stack",
            title: String(localized: "Group conversations", bundle: .module),
            subtitle: "",
            isOn: mailboxBinding(for: \.groupByThread)
        )
    }

    private var groupByDateRow: some View {
        SettingsToggleRow(
            symbolName: "calendar",
            title: String(localized: "Group by received date", bundle: .module),
            subtitle: "",
            isOn: mailboxBinding(for: \.groupByDate)
        )
    }

    private var arrivalTimeRow: some View {
        SettingsToggleRow(
            symbolName: "clock",
            title: String(localized: "Show arrival time", bundle: .module),
            subtitle: String(localized: "Older mail shows the time as well as the date.", bundle: .module),
            isOn: mailboxBinding(for: \.showAbsoluteArrivalTime)
        )
    }

    private var senderImagesRow: some View {
        SettingsToggleRow(
            symbolName: "person.crop.circle",
            title: String(localized: "Show sender images", bundle: .module),
            subtitle: "",
            isOn: mailboxBinding(for: \.showSenderAvatars)
        )
    }

    private var sortOrderRow: some View {
        SettingsPickerRow(
            symbolName: "arrow.up.arrow.down",
            title: String(localized: "Sort order", bundle: .module),
            subtitle: "",
            selection: mailboxBinding(for: \.sortOrder)
        ) {
            ForEach(MailboxSortOrder.allCases) { order in
                Text(order.title).tag(order)
            }
        }
    }

    private var previewLinesRow: some View {
        SettingsSegmentedRow(
            symbolName: "text.justify.left",
            title: String(localized: "Preview lines", bundle: .module),
            subtitle: "",
            selection: mailboxBinding(for: \.previewLineCount),
            segments: MailboxPreviewLineCount.allCases.map { BrevSegment($0.shortTitle, value: $0) }
        )
    }

    private var readingPaneRow: some View {
        SettingsPickerRow(
            symbolName: "rectangle.split.2x1",
            title: String(localized: "Reading pane", bundle: .module),
            subtitle: "",
            selection: mailboxBinding(for: \.readingPanePlacement)
        ) {
            ForEach(MailboxReadingPanePlacement.allCases) { placement in
                Text(placement.title).tag(placement)
            }
        }
    }

    private var folderStatsRow: some View {
        SettingsToggleRow(
            symbolName: "chart.bar.doc.horizontal",
            title: String(localized: "Show folder stats", bundle: .module),
            subtitle: String(localized: "Message counts at the bottom of the list.", bundle: .module),
            isOn: mailboxBinding(for: \.showFolderStats)
        )
    }

    private var inboxClassificationRow: some View {
        let title = String(localized: "Inbox tabs", bundle: .module)
        let subtitle = inboxClassificationSettings.mode.subtitle
        // The three names are too long for a segmented control in the
        // trailing column, so macOS lists them in a popup.
        #if os(macOS)
        return SettingsPickerRow(
            symbolName: "tray.2", title: title, subtitle: subtitle, selection: inboxClassificationModeBinding
        ) {
            ForEach(InboxClassificationMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        #else
        return SettingsSegmentedRow(
            symbolName: "tray.2", title: title, subtitle: subtitle, selection: inboxClassificationModeBinding,
            segments: InboxClassificationMode.allCases.map { BrevSegment($0.title, value: $0) }
        )
        #endif
    }

    private var statsDetailRow: some View {
        SettingsSegmentedRow(
            symbolName: "text.line.first.and.arrowtriangle.forward",
            title: String(localized: "Stats detail", bundle: .module),
            subtitle: "",
            selection: mailboxBinding(for: \.folderStatsDetail),
            segments: MailboxFolderStatsDetail.allCases.map { BrevSegment($0.title, value: $0) }
        )
    }

    private var inboxClassificationModeBinding: Binding<InboxClassificationMode> {
        Binding(
            get: { inboxClassificationSettings.mode },
            set: { newValue in
                inboxClassificationSettings.mode = newValue
                settingsStore.save(inboxClassificationSettings)
            }
        )
    }

    #if os(iOS)
    private var fontPreview: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text("Preview", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textTertiary.color)
            Text("Brev keeps message text calm, readable, and easy to scan.", bundle: .module)
                .font(readerFamily.font(size: mailboxSettings.textSize.bodyPointSize))
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsInlineSurface(cornerRadius: BrevRadius.sm)
    }
    #endif

    private func mailboxBinding<Value>(
        for keyPath: WritableKeyPath<MailboxViewSettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { mailboxSettings[keyPath: keyPath] },
            set: { newValue in
                mailboxSettings[keyPath: keyPath] = newValue
                settingsStore.save(mailboxSettings)
            }
        )
    }

    private func folderBinding(
        for keyPath: WritableKeyPath<FolderPreferences, Bool>
    ) -> Binding<Bool> {
        folderPreferenceBinding(for: keyPath)
    }

    private func folderPreferenceBinding<Value>(
        for keyPath: WritableKeyPath<FolderPreferences, Value>
    ) -> Binding<Value> {
        Binding(
            get: { folderPreferences[keyPath: keyPath] },
            set: { newValue in
                folderPreferences[keyPath: keyPath] = newValue
                settingsStore.save(folderPreferences)
            }
        )
    }
}
