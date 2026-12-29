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

#if os(iOS)
import UIKit
#endif

/// What the mail window has room for, so Settings leaves out choices that would change nothing.
@MainActor
enum SettingsWindowPolicy {
    /// Whether a message can stand beside or below the list: on a Mac, an iPad and an unfolded iPhone.
    static var hasRoomForReadingPane: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad || UIApplication.shared.connectedScenes.contains {
            ($0 as? UIWindowScene)?.traitCollection.horizontalSizeClass == .regular
        }
        #else
        true
        #endif
    }
}
