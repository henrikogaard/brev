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

/// One grid for every Settings page: the title, the group headings and the row
/// text share a left edge, and controls end on the same right edge. On the Mac
/// only accounts, mailboxes and folders have a badge or symbol before the text.
enum SettingsLayout {
    static let pageTitleSize: CGFloat = 24
    static let groupTitleSize: CGFloat = 14
    static let rowTitleSize: CGFloat = 13
    /// Space between a Mac row and the edge of its card.
    static let rowInset: CGFloat = 14
    static let symbolWidth: CGFloat = 24
    static let symbolSpacing: CGFloat = BrevSpacing.sm
    static let symbolColumn: CGFloat = symbolWidth + symbolSpacing
    /// Width of a slider at the end of a row. Menus and switches take their own width.
    static let trailingControlWidth: CGFloat = 240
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

    /// Space above and below what a Mac row contains.
    static func rowPadding(_ density: MailboxListDensity) -> CGFloat {
        density.desktopSpacing(BrevSpacing.sm)
    }

    /// The least height of what a Mac row contains, so a row with only text is
    /// as tall as the one with a menu or a button.
    static func rowContentHeight(_ density: MailboxListDensity) -> CGFloat {
        switch density {
        case .compact: 24
        case .comfortable: 28
        case .spacious: 32
        }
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

/// A button that deletes or resets something: red among the rows on iPhone and
/// iPad, plain on the Mac, where the question it opens carries the colour.
var settingsDestructiveStyle: BrevButtonStyle {
    #if os(iOS)
    .destructive
    #else
    .secondary
    #endif
}

/// Text below a group on iPhone and iPad, where a switch shows only its title.
/// On the Mac each row explains itself.
func settingsPhoneNote(_ text: @autoclosure () -> String) -> String {
    settingsText(mac: "", phone: text())
}

/// A group of settings rows. macOS draws a small heading above one rounded
/// card, a hairline between the rows and the explanation below, like System
/// Settings. iOS renders a native `Section` inside the pane's `Form`, with the
/// subtitle as footer.
///
/// Attach sheets, dialogs and alerts to one row or to the `SectionScaffold`,
/// never to a group or a stack of groups or rows. On iOS those have no view of
/// their own, so every row would present the sheet, and that closes Settings.
struct SettingsGroup<Content: View>: View {
    @Environment(\.brevTheme) private var theme
    let title: String
    let note: String
    let subtitle: String
    let content: Content

    /// - Parameters:
    ///   - title: The heading. Leave it out for the first group of a page, whose title says enough.
    ///   - note: A few words at the end of the heading on the Mac.
    ///   - subtitle: One short sentence below the rows, only when the rows need it.
    init(title: String = "", note: String = "", subtitle: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.subtitle = subtitle
        self.content = content()
    }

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
            if !title.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                    Text(title)
                        .id(title)
                        .brevFont(.headline, desktopSize: SettingsLayout.groupTitleSize)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    if !note.isEmpty {
                        Spacer(minLength: 0)
                        Text(verbatim: note)
                            .brevFont(.callout)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .padding(.horizontal, BrevSpacing.xxs)
            }
            SettingsCard { content }
            if !subtitle.isEmpty {
                SettingsFootnote(subtitle)
            }
        }
        #endif
    }
}

/// Small text below the card or page it explains.
struct SettingsFootnote: View {
    @Environment(\.brevTheme) private var theme
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        #if os(iOS)
        Section {} footer: {
            Text(verbatim: text)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
        }
        #else
        Text(verbatim: text)
            .brevFont(.callout)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, BrevSpacing.xxs)
        #endif
    }
}

#if os(macOS)
/// The rounded surface of a group. Each view inside it is a row: rows get one
/// height and inset and a hairline between them.
struct SettingsCard<Content: View>: View {
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var densityRaw = MailboxListDensity.platformDefault.rawValue
    @ViewBuilder let content: Content

    private var density: MailboxListDensity { MailboxListDensity(rawValue: densityRaw) ?? .comfortable }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if #available(macOS 15, *) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { BrevDivider() }
                        row
                            .frame(
                                maxWidth: .infinity,
                                minHeight: SettingsLayout.rowContentHeight(density),
                                alignment: .leading
                            )
                            .padding(.vertical, SettingsLayout.rowPadding(density))
                            .padding(.horizontal, SettingsLayout.rowInset)
                    }
                }
            } else {
                // macOS 14 cannot take the rows apart, so they are only spaced.
                VStack(alignment: .leading, spacing: density.desktopSpacing(BrevSpacing.md)) { content }
                    .padding(.vertical, density.desktopSpacing(BrevSpacing.md))
                    .padding(.horizontal, SettingsLayout.rowInset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .brevQuietSurface(cornerRadius: BrevRadius.lg)
    }
}
#endif

