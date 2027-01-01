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

/// A bulk change that the server accepted for some of the messages before it failed for the rest.
///
/// A backend throws this only when at least one message was changed and at least one was not. It has already
/// updated its own store for `completedMessageIDs`, so a caller must keep those changes on screen and undo
/// only the others. When nothing was changed, the backend throws the plain error instead.
public struct PartialMutationError: Error, LocalizedError {
    /// The messages the server confirmed, in the order they were requested.
    public let completedMessageIDs: [MessageHeader.ID]
    /// Why the remaining messages were not changed.
    public let underlying: any Error

    /// Creates an error for a change that reached only `completedMessageIDs`.
    public init(completedMessageIDs: [MessageHeader.ID], underlying: any Error) {
        self.completedMessageIDs = completedMessageIDs
        self.underlying = underlying
    }

    public var errorDescription: String? {
        underlying.localizedDescription
    }

    /// The reason behind `error`, without the partial-success wrapper. Use it before matching on error cases.
    public static func reason(for error: any Error) -> any Error {
        (error as? PartialMutationError)?.underlying ?? error
    }
}
