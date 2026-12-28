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

/// The page for one cached task (ADR-0072 #12).
///
/// The circle beside the title completes the task, as in the list. The deadline, the list it is
/// saved in, links and notes follow. The view never issues provider requests.
public struct TaskDetailView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .title2) private var circleSize: CGFloat = 24

    let task: PIMTask
    let collection: PIMCollection?
    let source: PIMSource?
    let onEdit: (() -> Void)?
    let onDelete: (() -> Void)?
    let onToggleCompleted: (() -> Void)?
    /// Whether this task has a queued offline edit waiting to sync.
    let isPendingSync: Bool
    let now: Date

    public init(
        task: PIMTask,
        collection: PIMCollection? = nil,
        source: PIMSource? = nil,
        onEdit: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onToggleCompleted: (() -> Void)? = nil,
        isPendingSync: Bool = false,
        now: Date = Date()
    ) {
        self.task = task
        self.collection = collection
        self.source = source
        self.onEdit = onEdit
        self.onDelete = onDelete
        self.onToggleCompleted = onToggleCompleted
        self.isPendingSync = isPendingSync
        self.now = now
    }

    public var body: some View {
        PIMDetailPage(
            label: String(localized: "Task details", bundle: .module),
            onEdit: onEdit,
            deletion: deletion,
            link: PIMDeepLinkPolicy.url(forTaskID: task.id),
            linkHint: String(localized: "Copies a link that reopens this task in Brev", bundle: .module)
        ) {
            header
        } facts: {
            if let hint = PIMDetailEditabilityHint.text(
                source: source, collection: collection, editActionsAvailable: onEdit != nil || onDelete != nil
            ) {
                PIMDetailNotice(message: hint)
            }
            if hasFacts {
                PIMDetailSection { facts }
            }
            if let notes = task.notes, !notes.allSatisfy(\.isWhitespace) {
                PIMDetailSection(String(localized: "Notes", bundle: .module)) { PIMDetailNotes(text: notes) }
            }
        }
    }

    private var deletion: PIMDeletion? {
        onDelete.map { onDelete in
            PIMDeletion(
                question: String(localized: "Delete this task?", bundle: .module),
                message: TaskRowPresentation.deletionMessage(for: task),
                choices: [.init(title: String(localized: "deleteTask.title", bundle: .module), perform: onDelete)]
            )
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            if let onToggleCompleted {
                Button(action: onToggleCompleted) { circle }
                    .buttonStyle(.plain)
                    .help(
                        task.isCompleted
                            ? String(localized: "Reopen", bundle: .module)
                            : String(localized: "Mark as completed", bundle: .module)
                    )
                    .accessibilityLabel(TaskRowPresentation.toggleLabel())
                    .accessibilityValue(TaskRowPresentation.toggleValue(for: task))
                    .accessibilityAddTraits(.isToggle)
            } else {
                circle.accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Text(task.title ?? String(localized: "Untitled task", bundle: .module))
                    .brevFont(.title)
                    .foregroundStyle(task.isCompleted ? theme.textSecondary.color : theme.textPrimary.color)
                    .strikethrough(task.isCompleted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if isPendingSync { PIMPendingSyncBadge() }
            }
        }
    }

    private var circle: some View {
        let changes = onToggleCompleted != nil
        return Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
        #if os(iOS)
            .font(.system(size: circleSize))
            .frame(minWidth: TaskRowPresentation.minimumToggleSize, minHeight: TaskRowPresentation.minimumToggleSize)
        #else
            .brevFont(.title, desktopSize: 20)
        #endif
            .foregroundStyle(
                changes ? (task.isCompleted ? theme.semanticAccent : theme.textSecondary).color : theme.textTertiary.color
            )
            .contentShape(Rectangle())
    }

    // MARK: - Facts

    private var hasFacts: Bool {
        task.due != nil || task.completedAt != nil || statusText != nil || !task.links.isEmpty
            || PIMDetailOrigin.text(collection: collection, source: source) != nil
    }

    @ViewBuilder
    private var facts: some View {
        if let due = task.due {
            let overdue = TaskRowPresentation.isOverdue(task, now: now, calendar: calendar)
            PIMDetailRow(String(localized: "Due", bundle: .module)) {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(verbatim: dueText(due))
                        .foregroundStyle(overdue ? theme.danger.color : theme.textPrimary.color)
                    if overdue {
                        Text(TaskRowPresentation.overdueText())
                            .brevFont(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.danger.color)
                    }
                }
            }
        }
        if let statusText {
            PIMDetailRow(String(localized: "Status", bundle: .module)) { Text(statusText) }
        }
        if let completedAt = task.completedAt {
            PIMDetailRow(String(localized: "Completed", bundle: .module)) {
                Text(verbatim: completedAt.formatted(style(time: true)))
            }
        }
        ForEach(task.links, id: \.self) { link in
            PIMDetailRow(String(localized: "Link", bundle: .module), copies: link) {
                PIMDetailLink(text: link, url: PIMDetailText.webURL(link))
            }
        }
        PIMDetailOrigin(label: String(localized: "List", bundle: .module), collection: collection, source: source)
    }

    /// The circle tells open and completed tasks apart, so only the other states are written out.
    private var statusText: String? {
        switch task.status {
        case .needsAction, .completed: nil
        case .inProcess: String(localized: "In progress", bundle: .module)
        case .cancelled: String(localized: "Cancelled", bundle: .module)
        }
    }

    private func dueText(_ due: Date) -> String {
        guard task.isDueDateOnly else { return due.formatted(style(time: true)) }
        // A date without a time is stored as midnight UTC.
        let day = CalendarEventPresentation.floatingDay(due, from: .gmt, to: calendar.timeZone)
        return day.formatted(style(time: false))
    }

    private func style(time: Bool) -> Date.FormatStyle {
        let day = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day().year()
        return CalendarGridLayout.displayStyle(time ? day.hour().minute() : day, calendar: calendar)
    }
}
