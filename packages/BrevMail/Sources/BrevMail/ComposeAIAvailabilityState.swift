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

struct ComposeAIAvailabilityState: Equatable, Sendable {
    var settings: AIWriterSettings
    /// Whether the account has an assistant. The mail server has no say in this.
    var hasProviderBackend: Bool
    var isBusy: Bool
    var hasActiveRequest: Bool

    /// Whether the compose window shows its AI buttons. They are hidden, not disabled, while AI can't help.
    var isReady: Bool {
        hasProviderBackend && settings.isAvailable && settings.isDraftingEnabled
    }

    func context(
        bodyText: String,
        selectedText: String? = nil,
        promptText: String? = nil,
        hasReplyContext: Bool = true,
        hasSubjectTarget: Bool = true
    ) -> ComposeAIActionContext {
        ComposeAIActionContext(
            hasBackend: hasProviderBackend,
            isEnabled: settings.isEnabled && settings.isDraftingEnabled,
            hasConsent: settings.consentGiven,
            isBusy: isBusy,
            hasActiveRequest: hasActiveRequest,
            bodyText: bodyText,
            selectedText: selectedText,
            promptText: promptText,
            hasReplyContext: hasReplyContext,
            hasSubjectTarget: hasSubjectTarget
        )
    }
}
