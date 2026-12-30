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
import CoreGraphics

/// The medium macOS type scale for the two mail navigation columns.
/// BrevFont adjusts chrome for the saved text size. Explicit row fonts use the same delta.
struct MailListTypography {
    let density: MailboxListDensity

    var isCompact: Bool { density == .compact }
    var folder: CGFloat { isCompact ? 12 : 15 }
    var section: CGFloat { isCompact ? 11 : 14 }
    var folderCount: CGFloat { isCompact ? 11 : 12 }
    var symbol: CGFloat { isCompact ? 12 : 14 }
    var folderSymbol: CGFloat { isCompact ? symbol : 16 }
    var title: CGFloat { isCompact ? 13 : 23 }
    var titleCount: CGFloat { isCompact ? 11 : 17 }
    var context: CGFloat { isCompact ? 11.5 : 13 }
    var searchSize: BrevSearchFieldSize { isCompact ? .compact : .full }

    func sender(_ size: MailboxTextSize) -> CGFloat {
        isCompact ? max(12, size.bodyPointSize - 2) : size.bodyPointSize
    }

    func subject(_ size: MailboxTextSize) -> CGFloat {
        isCompact ? preview(size) : size.listTitlePointSize
    }

    func preview(_ size: MailboxTextSize) -> CGFloat {
        isCompact ? max(11.5, size.listDetailPointSize - 1) : size.listDetailPointSize
    }

    func childSender(_ size: MailboxTextSize) -> CGFloat {
        isCompact ? subject(size) : max(11.5, size.listTitlePointSize - 0.5)
    }

    func childDetail(_ size: MailboxTextSize) -> CGFloat {
        isCompact ? timestamp(size) : max(11.5, size.captionPointSize)
    }

    func timestamp(_ size: MailboxTextSize) -> CGFloat {
        isCompact ? max(11, size.listDetailPointSize - 1.5) : max(12, size.listDetailPointSize)
    }
}