/// Stacks the groups of a pane. macOS spaces them in a `VStack`; on iOS the
/// stack disappears so every `SettingsGroup` becomes a `Section` of the
/// enclosing `Form` (a real `VStack` would collapse them into one row).
struct SettingsGroupStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        Group { content }
        #else
        VStack(alignment: .leading, spacing: 22) { content }
        #endif
    }
}

/// The rows of an editable list, such as rules, templates and VIP senders. Put
/// it straight in a `SettingsGroup`, which makes every element a row of its own.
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
        ForEach(elements, id: id) { orderedRow($0) }
        #endif
    }

    #if os(macOS)
    @ViewBuilder
    private func orderedRow(_ element: Element) -> some View {
        let content = row(element).environment(\.settingsRowMoves, moves(of: element))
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
            .settingsRowFill(theme.selection.color.opacity(isTargeted ? 1 : 0))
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
    /// Question asked before a destructive action runs. The title gets an ellipsis by itself.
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
                BrevButton(
                    verbatim: confirmationTitle == nil ? text : text.askingFirst,
                    systemImage: systemImage, style: style, size: size, action: start
                )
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
        case .verbatim(let text): Text(verbatim: confirmationTitle == nil ? text : text.askingFirst)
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
        HStack(spacing: BrevSpacing.sm) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }
}

struct SettingsToggleRow: View {
    @Environment(\.brevTheme) private var theme
    /// The symbol macOS draws in `category`'s colour, for a row that stands for a mailbox type.
    var symbolName = ""
    let title: String
    var subtitle = ""
    @Binding var isOn: Bool
    var isEnabled = true
    /// Draws the account's badge on macOS.
    var account: BrevAccount?
    var category: BrevCategoryColor?

    var body: some View {
        #if os(iOS)
        // iOS Settings toggles carry only a title; the explanation is the
        // accessibility hint and the group footer. A disabled row keeps full
        // contrast by switching to the secondary text token, not by fading.
        Toggle(isOn: $isOn) {
            Text(title)
                .id(title)
                .brevFont(.body)
                .foregroundStyle((isEnabled ? theme.textPrimary : theme.textSecondary).color)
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
    let title: String
    let subtitle: String
    @Binding var selection: Selection
    var selectionTitle: String?
    /// Draws the account's badge on macOS.
    var account: BrevAccount?
    /// Like `account`, for a row that stands for one mailbox.
    var mailbox: SettingsMailbox?
    @ViewBuilder let content: Content

    init(
        title: String,
        subtitle: String = "",
        selection: Binding<Selection>,
        selectionTitle: String? = nil,
        account: BrevAccount? = nil,
        mailbox: SettingsMailbox? = nil,
        @ViewBuilder content: () -> Content
    ) {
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
                }
            }
            stacked
        }
        #endif
    }

    private var label: some View {
        SettingsRowLabel(title: title, subtitle: subtitle, account: account, mailbox: mailbox)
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

struct SettingsSegmentedRow<Selection: Hashable, Content: View>: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    var subtitle = ""
    @Binding var selection: Selection
    var isEnabled = true
    var controlWidth: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        // Title above a full-width segmented control; accessibility sizes use
        // a menu so segment labels never clip.
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text(title)
                .id(title)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            if dynamicTypeSize.isAccessibilitySize {
                picker.pickerStyle(.menu).tint(theme.textSecondary.color)
            } else {
                picker.pickerStyle(.segmented)
            }
        }
        .accessibilityHint(subtitle)
        .padding(.vertical, BrevSpacing.xxs)
        #else
        if let controlWidth {
            HStack(alignment: .center, spacing: BrevSpacing.md) {
                label
                    .frame(maxWidth: .infinity, alignment: .leading)
                picker.pickerStyle(.segmented)
                    .frame(maxWidth: .infinity)
                    .frame(width: controlWidth, alignment: .trailing)
            }
            .disabled(!isEnabled)
        } else {
            // Same trailing column as switches and popups when it fits; otherwise
            // the control drops under the title text, never under the symbol.
            ViewThatFits(in: .horizontal) {
                if !dynamicTypeSize.isAccessibilitySize {
                    HStack(alignment: .center, spacing: BrevSpacing.md) {
                        label
                        Spacer(minLength: BrevSpacing.md)
                        picker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        label
                        picker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                            .settingsStackedControl()
                    }
                }
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    label
                    picker.pickerStyle(.menu)
                        .settingsStackedControl(isMenu: true)
                }
            }
            .disabled(!isEnabled)
        }
        #endif
    }

    private var label: some View {
        SettingsRowLabel(title: title, subtitle: subtitle)
    }

    private var picker: some View {
        Picker(title, selection: $selection) { content }
            .labelsHidden()
            .disabled(!isEnabled)
    }
}

