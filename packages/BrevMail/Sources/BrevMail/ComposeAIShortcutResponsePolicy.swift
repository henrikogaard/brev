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

import BrevAI

struct ComposeAIShortcutRequest: Equatable, Sendable {
    let action: AIShortcutAction
    let inputText: String
    let bodyTextSnapshot: String
    let target: ComposeAIShortcutTarget
    /// What the person wrote, apart from the signature and the quoted message.
    /// `nil` takes the whole body as written.
    let written: ComposeWrittenText?

    init(action: AIShortcutAction, inputText: String) {
        self.action = action
        self.inputText = inputText
        bodyTextSnapshot = inputText
        target = .wholeDraft
        written = nil
    }

    init(
        action: AIShortcutAction,
        bodyText: String,
        target: ComposeAIShortcutTarget,
        written: ComposeWrittenText? = nil
    ) {
        self.action = action
        bodyTextSnapshot = bodyText
        self.target = target
        self.written = written
        switch target {
        case .wholeDraft:
            inputText = written?.text ?? bodyText
        case .selection(let selection):
            inputText = selection.selectedText
        }
    }

    /// Whether there was anything to replace when the request started.
    var hasWrittenText: Bool {
        !(written?.text ?? bodyTextSnapshot).allSatisfy(\.isWhitespace)
    }

    /// The body with `responseText` in place of the text the request covers.
    fileprivate func body(applying responseText: String, to currentBodyText: String) -> String? {
        switch target {
        case .wholeDraft:
            written?.replacingText(with: responseText) ?? responseText
        case .selection(let selection):
            selection.replacingSelection(in: currentBodyText, with: responseText)
        }
    }
}

enum ComposeAIShortcutTarget: Equatable, Sendable {
    case wholeDraft
    case selection(ComposeBodyTextSelection)
}

enum ComposeAIShortcutResponsePolicy {
    static func canApplyResponse(
        request: ComposeAIShortcutRequest,
        activeRequest: ComposeAIShortcutRequest?,
        currentBodyText: String
    ) -> Bool {
        canApplyResponse(
            request: request,
            activeRequest: activeRequest,
            currentBodyText: currentBodyText,
            currentSelection: nil
        )
    }

    static func canApplyResponse(
        request: ComposeAIShortcutRequest,
        activeRequest: ComposeAIShortcutRequest?,
        currentBodyText: String,
        currentSelection: ComposeBodyTextSelection?
    ) -> Bool {
        guard activeRequest == request else {
            return false
        }
        return canApplySnapshot(
            request: request,
            currentBodyText: currentBodyText,
            currentSelection: currentSelection
        )
    }

    static func canApplySnapshot(
        request: ComposeAIShortcutRequest,
        currentBodyText: String,
        currentSelection: ComposeBodyTextSelection?
    ) -> Bool {
        guard currentBodyText == request.bodyTextSnapshot else {
            return false
        }
        switch request.target {
        case .wholeDraft:
            return true
        case .selection(let selection):
            return currentSelection == selection
        }
    }

    static func appliedText(
        for request: ComposeAIShortcutRequest,
        activeRequest: ComposeAIShortcutRequest?,
        currentBodyText: String,
        currentSelection: ComposeBodyTextSelection?,
        responseText: String
    ) -> String? {
        guard canApplyResponse(
            request: request,
            activeRequest: activeRequest,
            currentBodyText: currentBodyText,
            currentSelection: currentSelection
        ) else {
            return nil
        }
        return request.body(applying: responseText, to: currentBodyText)
    }

    static func appliedPreviewText(
        for request: ComposeAIShortcutRequest,
        currentBodyText: String,
        currentSelection: ComposeBodyTextSelection?,
        responseText: String
    ) -> String? {
        guard canApplySnapshot(
            request: request,
            currentBodyText: currentBodyText,
            currentSelection: currentSelection
        ) else {
            return nil
        }
        return request.body(applying: responseText, to: currentBodyText)
    }
}
