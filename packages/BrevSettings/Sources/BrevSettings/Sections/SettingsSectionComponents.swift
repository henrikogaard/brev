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

#if os(macOS)
import AppKit
#endif
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// One grid for every Settings pane: a fixed symbol column, one gap between
/// symbol and text, and a fixed trailing control slot. Group content indents
/// by exactly one symbol column, so row symbols sit under the group title and
/// stacked controls, previews and notes share the row text edge.
enum SettingsLayout {
    static let groupTitleSize: CGFloat = 19
    static let symbolWidth: CGFloat = 24
    static let symbolSpacing: CGFloat = BrevSpacing.sm
    static let symbolColumn: CGFloat = symbolWidth + symbolSpacing
    /// Trailing slot for popups; each popup hugs its value and ends on the
    /// same right edge as the switches above and below it.
    static let trailingControlWidth: CGFloat = 220
    /// The narrowest a row label gets before its control moves below it.
    static let wrappingLabelWidth: CGFloat = 240
    static let segmentedControlWidth: CGFloat = 320
    /// Reading width of a pane's groups on macOS.
    static let contentMaxWidth: CGFloat = 680
    /// The mail sidebar's selection radius (`FolderSidebarSelectionPresentation`).
    static let sidebarSelectionCornerRadius: CGFloat = 10

    /// Leading/trailing inset shared by pane headers, scope bars and content.
    /// iOS menu pickers pad their label inside the tappable button; offset it
    /// so the visible value lines up with neighbouring text and switches.
    /// Measured on iOS 27: ~16 pt trailing inline, ~18 pt leading when stacked
    /// (stacking only happens at accessibility sizes).
    static let menuButtonInset: CGFloat = {
        #if os(iOS)
        BrevSpacing.lg
        #else
        0
        #endif
    }()

    static let stackedMenuButtonInset: CGFloat = {
        #if os(iOS)
        BrevSpacing.lg + BrevSpacing.xxs
        #else
        0
        #endif
    }()

    static func paneHorizontalInset(_ density: MailboxListDensity) -> CGFloat {
        #if os(iOS)
        BrevSpacing.lg
        #else
        density.desktopSpacing(BrevSpacing.xxl)
        #endif
    }
}

enum SettingsCalloutTone {
    case info
    case success
    case warning

    var symbolColor: KeyPath<BrevTheme, BrevColor> {
        switch self {
        case .info: return \.info
        case .success: return \.success
        case .warning: return \.warning
        }
    }
}

/// Picks between the Mac's wording and the one iPhone and iPad use, for a page
/// both share.
func settingsText(mac: @autoclosure () -> String, phone: @autoclosure () -> String) -> String {
    #if os(macOS)
    mac()
    #else
    phone()
    #endif
}

/// A titled group of settings rows. macOS draws it like System Settings: a
/// plain heading and footnote above one rounded inset surface. iOS renders a
/// native `Section` inside the pane's `Form`, with the subtitle as footer.
///
/// Attach sheets, dialogs and alerts to one row or to the `SectionScaffold`,
/// never to a group or a stack of groups or rows. On iOS those have no view of
/// their own, so every row would present the sheet, and that closes Settings.
struct SettingsGroup<Content: View>: View {
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var interfaceDensityRaw = MailboxListDensity.platformDefault
        .rawValue
    private var interfaceDensity: MailboxListDensity { MailboxListDensity(rawValue: interfaceDensityRaw) ?? .comfortable }
    @Environment(\.brevTheme) private var theme
    /// Empty for the group that a page's own title already names.
    let title: String
    let subtitle: String
    /// Kept for call sites and search metadata; Apple's grouped headings
    /// carry no glyph, so only rows show symbols.
    let symbolName: String
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        Section {
            Group { content }
                .listRowBackground(theme.bgPrimary.color)
                .listRowSeparatorTint(theme.separator.color)
        } header: {
            if !title.isEmpty {
                Text(title)
                    .id(title)
                    .textCase(nil)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        } footer: {
            if !subtitle.isEmpty {
                Text(subtitle)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if !title.isEmpty || !subtitle.isEmpty {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    if !title.isEmpty {
                        Text(title)
                            .id(title)
                            .brevFont(.headline, desktopSize: SettingsLayout.groupTitleSize)
                            .foregroundStyle(theme.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .brevFont(.callout)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // A heading starts something new; cards without one belong
                // together and sit closer.
                .padding(.top, BrevSpacing.sm)
            }

            VStack(alignment: .leading, spacing: interfaceDensity.desktopSpacing(BrevSpacing.md)) {
                content
            }
            .settingsGroupedSurface()
        }
        .padding(.bottom, interfaceDensity.desktopSpacing(BrevSpacing.xs))
        #endif
    }
}

/// Stacks the groups of a pane. macOS spaces them in a `VStack`; on iOS the
/// stack disappears so every `SettingsGroup` becomes a `Section` of the
/// enclosing `Form` (a real `VStack` would collapse them into one row).
struct SettingsGroupStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        Group { content }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.lg) { content }
        #endif
    }
}

