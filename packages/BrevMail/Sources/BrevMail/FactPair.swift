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

/// Two short facts with a dot between them, or one under the other when they don't fit on one line, so that no line
/// starts or ends with the dot.
struct FactPair: View {
    let first: Text
    let second: Text?

    var body: some View {
        if let second {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
                    first
                    Text(verbatim: "·").accessibilityHidden(true)
                    second
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 0) {
                    first
                    second
                }
            }
        } else {
            first
        }
    }
}
