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

/// Filtered tasks grouped by deadline or list, with separate open and completion actions.
public struct TasksListView: View {
    @Environment(\.brevTheme) private var theme

    let sections: [TasksBrowsingModel.ListSection]
    @Binding var selectedTaskID: PIMTask.ID?
    let onToggleCompleted: ((PIMTask) -> Void)?
    let canEdit: (PIMTask) -> Bool
    let listTitle: (PIMTask) -> String?
    let now: Date

    public init(
        sections: [TasksBrowsingModel.ListSection],
        selectedTaskID: Binding<PIMTask.ID?>,
        onToggleCompleted: ((PIMTask) -> Void)? = nil,
        canEdit: @escaping (PIMTask) -> Bool = { _ in true },
        listTitle: @escaping (PIMTask) -> String? = { _ in nil },
        now: Date = Date()
    ) {
        self.sections = sections
        _selectedTaskID = selectedTaskID
        self.onToggleCompleted = onToggleCompleted
        self.canEdit = canEdit
        self.listTitle = listTitle
        self.now = now
    }

    public var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.tasks, id: \.rowID) { task in
                            let selected = selectedTaskID == task.rowID
                            TaskRowView(
                                task: task,
                                onToggleCompleted: canEdit(task) ? onToggleCompleted : nil,
                                now: now, listTitle: listTitle(task), isSelected: selected,
                                onSelect: { selectedTaskID = task.rowID },
                                section: section
                            )
                            .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(PIMSelectionRowBackground(isSelected: selected))
                        }
                    } header: {
                        HStack {
                            Text(section.title).fontWeight(.semibold)
                            #if os(macOS)
                            Spacer()
                            #endif
                            Text(section.tasks.count.formatted()).monospacedDigit()
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        #if os(iOS)
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #else
                        .brevFont(.caption, desktopSize: 12)
                        .foregroundStyle(theme.textSecondary.color)
                        #endif
                        .textCase(nil)
                        .pimSectionHeadingInset()
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .listStyle(.plain)
            #if os(iOS)
                .contentMargins(.top, 0, for: .scrollContent)
                .listSectionSpacing(.compact)
            #endif
                .scrollContentBackground(.hidden)
                .accessibilityLabel(String(localized: "Tasks", bundle: .module))
                .modifier(DirectorySelection(selection: $selectedTaskID, proxy: proxy) {
                    sections.flatMap { $0.tasks.map(\.rowID) }
                })
        }
    }
}

/// A task title opens detail. Only the adjacent checkbox changes completion.
public struct TaskRowView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .title3) private var checkboxGlyphSize: CGFloat = 22
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let task: PIMTask
    let onToggleCompleted: ((PIMTask) -> Void)?
    let now: Date
    let listTitle: String?
    let isSelected: Bool
    let onSelect: (() -> Void)?
    private let visibleListTitle: String?
    private let showsDateColumn: Bool

    public init(
        task: PIMTask,
        onToggleCompleted: ((PIMTask) -> Void)? = nil,
        now: Date = Date(),
        listTitle: String? = nil,
        isSelected: Bool = false,
        onSelect: (() -> Void)? = nil,
        section: TasksBrowsingModel.ListSection? = nil
    ) {
        self.task = task
        self.onToggleCompleted = onToggleCompleted
        self.now = now
        self.listTitle = listTitle
        self.isSelected = isSelected
        self.onSelect = onSelect
        #if os(iOS)
        visibleListTitle = listTitle == section?.title ? nil : listTitle
        showsDateColumn = section.map { TaskRowPresentation.showsDateColumn(for: task, sectionID: $0.id) } ?? true
        #else
        visibleListTitle = listTitle
        showsDateColumn = true
        #endif
    }

    public var body: some View {
        HStack(alignment: stacksDetails ? .top : .center, spacing: BrevSpacing.xs) {
            if let onToggleCompleted {
                Button { onToggleCompleted(task) } label: {
                    symbol(task.isCompleted ? "checkmark.circle.fill" : "circle")
                }
                .accessibilityLabel(TaskRowPresentation.toggleLabel())
                .accessibilityValue(TaskRowPresentation.toggleValue(for: task))
                .accessibilityAddTraits(.isToggle)
            } else {
                #if os(macOS)
                symbol(task.isCompleted ? "checkmark.circle.fill" : "circle", color: theme.textTertiary)
                    .accessibilityHidden(true)
                    .help(String(localized: "Read-only", bundle: .module))
                #else
                symbol("lock")
                    .accessibilityHidden(true)
                    .help(String(localized: "Read-only", bundle: .module))
                #endif
            }
            if let onSelect {
                Button(action: onSelect) { textColumn }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilitySortPriority(1)
            } else {
                textColumn
            }
        }
        .buttonStyle(.plain)
        #if os(iOS)
            .padding(.vertical, BrevSpacing.xs)
        #endif
            .frame(minHeight: 46)
            .accessibilityElement(children: .contain)
    }

    private func symbol(_ name: String, color: BrevColor? = nil) -> some View {
        let checked = task.isCompleted && onToggleCompleted != nil
        return Image(systemName: name)
        #if os(iOS)
            .font(.system(size: checkboxGlyphSize))
            .frame(minWidth: TaskRowPresentation.minimumToggleSize, minHeight: TaskRowPresentation.minimumToggleSize)
        #else
            .brevFont(.body, desktopSize: 17)
            .frame(width: 28, height: 32)
        #endif
            .foregroundStyle((color ?? (checked ? theme.semanticAccent : theme.textSecondary)).color)
            .contentShape(Rectangle())
    }

    private var stacksDetails: Bool { dynamicTypeSize.isAccessibilitySize }

    private var textColumn: some View {
        let layout = stacksDetails
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xxs))
            : AnyLayout(HStackLayout(spacing: BrevSpacing.sm))
        return layout {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(task.title ?? String(localized: "Untitled task", bundle: .module))
                    .brevFont(.subheadline, desktopSize: 13)
                    .fontWeight(isSelected ? .semibold : .medium)
                    .foregroundStyle(task.isCompleted ? theme.textSecondary.color : theme.textPrimary.color)
                    .strikethrough(task.isCompleted)
                    .lineLimit(stacksDetails ? nil : 2)
                if let visibleListTitle {
                    Text(visibleListTitle)
                        .brevFont(.caption, desktopSize: 12)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(stacksDetails ? nil : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsDateColumn { dueLabel }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TaskRowPresentation.rowLabel(
            for: task, now: now, calendar: calendar, listTitle: listTitle, readOnly: onToggleCompleted == nil
        ))
    }

    private var dueLabel: some View {
        let overdue = TaskRowPresentation.isOverdue(task, now: now, calendar: calendar)
        return VStack(alignment: stacksDetails ? .leading : .trailing, spacing: 0) {
            if overdue {
                Text(TaskRowPresentation.overdueText()).fontWeight(.semibold)
            }
            Text(verbatim: TaskRowPresentation.dateColumn(for: task, now: now, calendar: calendar))
                .monospacedDigit()
        }
        .brevFont(.caption, desktopSize: 12)
        .foregroundStyle(overdue ? theme.danger.color : theme.textSecondary.color)
        .fixedSize(horizontal: !stacksDetails, vertical: true)
    }
}
