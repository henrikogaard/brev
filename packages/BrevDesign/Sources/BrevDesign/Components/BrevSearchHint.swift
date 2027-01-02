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

import BrevThemes
import SwiftUI

#if os(iOS)
import UIKit

public extension View {
    /// Shows the hint in the system's search field in the theme's secondary text color. Use it next to `searchable`.
    ///
    /// iOS ignores a color on the prompt itself, and its own gray can be as low as 3:1 on a dark iPad field.
    func brevSearchHint() -> some View {
        background { SearchHintColor().accessibilityHidden(true) }
    }
}

/// Finds the search field of the page it is on and colors the hint.
private struct SearchHintColor: UIViewControllerRepresentable {
    @Environment(\.brevTheme) private var theme

    func makeUIViewController(context: Context) -> Finder {
        Finder()
    }

    func updateUIViewController(_ finder: Finder, context: Context) {
        finder.color = UIColor(theme.textSecondary.color)
        finder.apply()
    }

    final class Finder: UIViewController {
        var color: UIColor?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.isHidden = true
        }

        // SwiftUI can add the search field after this view, so look again when the page appears or changes size.
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            apply()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            apply()
        }

        func apply() {
            guard let color, let field = searchField, let hint = field.attributedPlaceholder, hint.length > 0,
                  hint.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor != color
            else { return }
            field.attributedPlaceholder = NSAttributedString(string: hint.string, attributes: [.foregroundColor: color])
        }

        private var searchField: UISearchTextField? {
            var page: UIViewController? = self
            while let current = page {
                if let search = current.navigationItem.searchController { return search.searchBar.searchTextField }
                page = current.parent
            }
            return nil
        }
    }
}
#endif
