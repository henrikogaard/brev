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
import BrevDesign
import BrevThemes
import SwiftUI

/// A square with an assistant's initials. Brev draws no logos, which belong to their owners.
struct AIAssistantTile: View {
    @Environment(\.brevTheme) private var theme
    let name: String
    /// Drawn instead of the initials.
    var systemImage: String?

    var body: some View {
        Group {
            if let systemImage {
                Image(systemName: systemImage)
            } else {
                Text(verbatim: Self.monogram(for: name))
            }
        }
        .font(.system(size: Self.side * 0.4, weight: .bold))
        .foregroundStyle(theme.textPrimary.color)
        .frame(width: Self.side, height: Self.side)
        .background(theme.bgTertiary.color, in: RoundedRectangle(cornerRadius: Self.side / 4, style: .continuous))
        .accessibilityHidden(true)
        .settingsBadgeSeparator()
    }

    private static let side: CGFloat = {
        #if os(iOS)
        36
        #else
        28
        #endif
    }()

    /// The first two capital letters, as in OpenCode, or the first letter of a name without any.
    static func monogram(for name: String) -> String {
        let capitals = String(name.filter(\.isUppercase).prefix(2))
        return capitals.isEmpty ? name.prefix(1).uppercased() : capitals
    }
}

/// One assistant in the list on the AI page: what it is, whether it is in use and the one thing to do about it.
struct AIAssistantRow: View {
    /// Something else that can be done with it, in the row's menu.
    struct Action: Identifiable {
        let title: String
        var isDestructive = false
        let perform: () -> Void

        var id: String { title }
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let entry: AIAssistantsModel.Entry
    let isInUse: Bool
    /// Brev is starting it or connecting to it.
    let isBusy: Bool
    /// Why it could not be used.
    let problem: String?
    var signInCommand: String?
    var actions: [Action] = []
    let choose: () -> Void

    var body: some View {
        #if os(iOS)
        HStack(spacing: BrevSpacing.md) {
            Button { if actionTitle != nil { choose() } } label: {
                HStack(spacing: BrevSpacing.md) {
                    label
                    Spacer(minLength: 0)
                    trailing
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(AIAssistantRowStyle())
            // The one in use has nothing to press, but isn't turned off for it.
            .disabled(isBusy || (actionTitle == nil && !isInUse))
            .accessibilityAddTraits(isInUse ? .isSelected : [])
            menu
        }
        #else
        HStack(spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.md) {
                SettingsRadioMark(isOn: isInUse)
                label
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            // The button does the same for the keyboard and VoiceOver.
            .onTapGesture { if actionTitle != nil, !isBusy { choose() } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isInUse ? .isSelected : [])
            if let signInCommand {
                VStack(alignment: .trailing, spacing: BrevSpacing.xs) {
                    SettingsButton(String(localized: "Copy Command and Open Terminal", bundle: .module)) {
                        // Only the user can paste and run this. No shell, arguments, or agent-supplied text.
                        NSPasteboard.general.clearContents()
                        guard NSPasteboard.general.setString(signInCommand, forType: .string) else { return }
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                    }
                    trailing
                }
            } else {
                trailing
            }
            menu
        }
        #endif
    }

    /// The one thing to do about it, or `nil` when there is nothing to do.
    private var actionTitle: String? {
        if problem != nil { return String(localized: "Try Again", bundle: .module) }
        switch entry.state {
        case .ready where isInUse: return nil
        case .ready where entry.id == .off: return String(localized: "turnOff.action", defaultValue: "Turn Off", bundle: .module)
        case .ready: return String(localized: "Use", bundle: .module)
        case .needsConnector: return String(localized: "Set Up…", bundle: .module)
        case .needsNode: return String(localized: "Get Node.js", bundle: .module)
        case .needsConnection: return String(localized: "Connect", bundle: .module)
        case .unavailable: return nil
        }
    }

    private var label: some View {
        HStack(spacing: BrevSpacing.md) {
            if !dynamicTypeSize.isAccessibilitySize {
                AIAssistantTile(name: entry.name, systemImage: entry.id == .off ? "nosign" : nil)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: entry.name)
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle((entry.state == .unavailable ? theme.textSecondary : theme.textPrimary).color)
                Text(verbatim: problem ?? entry.status)
                    .brevFont(.callout)
                    .foregroundStyle(statusColor)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusColor: Color {
        switch problem == nil ? entry.tone : .attention {
        case .plain: theme.textSecondary.color
        case .good: theme.success.color
        case .attention: theme.warning.color
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if isBusy {
            HStack(spacing: BrevSpacing.xs) {
                ProgressView().controlSize(.small)
                Text("Starting…", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
        } else if let actionTitle {
            #if os(iOS)
            Text(verbatim: actionTitle)
                .brevFont(.body)
                .foregroundStyle(theme.accent.color)
            #else
            SettingsButton(actionTitle, action: choose)
                .accessibilityLabel(
                    entry.id == .off
                        ? Text("Turn off AI", bundle: .module)
                        : Text(verbatim: "\(actionTitle) \(entry.name)")
                )
            #endif
        } else if isInUse {
            #if os(iOS)
            Image(systemName: "checkmark")
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            #else
            if entry.id != .off, entry.state == .ready {
                Text("In use", bundle: .module)
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle(theme.success.color)
            }
            #endif
        }
    }

    @ViewBuilder
    private var menu: some View {
        if !actions.isEmpty {
            BrevOverflowMenu(label: String(localized: "Actions for \(entry.name)", bundle: .module)) {
                ForEach(actions) { action in
                    Button(action.title, role: action.isDestructive ? .destructive : nil, action: action.perform)
                }
            }
            .disabled(isBusy)
        }
    }
}

#if os(iOS)
/// Unlike the plain style it doesn't fade a row that can't be pressed, which says why.
private struct AIAssistantRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}
#endif
