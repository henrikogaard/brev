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
import CoreGraphics
import SwiftUI
import Testing

@Suite("MailPaneHingeLayoutPolicy")
struct MailPaneHingeLayoutPolicyTests {
    @Test("Organizer setup keeps its call to action above or beside a fold and centers on an ordinary iPad")
    func organizerPlacement() {
        let landscape = HingeDivisionObservation(
            containerSize: CGSize(width: 951, height: 669),
            divisionRect: CGRect(x: 455.5, y: 0, width: 40, height: 669)
        )
        let portrait = HingeDivisionObservation(
            containerSize: CGSize(width: 669, height: 906),
            divisionRect: CGRect(x: 0, y: 431.5, width: 669, height: 40)
        )
        #expect(landscape.organizerDivision?.orientation == .vertical)
        #expect(portrait.organizerDivision?.orientation == .horizontal)
        #expect(HingeDivisionObservation.empty.organizerDivision == nil)
        #expect(landscape.organizerSetupInsets.trailing == 495.5)
        #expect(landscape.organizerSetupInsets.bottom == 0)
        #expect(portrait.organizerSetupInsets.bottom == 474.5)
        #expect(portrait.organizerSetupInsets.trailing == 0)
        #expect(HingeDivisionObservation.empty.organizerSetupInsets == EdgeInsets())
    }