#if os(macOS)
struct SettingsSegment<Value: Hashable> {
    let title: String
    let value: Value
}

struct SettingsEqualWidthSegmentedRow<Selection: Hashable>: View {
    let title: String
    var subtitle = ""
    @Binding var selection: Selection
    let segments: [SettingsSegment<Selection>]
    let controlWidth: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: BrevSpacing.md) {
            SettingsRowLabel(title: title, subtitle: subtitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            SettingsEqualWidthSegmentedControl(
                selection: $selection,
                segments: segments,
                segmentWidth: controlWidth / CGFloat(max(segments.count, 1))
            )
            .frame(width: controlWidth)
            .accessibilityLabel(title)
        }
    }
}

struct SettingsEqualWidthSegmentedControl<Selection: Hashable>: NSViewRepresentable {
    @Environment(\.brevTheme) private var theme

    @Binding var selection: Selection
    let segments: [SettingsSegment<Selection>]
    let segmentWidth: CGFloat

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: segments.map(\.title),
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.selectionDidChange(_:))
        )
        control.segmentDistribution = .fillEqually
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        if control.segmentCount != segments.count {
            control.segmentCount = segments.count
        }
        for (index, segment) in segments.enumerated() {
            control.setLabel(segment.title, forSegment: index)
            control.setWidth(segmentWidth, forSegment: index)
        }
        control.segmentDistribution = .fillEqually
        control.selectedSegment = segments.firstIndex { $0.value == selection } ?? -1
        control.selectedSegmentBezelColor = NSColor(theme.accent.color)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject {
        var parent: SettingsEqualWidthSegmentedControl

        init(parent: SettingsEqualWidthSegmentedControl) {
            self.parent = parent
        }

        @objc
        func selectionDidChange(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard parent.segments.indices.contains(index) else { return }
            parent.selection = parent.segments[index].value
        }
    }
}
#endif

/// A note under the rows it explains, on their left edge. It has no surface of
/// its own, which would be a card in a card. On the Mac only a warning has a
/// symbol, so the one note that needs attention stands out.
struct SettingsInfoCallout: View {
    @Environment(\.brevTheme) private var theme
    let symbolName: String
    let message: String
    let tone: SettingsCalloutTone

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
            if showsSymbol {
                SettingsSymbol(symbolName: symbolName, color: theme[keyPath: tone.symbolColor])
            }
            Text(message)
                .brevFont(.caption, desktopSize: 12)
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var showsSymbol: Bool {
        #if os(macOS)
        tone == .warning
        #else
        true
        #endif
    }

    private var textColor: Color {
        #if os(macOS)
        (tone == .warning ? theme.textPrimary : theme.textSecondary).color
        #else
        theme.textSecondary.color
        #endif
    }
}

/// The text of a row, after the badge of the account, mailbox or folder it
/// stands for. iPhone and iPad also draw the row's symbol.
struct SettingsRowLabel: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    var symbolName = ""
    let title: String
    var subtitle = ""
    /// Draws the account's badge on macOS.
    var account: BrevAccount?
    /// Like `account`, for a row that stands for one mailbox.
    var mailbox: SettingsMailbox?
    /// Draws the symbol in this colour on macOS, when the row stands for a mailbox type.
    var category: BrevCategoryColor?

    var body: some View {
        HStack(spacing: SettingsLayout.symbolSpacing) {
            leading
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(title)
                    .id(title)
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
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
        } else if let category {
            SettingsSymbol(symbolName: symbolName, color: theme.categoryColor(category))
        }
        #else
        if !symbolName.isEmpty {
            SettingsSymbol(symbolName: symbolName)
        }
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

/// A row with a fixed value, such as the account type or the room something takes.
struct SettingsValueRow<Accessory: View>: View {
    @Environment(\.brevTheme) private var theme
    let title: String
    var subtitle = ""
    let value: String
    /// What can be done with it, after the value.
    @ViewBuilder let accessory: Accessory

    var body: some View {
        LabeledContent {
            HStack(spacing: BrevSpacing.sm) {
                Text(verbatim: value)
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle(theme.textSecondary.color)
                    .monospacedDigit()
                    .textSelection(.enabled)
                accessory
            }
        } label: {
            SettingsRowLabel(title: title, subtitle: subtitle)
        }
        #if os(macOS)
        .labeledContentStyle(SettingsValueRowStyle())
        #endif
    }
}

#if os(macOS)
/// Puts the value at the end of the row, where the other rows have their switch or menu.
private struct SettingsValueRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: BrevSpacing.md) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            configuration.content
        }
    }
}
#endif

