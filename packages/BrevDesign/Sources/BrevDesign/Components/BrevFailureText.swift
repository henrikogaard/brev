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

public extension String {
    /// This sentence, then the reason the error gives, if it gives one:
    /// “Couldn't refresh mail. The connection was lost.”
    func explained(by error: any Error) -> String {
        explained(by: error.localizedDescription)
    }

    /// This sentence, then `reason` when there is one.
    func explained(by reason: String) -> String {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return reason.isEmpty ? self : "\(self) \(reason)"
    }
}
