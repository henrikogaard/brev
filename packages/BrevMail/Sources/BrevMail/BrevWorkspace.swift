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
    /// The trailing space narrows when the dock's own button follows.
    var trailingInset = BrevSpacing.md
    #if os(iOS)
    /// Names the sections in the size of a system tab bar, where the track is no wider than a sidebar.
    var isNarrow = false
    @ScaledMetric(relativeTo: .caption2) private var narrowNameSize: CGFloat = 10
    #endif
    #if os(macOS)
    @State private var hovered: BrevSection?
    private static let buttonHeight: CGFloat = 36
    static let desktopHeight = buttonHeight + 2 * (BrevSpacing.xs + BrevSpacing.sm)
    private let symbolSize: CGFloat = 18
    #else
    static let railWidth: CGFloat = 44 + 2 * BrevSpacing.xxs
    /// The height of the horizontal track, which the dock's own button matches.
    static let trackHeight: CGFloat = 44 + 2 * BrevSpacing.xs
    /// The horizontal track with the space around it.
    static let dockHeight = trackHeight + 2 * BrevSpacing.sm
    static let maximumWidth: CGFloat = 420
    private static let buttonHeight: CGFloat = 44
    private let symbolSize: CGFloat = 19
    #endif

    var body: some View {
        #if os(macOS)
        track
            .frame(height: Self.desktopHeight)
        #else
        track
            .frame(maxWidth: vertical ? Self.railWidth : Self.maximumWidth)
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
        .padding(.leading, vertical ? 0 : BrevSpacing.md)
        .padding(.trailing, vertical ? 0 : trailingInset)
        .padding(.vertical, vertical ? 0 : BrevSpacing.sm)
    }

    private var nameFont: Font {
        #if os(iOS)
        if isNarrow { return .system(size: narrowNameSize, weight: .medium) }
        #endif
        return .caption.weight(.medium)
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
                            .font(nameFont)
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
/// Where the window shows its sections.
enum WorkspaceDockPlacement {
    /// A row below everything else, on phones and on an iPad in portrait.
    case bottom
    /// A rail along the Duo's system edge.
    case systemEdge
    /// At the bottom of the leading column, as on the Mac. An iPad in landscape
    /// has neither the height for a row nor a side to give away.
    case column

    static func resolve(size: CGSize, isPad: Bool, division: MailPaneDivisionOrientation?) -> Self {
        if let division {
            // Keep the upper edge free for a Live Activity, status and four message actions.
            return division == .vertical && size.height >= 620 ? .systemEdge : .bottom
        }
        if isPad, size.width >= 900, size.height >= 320, size.width > size.height { return .column }
        return .bottom
    }
}

/// The surface behind controls at the bottom edge: the dock, the selection actions
/// and the search scope. Its top feathers into the rows above, so they dissolve
/// under the controls instead of being cut off.
struct BottomControlsSurface: View {
    @Environment(\.brevTheme) private var theme
    /// The surface of the pane that the controls lie over.
    var role = WindowSurfaceRole.content

    private static let feather = BrevSpacing.lg

    var body: some View {
        BrevWindowSurfaceBackground(role: role)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.clear, theme.textPrimary.color],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: Self.feather)
                    theme.textPrimary.color
                }
            }
            // Feather above the controls without taking space from the list.
            .padding(.top, -Self.feather)
            .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
            // VoiceOver skips a plain drawing by itself. Hiding it here would add an empty element instead.
            .allowsHitTesting(false)
    }
}

/// What the window's dock can start, shown as a round button beside the sections.
struct WorkspaceDockAction {
    let title: String
    let symbol: String
    let isEnabled: Bool
    let perform: () -> Void

    /// The Duo's system edge has no room for a sixth target below its status and
    /// message actions, and a sidebar holds only the sections. New Message stays in
    /// the list's toolbar there.
    static func fits(_ placement: WorkspaceDockPlacement) -> Bool {
        placement == .bottom
    }
}

/// The dock's round button. It keeps its place on every Mail screen that shows the dock.
struct WorkspaceDockButton: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: WorkspaceDockAction
    private let size = BrevSectionSwitcher.trackHeight

    var body: some View {
        Button(action: action.perform) {
            Image(systemName: action.symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(theme.onAccent.color)
                .frame(width: size, height: size)
                .background(Circle().fill(theme.accent.color))
                .overlay {
                    if contrast == .increased {
                        Circle().strokeBorder(theme.textPrimary.color, lineWidth: 1)
                    }
                }
                .contentShape(Circle())
                .opacity(action.isEnabled ? 1 : 0.45)
                // Mail blocks the composer for a moment at every refresh. Only a longer wait dims the button.
                .animation(
                    reduceMotion ? nil : .easeOut(duration: 0.2).delay(action.isEnabled ? 0 : 0.5),
                    value: action.isEnabled
                )
        }
        .buttonStyle(.plain)
        .disabled(!action.isEnabled)
        .accessibilityLabel(Text(verbatim: action.title))
        .accessibilityShowsLargeContentViewer { Label(action.title, systemImage: action.symbol) }
        .help(action.title)
    }
}

