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

import BrevBackend
import SwiftUI

/// Cross-platform menu commands shared by macOS and iOS.
/// Platform-specific additions (Import/Export, Keyboard Shortcuts window)
/// are defined separately in each app target. `MailCommandPlatformPolicy`
/// captures the platform capability matrix this split reflects; it is a
/// test-only record of intent, not a runtime gate — the macOS-only groups
/// are separated at compile time by living in the macOS app target.
public struct MailCommands: Commands {
    @FocusedValue(\.mailNavigation) private var navigation
    @FocusedValue(\.mailBackend) private var messageBackend
    @FocusedValue(\.mailFolders) private var folders
    @FocusedValue(\.refreshSelectedMailFolder) private var refreshSelectedFolder
    @FocusedValue(\.mailMessageCommandActions) private var messageActions
    @FocusedValue(\.mailComposePresentationActions) private var composeActions
    @FocusedValue(\.mailPrintExportActions) private var printExportActions
    @FocusedValue(\.mailContextColumnAction) private var mailContextColumnAction
    @FocusedValue(\.mailHelpActions) private var helpActions
    @FocusedValue(\.mailListSelectAll) private var listSelectAll
    @FocusedValue(\.mailTriageAction) private var triageAction
    @AppStorage("folders.showIcons") private var showSidebarIcons = true
    @AppStorage(FolderAliasPreferencesStorage.storageKey) private var folderAliasData = Data()

    /// Creates the cross-platform command set.
    public init() {}

