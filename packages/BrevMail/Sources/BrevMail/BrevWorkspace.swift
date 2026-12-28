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

/// What one Brev window can show.
enum BrevSection: Hashable {
    case mail, calendar, contacts, tasks
    #if os(macOS)
    /// Has its own ways in and out. iPhone and iPad present Settings as a sheet instead.
    case settings
    #endif

    /// The sections the switcher offers.
    static let switcher: [BrevSection] = [.mail, .calendar, .contacts, .tasks]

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
        #if os(macOS)
        case .settings: String(localized: "Settings", bundle: .module)
        #endif
        }
    }

    var symbol: String {
        switch self {
        case .mail: "envelope"
        case .calendar: "calendar"
        case .contacts: "person.2"
        case .tasks: "checklist"
        #if os(macOS)
        case .settings: "gearshape"
        #endif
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

    #if os(macOS)
    /// The section Settings was opened from, and leads back to.
    private(set) var sectionBehindSettings = BrevSection.mail
    /// The page Settings shall open. Settings sets it back to nil.
    var settingsRequest: SettingsSection?
    /// Whether the reader holds a reply. Its text is nowhere else, so the reader has to stay.
    var hasDockedReply = false

    /// Shows Settings, at `page` or where someone left it. Returns false while an editor
    /// or a docked reply needs the window.
    func openSettings(_ page: SettingsSection?) -> Bool {
        guard !isEditing, !hasDockedReply else { return false }
        if section != .settings { sectionBehindSettings = section }
        settingsRequest = page
        section = .settings
        return true
    }
    #endif
}

/// Selection is owned by the main window. Auxiliary readers and standalone windows
/// have no switcher and keep their own toolbar and keyboard handling.
///
/// The window keeps one object. As a struct with closures it counted as changed
/// whenever anything in the environment changed, and every reader of it redrew.
/// Only on the Mac, while a docked reply or an editor is open, the mail root shares a
/// stand-in that is made anew each time.
@MainActor
final class BrevWorkspace {
    let route: BrevWorkspaceRoute
    let selection: Binding<BrevSection>
    fileprivate(set) var organizer: @MainActor (BrevSection) -> AnyView
    #if os(macOS)
    /// Settings for this window, once `settingsInMailWindow` has set it.
    var settings: (@MainActor () -> AnyView)?
    /// The window all of this is in.
    weak var window: NSWindow?
    let lastSettingsPlace = SettingsLastPlace()
    #endif

    init(
        route: BrevWorkspaceRoute,
        selection: Binding<BrevSection>,
        organizer: @escaping @MainActor (BrevSection) -> AnyView
    ) {
        self.route = route
        self.selection = selection
        self.organizer = organizer
    }

    func open(_ section: BrevSection) {
        guard selection.wrappedValue != section else { return }
        selection.wrappedValue = section
    }

    /// What fills the window in any section but Mail.
    func screen(for section: BrevSection) -> AnyView {
        #if os(macOS)
        if section == .settings { return settings?() ?? AnyView(EmptyView()) }
        #endif
        return organizer(section)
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

@MainActor
private final class BrevWorkspaceOrganizerEditors {
    let calendar: CalendarEditingModel
    let contacts: ContactsEditingModel
    let tasks: TasksEditingModel

    init(session: AppSession) {
        calendar = CalendarEditingModel(
            writeService: session.pimEventWriteService,
            coordinator: session.pimSourceCoordinator,
            collectionService: session.pimCollectionService,
            driveFeature: session.googleDriveFeature
        )
        contacts = ContactsEditingModel(
            writeService: session.pimContactWriteService,
            coordinator: session.pimSourceCoordinator,
            collectionService: session.pimCollectionService
        )
        tasks = TasksEditingModel(
            writeService: session.pimTaskWriteService,
            coordinator: session.pimSourceCoordinator,
            collectionService: session.pimCollectionService
        )
    }
}

private struct BrevWorkspaceHost: ViewModifier {
    let session: AppSession
    let calendar: CalendarBrowsingModel
    let contacts: ContactsBrowsingModel
    let tasks: TasksBrowsingModel
    @Binding var pendingLink: PIMDeepLink?
    let onOpenSettings: (SettingsSection) -> Void
    @State private var workspace: BrevWorkspace
    @State private var editors: BrevWorkspaceOrganizerEditors

    @MainActor
    init(
        session: AppSession,
        calendar: CalendarBrowsingModel,
        contacts: ContactsBrowsingModel,
        tasks: TasksBrowsingModel,
        pendingLink: Binding<PIMDeepLink?>,
        onOpenSettings: @escaping (SettingsSection) -> Void
    ) {
        self.session = session
        self.calendar = calendar
        self.contacts = contacts
        self.tasks = tasks
        _pendingLink = pendingLink
        self.onOpenSettings = onOpenSettings
        _editors = State(initialValue: BrevWorkspaceOrganizerEditors(session: session))
        let route = BrevWorkspaceRoute()
        _workspace = State(initialValue: BrevWorkspace(
            route: route,
            selection: Binding(get: { route.section }, set: { route.open($0) }),
            organizer: { _ in AnyView(EmptyView()) }
        ))
    }

    private var route: BrevWorkspaceRoute { workspace.route }

    func body(content: Content) -> some View {
        let screens = BrevWorkspaceOrganizerScreens(
            calendar: calendar, contacts: contacts, tasks: tasks, editors: editors, onOpenSettings: onOpenSettings
        )
        workspace.organizer = { AnyView(screens.screen(for: $0)) }
        return content
            .environment(\.brevWorkspace, workspace)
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
}

/// Builds the organizers for `BrevWorkspace.organizer`. Kept apart from the host, because
/// the host holds the workspace: a closure with the host in it would keep both alive after
/// the window has closed.
@MainActor
private struct BrevWorkspaceOrganizerScreens {
    let calendar: CalendarBrowsingModel
    let contacts: ContactsBrowsingModel
    let tasks: TasksBrowsingModel
    let editors: BrevWorkspaceOrganizerEditors
    let onOpenSettings: (SettingsSection) -> Void

    @ViewBuilder
    func screen(for section: BrevSection) -> some View {
        switch section {
        case .calendar:
            CalendarRootView(
                model: calendar,
                editing: editors.calendar,
                onOpenSettings: onOpenSettings
            )
        case .contacts:
            ContactsRootView(
                model: contacts,
                editing: editors.contacts,
                onOpenSettings: onOpenSettings
            )
        case .tasks:
            TasksRootView(
                model: tasks,
                editing: editors.tasks,
                onOpenSettings: onOpenSettings
            )
        case .mail:
            EmptyView()
        #if os(macOS)
        case .settings:
            EmptyView()
        #endif
        }
    }
}

#if os(iOS)
extension EnvironmentValues {
    @Entry var organizerHinge = HingeDivisionObservation.empty
}
#endif

/// The window owns one switcher across Mail and the organizers.
struct BrevSectionSwitcher: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var selection: BrevSection
    var vertical = false
    #if os(macOS)
    @State private var hovered: BrevSection?
    private static let buttonHeight: CGFloat = 36
    static let desktopHeight = buttonHeight + 2 * (BrevSpacing.xs + BrevSpacing.sm)
    private let symbolSize: CGFloat = 18
    #else
    static let railWidth: CGFloat = 44 + 2 * BrevSpacing.xxs
    private static let buttonHeight: CGFloat = 44
    private let symbolSize: CGFloat = 19
    #endif

    var body: some View {
        #if os(macOS)
        track
            .frame(height: Self.desktopHeight)
        #else
        track
            .frame(maxWidth: vertical ? Self.railWidth : 420)
        #endif
    }

    private var track: some View {
        Group {
            #if os(macOS)
            buttons(labelled: false)
            #else
            if vertical {
                VStack(spacing: BrevSpacing.xs) { sectionButtons(labelled: false) }
            } else {
                ViewThatFits(in: .horizontal) {
                    buttons(labelled: true)
                    buttons(labelled: false)
                }
            }
            #endif
        }
        .padding(vertical ? BrevSpacing.xxs : BrevSpacing.xs)
        .background {
            if vertical {
                Color.clear.brevGlassCapsule()
            } else {
                Capsule().fill(theme.textPrimary.color.opacity(0.055))
            }
        }
        .padding(.horizontal, vertical ? 0 : BrevSpacing.md)
        .padding(.vertical, vertical ? 0 : BrevSpacing.sm)
    }

    private func buttons(labelled: Bool) -> some View {
        HStack(spacing: 0) { sectionButtons(labelled: labelled) }
    }

    private func sectionButtons(labelled: Bool) -> some View {
        ForEach(BrevSection.switcher, id: \.self) { section in
            let selected = selection == section
            Button {
                if !selected { selection = section }
            } label: {
                VStack(spacing: BrevSpacing.xxs) {
                    Image(systemName: section.symbol)
                        .symbolVariant(selected ? .fill : .none)
                        .font(.system(size: symbolSize, weight: selected ? .medium : .regular))
                        .frame(height: 21)
                    #if os(iOS)
                        .foregroundStyle(selected ? theme.semanticAccent.color : theme.textSecondary.color)
                    #endif
                    if labelled {
                        Text(verbatim: section.title)
                            .font(.caption.weight(.medium))
                            .fixedSize()
                            .padding(.horizontal, BrevSpacing.xs)
                    }
                }
                .foregroundStyle(selected ? theme.textPrimary.color : theme.textSecondary.color)
                .frame(minWidth: Self.buttonHeight, maxWidth: .infinity, minHeight: Self.buttonHeight)
                .background {
                    if selected {
                        #if os(macOS)
                        Capsule().fill(theme.semanticAccent.color.opacity(
                            BrevStateOpacity.selectedTabFill(mode: theme.mode, increasedContrast: contrast == .increased)
                        ))
                        if contrast == .increased {
                            Capsule().strokeBorder(theme.textPrimary.color, lineWidth: 2)
                        }
                        #else
                        Capsule().fill(vertical ? theme.textPrimary.color.opacity(0.17) : theme.selection.color)
                        if contrast == .increased {
                            Capsule().strokeBorder(theme.textPrimary.color, lineWidth: 1)
                        }
                        #endif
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
            // At large text sizes only the icons fit. Holding one then shows it enlarged, as in a system tab bar.
            .accessibilityShowsLargeContentViewer { Label(section.title, systemImage: section.symbol) }
            .help(section.title)
            #if os(macOS)
                .onHover { inside in hovered = inside ? section : nil }
            #endif
        }
    }
}

#if os(macOS)
private struct WorkspacePaneWidth: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

extension View {
    /// A resized list can be narrower than the last visible Mail sidebar.
    func workspaceDockBoundary(visible: Bool) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: WorkspacePaneWidth.self, value: visible ? proxy.size.width : nil)
            }
        }
    }

    func workspaceDock(selection: Binding<BrevSection>?, width: CGFloat) -> some View {
        overlayPreferenceValue(WorkspacePaneWidth.self) { available in
            if let selection {
                BrevSectionSwitcher(selection: selection)
                    .frame(width: min(width, available ?? width))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
    }
}
#else
enum WorkspaceDockPlacement {
    case bottom, systemEdge, side

    static func resolve(size: CGSize, isPad: Bool, division: MailPaneDivisionOrientation?) -> Self {
        if let division {
            // Keep the upper edge free for a Live Activity, status and four message actions.
            return division == .vertical && size.height >= 620 ? .systemEdge : .bottom
        }
        // Leave room for two readable columns beside a dedicated iPad rail.
        if isPad, size.width >= 900, size.height >= 320, size.width > size.height { return .side }
        return .bottom
    }
}

/// Follow presentation through empty suggestions and submitted results, even with no keyboard.
struct WorkspaceSearchPresented: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    func workspaceDock(selection: Binding<BrevSection>?, placement: WorkspaceDockPlacement) -> some View {
        modifier(WorkspaceDock(selection: selection, placement: placement))
    }
}

private struct WorkspaceDock: ViewModifier {
    let selection: Binding<BrevSection>?
    let placement: WorkspaceDockPlacement
    @State private var searching = false

    func body(content: Content) -> some View {
        // Keep both navigation stacks mounted while rotating or editing. Only iPad
        // needs extra space. On Duo the native action strip already has a gutter.
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.trailing, placement == .side ? BrevSectionSwitcher.railWidth + 2 * BrevSpacing.md : 0)
                .background {
                    if placement == .side {
                        BrevWindowSurfaceBackground(role: .content).ignoresSafeArea()
                    }
                }
            if let selection, placement == .bottom, !searching {
                BrevSectionSwitcher(selection: selection)
                    .frame(maxWidth: .infinity)
                    .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
            }
        }
        .onPreferenceChange(WorkspaceSearchPresented.self) { searching = $0 }
        .overlay {
            // Phone search can raise the rail into the system toolbar when the keyboard appears.
            if let selection, placement != .bottom, !searching {
                BrevSectionSwitcher(selection: selection, vertical: true)
                    .padding(.trailing, placement == .systemEdge ? BrevSpacing.xl : BrevSpacing.md)
                    // The Duo gutter extends past the bottom home indicator inset.
                    .padding(.bottom, placement == .systemEdge ? BrevSpacing.md : BrevSpacing.xxl)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .ignoresSafeArea(.container, edges: placement == .systemEdge ? [.trailing, .bottom] : .trailing)
            }
        }
    }
}
#endif
