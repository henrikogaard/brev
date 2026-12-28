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

import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// A message that goes out later: what it is, who gets it and when. When Brev
/// isn't sure that it was sent, the row says why and offers to send it again.
struct ScheduledOutboxRow: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    let entry: PendingScheduledSend
    let isBusy: Bool
    let canEdit: Bool
    /// Chooses another time, or for a message to look at, sends it again.
    let onChange: () -> Void
    /// Takes the message off the schedule. It stays as a draft.
    let onMoveToDrafts: () -> Void

    private var canAct: Bool { canEdit && !isBusy && entry.state != .delivering }

    #if os(macOS)
    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            summary
            if canEdit, entry.state != .delivering {
                HStack(spacing: BrevSpacing.sm) {
                    BrevButton(verbatim: changeTitle, style: .secondary, size: .compact, action: onChange)
                    BrevButton(verbatim: draftsTitle, style: .tertiary, size: .compact, action: onMoveToDrafts)
                }
                .disabled(!canAct)
            }
        }
        .padding(.vertical, BrevSpacing.xxs)
    }
    #else
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                Button(action: onChange) {
                    summary
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(canAct ? changeTitle : "")
                if canEdit, entry.state == .needsReview {
                    BrevButton(verbatim: changeTitle, style: .secondary, size: .compact, action: onChange)
                }
            }
            if canEdit, entry.state != .delivering {
                BrevOverflowMenu(label: String(localized: "Actions for \(title)", bundle: .module)) {
                    Button(changeTitle, systemImage: "clock", action: onChange)
                    Button(draftsTitle, systemImage: "doc.text", action: onMoveToDrafts)
                }
                .padding(.trailing, -BrevSpacing.md)
            }
        }
        .disabled(!canAct)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canAct {
                Button(draftsTitle, systemImage: "doc.text", action: onMoveToDrafts)
                    .tint(theme.semanticAccent.color)
            }
        }
    }
    #endif

    private var summary: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: title)
                .brevFont(.body)
                .fontWeight(.medium)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
            if !entry.recipients.isEmpty {
                Text("to \(entry.recipients.formatted(.list(type: .and).locale(locale)))", bundle: .module)
                    .outboxDetail()
                    .lineLimit(1)
            }
            state
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var state: some View {
        switch entry.state {
        case .waiting:
            Text("Sends \(formatted(entry.scheduledFor))", bundle: .module).outboxDetail()
            if let problem = entry.lastError {
                Text(verbatim: problem).outboxDetail()
            }
            if let retry = entry.nextAttemptAt {
                Text("Next try: \(formatted(retry))", bundle: .module).outboxDetail()
            }
        case .delivering:
            HStack(spacing: BrevSpacing.sm) {
                ProgressView().controlSize(.small)
                Text(verbatim: String(localized: "sendingNow.status", defaultValue: "Sending…", bundle: .module))
                    .outboxDetail()
            }
        case .needsReview:
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(theme.danger.color)
                    .accessibilityHidden(true)
                Text(verbatim: entry.lastError ?? Self.uncertain)
                    .outboxDetail()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .imageScale(.small)
        }
    }

    private var title: String {
        entry.subject.isEmpty ? String(localized: "Scheduled message", bundle: .module) : entry.subject
    }

    private var changeTitle: String {
        entry.state == .needsReview
            ? String(localized: "Send Again…", bundle: .module)
            : String(localized: "Change Time…", bundle: .module)
    }

    private var draftsTitle: String { String(localized: "Move to Drafts", bundle: .module) }

    private static var uncertain: String {
        String(localized: "Look in Sent before you send this message again.", bundle: .module)
    }

    private func formatted(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(locale: locale, timeZone: timeZone)
                .weekday(.abbreviated).month(.abbreviated).day().hour().minute()
        )
    }
}
