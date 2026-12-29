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

import BrevSettings
import Foundation

enum TemplatePickerPresentation {
    static func visibleTemplates(
        settings: MessageTemplateSettings,
        accountID: String?,
        searchText: String
    ) -> [MessageTemplate] {
        let templates = settings.templates(for: accountID)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return templates }
        return templates.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.body.localizedCaseInsensitiveContains(query)
                || ($0.subject?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    /// The subject and the start of the text on one line.
    static func preview(of template: MessageTemplate) -> String {
        [template.subject ?? "", template.body.split(whereSeparator: \.isWhitespace).joined(separator: " ")]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// The open message as a new template: only what the person wrote. A reply
    /// or a forward keeps no subject, because that belongs to the other message.
    static func template(
        named name: String,
        writtenText: String,
        subject: String,
        answersMessage: Bool
    ) -> MessageTemplate {
        let subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return MessageTemplate(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            body: writtenText.trimmingCharacters(in: .whitespacesAndNewlines),
            subject: subject.isEmpty || answersMessage ? nil : subject
        )
    }
}