/// Stacks the rows of a group. macOS spaces them in a `VStack`; on iOS each
/// child becomes its own `Form` row with native separators.
struct SettingsRowStack<Content: View>: View {
    var spacing: CGFloat = BrevSpacing.md
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        Group { content }
        #else
        VStack(alignment: .leading, spacing: spacing) { content }
        #endif
    }
}

/// The rows of a list. macOS draws a hairline between them; iOS already has the
/// `Form`'s own separators.
///
/// With `onMove` the user orders the list: by dragging a row, or with Move Up
/// and Move Down in the menu of a ``SettingsItemRow``.
struct SettingsList<Element, ID: Hashable, Row: View>: View {
    private let elements: [Element]
    private let id: KeyPath<Element, ID>
    private let onMove: ((IndexSet, Int) -> Void)?
    private let row: (Element) -> Row

    /// Creates a list that identifies its elements by `id`.
    /// - Parameters:
    ///   - elements: The rows' data, in order.
    ///   - id: What tells the elements apart.
    ///   - onMove: Changes the order, called like `ForEach.onMove`.
    ///   - row: Draws one element.
    init(
        _ elements: [Element],
        id: KeyPath<Element, ID>,
        onMove: ((IndexSet, Int) -> Void)? = nil,
        @ViewBuilder row: @escaping (Element) -> Row
    ) {
        self.elements = elements
        self.id = id
        self.onMove = onMove
        self.row = row
    }

    var body: some View {
        #if os(iOS)
        ForEach(elements, id: id) { element in
            row(element)
                .environment(\.settingsRowMoves, moves(of: element))
        }
        .onMove(perform: onMove)
        #else
        VStack(alignment: .leading, spacing: 0) {
            ForEach(elements, id: id) { element in
                if element[keyPath: id] != elements.first?[keyPath: id] {
                    BrevDivider()
                }
                orderedRow(element)
            }
        }
        // The rows' own room and the card's together would be too much.
        .padding(.vertical, -BrevSpacing.xs)
        #endif
    }

    #if os(macOS)
    @ViewBuilder
    private func orderedRow(_ element: Element) -> some View {
        let content = row(element)
            .environment(\.settingsRowMoves, moves(of: element))
            .padding(.vertical, BrevSpacing.sm)
        if let onMove, elements.count > 1 {
            content.modifier(SettingsReorderableRow(id: Self.dragID(of: element, id)) { moved in
                guard let from = elements.firstIndex(where: { Self.dragID(of: $0, id) == moved }),
                      let to = index(of: element) else { return }
                onMove(IndexSet(integer: from), from < to ? to + 1 : to)
            })
        } else {
            content
        }
    }

    private static func dragID(of element: Element, _ id: KeyPath<Element, ID>) -> String {
        String(describing: element[keyPath: id])
    }
    #endif

    private func moves(of element: Element) -> SettingsRowMoves? {
        guard let onMove, let index = index(of: element) else { return nil }
        return SettingsRowMoves(index: index, count: elements.count, onMove: onMove)
    }

    private func index(of element: Element) -> Int? {
        elements.firstIndex { $0[keyPath: id] == element[keyPath: id] }
    }
}

extension SettingsList where Element: Identifiable, ID == Element.ID {
    /// Creates a list of identifiable elements.
    init(
        _ elements: [Element],
        onMove: ((IndexSet, Int) -> Void)? = nil,
        @ViewBuilder row: @escaping (Element) -> Row
    ) {
        self.init(elements, id: \.id, onMove: onMove, row: row)
    }
}

#if os(macOS)
/// Lets a row be dragged onto another row of the same list to take its place.
private struct SettingsReorderableRow: ViewModifier {
    /// Tells a settings row apart from other text that can be dropped.
    private static let prefix = "brev.settings-row.v1:"

    @Environment(\.brevTheme) private var theme
    @State private var isTargeted = false
    let id: String
    let onDrop: (String) -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                    .fill(theme.selection.color)
                    .padding(.horizontal, -BrevSpacing.xs)
                    .padding(.vertical, -BrevSpacing.xs)
                    .opacity(isTargeted ? 1 : 0)
            }
            .draggable(Self.prefix + id)
            .dropDestination(for: String.self) { items, _ in
                guard let item = items.first, item.hasPrefix(Self.prefix) else { return false }
                let moved = String(item.dropFirst(Self.prefix.count))
                guard moved != id else { return false }
                onDrop(moved)
                return true
            } isTargeted: { isTargeted = $0 }
    }
}
#endif

