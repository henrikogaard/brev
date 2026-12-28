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

import UIKit
import UserNotifications
import UserNotificationsUI

/// The expanded new-mail notification: who wrote, what about, how the message
/// starts and, with several accounts, which one it came to. Uses the system's
/// colours, because the extension links no Brev packages.
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private static let avatarSize: CGFloat = 40

    private let avatarLabel = UILabel()
    private let senderLabel = UILabel()
    private let dateLabel = UILabel()
    private let subjectLabel = UILabel()
    private let snippetLabel = UILabel()
    private let accountLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
    }

    func didReceive(_ notification: UNNotification) {
        configure(with: notification.request.content, fallbackDate: notification.date)
    }

    private func setupUI() {
        view.backgroundColor = .systemBackground

        style(avatarLabel, .headline, weight: .semibold, color: .label, maximumPointSize: 24)
        avatarLabel.textAlignment = .center
        avatarLabel.backgroundColor = .systemGray5
        avatarLabel.layer.cornerRadius = Self.avatarSize / 2
        avatarLabel.clipsToBounds = true
        avatarLabel.isAccessibilityElement = false

        style(senderLabel, .subheadline, weight: .semibold, color: .label)
        style(dateLabel, .caption1, color: .secondaryLabel)
        dateLabel.setContentHuggingPriority(.required, for: .horizontal)
        dateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        style(subjectLabel, .subheadline, color: .label, lines: 2)
        style(snippetLabel, .footnote, color: .secondaryLabel, lines: 6)
        style(accountLabel, .caption1, color: .secondaryLabel)

        let headline = UIStackView(arrangedSubviews: [senderLabel, dateLabel])
        headline.alignment = .firstBaseline
        headline.spacing = 8
        let text = UIStackView(arrangedSubviews: [headline, subjectLabel, snippetLabel, accountLabel])
        text.axis = .vertical
        text.spacing = 4
        text.setCustomSpacing(8, after: subjectLabel)
        text.setCustomSpacing(10, after: snippetLabel)
        let page = UIStackView(arrangedSubviews: [avatarLabel, text])
        page.alignment = .top
        page.spacing = 12
        page.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page)

        NSLayoutConstraint.activate([
            avatarLabel.widthAnchor.constraint(equalToConstant: Self.avatarSize),
            avatarLabel.heightAnchor.constraint(equalToConstant: Self.avatarSize),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            page.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        ])
    }

    private func configure(with content: UNNotificationContent, fallbackDate: Date) {
        let info = content.userInfo
        let sender = info["senderName"] as? String ?? content.title
        senderLabel.text = sender
        avatarLabel.text = senderInitials(from: sender)
        subjectLabel.text = info["subject"] as? String ?? content.subtitle
        // The body repeats the subject, so a message without a text shows none.
        snippetLabel.text = info["snippet"] as? String ?? (info["subject"] == nil ? content.body : nil)
        snippetLabel.isHidden = snippetLabel.text?.isEmpty ?? true
        dateLabel.text = relativeDate(from: info["date"] as? String, fallbackDate: fallbackDate)
        showAccount(named: info["accountName"] as? String, color: accountColor(from: info))
    }

    /// The account's name after a dot in its colour. Left out with one account.
    private func showAccount(named name: String?, color: UIColor?) {
        accountLabel.isHidden = name == nil
        guard let name else { return }
        let text = NSMutableAttributedString()
        if let color, let dot = UIImage(
            systemName: "circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(font: accountLabel.font, scale: .small)
        ) {
            text.append(NSAttributedString(attachment: NSTextAttachment(
                image: dot.withTintColor(color, renderingMode: .alwaysOriginal)
            )))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: name))
        accountLabel.attributedText = text
        accountLabel.accessibilityLabel = name
    }

    private func accountColor(from info: [AnyHashable: Any]) -> UIColor? {
        guard let light = (info["accountColorLight"] as? String).flatMap(Self.color(hex:)),
              let dark = (info["accountColorDark"] as? String).flatMap(Self.color(hex:))
        else { return nil }
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    private static func color(hex: String) -> UIColor? {
        let digits = hex.drop { $0 == "#" }.prefix(6)
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return UIColor(
            red: CGFloat(value >> 16 & 0xFF) / 255,
            green: CGFloat(value >> 8 & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    private func senderInitials(from name: String) -> String {
        let components = name.split(separator: " ")
        if components.count >= 2 {
            return String(components[0].prefix(1) + components[1].prefix(1)).uppercased()
        }
        return String(name.prefix(1)).uppercased()
    }

    private func relativeDate(from dateString: String?, fallbackDate: Date) -> String {
        let date = dateString.flatMap(Self.iso8601Formatter.date(from:))
            ?? fallbackDate
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private static let iso8601Formatter = ISO8601DateFormatter()

    /// Gives a label a system font that follows Dynamic Type.
    private func style(
        _ label: UILabel,
        _ style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        color: UIColor,
        lines: Int = 1,
        maximumPointSize: CGFloat? = nil
    ) {
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: style).pointSize, weight: weight)
        let metrics = UIFontMetrics(forTextStyle: style)
        label.font = maximumPointSize.map { metrics.scaledFont(for: font, maximumPointSize: $0) }
            ?? metrics.scaledFont(for: font)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = lines
    }
}
