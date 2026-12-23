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
@testable import BrevMail
import Foundation
import Testing

@Suite("ComposePresentation")
struct ComposePresentationTests {
    @Test("compact iOS compose chrome does not force desktop minimum size")
    func compactIOSComposeChromeDoesNotForceDesktopMinimumSize() {
        let metrics = ComposeLayoutPolicy.frameMetrics(for: .compactIOS)

        #expect(metrics.minWidth == nil)
        #expect(metrics.minHeight == nil)
    }

    @Test("phone compose adapts to unfolded regular size classes while keeping landscape compact")
    func phoneComposeAdaptsToUnfoldedRegularSizeClasses() {
        // Unfolded foldable (regular width + regular height) gets regular iOS layout.
        #expect(ComposeLayoutPolicy.platform(
            horizontalSizeClassIsCompact: false,
            isAccessibilitySize: false,
            deviceClass: .phone,
            verticalSizeClassIsCompact: false
        ) == .regularIOS)
        // Standard iPhone Pro Max landscape (regular width + compact height) stays compact.
        #expect(ComposeLayoutPolicy.platform(
            horizontalSizeClassIsCompact: false,
            isAccessibilitySize: false,
            deviceClass: .phone,
            verticalSizeClassIsCompact: true
        ) == .compactIOS)
        // Outer cover / standard portrait stays compact.
        #expect(ComposeLayoutPolicy.platform(
            horizontalSizeClassIsCompact: true,
            isAccessibilitySize: false,
            deviceClass: .phone,
            verticalSizeClassIsCompact: false
        ) == .compactIOS)
        // Accessibility text sizes always keep the scrollable accessibility layout on iOS.
        #expect(ComposeLayoutPolicy.platform(
            horizontalSizeClassIsCompact: false,
            isAccessibilitySize: true,
            deviceClass: .phone,
            verticalSizeClassIsCompact: false
        ) == .compactIOSAccessibility)
        #expect(ComposeLayoutPolicy.platform(
            horizontalSizeClassIsCompact: false,
            isAccessibilitySize: true,
            deviceClass: .pad,
            verticalSizeClassIsCompact: false
        ) == .compactIOSAccessibility)
    }

    @Test("regular iOS compose lets the system sheet container size without clipping narrow regular scenes")
    func regularIOSComposeChromeFitsNarrowestRegularWidthIPadScene() {
        #expect(ComposeLayoutPolicy.frameMetrics(for: .regularIOS) == ComposeFrameMetrics(
            minWidth: nil,
            minHeight: nil
        ))
    }

    @Test("macOS compose chrome keeps roomy desktop minimum size")
    func macOSComposeChromeKeepsRoomyDesktopMinimumSize() {
        #expect(ComposeLayoutPolicy.frameMetrics(for: .macOS) == ComposeFrameMetrics(
            minWidth: 680,
            minHeight: 560
        ))
    }

    @Test("send errors keep readable backend messages")
    func sendErrorsKeepReadableBackendMessages() {
        #expect(ComposePresentation.sendErrorMessage(
            for: MailBackendError.network(underlying: "offline")
        ) == "Couldn't send: Network error: offline")
    }

    @Test("send errors fall back when localized message is blank")
    func sendErrorsFallBackWhenLocalizedMessageIsBlank() {
        let error = NSError(domain: "BrevTests", code: 1, userInfo: [NSLocalizedDescriptionKey: " "])

        #expect(ComposePresentation.sendErrorMessage(for: error) == "Couldn't send your message.")
    }

    @Test("save draft errors keep readable backend messages")
    func saveDraftErrorsKeepReadableBackendMessages() {
        #expect(ComposePresentation.saveDraftErrorMessage(
            for: MailBackendError.quotaExceeded
        ) == "Couldn't save draft: Mailbox quota exceeded.")
    }

    @Test("save draft errors fall back when localized message is blank")
    func saveDraftErrorsFallBackWhenLocalizedMessageIsBlank() {
        let error = NSError(domain: "BrevTests", code: 1, userInfo: [NSLocalizedDescriptionKey: " "])

        #expect(ComposePresentation.saveDraftErrorMessage(for: error) == "Couldn't save your draft.")
    }

    @Test("a refused discard shows the account's reason, never a raw draft ID")
    func discardErrorMessage() {
        let reason = "This draft was changed in another app."
        #expect(ComposePresentation.discardErrorMessage(for: MailBackendError.backendSpecific(message: reason)) == reason)
        for error in [MailBackendError.notFound(id: "AAMk-1"), .network(underlying: "timeout")] {
            #expect(ComposePresentation.discardErrorMessage(for: error) == "Couldn't discard the draft.")
        }
    }

    @Test("AI shortcut errors keep readable backend messages")
    func aiShortcutErrorsKeepReadableBackendMessages() {
        #expect(ComposePresentation.aiShortcutErrorMessage(
            for: MailBackendError.rateLimited(retryAfter: 12)
        ) == "Couldn't update with AI Writer: Rate limited. Try again in 12 seconds.")
    }

    @Test("AI shortcut errors fall back when localized message is blank")
    func aiShortcutErrorsFallBackWhenLocalizedMessageIsBlank() {
        let error = NSError(domain: "BrevTests", code: 1, userInfo: [NSLocalizedDescriptionKey: " "])

        #expect(ComposePresentation.aiShortcutErrorMessage(for: error) == String(
            localized: "couldntUpdateAiWriter.period",
            bundle: .module
        ))
    }

    @Test("compose errors render as dismissible danger inline status")
    func composeErrorsRenderAsDismissibleDangerInlineStatus() {
        let status = ComposePresentation.errorStatus("Couldn't send: offline")

        #expect(status == ComposeErrorStatus(
            message: "Couldn't send: offline",
            tone: .danger,
            isDismissible: true,
            lineLimit: nil
        ))
    }

    @Test("compose interaction is busy while sending, saving, or AI Writer is working")
    func composeInteractionIsBusyDuringMutatingWork() {
        #expect(ComposePresentation.isInteractionBusy(
            isSending: true,
            isSavingDraft: false,
            isAIWorking: false
        ))
        #expect(ComposePresentation.isInteractionBusy(
            isSending: false,
            isSavingDraft: true,
            isAIWorking: false
        ))
        #expect(ComposePresentation.isInteractionBusy(
            isSending: false,
            isSavingDraft: false,
            isAIWorking: true
        ))
        #expect(!ComposePresentation.isInteractionBusy(
            isSending: false,
            isSavingDraft: false,
            isAIWorking: false
        ))
    }

    @Test("compose body appearance falls back to system for unknown stored values")
    func composeBodyAppearanceFallsBackToSystemForUnknownStoredValues() {
        #expect(ComposeBodyAppearance.resolve("missing") == .system)
    }

    @Test("compose body appearance maps system light and dark to readable editor themes")
    func composeBodyAppearanceMapsToReadableEditorThemes() {
        #expect(ComposeBodyAppearance.system.resolved(for: .light) == .light)
        #expect(ComposeBodyAppearance.system.resolved(for: .dark) == .dark)
        #expect(ComposeBodyAppearance.light.editorTheme.id == "brev-mono-light")
        #expect(ComposeBodyAppearance.dark.editorTheme.id == "brev-mono-dark")
        #expect(ComposeBodyAppearance.light.editorTheme.textPrimary.hex != ComposeBodyAppearance.light.editorTheme.bgPrimary.hex)
        #expect(ComposeBodyAppearance.dark.editorTheme.textPrimary.hex != ComposeBodyAppearance.dark.editorTheme.bgPrimary.hex)
    }

    @Test("compose chrome uses flat hairline fields under the unified toolbar")
    func composeChromeUsesFlatHairlineFieldsUnderUnifiedToolbar() {
        let chrome = ComposePresentation.chrome

        #expect(chrome.fieldPanelTreatment == .flatHairline)
        #expect(chrome.fieldRows == [.recipients, .sender, .subject])
    }

    @Test("compose window title follows the subject and localizes the empty fallback")
    func composeWindowTitle() {
        #expect(ComposePresentation.windowTitle(subject: "  ") == "New Message")
        #expect(ComposePresentation.windowTitle(subject: "  Release plan  ") == "Release plan")
    }

    @Test("compact compose separates primary and utility actions")
    func compactComposeSeparatesPrimaryAndUtilityActions() {
        let layout = ComposePresentation.toolbarActionLayout(for: .compactIOSAccessibility)

        #expect(layout.primaryActions == [.close, .scheduleSend, .send])
        #expect(layout.utilityActions == [.attach, .format, .moreActions])
        #expect(layout.overflowActions == [
            .templates,
            .signature,
            .messageOptions,
            .format,
            .security,
            .aiWriter,
            .saveDraft,
            .scheduleSend,
            .discardDraft
        ])
        #expect(layout.moreActionsAccessibilityLabel == "Compose actions")
        #expect(layout.moreActionsAccessibilityValue == [
            "Templates",
            "Signature",
            "Message Options",
            "Format",
            "Message Security",
            "AI Writer",
            "Save Draft",
            "Schedule send",
            "Discard Draft"
        ].joined(separator: ", "))
    }

    @Test("regular iPad uses the same primary and utility action split")
    func regularToolbarFitsNarrowIPadScene() {
        let layout = ComposePresentation.toolbarActionLayout(for: .regularIOS)
        #expect(layout.primaryActions == [.close, .scheduleSend, .send])
        #expect(layout.utilityActions == [.attach, .format, .moreActions])
        #expect(layout.overflowActions.contains(.signature))
        #expect(layout.overflowActions.contains(.security))
        #expect(layout.overflowActions.contains(.scheduleSend))
        #expect(!layout.overflowActions.contains(.attach))
    }

    @Test("macOS keeps common editing tools and Send direct with one secondary menu")
    func macOSToolbarKeepsOnlyCommonActionsDirect() {
        let layout = ComposePresentation.toolbarActionLayout(for: .macOS)

        #expect(layout.primaryActions == [.attach, .format, .send, .scheduleSend, .moreActions])
        #expect(layout.utilityActions.isEmpty)
        #expect(layout.overflowActions == [
            .templates,
            .signature,
            .messageOptions,
            .security,
            .aiWriter,
            .editorAppearance,
            .preview,
            .saveDraft,
            .scheduleSend,
            .discardDraft
        ])
    }

    @Test("compose title describes new reply and forward modes")
    func composeTitleDescribesMode() {
        #expect(ComposePresentation.title(isReplying: false, isForwarding: false) == "New Message")
        #expect(ComposePresentation.title(isReplying: true, isForwarding: false) == "Reply")
        #expect(ComposePresentation.title(isReplying: false, isForwarding: true) == "Forward")
        #expect(ComposePresentation.title(isReplying: true, isForwarding: true) == "Reply")
    }

    @Test("macOS toolbar controls use an accessible hit target around compact icons")
    func macOSToolbarControlsUseAccessibleHitTargetAroundCompactIcons() {
        let metrics = ComposeLayoutPolicy.toolbarMetrics(for: .macOS)

        #expect(metrics.buttonSize == 26)
        #expect(metrics.hitTargetSize == 36)
        #expect(metrics.height == 42)
        #expect(metrics.utilityHeight == 0)
        #expect(metrics.leadingInset == 76)
        #expect(metrics.topInset == 0)
        #expect(metrics.hitTargetSize > metrics.buttonSize)
    }

    @Test("iOS toolbar controls use a 44-point hit target around compact icons")
    func iOSToolbarControlsUse44PointHitTargetAroundCompactIcons() {
        let metrics = ComposeLayoutPolicy.toolbarMetrics(for: .regularIOS)

        #expect(metrics.buttonSize == 26)
        #expect(metrics.hitTargetSize == 44)
        #expect(metrics.height == 52)
        #expect(metrics.utilityHeight == 48)
        #expect(metrics.leadingInset == 0)
        #expect(metrics.topInset == 0)
        #expect(metrics.hitTargetSize >= 44)
        #expect(metrics.hitTargetSize > metrics.buttonSize)
    }

    @Test("compose toolbar actions expose readable accessibility labels")
    func composeToolbarActionsExposeReadableAccessibilityLabels() {
        #expect(ComposeToolbarAction.aiWriter.accessibilityLabel == "AI Writer")
        #expect(ComposeToolbarAction.format.accessibilityLabel == "Format")
        #expect(ComposeToolbarAction.messageOptions.accessibilityLabel == "Message Options")
        #expect(ComposeToolbarAction.editorAppearance.accessibilityLabel == "Editor Appearance")
        #expect(ComposeToolbarAction.preview.accessibilityLabel == "Preview")
        #expect(ComposeToolbarAction.moreActions.accessibilityLabel == "Compose actions")
        #expect(ComposeToolbarAction.scheduleSend.accessibilityLabel == "Schedule send")
    }

    @Test("iOS landscape compose scrolls headers with body and compacts vertical bars (#362)")
    func iOSLandscapeComposeUsesScrollableLayoutAndCompactBars() {
        #expect(ComposeLayoutPolicy.usesScrollableFieldLayout(platform: .compactIOS, isCompactVertical: true))
        #expect(ComposeLayoutPolicy.usesScrollableFieldLayout(platform: .regularIOS, isCompactVertical: true))
        #expect(ComposeLayoutPolicy.usesScrollableFieldLayout(platform: .compactIOSAccessibility, isCompactVertical: false))
        #expect(!ComposeLayoutPolicy.usesScrollableFieldLayout(platform: .compactIOS, isCompactVertical: false))
        #expect(!ComposeLayoutPolicy.usesScrollableFieldLayout(platform: .macOS, isCompactVertical: true))

        #expect(ComposeLayoutPolicy.scrollableBodyMinHeight(platform: .compactIOS, isCompactVertical: true) == 160)
        #expect(ComposeLayoutPolicy.scrollableBodyMinHeight(platform: .compactIOSAccessibility, isCompactVertical: false) == 240)
        #expect(ComposeLayoutPolicy.scrollableBodyMinHeight(platform: .compactIOS, isCompactVertical: false) == nil)
        #expect(ComposeLayoutPolicy.scrollableBodyMinHeight(platform: .macOS, isCompactVertical: true) == nil)

        let landscapeMetrics = ComposeLayoutPolicy.toolbarMetrics(for: .compactIOS, isCompactVertical: true)
        #expect(landscapeMetrics.height == 44)
        #expect(landscapeMetrics.utilityHeight == 44)
        #expect(landscapeMetrics.hitTargetSize == 44)
    }

    @Test("iOS compose Send circle stays proportionate inside a 44 pt tap target")
    func iOSComposeSendCircleStaysProportionateInsideTapTarget() {
        for platform in [ComposeLayoutPlatform.compactIOS, .compactIOSAccessibility, .regularIOS] {
            let diameter = ComposeLayoutPolicy.sendButtonVisualDiameter(for: platform)
            let metrics = ComposeLayoutPolicy.toolbarMetrics(for: platform, isCompactVertical: true)
            #expect((34 ... 36).contains(diameter))
            #expect(metrics.hitTargetSize >= 44)
            #expect(diameter < metrics.hitTargetSize)
        }
        #expect(ComposeLayoutPolicy.sendButtonVisualDiameter(for: .macOS) == 36)
    }

    @Test("ComposeLiquidGlass respects Reduce Transparency accessibility setting")
    func composeLiquidGlassRespectsReduceTransparency() {
        #expect(!ComposeLiquidGlass.isEnabled(reduceTransparency: true))
        #expect(!ComposeLiquidGlass.usesSoftTopScrollEdge(reduceTransparency: true))
    }

    @Test("macOS floating formatting bar reserves scrollable bottom inset only while visible")
    func macFloatingFormattingBarBottomInsetTracksVisibility() {
        #expect(ComposeLiquidGlass.macFloatingFormattingBarBottomInset(isVisible: false) == 0)
        #expect(ComposeLiquidGlass.macFloatingFormattingBarBottomInset(isVisible: true) > 0)
    }

    @Test("macOS Format toolbar toggle disables during HTML Preview or blocked interaction")
    func macFormatToggleDisablesDuringHTMLPreviewAndBlockedInteraction() {
        #expect(!ComposeLiquidGlass.isMacFormatToggleDisabled(isInteractionBlocked: false, showsHTMLPreview: false))
        #expect(ComposeLiquidGlass.isMacFormatToggleDisabled(isInteractionBlocked: false, showsHTMLPreview: true))
        #expect(ComposeLiquidGlass.isMacFormatToggleDisabled(isInteractionBlocked: true, showsHTMLPreview: false))
        #expect(ComposeLiquidGlass.isMacFormatToggleDisabled(isInteractionBlocked: true, showsHTMLPreview: true))
    }
}