/// Settings uses compact buttons for inline actions and the regular button
/// for primary actions. iOS draws a plain accent row (red for
/// destructive actions) the way iOS Settings does, so a Form never carries
/// bordered pills inside rows.
///
/// On macOS use `.primary` only for the action that saves or starts a setup,
/// `.secondary` (the default) for everything else, `.tertiary` for a lesser
/// action beside one of those, and `SettingsIconButton` for deleting or
/// moving a row in a list.
struct SettingsButton: View {
    @Environment(\.brevTheme) private var theme

    private enum Title {
        case verbatim(String)
        case localized(LocalizedStringKey, Bundle?)
    }

    /// The plus of an "add" button on macOS; iOS rows carry text alone.
    static let addSymbol: String? = {
        #if os(macOS)
        "plus"
        #else
        nil
        #endif
    }()

    private let title: Title
    private let style: BrevButtonStyle
    /// Leading symbol, for "add" and "refresh" actions.
    private let systemImage: String?
    /// Question asked before a destructive action runs.
    private let confirmationTitle: String?
    private let action: () -> Void
    @State private var isConfirming = false

    /// Creates a button from an already-localized title.
    init(
        _ title: String,
        systemImage: String? = nil,
        style: BrevButtonStyle = .secondary,
        confirmationTitle: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = .verbatim(title)
        self.style = style
        self.systemImage = systemImage
        self.confirmationTitle = confirmationTitle
        self.action = action
    }

    /// Creates a button from a catalog key in the given bundle.
    init(
        _ title: LocalizedStringKey,
        systemImage: String? = nil,
        style: BrevButtonStyle = .secondary,
        bundle: Bundle?,
        action: @escaping () -> Void
    ) {
        self.title = .localized(title, bundle)
        self.style = style
        self.systemImage = systemImage
        confirmationTitle = nil
        self.action = action
    }

    var body: some View {
        #if os(iOS)
        Button(role: style == .destructive ? .destructive : nil, action: start) {
            if let systemImage {
                Label { titleText } icon: { Image(systemName: systemImage) }
            } else {
                titleText
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(style == .destructive ? theme.danger.color : theme.accent.color)
        .settingsConfirmation(confirmationTitle, confirm: confirmTitle, isPresented: $isConfirming, action: action)
        #else
        let size: BrevButtonSize = style == .primary ? .regular : .compact
        Group {
            switch title {
            case .verbatim(let text):
                BrevButton(verbatim: text, systemImage: systemImage, style: style, size: size, action: start)
                    .settingsConfirmation(confirmationTitle, confirm: text, isPresented: $isConfirming, action: action)
            case .localized(let key, let bundle):
                BrevButton(key, systemImage: systemImage, style: style, size: size, bundle: bundle, action: start)
            }
        }
        .brevTheme(style == .primary ? theme.withAccent(theme.semanticAccent) : theme)
        #endif
    }

    private func start() {
        if confirmationTitle != nil { isConfirming = true } else { action() }
    }

    #if os(iOS)
    private var confirmTitle: String {
        if case .verbatim(let text) = title { text } else { "" }
    }

    private var titleText: Text {
        switch title {
        case .verbatim(let text): Text(verbatim: text)
        case .localized(let key, let bundle): Text(key, bundle: bundle)
        }
    }
    #endif
}

/// Lays a pane's action buttons side by side on macOS; on iOS each button is
/// its own tappable row, so none of them shares a row with another control.
struct SettingsButtonRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        Group { content }
        #else
        HStack(spacing: BrevSpacing.sm) {
            content
            Spacer(minLength: 0)
        }
        #endif
    }
}

struct SettingsToggleRow: View {
    @Environment(\.brevTheme) private var theme
    let symbolName: String
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    var isEnabled = true
    /// Draws the account's badge in the symbol column on macOS.
    var account: BrevAccount?
    /// The symbol's colour on macOS when the row stands for a mailbox type.
    var category: BrevCategoryColor?
    /// Shows the explanation on iPhone and iPad too, for a switch the user
    /// should not turn on without having read it.
    var alwaysExplains = false