extension SettingsValueRow where Accessory == EmptyView {
    /// A row with a value and nothing to do about it.
    init(title: String, subtitle: String = "", value: String) {
        self.init(title: title, subtitle: subtitle, value: value) { EmptyView() }
    }
}

/// A row that opens a web page, marked with an arrow so nobody is surprised to land in the browser.
struct SettingsLinkRow: View {
    @Environment(\.brevTheme) private var theme
    let title: String
    var subtitle = ""
    let destination: URL

    var body: some View {
        Link(destination: destination) {
            HStack(spacing: BrevSpacing.sm) {
                SettingsRowLabel(title: title, subtitle: subtitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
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

/// A row that shows or hides the rows below it: a title and a trailing chevron
/// on the shared grid. A stock `DisclosureGroup` indents its title and draws it
/// in the small control size.
struct SettingsDisclosureRow: View {
    @Environment(\.brevTheme) private var theme
    var symbolName = ""
    let title: String
    var count: Int?
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.snappy) { isExpanded.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
                #if os(iOS)
                if !symbolName.isEmpty { SettingsSymbol(symbolName: symbolName) }
                #endif
                Text(title)
                    .id(title)
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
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
                            .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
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

/// Says what a page is waiting for.
struct SettingsProgressRow: View {
    @Environment(\.brevTheme) private var theme
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            ProgressView().controlSize(.small)
            Text(verbatim: text)
                .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                .foregroundStyle(theme.textSecondary.color)
        }
    }
}

/// Chooses the account a page is about. There is nothing to choose with one account.
struct SettingsAccountPickerGroup: View {
    let accounts: [BrevAccount]
    @Binding var selection: BrevAccount.ID?

    /// The account a page starts with: the one asked for while it exists, otherwise the first.
    static func initialSelection(_ requested: BrevAccount.ID?, among accounts: [BrevAccount]) -> BrevAccount.ID? {
        accounts.contains { $0.id == requested } ? requested : accounts.first?.id
    }

    var body: some View {
        if accounts.count > 1 {
            SettingsGroup {
                SettingsPickerRow(
                    title: String(localized: "Account", bundle: .module),
                    selection: $selection,
                    account: accounts.first { $0.id == selection }
                ) {
                    ForEach(accounts) { account in
                        Text(verbatim: AccountsSectionPresentation.title(for: account)).tag(Optional(account.id))
                    }
                }
            }
        }
    }
}

/// What a list says while it has nothing in it.
struct SettingsEmptyRow: View {
    @Environment(\.brevTheme) private var theme
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(verbatim: text)
            .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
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

    /// Puts a status line among the rows of a group, whose card is its surface.
    func settingsStatusPlacement() -> some View {
        brevInlineStatusPlacement(.row)
    }

    #if os(macOS)
    /// Fills a row up to the edges of its card, for the pointer and for what is dropped on it.
    func settingsRowFill(_ color: Color) -> some View {
        modifier(SettingsRowFill(color: color))
    }
    #endif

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
        brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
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

    /// Lines a control stacked below a row label up with the label's text.
    /// - Parameter isMenu: Offsets the iOS menu button's internal label padding.
    func settingsStackedControl(isMenu: Bool = false) -> some View {
        modifier(SettingsStackedControl(isMenu: isMenu))
    }
}

#if os(macOS)
private struct SettingsRowFill: ViewModifier {
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var densityRaw = MailboxListDensity.platformDefault.rawValue
    let color: Color

    func body(content: Content) -> some View {
        content.background {
            color
                .padding(.vertical, -SettingsLayout.rowPadding(MailboxListDensity(rawValue: densityRaw) ?? .comfortable))
                .padding(.horizontal, -SettingsLayout.rowInset)
        }
    }
}
#endif

private struct SettingsStackedControl: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var symbolWidth = SettingsLayout.symbolWidth
    let isMenu: Bool

    func body(content: Content) -> some View {
        content
        #if os(iOS)
        .padding(
            .leading,
            symbolWidth + SettingsLayout.symbolSpacing - (isMenu ? SettingsLayout.stackedMenuButtonInset : 0)
        )
        #endif
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// The rounded surface of a group, for content that is not a stack of rows.
    /// iOS rows already sit on the `Form`'s grouped surface, so nothing is added.
    @ViewBuilder
    func settingsGroupedSurface() -> some View {
        #if os(iOS)
        self
        #else
        padding(.horizontal, SettingsLayout.rowInset)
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
