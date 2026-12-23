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
import BrevDesign
import BrevSettings
import BrevThemes
import SwiftUI

// MARK: - ThreadConversationWindowPolicy

/// Virtualizes 50+ message mega-threads by keeping anchor starter cards, the active
/// recent window, and any explicitly expanded or selected cards mounted while folding
/// contiguous intermediate runs behind an interactive reveal banner.
enum ThreadConversationWindowPolicy {
    /// Threads at or below this count mount all cards directly with zero folding.
    static let megaThreadThreshold = 30
    /// Number of original starter cards anchored at the oldest end of the conversation.
    static let anchorCardCount = 2
    /// Number of most-recent cards kept open at the active end of the conversation by default.
    static let defaultActiveWindowCount = 20
    /// Number of additional intermediate cards revealed per click/tap on the folded banner.
    static let revealStepCount = 40
    /// Minimum contiguous hidden run required to collapse into a banner rather than showing cards directly.
    static let minimumFoldedSliceCount = 4

    enum Item: Equatable {
        case card(MessageHeader)
        case foldedRange(id: String, count: Int)

        var windowIdentity: String {
            switch self {
            case .card(let header):
                "card:\(header.id)"
            case .foldedRange(let id, _):
                id
            }
        }
    }

    static func windowItems(
        visibleHeaders: [MessageHeader],
        order: MailboxThreadOrder,
        expandedMessageIDs: Set<MessageHeader.ID>,
        selectedMessageID: MessageHeader.ID?,
        revealedExtraCount: Int,
        unfoldAll: Bool
    ) -> [Item] {
        let count = visibleHeaders.count
        guard !unfoldAll, count > megaThreadThreshold else {
            return visibleHeaders.map(Item.card)
        }
        if expandedMessageIDs.count >= count {
            return visibleHeaders.map(Item.card)
        }

        let activeWindow = min(count, defaultActiveWindowCount + max(0, revealedExtraCount))
        let anchorWindow = min(count, anchorCardCount)
        var visibleMask = [Bool](repeating: false, count: count)

        switch order {
        case .oldestFirst:
            for idx in 0 ..< anchorWindow {
                visibleMask[idx] = true
            }
            let tailStart = max(0, count - activeWindow)
            for idx in tailStart ..< count {
                visibleMask[idx] = true
            }
        case .newestFirst:
            for idx in 0 ..< activeWindow {
                visibleMask[idx] = true
            }
            let tailStart = max(0, count - anchorWindow)
            for idx in tailStart ..< count {
                visibleMask[idx] = true
            }
        }

        for (idx, header) in visibleHeaders.enumerated()
            where expandedMessageIDs.contains(header.id) || header.id == selectedMessageID {
            visibleMask[idx] = true
        }

        var items: [Item] = []
        items.reserveCapacity(activeWindow + anchorWindow + 4)
        var index = 0
        while index < count {
            if visibleMask[index] {
                items.append(.card(visibleHeaders[index]))
                index += 1
                continue
            }
            let runStart = index
            while index < count, !visibleMask[index] {
                index += 1
            }
            let runLength = index - runStart
            if runLength < minimumFoldedSliceCount {
                for visibleIdx in runStart ..< index {
                    items.append(.card(visibleHeaders[visibleIdx]))
                }
            } else {
                let startID = visibleHeaders[runStart].id
                let endID = visibleHeaders[index - 1].id
                items.append(.foldedRange(id: "folded:\(startID):\(endID)", count: runLength))
            }
        }
        return items
    }
}

// MARK: - ThreadFoldedMessagesBanner

/// Lightweight interactive row replacing a folded intermediate slice in a mega-thread.
struct ThreadFoldedMessagesBanner: View {
    @Environment(\.brevTheme) private var theme

    let count: Int
    let onRevealMore: () -> Void
    let onRevealAll: () -> Void

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            Button(action: onRevealMore) {
                HStack(spacing: BrevSpacing.xs) {
                    Image(systemName: "rectangle.expand.vertical")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent.color)
                    Text("Show \(count) earlier messages", bundle: .module)
                        .brevFont(.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(theme.textSecondary.color)
                    Spacer(minLength: BrevSpacing.xs)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if count > ThreadConversationWindowPolicy.revealStepCount {
                Button(action: onRevealAll) {
                    Text("Show All", bundle: .module)
                        .brevFont(.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(theme.accent.color)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                .fill(theme.bgSecondary.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous)
                .stroke(theme.border.color, lineWidth: 0.5)
        )
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.xs)
    }
}