    var body: some View {
        #if os(iOS)
        // iOS Settings toggles carry only a title; the explanation is the
        // accessibility hint and the group footer. A disabled row keeps full
        // contrast by switching to the secondary text token, not by fading.
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(title)
                    .id(title)
                    .brevFont(.body)
                    .foregroundStyle((isEnabled ? theme.textPrimary : theme.textSecondary).color)
                if alwaysExplains {
                    Text(subtitle)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        // Read once, as the hint.
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityHint(subtitle)
        .tint(theme.accent.color)
        .disabled(!isEnabled)
        #else
        // A macOS switch hugs its label, so without the greedy frame each
        // row's switch landed just after its own text — every row at a
        // different x, and none lined up with the pickers beside them.
        Toggle(isOn: $isOn) {
            SettingsRowLabel(
                symbolName: symbolName, title: title, subtitle: subtitle, account: account, category: category
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .settingsSwitchStyle()
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
        .help(subtitle)
        .disabled(!isEnabled)
        #endif
    }

    #if os(macOS)
    static func usesHighContrastMonochromeSwitch(for theme: BrevTheme) -> Bool {
        theme.mode == .dark && theme.accent.relativeLuminance >= 0.65
    }
    #endif
}

extension View {
    /// The switch every Settings toggle draws, so a switch inside a list row
    /// looks like the ones in plain rows.
    func settingsSwitchStyle() -> some View {
        modifier(SettingsSwitchStyle())
    }
}

/// A switch without text, for a list row that draws its own title.
struct SettingsSwitch: View {
    /// What the switch turns on, for VoiceOver.
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { EmptyView() }
            .labelsHidden()
            .settingsSwitchStyle()
            .accessibilityLabel(label)
    }
}

/// Dark monochrome themes use a near-white accent that AppKit's native
/// NSSwitch clamps to a low-contrast mid-gray (~#9c9c9e) to keep its white
/// knob legible; those themes get a crisp high-contrast switch drawn from
/// theme tokens. Every other theme keeps the tinted native switch.
private struct SettingsSwitchStyle: ViewModifier {
    @Environment(\.brevTheme) private var theme

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(macOS)
        if SettingsToggleRow.usesHighContrastMonochromeSwitch(for: theme) {
            content.toggleStyle(SettingsHighContrastSwitchToggleStyle(theme: theme))
        } else {
            content.toggleStyle(.switch).tint(theme.accent.color)
        }
        #else
        content.toggleStyle(.switch).tint(theme.accent.color)
        #endif
    }
}

#if os(macOS)
/// High-contrast capsule switch for dark monochrome themes (`Brev Mono Dark`,
/// `Brev Mono Grey`) where native `NSSwitch` clamps near-white tints to muted
/// gray behind its white knob.
private struct SettingsHighContrastSwitchToggleStyle: ToggleStyle {
    let theme: BrevTheme
    @Environment(\.isEnabled) private var isEnabled

    private static let trackWidth: CGFloat = 38
    private static let trackHeight: CGFloat = 22
    private static let thumbSize: CGFloat = 18

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: BrevSpacing.md) {
            configuration.label
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? theme.accent.color : theme.bgTertiary.color)
                        .overlay {
                            if !configuration.isOn {
                                Capsule().strokeBorder(theme.controlBorder.color, lineWidth: 1)
                            }
                        }
                        .frame(width: Self.trackWidth, height: Self.trackHeight)

                    Circle()
                        .fill(configuration.isOn ? theme.bgPrimary.color : theme.textPrimary.color)
                        .frame(width: Self.thumbSize, height: Self.thumbSize)
                        .padding(2)
                }
                .contentShape(Capsule())
            }
            // The row's text stays readable when disabled; only the
            // control fades, as a native switch does.
            .brevPlainButtonStyle()
            .focusable(isEnabled)
            .onKeyPress(.space, phases: .down) { _ in
                guard isEnabled else { return .ignored }
                withAnimation(.easeInOut(duration: 0.15)) {
                    configuration.isOn.toggle()
                }
                return .handled
            }
            .disabled(!isEnabled)
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) {
                configuration.label
            }
            .disabled(!isEnabled)
        }
    }
}
#endif

