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

import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// The task detail pane (ADR-0072 #12).
///
/// Shows the synced record's fields plus provenance (source, list,
/// provider version) and the Copy Link / Edit / Delete affordances
/// when wired. The view never issues provider requests.
public struct TaskDetailView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar

    let task: PIMTask
    let collection: PIMCollection?
    let source: PIMSource?
    let onEdit: (() -> Void)?
    let onDelete: (() -> Void)?
    let onToggleCompleted: (() -> Void)?
    /// Whether this task has a queued offline edit waiting to sync.
    let isPendingSync: Bool

    public init(
        task: PIMTask,
        collection: PIMCollection? = nil,
        source: PIMSource? = nil,
        onEdit: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onToggleCompleted: (() -> Void)? = nil,
        isPendingSync: Bool = false
    ) {
        self.task = task
        self.collection = collection
        self.source = source
        self.onEdit = onEdit
        self.onDelete = onDelete
        self.onToggleCompleted = onToggleCompleted
        self.isPendingSync = isPendingSync
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                header.pimDetailMenu(link: PIMDeepLinkPolicy.url(forTaskID: task.id))
                if let onToggleCompleted {
                    Button(action: onToggleCompleted) {
                        Label(
                            task.isCompleted ? String(localized: "Reopen", bundle: .module)
                                : String(localized: "Complete", bundle: .module),
                            systemImage: task.isCompleted ? "arrow.uturn.backward" : "checkmark"
                        )
                        #if os(iOS)
                        .brevFont(.body)
                        .fontWeight(.semibold)
                        .padding(.horizontal, BrevSpacing.md)
                        .frame(minHeight: 44)
                        .background(theme.bgSecondary.color, in: RoundedRectangle(cornerRadius: BrevRadius.md))
                        #endif
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.semanticAccent.color)
                }
                #if os(macOS)
                if onEdit != nil || onDelete != nil {
                    PIMDetailActions(onEdit: onEdit, onDelete: onDelete, link: nil)
                }
                #else
                PIMDetailActions(onEdit: onEdit, onDelete: onDelete, link: PIMDeepLinkPolicy.url(forTaskID: task.id))
                #endif
                if isPendingSync {
                    PIMPendingSyncBadge()
                }
                if let hint = PIMDetailEditabilityHint.text(
                    source: source,
                    collection: collection,
                    editActionsAvailable: onEdit != nil || onDelete != nil
                ) {
                    BrevInlineStatus(
                        message: hint,
                        tone: .info,
                        lineLimit: nil
                    )
                }
                BrevDivider()
                #if os(macOS)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: BrevSpacing.xxl) {
                        taskDates
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: BrevSpacing.md) {
                        taskDates
                    }
                }
                #else
                taskDates
                #endif
                notes
                provenance
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            #if os(macOS)
                .padding(BrevSpacing.xl)
            #else
                .padding(BrevSpacing.lg)
            #endif
        }
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            #if os(macOS)
            Image(
                systemName: task.isCompleted
                    ? "checkmark.circle.fill" : "circle"
            )
            .foregroundStyle(
                task.isCompleted
                    ? theme.success.color : theme.textTertiary.color
            )
            .accessibilityHidden(true)
            #endif
            Text(task.title ?? String(
                localized: "Untitled task", bundle: .module
            ))
            .brevFont(.title)
            .foregroundStyle(theme.textPrimary.color)
            .strikethrough(task.isCompleted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var timestamp: Date.FormatStyle {
        CalendarGridLayout.displayStyle(Date.FormatStyle(date: .abbreviated, time: .shortened), calendar: calendar)
    }

    @ViewBuilder
    private var taskDates: some View {
        field(String(localized: "Status", bundle: .module)) {
            Text(statusText)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
        }
        if let due = task.due {
            field(String(localized: "Due", bundle: .module)) {
                Text(
                    verbatim: task.isDueDateOnly
                        ? TaskRowPresentation.dueText(due, isDateOnly: true, calendar: calendar)
                        : due.formatted(timestamp)
                )
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            }
        }
        if let completedAt = task.completedAt {
            field(String(localized: "Completed", bundle: .module)) {
                Text(verbatim: completedAt.formatted(timestamp))
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
            }
        }
    }

    @ViewBuilder
    private var notes: some View {
        if let notes = task.notes,
           !notes.trimmingCharacters(in: .whitespacesAndNewlines)
           .isEmpty {
            field(String(localized: "Notes", bundle: .module)) {
                Text(notes)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
            }
        }
        ForEach(task.links, id: \.self) { link in
            field(String(localized: "Link", bundle: .module)) {
                Text(link)
                    .brevFont(.caption)
                    .foregroundStyle(theme.accent.color)
                    .textSelection(.enabled)
            }
        }
    }

    private var statusText: String {
        switch task.status {
        case .needsAction:
            String(localized: "Needs action", bundle: .module)
        case .inProcess:
            String(localized: "In progress", bundle: .module)
        case .completed:
            String(localized: "Completed", bundle: .module)
        case .cancelled:
            String(localized: "Cancelled", bundle: .module)
        }
    }

    private var provenance: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            BrevDivider()
            #if os(iOS)
            let source = source?.displayName == collection?.displayName ? nil : source
            #endif
            if let collection {
                Text(collection.displayName)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let source {
                Text(source.displayName)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }
        }
    }

    private func field<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(title)
                .brevFont(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textSecondary.color)
            content()
        }
    }
}