    public var body: some Commands {
        // MARK: - File menu additions

        CommandGroup(after: .newItem) {
            Button(String(localized: "New Message", bundle: .module)) {
                composeActions?.newMessage()
            }
            .keyboardShortcut("n")
            .disabled(!isComposePresentationAvailable)

            Button(String(localized: "Get New Mail", bundle: .module)) {
                guard isRefreshSelectedFolderAvailable else { return }
                Task {
                    await refreshSelectedFolder?()
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(
                navigation?.selectedFolderID == nil
                    || refreshSelectedFolder == nil
                    || !isRefreshSelectedFolderAvailable
                    || folders?.contains { $0.id == navigation?.selectedFolderID } != true
            )
        }

        CommandGroup(replacing: .printItem) {
            Button(String(localized: "Print…", bundle: .module)) {
                printExportActions?.print()
            }
            .keyboardShortcut("p")
            .disabled(printExportActions?.isAvailable != true)

            Button(String(localized: "Export as PDF…", bundle: .module)) {
                printExportActions?.exportPDF()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(printExportActions?.isAvailable != true)
        }

        // MARK: - Edit menu additions

        #if os(macOS)
        // Enabled only while the message list holds keyboard focus (it
        // publishes `listSelectAll` then). Everywhere else the item is
        // disabled and ⌘A falls through to the standard Select All, so text
        // fields keep working.
        CommandGroup(after: .pasteboard) {
            Button(String(localized: "Select All Messages", bundle: .module)) {
                listSelectAll?.perform()
            }
            .keyboardShortcut("a")
            .disabled(listSelectAll == nil)
        }
        #endif

        // MARK: - Message menu

        CommandMenu(String(localized: "message", bundle: .module).localizedCapitalized) {
            Button(String(localized: "Previous Message", bundle: .module)) {
                navigation?.selectPreviousHeader()
            }
            .keyboardShortcut(.upArrow, modifiers: [.command])
            .disabled(navigation?.hasCurrentFolderHeaders != true)

            Button(String(localized: "Next Message", bundle: .module)) {
                navigation?.selectNextHeader()
            }
            .keyboardShortcut(.downArrow, modifiers: [.command])
            .disabled(navigation?.hasCurrentFolderHeaders != true)

            Divider()

            Button(String(localized: "Reply", bundle: .module)) {
                guard isComposePresentationAvailable,
                      let header = navigation?.selectedHeader else { return }
                composeActions?.reply(header, sourceID: navigation?.selectedSourceID)
            }
            .keyboardShortcut("r")
            .disabled(!messageCommandState.canReply)

            Button(String(localized: "Reply All", bundle: .module)) {
                guard isComposePresentationAvailable,
                      let header = navigation?.selectedHeader else { return }
                composeActions?.replyAll(header, sourceID: navigation?.selectedSourceID)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!messageCommandState.canReplyAll)

            Button(String(localized: "Forward", bundle: .module)) {
                guard isComposePresentationAvailable,
                      let header = navigation?.selectedHeader else { return }
                composeActions?.forward(header, sourceID: navigation?.selectedSourceID)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!messageCommandState.canForward)

            Divider()

            Button(readToggleTitle) {
                guard isMessageActionAvailable,
                      let header = navigation?.selectedHeader else { return }
                Task {
                    await messageActions?.toggleRead(header)
                }
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(!messageCommandState.canToggleRead)

            Button(flagToggleTitle) {
                guard isMessageActionAvailable,
                      let header = navigation?.selectedHeader else { return }
                Task {
                    await messageActions?.toggleStar(header)
                }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(!messageCommandState.canToggleFlag)

            Divider()

            Button(String(localized: "Archive", bundle: .module)) {
                guard isMessageActionAvailable,
                      let header = navigation?.selectedHeader else { return }
                Task {
                    await messageActions?.archive(header)
                }
            }
            .keyboardShortcut("e")
            .disabled(!messageCommandState.canArchive)

            let moveFolderCandidates = MessageCommandPresentation.moveFolderCandidates(
                from: folders ?? [],
                currentFolderID: navigation?.selectedHeaderCommandSummary?.folderID
            )
            if !moveFolderCandidates.isEmpty {
                MailCommandsMoveSubmenu(
                    destinations: moveFolderCandidates,
                    sourceID: navigation?.selectedSourceID,
                    folderAliasData: folderAliasData,
                    capabilities: mailBackendCapabilities,
                    canMove: messageCommandState.canMove,
                    onMove: { destination in
                        guard isMessageActionAvailable,
                              let header = navigation?.selectedHeader else { return }
                        Task {
                            await messageActions?.move(header, to: destination)
                        }
                    }
                )
            }

            // Copy/Move to Local Folder (ADR-0077): offered when the session
            // has a local backend and the selected message isn't already
            // filed under the local account.
            if messageActions?.canFileLocally == true,
               navigation?.selectedSourceID?.accountID != LocalMailBackend.accountID {
                Button(String(localized: "copyToLocalFolder.menu", bundle: .module)) {
                    guard isMessageActionAvailable,
                          let header = navigation?.selectedHeader else { return }
                    navigation?.presentedSheet = .copyToLocal(
                        messageIDs: [header.id],
                        sourceID: navigation?.selectedSourceID,
                        fromFolderID: header.folderID
                    )
                }
                .disabled(!messageCommandState.canMove)
                Button(String(localized: "moveToLocalFolder.menu", bundle: .module)) {
                    guard isMessageActionAvailable,
                          let header = navigation?.selectedHeader else { return }
                    navigation?.presentedSheet = .moveToLocal(
                        messageIDs: [header.id],
                        sourceID: navigation?.selectedSourceID,
                        fromFolderID: header.folderID
                    )
                }
                .disabled(!messageCommandState.canMove)
            }

            if let junkActionTitle = messageCommandState.junkActionTitle {
                Button(junkActionTitle) {
                    guard isMessageActionAvailable,
                          let header = navigation?.selectedHeader else { return }
                    Task {
                        await messageActions?.setJunk(currentFolder?.role != .spam, for: header)
                    }
                }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(!messageCommandState.canSetJunk)
            }

            Button(String(localized: "Delete", bundle: .module)) {
                guard isMessageActionAvailable,
                      let header = navigation?.selectedHeader else { return }
                Task {
                    await messageActions?.delete(header)
                }
            }
            .keyboardShortcut(.delete)
            .disabled(!messageCommandState.canDelete)

            Divider()

            // Additional / alternative shortcuts live in a submenu so the
            // top-level Message menu lists each action once, while the
            // bindings Apple Mail, Thunderbird, and Gmail users expect stay
            // registered and active.
            Menu(String(localized: "Alternate Shortcuts", bundle: .module)) {
                Button(readToggleTitle) {
                    guard isMessageActionAvailable,
                          let header = navigation?.selectedHeader else { return }
                    Task {
                        await messageActions?.toggleRead(header)
                    }
                }
                // Cmd+U — alternate for toggle read (Apple Mail binding)
                .keyboardShortcut("u")
                .disabled(!messageCommandState.canToggleRead)

                Button(flagToggleTitle) {
                    guard isMessageActionAvailable,
                          let header = navigation?.selectedHeader else { return }
                    Task {
                        await messageActions?.toggleStar(header)
                    }
                }
                // Cmd+S — alternate for toggle flag
                .keyboardShortcut("s")
                .disabled(!messageCommandState.canToggleFlag)

                Button(String(localized: "Forward", bundle: .module)) {
                    guard isComposePresentationAvailable,
                          let header = navigation?.selectedHeader else { return }
                    composeActions?.forward(header)
                }
                // Cmd+F — alternate for forward (Apple Mail binding)
                .keyboardShortcut("f")
                .disabled(!messageCommandState.canForward)

                Button(String(localized: "Previous Message", bundle: .module)) {
                    navigation?.selectPreviousHeader()
                }
                // Cmd+[ — Gmail-style previous-message shortcut
                .keyboardShortcut("[")
                .disabled(navigation?.hasCurrentFolderHeaders != true)

                Button(String(localized: "Next Message", bundle: .module)) {
                    navigation?.selectNextHeader()
                }
                // Cmd+] — Gmail-style next-message shortcut
                .keyboardShortcut("]")
                .disabled(navigation?.hasCurrentFolderHeaders != true)
            }

            Button(String(localized: "Focus Search", bundle: .module)) {
                navigation?.requestSearchFocus()
            }
            .keyboardShortcut("/")

            Divider()

            Button(triageAction?.title ?? String(localized: "Start Triage", bundle: .module)) {
                triageAction?.toggle()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(triageAction?.isAvailable != true)
        }

        // MARK: - View menu

        #if os(macOS)
        SidebarCommands()
        CommandGroup(after: .sidebar) {
            Button(navigation?.isReadingFocused == true
                ? String(localized: "Exit Focus Reading", bundle: .module)
                : String(localized: "Focus Reading", bundle: .module)) {
                    navigation?.isReadingFocused.toggle()
                }
                .keyboardShortcut("r", modifiers: [.command, .control])
                .disabled(navigation?.hasSelectedMessage != true)

            Button(String(localized: "Find in Message", bundle: .module)) {
                navigation?.isFindingInMessage = true
            }
            .keyboardShortcut("f", modifiers: [.command, .option, .shift])
            .disabled(navigation?.hasSelectedMessage != true)
            Divider()

            Toggle(String(localized: "Show Sidebar Icons", bundle: .module), isOn: $showSidebarIcons)

            Divider()

            Button(mailContextColumnAction?.label ?? MailContextColumnVisibility.toolbarLabel) {
                mailContextColumnAction?.toggle()
            }
            .keyboardShortcut(
                KeyEquivalent(MailContextColumnVisibility.keyboardShortcutKey),
                modifiers: MailContextColumnVisibility.keyboardShortcutModifiers
            )
            .disabled(mailContextColumnAction?.isAvailable != true)
        }
        #endif

        #if os(iOS)
        iOSHelpCommands
        #endif
    }

    // MARK: - Supporting computed properties

    private var readToggleTitle: String {
        messageCommandState.readToggleTitle
    }

    private var flagToggleTitle: String {
        messageCommandState.flagToggleTitle
    }

    private var messageCommandState: MailMessageCommandState {
        MailMessageCommandStatePolicy.state(
            selectedSummary: navigation?.selectedHeaderCommandSummary,
            folders: folders,
            backendCapabilities: mailBackendCapabilities,
            messageActionsAvailable: isMessageActionAvailable,
            composePresentationAvailable: isComposePresentationAvailable
        )
    }

    private var currentFolder: Folder? {
        guard let folderID = navigation?.selectedHeaderCommandSummary?.folderID else { return nil }
        return folders?.first { $0.id == folderID }
    }

    private var mailBackendCapabilities: BackendCapabilities {
        guard let backend = messageBackend else { return [] }
        return backend.capabilities
    }

    private var isMessageActionAvailable: Bool {
        messageActions?.isAvailable == true
    }

    private var isRefreshSelectedFolderAvailable: Bool {
        refreshSelectedFolder?.isAvailable == true
    }

    private var isComposePresentationAvailable: Bool {
        composeActions?.isAvailable == true
    }

    // MARK: - iPadOS Help menu

    /// iPadOS exposes the same Keyboard Shortcuts reference the macOS Help
    /// menu opens — presented as a sheet by the focused scene (#79).
    /// Command menus only surface with a hardware keyboard, so no iPhone
    /// gate is needed.
    #if os(iOS)
    @CommandsBuilder
    private var iOSHelpCommands: some Commands {
        CommandMenu(String(localized: "Help", bundle: .module)) {
            Button(String(localized: "Keyboard Shortcuts…", bundle: .module)) {
                helpActions?.keyboardShortcuts()
            }
            .disabled(helpActions == nil)
        }
    }
    #endif
}

/// Defers decoding folder aliases and building the Move submenu buttons until
/// the submenu's inputs change or the menu opens (#269).
private struct MailCommandsMoveSubmenu: View {
    let destinations: [Folder]
    let sourceID: MailSourceID?
    let folderAliasData: Data
    let capabilities: BackendCapabilities
    let canMove: Bool
    let onMove: (Folder) -> Void

    var body: some View {
        Menu(String(localized: "Move", bundle: .module)) {
            let aliases = FolderAliasPreferencesStorage.decode(folderAliasData) ?? .defaults
            ForEach(destinations) { destination in
                let title = FolderSidebarPresentation.displayName(
                    for: destination,
                    sourceID: sourceID,
                    aliasPreferences: aliases,
                    capabilities: capabilities
                )
                Button(title) {
                    onMove(destination)
                }
                .disabled(!canMove)
            }
        }
        .disabled(!canMove)
    }
}
