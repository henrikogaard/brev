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

import BrevDesign
import SwiftUI

/// The sender line of a message row: the name, and the paperclip and time at the trailing edge. Where the time
/// would leave the name less than its minimum width, the time gets a line of its own.
///
/// `ViewThatFits` built and measured both arrangements for every row, a tenth of what a new row costs while
/// scrolling. A long name is shortened: it never pushes the time down, so rows keep the same height.
struct MessageListSenderLine: Layout {
    var senderMinimumWidth = MessageListSenderPresentation.minimumWidth
    var spacing = BrevSpacing.xs
    var lineSpacing = BrevSpacing.xxs

    /// Whether the name and a `tail` this wide share a line of `width`.
    func sharesLine(tail: CGFloat, in width: CGFloat) -> Bool {
        senderMinimumWidth + spacing + tail <= width
    }

    func makeCache(subviews: Subviews) -> CGSize {
        subviews.last?.sizeThatFits(.unspecified) ?? .zero
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache tail: inout CGSize) -> CGSize {
        guard let sender = subviews.first else { return .zero }
        let width = max(
            proposal.width ?? sender.sizeThatFits(.unspecified).width + spacing + tail.width,
            max(senderMinimumWidth, tail.width)
        )
        if sharesLine(tail: tail.width, in: width) {
            let name = sender.sizeThatFits(ProposedViewSize(width: width - spacing - tail.width, height: nil))
            return CGSize(width: width, height: max(name.height, tail.height))
        }
        let name = sender.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: name.height + lineSpacing + tail.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache tail: inout CGSize) {
        guard let sender = subviews.first, let time = subviews.last else { return }
        if sharesLine(tail: tail.width, in: bounds.width) {
            sender.place(
                at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: bounds.width - spacing - tail.width, height: nil)
            )
            time.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(tail))
        } else {
            sender.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
            time.place(
                at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing, proposal: ProposedViewSize(tail)
            )
        }
    }
}