/// Follow presentation through empty suggestions and submitted results, even with no keyboard.
struct WorkspaceSearchPresented: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    func workspaceDock(
        selection: Binding<BrevSection>?, placement: WorkspaceDockPlacement, action: WorkspaceDockAction? = nil
    ) -> some View {
        modifier(WorkspaceDock(selection: selection, placement: placement, action: action))
    }

    /// Shows the window's sections at the bottom of this column while it is the leading one
    /// and `WorkspaceDockPlacement.column` applies. The rows can scroll clear of them.
    func workspaceColumnDock(visible: Bool, surface: WindowSurfaceRole = .content) -> some View {
        modifier(WorkspaceColumnDock(visible: visible, surface: surface))
    }
}

extension EnvironmentValues {
    /// The window's sections while they belong at the bottom of its leading column.
    @Entry var workspaceColumnSections: Binding<BrevSection>?
}

private struct WorkspaceColumnDock: ViewModifier {
    /// The same in every section, so the buttons stay put when one of them is pressed.
    private static let width: CGFloat = 250

    @Environment(\.workspaceColumnSections) private var sections
    @State private var height = BrevSectionSwitcher.dockHeight
    let visible: Bool
    let surface: WindowSurfaceRole

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.bottom, visible && sections != nil ? height : 0)
            .overlay {
                if visible, let sections {
                    BrevSectionSwitcher(selection: sections, isNarrow: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                        .frame(maxWidth: Self.width)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { BottomControlsSurface(role: surface) }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        // Typing leaves the sections behind the keyboard, like a system tab bar.
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                }
            }
    }
}

private struct WorkspaceDock: ViewModifier {
    /// More than the window's own bottom inset, and less than any keyboard on the screen.
    private static let keyboardInset: CGFloat = 120

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selection: Binding<BrevSection>?
    let placement: WorkspaceDockPlacement
    let action: WorkspaceDockAction?
    @State private var searching = false
    @State private var typing = false

    func body(content: Content) -> some View {
        // Keep both navigation stacks mounted while rotating or editing.
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.workspaceColumnSections, placement == .column ? selection : nil)
            // Typing leaves the sections behind the keyboard, like a system tab bar.
            if let selection, placement == .bottom, !searching, !typing {
                bottomDock(selection)
                    .frame(maxWidth: .infinity)
                    .background { BottomControlsSurface() }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.bottom > Self.keyboardInset } action: { isShown in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { typing = isShown }
        }
        .onPreferenceChange(WorkspaceSearchPresented.self) { searching = $0 }
        .overlay {
            // Phone search can raise the rail into the system toolbar when the keyboard appears.
            if let selection, placement == .systemEdge, !searching {
                BrevSectionSwitcher(selection: selection, vertical: true)
                    .padding(.trailing, BrevSpacing.xl)
                    // The Duo gutter extends past the bottom home indicator inset.
                    .padding(.bottom, BrevSpacing.md)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .ignoresSafeArea(.container, edges: [.trailing, .bottom])
            }
        }
    }

    /// A wide window keeps the sections centered and in place with the button
    /// beside them. A phone shares one row between the two.
    @ViewBuilder
    private func bottomDock(_ selection: Binding<BrevSection>) -> some View {
        if let action {
            ViewThatFits(in: .horizontal) {
                BrevSectionSwitcher(selection: selection)
                    .frame(width: BrevSectionSwitcher.maximumWidth)
                    .overlay(alignment: .trailing) {
                        WorkspaceDockButton(action: action)
                            .alignmentGuide(.trailing) { $0[.leading] }
                    }
                    .padding(.horizontal, BrevSectionSwitcher.trackHeight + BrevSpacing.md)
                HStack(spacing: 0) {
                    BrevSectionSwitcher(selection: selection, trailingInset: BrevSpacing.sm)
                    WorkspaceDockButton(action: action)
                        .padding(.trailing, BrevSpacing.md)
                }
            }
        } else {
            BrevSectionSwitcher(selection: selection)
        }
    }
}
#endif