struct SettingsPickerRow<Selection: Hashable, Content: View>: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let symbolName: String
    let title: String
    let subtitle: String
    @Binding var selection: Selection
    var selectionTitle: String?
    /// Draws the account's badge in the symbol column on macOS.
    var account: BrevAccount?
    /// Like `account`, for a row that stands for one mailbox.
    var mailbox: SettingsMailbox?
    @ViewBuilder let content: Content

    init(
        symbolName: String,
        title: String,
        subtitle: String,
        selection: Binding<Selection>,
        selectionTitle: String? = nil,
        account: BrevAccount? = nil,
        mailbox: SettingsMailbox? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.symbolName = symbolName
        self.title = title
        self.subtitle = subtitle
        _selection = selection
        self.selectionTitle = selectionTitle
        self.account = account
        self.mailbox = mailbox
        self.content = content()
    }

    var body: some View {
        #if os(iOS)
        // A native menu `Picker` row: the title leads and the current value
        // trails, wrapping under the title at accessibility sizes.
        Picker(selection: $selection) {
            content
        } label: {
            Text(title)
                .id(title)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
        }
        .pickerStyle(.menu)
        .tint(theme.textSecondary.color)
        .accessibilityHint(subtitle)
        #else
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(alignment: .center, spacing: BrevSpacing.md) {
                    // A long subtitle wraps beside the menu; measured on one
                    // line it would send the menu below the text.
                    label
                        .frame(
                            idealWidth: SettingsLayout.wrappingLabelWidth, maxWidth: .infinity, alignment: .leading
                        )
                    picker
                        .frame(width: SettingsLayout.trailingControlWidth, alignment: .trailing)
                }
            }
            stacked
        }
        #endif
    }

    private var label: some View {
        SettingsRowLabel(
            symbolName: symbolName, title: title, subtitle: subtitle, account: account, mailbox: mailbox
        )
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            label
            picker
                .settingsStackedControl(isMenu: true)
        }
    }

    @ViewBuilder
    private var picker: some View {
        if let selectionTitle {
            pickerContent.accessibilityValue(selectionTitle)
        } else {
            pickerContent
        }
    }

    private var pickerContent: some View {
        ZStack(alignment: .trailing) {
            Picker(title, selection: $selection) {
                content
            }
            .labelsHidden()
            #if os(macOS)
                .fixedSize()
            #endif
                .opacity(selectionTitle == nil ? 1 : 0.01)

            if let selectionTitle {
                HStack(spacing: BrevSpacing.xs) {
                    Text(selectionTitle)
                        .brevFont(.subheadline)
                    Image(systemName: "chevron.up.chevron.down")
                        .brevFont(.caption)
                }
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, BrevSpacing.sm)
                .padding(.vertical, BrevSpacing.xs)
                .settingsInlineSurface(cornerRadius: BrevRadius.sm)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

/// A row for choosing between a few short options that are all visible at once.
struct SettingsSegmentedRow<Selection: Hashable>: View {
    @Environment(\.brevTheme) private var theme
    let symbolName: String
    let title: String
    let subtitle: String
    @Binding var selection: Selection
    let segments: [BrevSegment<Selection>]
    var isEnabled = true
    /// Rows with the same width line up under each other on macOS.
    var controlWidth: CGFloat?

    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text(title)
                .id(title)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            control
        }
        .accessibilityHint(subtitle)
        .padding(.vertical, BrevSpacing.xxs)
        .disabled(!isEnabled)
        #else
        // Same trailing column as switches and popups when it fits; otherwise
        // the control drops under the title text, never under the symbol.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: BrevSpacing.md) {
                label
                Spacer(minLength: BrevSpacing.md)
                control.frame(width: controlWidth)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                label
                control
                    .frame(width: controlWidth)
                    .settingsStackedControl()
            }
        }
        .disabled(!isEnabled)
        #endif
    }

    private var label: some View {
        SettingsRowLabel(symbolName: symbolName, title: title, subtitle: subtitle)
    }

    private var control: some View {
        BrevSegmentedControl(title, selection: $selection, segments: segments, expands: controlWidth != nil)
    }
}

/// A note under the rows it explains: a tinted symbol and small text on the
/// row grid. It has no surface of its own, which would be a card in a card.
struct SettingsInfoCallout: View {
    @Environment(\.brevTheme) private var theme
    let symbolName: String
    let message: String
    let tone: SettingsCalloutTone

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
            SettingsSymbol(symbolName: symbolName, color: theme[keyPath: tone.symbolColor])
            Text(message)
                .brevFont(.caption, desktopSize: 12)
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var textColor: Color {
        #if os(macOS)
        (tone == .warning ? theme.textPrimary : theme.textSecondary).color
        #else
        theme.textSecondary.color
        #endif
    }
}

