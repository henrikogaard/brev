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

import BrevDesign
import BrevSettings
import BrevThemes
import SwiftUI

/// The primary destinations in one Brev window.
enum BrevSection: CaseIterable, Hashable {
    case mail, calendar, contacts, tasks

    init(link: PIMDeepLink) {
        switch link {
        case .event: self = .calendar
        case .contact: self = .contacts
        case .task: self = .tasks
        }
    }

    var title: String {
        switch self {
        case .mail: String(localized: "Mail", bundle: .module)
        case .calendar: String(localized: "Calendar", bundle: .module)
        case .contacts: String(localized: "Contacts", bundle: .module)
        case .tasks: String(localized: "Tasks", bundle: .module)
        }
    }

    var symbol: String {
        switch self {
        case .mail: "envelope"
        case .calendar: "calendar"
        case .contacts: "person.2"
        case .tasks: "checklist"
        }
    }
}

/// Defer incoming navigation until an editor or Undo Send finishes.
@MainActor
@Observable
final class BrevWorkspaceRoute {
    private(set) var section = BrevSection.mail
    private var deferred: BrevSection?
    var isEditing = false {
        didSet {
            if !isEditing, let deferred {
                self.deferred = nil
                section = deferred
            }
        }
    }

    func open(_ destination: BrevSection) {
        if isEditing {
            deferred = destination
        } else {
            section = destination
        }
    }
}

/// Selection is owned by the main window. Auxiliary readers and standalone windows
/// have no switcher and keep their own toolbar and keyboard handling.
struct BrevWorkspace {
    let route: BrevWorkspaceRoute
    var selection: Binding<BrevSection>
    let organizer: @MainActor (BrevSection) -> AnyView

    func open(_ section: BrevSection) {
        guard selection.wrappedValue != section else { return }
        selection.wrappedValue = section
    }
}

extension EnvironmentValues {
    @Entry var brevWorkspace: BrevWorkspace?
}

public extension View {
    /// Enables in-place organizer navigation in a signed-in mail window.
    @MainActor
    func brevWorkspace(
        session: AppSession,
        calendar: CalendarBrowsingModel,
        contacts: ContactsBrowsingModel,
        tasks: TasksBrowsingModel,
        pendingLink: Binding<PIMDeepLink?> = .constant(nil),
        onOpenSettings: @escaping (SettingsSection) -> Void
    ) -> some View {
        modifier(BrevWorkspaceHost(
            session: session, calendar: calendar, contacts: contacts, tasks: tasks,
            pendingLink: pendingLink, onOpenSettings: onOpenSettings
        ))
    }
}

private struct BrevWorkspaceHost: ViewModifier {
    let session: AppSession
    let calendar: CalendarBrowsingModel
    let contacts: ContactsBrowsingModel
    let tasks: TasksBrowsingModel
    @Binding var pendingLink: PIMDeepLink?
    let onOpenSettings: (SettingsSection) -> Void
    @State private var route = BrevWorkspaceRoute()

    func body(content: Content) -> some View {
        content
            .environment(
                \.brevWorkspace,
                BrevWorkspace(route: route, selection: Binding(get: { route.section }, set: { route.open($0) })) { section in
                    AnyView(organizer(section))
                }
            )
            .onChange(of: route.isEditing ? nil : pendingLink, initial: true) { _, link in
                guard let link else { return }
                pendingLink = nil
                route.open(BrevSection(link: link))
                Task {
                    switch link {
                    case .event(let id): await calendar.revealEvent(id: id)
                    case .contact(let id): await contacts.revealContact(id: id)
                    case .task(let id): await tasks.revealTask(id: id)
                    }
                }
            }
    }

    @ViewBuilder
    private func organizer(_ section: BrevSection) -> some View {
        switch section {
        case .calendar:
            CalendarRootView(
                model: calendar,
                editing: CalendarEditingModel(
                    writeService: session.pimEventWriteService, coordinator: session.pimSourceCoordinator,
                    collectionService: session.pimCollectionService, driveFeature: session.googleDriveFeature
                ),
                onOpenSettings: onOpenSettings
            )
        case .contacts:
            ContactsRootView(
                model: contacts,
                editing: ContactsEditingModel(
                    writeService: session.pimContactWriteService, coordinator: session.pimSourceCoordinator,
                    collectionService: session.pimCollectionService
                ),
                onOpenSettings: onOpenSettings
            )
        case .tasks:
            TasksRootView(
                model: tasks,
                editing: TasksEditingModel(
                    writeService: session.pimTaskWriteService, coordinator: session.pimSourceCoordinator,
                    collectionService: session.pimCollectionService
                ),
                onOpenSettings: onOpenSettings
            )
        case .mail:
            EmptyView()
        }
    }
}

/// A labelled switcher in the existing sidebar footer and in the organizer.
struct BrevSectionSwitcher: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var selection: BrevSection

    var body: some View {
        HStack(spacing: BrevSpacing.xxs) {
            ForEach(BrevSection.allCases, id: \.self) { section in
                let selected = selection == section
                Button {
                    selection = section
                } label: {
                    VStack(spacing: BrevSpacing.xxs) {
                        Image(systemName: section.symbol)
                            .font(.system(size: 16, weight: selected ? .semibold : .regular))
                        if !dynamicTypeSize.isAccessibilitySize {
                            Text(verbatim: section.title)
                                .brevFont(.caption, desktopSize: 11)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .foregroundStyle(selected ? theme.textPrimary.color : theme.textSecondary.color)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                                .fill(theme.accent.color.opacity(0.18))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: section.title))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(section.title)
            }
        }
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xs)
        .frame(maxWidth: 420)
    }
}