    @Test("flat landscape shares the available width without reserving an inactive hinge")
    func flatLandscapeGivesTheReaderMoreRoom() throws {
        let safeArea = CGRect(x: 0, y: 0, width: 867, height: 629)
        let hinge = CGRect(x: 455.5, y: 0, width: 40, height: 669)
        let flat = MailPaneHingeLayoutPolicy.workspaceObservation(
            windowSafeArea: safeArea, windowDivisionRect: hinge, isActive: false
        )
        let split = try #require(flat.organizerDivision)
        #expect(split.orientation == .vertical)
        #expect(split.frame.minX == 390)
        #expect(split.frame.width == 0)
        #expect(flat.organizerSetupInsets.trailing == 477)
        #expect(MailPaneHingeLayoutPolicy.messageListTrailingClearance(
            containerSize: flat.containerSize, divisionRect: flat.divisionRect
        ) == 0)
        let bent = MailPaneHingeLayoutPolicy.workspaceObservation(
            windowSafeArea: safeArea, windowDivisionRect: hinge, isActive: true
        )
        #expect(bent.organizerDivision?.frame.midX == hinge.midX)
        #expect(bent.organizerDivision?.frame.width == hinge.width)
    }

    @Test("flat portrait leaves the entire reader available behind the drawer")
    func flatFoldPreservesOtherLayouts() {
        let portrait = MailPaneHingeLayoutPolicy.workspaceObservation(
            windowSafeArea: CGRect(x: 0, y: 24, width: 669, height: 906),
            windowDivisionRect: CGRect(x: 0, y: 455.5, width: 669, height: 40), isActive: false
        )
        #expect(portrait.organizerDivision?.orientation == .horizontal)
        #expect(portrait.organizerDivision?.frame.minY == 431.5)
        #expect(portrait.organizerSetupInsets == EdgeInsets())
        #expect(portrait.organizerDivision?.drawerWidth == 401)
        let bent = MailPaneHingeLayoutPolicy.workspaceObservation(
            windowSafeArea: CGRect(x: 0, y: 24, width: 669, height: 906),
            windowDivisionRect: CGRect(x: 0, y: 455.5, width: 669, height: 40), isActive: true
        )
        #expect(bent.organizerDivision?.drawerWidth == nil)
        #expect(bent.organizerSetupInsets.bottom == 474.5)
        let narrow = MailPaneHingeLayoutPolicy.workspaceObservation(
            windowSafeArea: CGRect(x: 84, y: 0, width: 550, height: 629),
            windowDivisionRect: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: false
        )
        #expect(narrow.organizerDivision == nil)
    }

    @Test("the keyboard can shrink the reader below 240 points without removing the portrait split")
    func portraitKeyboardKeepsSplit() throws {
        let safeArea = CGRect(x: 0, y: 24, width: 669, height: 906)
        let hinge = CGRect(x: 0, y: 455.5, width: 669, height: 40)
        let keyboardTop: CGFloat = 625
        #expect(keyboardTop - hinge.maxY < MailPaneHingeLayoutPolicy.minimumUsableHalfSpan)
        let workspace = MailPaneHingeLayoutPolicy.workspaceObservation(
            windowSafeArea: safeArea, windowDivisionRect: hinge
        )
        let split = try #require(MailPaneHingeLayoutPolicy.bottomStackSplit(
            containerSize: workspace.containerSize, divisionRect: workspace.divisionRect
        ))
        #expect(split.topPaneHeight == 431)
        #expect(split.hingeGap == 40)
        #expect(workspace.containerSize == safeArea.size)
    }

    @Test("unfolded iPhone Duo landscape snaps message list column to vertical hinge")
    func unfoldedDuoLandscapeSnapsListColumnToVerticalHinge() throws {
        let containerSize = CGSize(width: 951, height: 669)
        let divisionRect = CGRect(x: 465, y: 0, width: 21, height: 669)

        let width = try #require(
            MailPaneHingeLayoutPolicy.messageListColumnWidth(
                platform: .iPad,
                containerSize: containerSize,
                divisionRect: divisionRect
            )
        )

        #expect(width.minimum == 465)
        #expect(width.ideal == 475)
        #expect(width.maximum == 486)
        #expect(width.ideal > 340)

        // When the split sits at the hinge centerline (x = 475), the reader
        // starts at x = 475 and the hinge's trailing margin spans local x 0..11.
        let localDivision = CGRect(x: divisionRect.minX - width.ideal, y: 0, width: divisionRect.width, height: 669)
        let readerSize = CGSize(width: containerSize.width - width.ideal, height: 669)
        let insets = MailPaneHingeLayoutPolicy.readerInsets(
            readerSize: readerSize,
            localDivisionRect: localDivision
        )
        #expect(width.ideal + insets.leading >= divisionRect.maxX)
        #expect(insets.trailing == 0)
        #expect(insets.horizontalDivisionBand == nil)

        // iOS 27.2 reports a 40 pt hinge band (20 pt margins each side): list
        // trailing clearance keeps row timestamps off the left hinge margin and
        // split-view supplementary fraction tiles 50/50 side-by-side.
        let duoBand = CGRect(x: 455.5, y: 0, width: 40, height: 669)
        let listClearance = MailPaneHingeLayoutPolicy.messageListTrailingClearance(
            containerSize: containerSize,
            divisionRect: duoBand
        )
        #expect(listClearance == 20)
        let fraction = try #require(
            MailPaneHingeLayoutPolicy.splitViewSupplementaryFraction(
                containerSize: containerSize,
                divisionRect: duoBand
            )
        )
        #expect(abs(fraction - 0.5) < 0.01)
    }

    @Test("three-column .all split visibility keeps base list bounds and disables hinge snapping")
    func threeColumnAllVisibilitySkipsMessageListHingeSnap() throws {
        let containerSize = CGSize(width: 951, height: 669)
        let duoBand = CGRect(x: 455.5, y: 0, width: 40, height: 669)

        let width = try #require(
            MailPaneHingeLayoutPolicy.messageListColumnWidth(
                platform: .iPad,
                containerSize: containerSize,
                divisionRect: duoBand,
                splitViewVisibility: .all
            )
        )
        #expect(width == MailPaneColumnWidthPolicy.messageList(platform: .iPad))
        #expect(
            MailPaneHingeLayoutPolicy.messageListTrailingClearance(
                containerSize: containerSize,
                divisionRect: duoBand,
                splitViewVisibility: .all
            ) == 0
        )
        #expect(
            MailPaneHingeLayoutPolicy.splitViewSupplementaryFraction(
                containerSize: containerSize,
                divisionRect: duoBand,
                splitViewVisibility: .all
            ) == nil
        )
    }

    @Test("reader leading inset clears a centered vertical hinge even when reader spans full width")
    func readerLeadingInsetClearsCenteredVerticalHinge() {
        let fullWidthReader = CGSize(width: 951, height: 669)
        let duoBand = CGRect(x: 455.5, y: 0, width: 40, height: 669)

        let insets = MailPaneHingeLayoutPolicy.readerInsets(
            readerSize: fullWidthReader,
            localDivisionRect: duoBand
        )
        #expect(insets.leading == 496)
        #expect(insets.trailing == 0)
        #expect(insets.horizontalDivisionBand == nil)
    }

    @Test("hairline zero-width vertical hinge snaps list column and avoids CGRect.intersection collapse")
    func hairlineVerticalHingeSnapsListColumn() throws {
        let containerSize = CGSize(width: 951, height: 669)
        let hairline = CGRect(x: 475.5, y: 0, width: 0, height: 669)

        let width = try #require(
            MailPaneHingeLayoutPolicy.messageListColumnWidth(
                platform: .iPad,
                containerSize: containerSize,
                divisionRect: hairline
            )
        )

        #expect(width.minimum == 475)
        #expect(width.ideal == 475)
        #expect(width.maximum == 476)
    }

    @Test("reader leading inset clears a vertical hinge when split stops short of the hinge")
    func readerLeadingInsetClearsIntersectingVerticalHinge() {
        // Suppose sidebar + list leave the reader starting at x = 340 across a
        // 951 pt landscape Duo, placing the hinge band at local x = 125..146.
        let readerSize = CGSize(width: 611, height: 669)
        let localDivision = CGRect(x: 125, y: 0, width: 21, height: 669)

        let insets = MailPaneHingeLayoutPolicy.readerInsets(
            readerSize: readerSize,
            localDivisionRect: localDivision
        )

        #expect(insets.leading == 146)
        #expect(insets.trailing == 0)
        #expect(insets.horizontalDivisionBand == nil)
        #expect(340 + insets.leading >= 486)
    }

    @Test("unfolded iPhone Duo portrait reports horizontal hinge band and bottom quick-reply clears it")
    func unfoldedDuoPortraitClearsHorizontalHinge() throws {
        let containerSize = CGSize(width: 669, height: 951)
        let divisionRect = CGRect(x: 0, y: 465, width: 669, height: 21)

        // A horizontal fold leaves the full width available to the list and reader.
        let width = try #require(
            MailPaneHingeLayoutPolicy.messageListColumnWidth(
                platform: .iPad,
                containerSize: containerSize,
                divisionRect: divisionRect
            )
        )
        #expect(width == MailPaneColumnWidth(minimum: 280, ideal: 280, maximum: 309))

        let insets = MailPaneHingeLayoutPolicy.readerInsets(
            readerSize: containerSize,
            localDivisionRect: divisionRect
        )
        #expect(insets.leading == 0)
        #expect(insets.trailing == 0)
        #expect(insets.horizontalDivisionBand == 465 ... 486)

        // Bottom-anchored quick-reply bar rests at the bottom of the lower half,
        // completely below y = 486.
        let replyBarFrame = MailPaneHingeLayoutPolicy.bottomAnchoredQuickReplyFrame(
            in: containerSize,
            barHeight: 60,
            bottomSafeArea: 21
        )
        #expect(replyBarFrame.minY == 870)
        #expect(replyBarFrame.maxY == 930)
        #expect(MailPaneHingeLayoutPolicy.clearsHorizontalHinge(replyBarFrame, band: insets.horizontalDivisionBand))

        // By contrast, the old inline reply frame at y 453..511 straddled the hinge.
        let legacyInlineReplyFrame = CGRect(x: 12, y: 453, width: 645, height: 58)
        #expect(!MailPaneHingeLayoutPolicy.clearsHorizontalHinge(
            legacyInlineReplyFrame,
            band: insets.horizontalDivisionBand
        ))

        // Stacked bottom reading pane splits above and below the horizontal hinge.
        let stacked = try #require(
            MailPaneHingeLayoutPolicy.bottomStackSplit(
                containerSize: containerSize,
                divisionRect: divisionRect
            )
        )
        #expect(stacked.topPaneHeight == 465)
        #expect(stacked.hingeGap == 21)
    }

    @Test("narrow unfolded portrait reserves a readable detail pane even without a vertical fold")
    func portraitReaderGetsRoom() throws {
        for division in [nil, CGRect(x: 0, y: 465, width: 669, height: 21)] {
            let width = try #require(MailPaneHingeLayoutPolicy.messageListColumnWidth(
                platform: .iPad,
                containerSize: CGSize(width: 669, height: 951),
                divisionRect: division
            ))
            #expect(width.minimum == 280)
            #expect(width.ideal == 280)
            #expect(669 - width.maximum >= 360)
        }
    }

    @Test("regular iPad with no division region preserves existing column bounds unchanged")
    func regularIPadWithoutHingePreservesExistingBounds() throws {
        let iPadSize = CGSize(width: 1194, height: 834)
        let listWidth = try #require(
            MailPaneHingeLayoutPolicy.messageListColumnWidth(
                platform: .iPad,
                containerSize: iPadSize,
                divisionRect: nil
            )
        )
        let sidebarWidth = try #require(MailPaneColumnWidthPolicy.folderSidebar(platform: .iPad))

        #expect(listWidth == MailPaneColumnWidth(minimum: 280, ideal: 340, maximum: 460))
        #expect(sidebarWidth == MailPaneColumnWidth(minimum: 220, ideal: 250, maximum: 360))
        #expect(MailPaneHingeLayoutPolicy.readerInsets(readerSize: iPadSize, localDivisionRect: nil) == .none)
        #expect(MailPaneHingeLayoutPolicy.bottomStackSplit(containerSize: iPadSize, divisionRect: nil) == nil)
    }

    @Test("folded iPhone Duo compact layout and macOS stay unaffected")
    func foldedDuoAndMacOSStayUnaffected() throws {
        let outerSize = CGSize(width: 466, height: 678)
        #expect(
            MailPaneHingeLayoutPolicy.messageListColumnWidth(
                platform: .iPhone,
                containerSize: outerSize,
                divisionRect: nil
            ) == nil
        )
        #expect(MailPaneHingeLayoutPolicy.readerInsets(readerSize: outerSize, localDivisionRect: nil) == .none)

        let macSize = CGSize(width: 1280, height: 800)
        let macWidth = try #require(
            MailPaneHingeLayoutPolicy.messageListColumnWidth(
                platform: .macOS,
                containerSize: macSize,
                divisionRect: CGRect(x: 630, y: 0, width: 20, height: 800)
            )
        )
        #expect(macWidth == MailPaneColumnWidthPolicy.messageList(platform: .macOS))
    }

    @Test("roundedObservation deduplicates sub-half-point geometry jitter")
    func roundedObservationDeduplicatesSubHalfPointJitter() {
        let first = MailPaneHingeLayoutPolicy.roundedObservation(
            containerSize: CGSize(width: 951.01, height: 669.02),
            divisionRect: CGRect(x: 465.04, y: 0.01, width: 20.98, height: 669.01)
        )
        let second = MailPaneHingeLayoutPolicy.roundedObservation(
            containerSize: CGSize(width: 950.98, height: 668.99),
            divisionRect: CGRect(x: 464.99, y: 0.0, width: 21.02, height: 668.99)
        )

        #expect(first == second)
        #expect(first.containerSize == CGSize(width: 951, height: 669))
        #expect(first.divisionRect == CGRect(x: 465, y: 0, width: 21, height: 669))
    }
}
