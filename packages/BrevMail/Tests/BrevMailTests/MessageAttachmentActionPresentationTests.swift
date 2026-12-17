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

@testable import BrevMail
import Testing

@Suite("MessageAttachmentActionPresentation")
struct MessageAttachmentActionPresentationTests {
    @Test("rows without a share sheet expose Preview Save and Open actions")
    func attachmentRowsExposePreviewSaveAndOpenActions() {
        let actions = MessageAttachmentActionPresentation.actions(
            resourceAvailable: true,
            isDownloading: false,
            isWorkBlocked: false,
            shareAvailable: false
        )

        #expect(actions.map(\.kind) == [.preview, .save, .open])
        #expect(actions.map(\.title) == ["Preview", "Save", "Open"])
        #expect(actions.map(\.systemImage) == ["eye", "arrow.down.circle", "arrow.up.forward"])
        #expect(actions.allSatisfy { !$0.isDisabled })
    }

    @Test("attachment rows keep preview primary and place file actions in overflow")
    func attachmentRowsKeepPreviewPrimaryAndPlaceFileActionsInOverflow() {
        let actions = MessageAttachmentActionPresentation.actions(
            resourceAvailable: true,
            isDownloading: false,
            isWorkBlocked: false
        )

        #expect(MessageAttachmentActionPresentation.primaryAction(in: actions)?.kind == .preview)
        #expect(MessageAttachmentActionPresentation.overflowActions(in: actions).map(\.kind) == [.save, .open])
    }

    @Test("attachment actions disable without a resource or while busy")
    func attachmentActionsDisableWithoutResourceOrWhileBusy() {
        #expect(MessageAttachmentActionPresentation.actions(
            resourceAvailable: false,
            isDownloading: false,
            isWorkBlocked: false
        ).allSatisfy { $0.isDisabled })

        #expect(MessageAttachmentActionPresentation.actions(
            resourceAvailable: true,
            isDownloading: true,
            isWorkBlocked: false
        ).allSatisfy { $0.isDisabled })

        #expect(MessageAttachmentActionPresentation.actions(
            resourceAvailable: true,
            isDownloading: false,
            isWorkBlocked: true
        ).allSatisfy { $0.isDisabled })
    }

    @Test("iOS Share action appears only when shareAvailable is enabled")
    func iOSShareActionVisibility() {
        let macActions = MessageAttachmentActionPresentation.actions(
            resourceAvailable: true,
            isDownloading: false,
            isWorkBlocked: false,
            shareAvailable: false
        )
        #expect(macActions.map(\.kind) == [.preview, .save, .open])
        #expect(MessageAttachmentActionPresentation.shareAction(in: macActions) == nil)

        let iosActions = MessageAttachmentActionPresentation.actions(
            resourceAvailable: true,
            isDownloading: false,
            isWorkBlocked: false,
            shareAvailable: true
        )
        #expect(iosActions.map(\.kind) == [.preview, .share, .save, .open])
        #expect(MessageAttachmentActionPresentation.overflowActions(in: iosActions).map(\.kind) == [.save, .open])
        let share = MessageAttachmentActionPresentation.shareAction(in: iosActions)
        #expect(share?.title == "Share")
        #expect(share?.systemImage == "square.and.arrow.up")
        #expect(share?.isDisabled == false)

        let disabledIOSActions = MessageAttachmentActionPresentation.actions(
            resourceAvailable: false,
            isDownloading: false,
            isWorkBlocked: false,
            shareAvailable: true
        )
        #expect(MessageAttachmentActionPresentation.shareAction(in: disabledIOSActions)?.isDisabled == true)
    }
}
