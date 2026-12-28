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

/// Keeps the messages of one answer apart.
///
/// An agent often says what it will do, uses a tool and then answers. Its text comes in pieces, without a line break
/// between the two messages.
struct ACPAnswerText {
    private var hasText = false
    private var messageID: String?
    private var isPaused = false

    /// A tool call has started, so the next text is a new message.
    mutating func pause() { isPaused = true }

    /// Returns the next piece of text, after a blank line if it starts a new message.
    ///
    /// - Parameter messageID: The message this piece is part of, from agents that say so.
    mutating func adding(_ text: String, messageID: String?) -> String {
        let isNewMessage = hasText && (isPaused || messageID != self.messageID)
        (hasText, self.messageID, isPaused) = (true, messageID, false)
        return isNewMessage ? "\n\n" + text : text
    }
}