struct SettingsRowLabel: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let symbolName: String
    let title: String
    let subtitle: String
    /// Draws the account's badge instead of the symbol on macOS.
    var account: BrevAccount?
    /// Like `account`, for a row that stands for one mailbox.
    var mailbox: SettingsMailbox?
    /// The symbol's colour on macOS when the row stands for a mailbox type.
    /// Every other row symbol stays neutral.
    var category: BrevCategoryColor?

    var body: some View {
        HStack(alignment: account == nil && mailbox == nil ? .firstTextBaseline : .center,
               spacing: SettingsLayout.symbolSpacing) {
            leading
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(title)
                    .id(title)
                    .brevFont(.body, desktopSize: 14)
                #if os(macOS)
                    .fontWeight(.medium)
                #endif
                    .foregroundStyle(titleColor)
                    .fixedSize(horizontal: false, vertical: true)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var leading: some View {
        #if os(macOS)
        if let mailbox {
            SettingsAccountBadge(mailbox: mailbox, diameter: SettingsLayout.symbolWidth)
        } else if let account {
            SettingsAccountBadge(account: account, diameter: SettingsLayout.symbolWidth)
        } else {
            SettingsSymbol(symbolName: symbolName, color: category.map { theme.categoryColor($0) })
        }
        #else
        SettingsSymbol(symbolName: symbolName)
        #endif
    }

    /// A disabled row stays readable: the title steps down one text role and
    /// the control fades, instead of the whole row fading together.
    private var titleColor: Color {
        #if os(macOS)
        (isEnabled ? theme.textPrimary : theme.textSecondary).color
        #else
        theme.textPrimary.color
        #endif
    }
}

/// An account's coloured initial, the same badge as the account cards in the
/// mail window's sidebar (#405).
struct SettingsAccountBadge: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.settingsAccountSources) private var orderedSourceIDs
    private let label: String
    private let accountID: BrevAccount.ID
    private let sourceID: MailSourceID?
    private let diameter: CGFloat

    /// The badge of an account, in the colour of its first mailbox.
    init(account: BrevAccount, diameter: CGFloat = 22) {
        label = SidebarAccountCardPresentation.shortLabel(title: account.displayName, email: account.emailAddress)
        accountID = account.id
        sourceID = nil
        self.diameter = diameter
    }

    /// The badge of one mailbox, which the sidebar lists as an account.
    init(mailbox: SettingsMailbox, diameter: CGFloat = 22) {
        label = SidebarAccountCardPresentation.shortLabel(
            title: mailbox.mailbox.displayName,
            email: mailbox.mailbox.email
        )
        accountID = mailbox.account.id
        sourceID = mailbox.id
        self.diameter = diameter
    }

    var body: some View {
        Text(verbatim: String(label.prefix(1)).uppercased())
            .font(.system(size: diameter / 2, weight: .bold))
            .foregroundStyle(theme.bgPrimary.color)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(theme.categoryColor(category).color))
            .accessibilityHidden(true)
    }

    private var category: BrevCategoryColor {
        SettingsAccountColorPolicy.category(
            accountID: accountID,
            sourceID: sourceID,
            orderedSourceIDs: orderedSourceIDs
        )
    }
}

/// Which colour an account has in Settings: the one its mailbox has in the
/// mail window's sidebar, where a lone account is blue.
enum SettingsAccountColorPolicy {
    static func category(
        accountID: BrevAccount.ID,
        sourceID: MailSourceID? = nil,
        orderedSourceIDs: [MailSourceID]
    ) -> BrevCategoryColor {
        guard let sourceID = sourceID ?? orderedSourceIDs.first(where: { $0.accountID == accountID }) else {
            return .blue
        }
        return MailIdentityColorPolicy.sourceCategory(sourceID: sourceID, orderedSourceIDs: orderedSourceIDs) ?? .blue
    }
}

private struct SettingsAccountSourcesKey: EnvironmentKey {
    static let defaultValue: [MailSourceID] = []
}

extension EnvironmentValues {
    /// Mailbox sources in the order the mail window's sidebar lists them.
    var settingsAccountSources: [MailSourceID] {
        get { self[SettingsAccountSourcesKey.self] }
        set { self[SettingsAccountSourcesKey.self] = newValue }
    }
}

/// A row that shows or hides the rows below it: symbol, title and a trailing
/// chevron on the shared grid. A stock `DisclosureGroup` puts its chevron in
/// the symbol column and its title in the small control size.
struct SettingsDisclosureRow: View {
    @Environment(\.brevTheme) private var theme
    /// Left out in a dialog, where the fields around it have none.
    var symbolName: String?
    let title: String
    var count: Int?
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.snappy) { isExpanded.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
                if let symbolName { SettingsSymbol(symbolName: symbolName) }
                Text(title)
                    .id(title)
                    .brevFont(.body, desktopSize: 14)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: BrevSpacing.md)
                if let count {
                    Text(verbatim: "\(count)")
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                }
                Image(systemName: "chevron.right")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded
            ? String(localized: "Expanded", bundle: .module)
            : String(localized: "Collapsed", bundle: .module))
    }
}

