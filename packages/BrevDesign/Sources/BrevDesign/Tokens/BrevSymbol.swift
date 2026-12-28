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

/// Symbols that depend on how the system draws its own controls.
public enum BrevSymbol {
    /// The "…" on a button in a bar or a swipe that opens a menu with more actions.
    ///
    /// iOS 26 and macOS 26 draw their own shape around a bar button, so the dots
    /// stand alone there. Earlier systems need the circle to show a button. Menus
    /// in the content always have plain dots; see ``BrevOverflowMenu``.
    public static var more: String {
        if #available(iOS 26, macOS 26, *) {
            return "ellipsis"
        }
        return "ellipsis.circle"
    }
}
