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

#if os(iOS)
extension EnvironmentValues {
    @Entry var organizerHinge = HingeDivisionObservation.empty
    @Entry var paneSwitcher: Binding<BrevSection>?
}
#endif

/// The window owns one switcher across Mail and the organizers.
struct BrevSectionSwitcher: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var selection: BrevSection
    var floating = false
    #if os(macOS)
    @State private var hovered: BrevSection?
    // The minimum Mail sidebar is 180 pt. Keep the same four hit targets even
    // when the leading pane is an entire calendar or a full-width setup page.
    static let desktopHeight: CGFloat = 32 + 2 * (BrevSpacing.xs + BrevSpacing.sm)
    private let buttonHeight: CGFloat = 32
    private let symbolSize: CGFloat = 16
    #else
    private let buttonHeight: CGFloat = 44
    private let symbolSize: CGFloat = 19
    #endif

    var body: some View {
        #if os(macOS)
        track
            .frame(width: 180, height: Self.desktopHeight)
        #else
        track
            .frame(maxWidth: 420)
        #endif
    }

    private var track: some View {
        Group {
            #if os(macOS)
            buttons(labelled: false)
            #else
            ViewThatFits(in: .horizontal) {
                buttons(labelled: true)
                buttons(labelled: false)
            }
            #endif
        }
        .padding(BrevSpacing.xs)
        .background {
            if floating {
                Color.clear.brevGlassCapsule()
            } else {
                Capsule().fill(theme.textPrimary.color.opacity(0.055))
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
    }

    private func buttons(labelled: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(BrevSection.allCases, id: \.self) { section in
                let selected = selection == section
                Button {
                    if !selected { selection = section }
                } label: {
                    VStack(spacing: BrevSpacing.xxs) {
                        Image(systemName: section.symbol)
                            .symbolVariant(selected ? .fill : .none)
                            .font(.system(size: symbolSize, weight: selected ? .medium : .regular))
                            .frame(height: 21)
                            .foregroundStyle(selected ? theme.semanticAccent.color : theme.textSecondary.color)
                        if labelled {
                            Text(verbatim: section.title)
                                .font(.caption.weight(.medium))
                                .fixedSize()
                                .padding(.horizontal, BrevSpacing.xs)
                        }
                    }
                    .foregroundStyle(selected ? theme.textPrimary.color : theme.textSecondary.color)
                    .frame(minWidth: buttonHeight, maxWidth: .infinity, minHeight: buttonHeight)
                    .background {
                        if selected {
                            Capsule().fill(theme.selection.color)
                            if contrast == .increased {
                                Capsule().strokeBorder(theme.textPrimary.color, lineWidth: 1)
                            }
                        }
                        #if os(macOS)
                        if !selected, hovered == section {
                            Capsule().fill(theme.bgTertiary.color)
                        }
                        #endif
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: section.title))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(section.title)
                #if os(macOS)
                    .onHover { inside in hovered = inside ? section : nil }
                #endif
            }
        }
    }
}

#if os(iOS)
extension View {
    /// Apply inside each navigation destination so the list can scroll its final row clear.
    func paneDock(trailingInset: CGFloat) -> some View {
        modifier(PaneDock(trailingInset: trailingInset))
    }
}

private struct PaneDock: ViewModifier {
    @Environment(\.paneSwitcher) private var selection
    let trailingInset: CGFloat

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let selection {
                BrevSectionSwitcher(selection: selection, floating: true)
                    .padding(.trailing, trailingInset)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

extension View {
    func workspaceDock(selection: Binding<BrevSection>?, inLeadingPane: Bool) -> some View {
        // A native bottom toolbar can draw through a safe-area inset. Give
        // navigation its own bounds so native actions stay above the switcher.
        VStack(spacing: 0) {
            self.frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.paneSwitcher, inLeadingPane ? selection : nil)
            if let selection, !inLeadingPane {
                BrevSectionSwitcher(selection: selection)
                    .frame(maxWidth: .infinity)
                    .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
            }
        }
    }
}
#endif