/// One of several choices: a mark for the one in use, its name, and what else
/// can be done with it at the trailing end.
struct SettingsChoiceRow<Accessory: View>: View {
    @Environment(\.brevTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var markWidth = SettingsLayout.symbolWidth
    let title: String
    var detail = ""
    /// The detail says what the user has to do before the choice works.
    var needsAttention = false
    let isSelected: Bool
    var canSelect = true
    let select: () -> Void
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: BrevSpacing.sm) {
            Button(action: select) {
                HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle((isSelected ? theme.semanticAccent : theme.textTertiary).color)
                        .frame(width: markWidth)
                    VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                        Text(verbatim: title)
                            .brevFont(.body, desktopSize: 14)
                        #if os(macOS)
                            .fontWeight(.medium)
                        #endif
                            .foregroundStyle((canSelect ? theme.textPrimary : theme.textSecondary).color)
                        if !detail.isEmpty {
                            Text(verbatim: detail)
                                .settingsListDetail()
                                .foregroundStyle((needsAttention ? theme.warning : theme.textSecondary).color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSelect)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            accessory
        }
    }
}

/// A row that tells something, such as a size or a version, with the value at
/// the trailing end where the other rows have their control.
struct SettingsValueRow<Accessory: View>: View {
    @Environment(\.brevTheme) private var theme
    let symbolName: String
    let title: String
    var subtitle = ""
    let value: String
    /// What can be done with it, after the value.
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            SettingsRowLabel(symbolName: symbolName, title: title, subtitle: subtitle)
            Spacer(minLength: BrevSpacing.sm)
            Text(verbatim: value)
                .brevFont(.body, desktopSize: 13)
                .foregroundStyle(theme.textSecondary.color)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            accessory
        }
    }
}

extension SettingsValueRow where Accessory == EmptyView {
    /// A row with a value and nothing to do about it.
    init(symbolName: String, title: String, subtitle: String = "", value: String) {
        self.init(symbolName: symbolName, title: title, subtitle: subtitle, value: value) { EmptyView() }
    }
}

