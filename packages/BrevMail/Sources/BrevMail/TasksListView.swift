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

/// The collection-sectioned task list inside the Tasks surface
/// (ADR-0072 #12).
///
/// Renders pre-grouped `ListSection`s — already filtered for
/// hidden collections, the list filter, completion visibility, and the
/// local search query — with a completion checkbox, title, and due
/// date per row.
public struct TasksListView: View {
    @Environment(\.brevTheme) private var theme

    /// Collection buckets in display-name order.
    let sections: [TasksBrowsingModel.ListSection]
    /// Selection shared with the detail pane.
    @Binding var selectedTaskID: PIMTask.ID?
    /// Completion toggle — nil renders a read-only checkbox.
    let onToggleCompleted: ((PIMTask) -> Void)?

    public init(
        sections: [TasksBrowsingModel.ListSection],
        selectedTaskID: Binding<PIMTask.ID?>,
        onToggleCompleted: ((PIMTask) -> Void)? = nil
    ) {
        self.sections = sections
        _selectedTaskID = selectedTaskID
        self.onToggleCompleted = onToggleCompleted
    }

    public var body: some View {
        List(selection: $selectedTaskID) {
            ForEach(sections) { section in
                Section {
                    ForEach(section.tasks) { task in
                        TaskRowView(
                            task: task,
                            onToggleCompleted: onToggleCompleted
                        )
                        .tag(task.id)
                        .listRowBackground(PIMSelectionRowBackground(
                            isSelected: selectedTaskID == task.id
                        ))
                    }
                } header: {
                    Text(section.title)
                        .brevFont(.subheadline, desktopSize: 14)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
        .listStyle(.plain)
        .accessibilityLabel(
            String(localized: "Tasks", bundle: .module)
        )
    }
}

/// One task row — completion checkbox, title, and a secondary line
/// (due date / notes preview). Extracted so the row renders identically
/// in the List and in snapshot fixtures.
///
/// On iOS VoiceOver sees two elements: the text (title, notes, due date and
/// "Overdue") and the completion toggle, labelled "Completed" with Yes or No
/// as its value. Activating the text never toggles completion. The toggle
/// is a 44 pt target and overdue is spelled out, not only coloured (audit
/// P4). macOS keeps its merged row.
public struct TaskRowView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .title3) private var checkboxGlyphSize: CGFloat = 22
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let task: PIMTask
    let onToggleCompleted: ((PIMTask) -> Void)?
    /// Clock for the overdue state.
    let now: Date

    public init(
        task: PIMTask,
        onToggleCompleted: ((PIMTask) -> Void)? = nil,
        now: Date = Date()
    ) {
        self.task = task
        self.onToggleCompleted = onToggleCompleted
        self.now = now
    }

    public var body: some View {
        #if os(iOS)
        nativeRow
        #else
        desktopRow
        #endif
    }

    private var subtitle: String? {
        let notes = task.notes?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return notes.isEmpty ? nil : notes
    }

    private var titleText: some View {
        Text(task.title ?? String(
            localized: "Untitled task", bundle: .module
        ))
        .brevFont(.subheadline, desktopSize: 14)
        .foregroundStyle(
            task.isCompleted
                ? theme.textSecondary.color
                : theme.textPrimary.color
        )
        .strikethrough(task.isCompleted)
        .lineLimit(stacksDetails ? nil : 1)
    }

    /// At accessibility text sizes the due date drops under the title
    /// instead of squeezing it to an ellipsis.
    private var stacksDetails: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    // MARK: - iOS

    #if os(iOS)
    private var nativeRow: some View {
        HStack(alignment: stacksDetails ? .top : .center, spacing: BrevSpacing.xs) {
            Button {
                onToggleCompleted?(task)
            } label: {
                Image(
                    systemName: task.isCompleted
                        ? "checkmark.circle.fill" : "circle"
                )
                .font(.system(size: checkboxGlyphSize))
                .foregroundStyle(
                    task.isCompleted
                        ? theme.success.color : theme.textSecondary.color
                )
                .frame(
                    minWidth: TaskRowPresentation.minimumToggleSize,
                    minHeight: TaskRowPresentation.minimumToggleSize
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onToggleCompleted == nil)
            .accessibilityLabel(TaskRowPresentation.toggleLabel())
            .accessibilityValue(TaskRowPresentation.toggleValue(for: task))
            .accessibilityAddTraits(.isToggle)

            textColumn
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    TaskRowPresentation.rowLabel(for: task, now: now, calendar: calendar)
                )
                .accessibilityAddTraits(.isButton)
                .accessibilitySortPriority(1)
        }
        .padding(.vertical, BrevSpacing.xxs)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var textColumn: some View {
        if stacksDetails {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                detailLines
                if let due = task.due {
                    dueLabel(due)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: BrevSpacing.sm) {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    detailLines
                }
                Spacer(minLength: BrevSpacing.sm)
                if let due = task.due {
                    dueLabel(due)
                }
            }
        }
    }

    @ViewBuilder
    private var detailLines: some View {
        titleText
        if let subtitle {
            Text(subtitle)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(stacksDetails ? nil : 1)
        }
    }

    private func dueLabel(_ due: Date) -> some View {
        let overdue = TaskRowPresentation.isOverdue(task, now: now, calendar: calendar)
        return VStack(alignment: stacksDetails ? .leading : .trailing, spacing: 0) {
            if overdue {
                Text(TaskRowPresentation.overdueText())
                    .brevFont(.caption)
                    .fontWeight(.semibold)
            }
            Text(verbatim: TaskRowPresentation.dueText(due, isDateOnly: task.isDueDateOnly, calendar: calendar))
                .brevFont(.caption)
        }
        .foregroundStyle(
            overdue ? theme.danger.color : theme.textSecondary.color
        )
    }
    #endif

    // MARK: - macOS

    #if os(macOS)
    private var desktopRow: some View {
        HStack(spacing: BrevSpacing.md) {
            Button {
                onToggleCompleted?(task)
            } label: {
                Image(
                    systemName: task.isCompleted
                        ? "checkmark.circle.fill" : "circle"
                )
                .brevFont(.body, desktopSize: 17)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .foregroundStyle(
                    task.isCompleted
                        ? theme.success.color : theme.textTertiary.color
                )
            }
            .buttonStyle(.plain)
            .disabled(onToggleCompleted == nil)
            .accessibilityLabel(
                task.isCompleted
                    ? String(
                        localized: "Mark as not completed",
                        bundle: .module
                    )
                    : String(
                        localized: "Mark as completed",
                        bundle: .module
                    )
            )

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                titleText
                if let subtitle {
                    Text(subtitle)
                        .brevFont(.caption, desktopSize: 12)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: BrevSpacing.sm)
            if let dueText = TaskRowPresentation.dueText(for: task, calendar: calendar) {
                Text(verbatim: dueText)
                    .brevFont(.caption, desktopSize: 12)
                    .layoutPriority(1)
                    .foregroundStyle(
                        TaskRowPresentation.isOverdue(task, now: now, calendar: calendar)
                            ? theme.danger.color
                            : theme.textSecondary.color
                    )
            }
        }
        .padding(.vertical, BrevSpacing.xxs)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
    #endif
}
