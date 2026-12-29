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

import Foundation

/// The paper a PDF is laid out for.
enum MailPaper {
    /// Letter where people use it, A4 everywhere else (the list is CLDR's `paperSize`).
    static func size(for locale: Locale) -> CGSize {
        let letterRegions: Set = [
            "BZ", "CA", "CL", "CO", "CR", "GT", "MX", "NI", "PA", "PH", "PR", "SV", "US", "VE",
        ]
        return letterRegions.contains(locale.region?.identifier ?? "")
            ? CGSize(width: 612, height: 792)
            : CGSize(width: 595, height: 842)
    }
}