/// A row that opens a page or dialog, with what it holds at the trailing end.
struct SettingsPageRow: View {
    @Environment(\.brevTheme) private var theme
    let symbolName: String
    let title: String
    var value: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                SettingsRowLabel(symbolName: symbolName, title: title, subtitle: "")
                Spacer(minLength: BrevSpacing.sm)
                if let value {
                    Text(verbatim: value)
                        .brevFont(.body, desktopSize: 13)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Image(systemName: "chevron.forward")
                #if os(iOS)
                    .font(.footnote.weight(.semibold))
                #else
                    .brevFont(.caption)
                #endif
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// A row that opens a web page, marked with an arrow so nobody is surprised to land in the browser.
struct SettingsLinkRow: View {
    @Environment(\.brevTheme) private var theme
    let symbolName: String
    let title: String
    var subtitle = ""
    let destination: URL

    var body: some View {
        Link(destination: destination) {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                SettingsRowLabel(symbolName: symbolName, title: title, subtitle: subtitle)
                Spacer(minLength: BrevSpacing.sm)
                Image(systemName: "arrow.up.right")
                #if os(iOS)
                    .font(.footnote.weight(.semibold))
                #else
                    .brevFont(.caption)
                #endif
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// Deletes one row of a list: a flat trash icon on macOS, so ten rows are not
/// ten filled buttons, and the iOS row action elsewhere.
struct SettingsDeleteButton: View {
    /// The visible title on iOS.
    var title = String(localized: "Delete", bundle: .module)
    /// What is deleted, for VoiceOver and the macOS tooltip.
    let label: String
    /// Question asked first, for a deletion that is slow or impossible to undo.
    var confirmationTitle: String?
    let action: () -> Void
    #if os(macOS)
    @State private var isConfirming = false
    #endif

    var body: some View {
        #if os(iOS)
        SettingsButton(title, style: .destructive, confirmationTitle: confirmationTitle, action: action)
            .accessibilityLabel(label)
        #else
        SettingsIconButton(systemName: "trash", label: label, isDestructive: true) {
            if confirmationTitle != nil { isConfirming = true } else { action() }
        }
        .settingsConfirmation(confirmationTitle, confirm: title, isPresented: $isConfirming, action: action)
        #endif
    }
}

#if os(macOS)
/// Settings and the mail inspector share the same pane-switching control.
typealias SettingsChipPicker<Option: Identifiable & Equatable> = BrevSegmentedTabs<Option>
#endif

/// Deletes, moves or refreshes one row of a list: the flat icon button with a
/// comfortable target and a hover fill on macOS (#405).
struct SettingsIconButton: View {
    let systemName: String
    /// What the button does, naming the row when a list repeats it.
    let label: String
    var isDestructive = false
    let action: () -> Void

    var body: some View {
        BrevIconButton(
            systemName: systemName,
            verbatimLabel: label,
            macHitSize: 24,
            isDestructive: isDestructive,
            action: action
        )
    }
}

/// Fixed-width symbol column. Glyph widths vary ("Aa", "Abc", "a.magnify"),
/// so a minimum width let wide symbols push their titles off the shared edge.
struct SettingsSymbol: View {
    @Environment(\.brevTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var width = SettingsLayout.symbolWidth
    let symbolName: String
    var color: BrevColor?

    var body: some View {
        // Wide glyphs (Abc, signature) step down a scale to stay inside the
        // column instead of overlapping the title.
        ViewThatFits(in: .horizontal) {
            glyph.imageScale(.medium)
            glyph.imageScale(.small)
        }
        .frame(width: width, alignment: .center)
        // Decoration: the row's title says what it is.
        .accessibilityHidden(true)
    }

    private var glyph: some View {
        Image(systemName: symbolName)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle((color ?? theme.textSecondary).color)
    }
}

extension View {
    /// Asks `question` before `action` runs; does nothing without a question.
    /// - Parameter message: What is lost and what is not, when the question alone does not say it.
    func settingsConfirmation(
        _ question: String?,
        message: String? = nil,
        confirm: String,
        isPresented: Binding<Bool>,
        action: @escaping () -> Void
    ) -> some View {
        confirmationDialog(question ?? "", isPresented: isPresented, titleVisibility: .visible) {
            Button(confirm, role: .destructive, action: action)
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            if let message { Text(verbatim: message) }
        }
    }

    /// Puts a status line among the rows of a settings group.
    func settingsStatusPlacement() -> some View {
        #if os(iOS)
        brevInlineStatusPlacement(.row)
        #else
        brevInlineStatusPlacement(.form)
        #endif
    }

    /// Puts a list row's symbol in the shared symbol column on macOS.
    @ViewBuilder
    func settingsListSymbol() -> some View {
        #if os(iOS)
        self
        #else
        frame(width: SettingsLayout.symbolWidth)
            .accessibilityHidden(true)
        #endif
    }

    /// The title of a list row: the size of every other settings row on macOS.
    func settingsListTitle() -> some View {
        #if os(iOS)
        brevFont(.subheadline)
        #else
        brevFont(.body, desktopSize: 14)
        #endif
    }

    /// The second line of a list row: the size of every other subtitle on macOS.
    func settingsListDetail() -> some View {
        #if os(iOS)
        brevFont(.caption)
        #else
        brevFont(.callout)
        #endif
    }

    /// Indents a control stacked below a row label to the label's text edge.
    /// - Parameter isMenu: Offsets the iOS menu button's internal label padding.
    func settingsStackedControl(isMenu: Bool = false) -> some View {
        modifier(SettingsStackedControl(isMenu: isMenu))
    }
}

private struct SettingsStackedControl: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var symbolWidth = SettingsLayout.symbolWidth
    let isMenu: Bool

    func body(content: Content) -> some View {
        content
            .padding(
                .leading,
                symbolWidth + SettingsLayout.symbolSpacing - (isMenu ? SettingsLayout.stackedMenuButtonInset : 0)
            )
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// The rounded inset surface every Settings group draws its rows on.
    /// iOS rows already sit on the `Form`'s grouped surface, so nothing is added.
    @ViewBuilder
    func settingsGroupedSurface() -> some View {
        #if os(iOS)
        self
        #else
        padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .brevQuietSurface(cornerRadius: BrevRadius.lg)
        #endif
    }

    /// A tile for one item nested inside a group, such as a rule or a template.
    /// macOS gives it the faint fill of the sidebar's account cards and no
    /// outline, so it does not read as a card in a card; on iOS the enclosing
    /// `Form` row is already the surface.
    @ViewBuilder
    func settingsInlineSurface(cornerRadius: CGFloat = BrevRadius.md) -> some View {
        #if os(iOS)
        self
        #else
        modifier(SettingsInlineSurface(cornerRadius: cornerRadius))
        #endif
    }

    /// The box around a multi-line text editor, so every editable text area
    /// in Settings shows where to type.
    @ViewBuilder
    func settingsEditorSurface() -> some View {
        #if os(iOS)
        self
        #else
        modifier(SettingsEditorSurface())
        #endif
    }
}

#if os(macOS)
private struct SettingsInlineSurface: ViewModifier {
    @Environment(\.brevTheme) private var theme
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(theme.textPrimary.color.opacity(0.04))
        )
    }
}

private struct SettingsEditorSurface: ViewModifier {
    @Environment(\.brevTheme) private var theme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .padding(BrevSpacing.sm)
            .background(theme.bgPrimary.color)
            .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .strokeBorder(theme.controlBorder.color, lineWidth: 1)
            }
    }
}
#endif
