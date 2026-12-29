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
import Testing

@Suite("Titles of buttons that ask first")
struct BrevActionTitleTests {
    @Test("three dots follow the title without a space in English")
    func english() {
        #expect("Insert Link".askingFirst == "Insert Link…")
    }

    @Test("the dots on a bar button are always one of the system's two shapes")
    func moreSymbol() {
        if #available(iOS 26, macOS 26, *) {
            #expect(BrevSymbol.more == "ellipsis")
        } else {
            #expect(BrevSymbol.more == "ellipsis.circle")
        }
    }
}
