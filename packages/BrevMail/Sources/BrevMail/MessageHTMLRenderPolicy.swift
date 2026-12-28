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

enum MessageHTMLRenderPolicy {
    static func shouldImportAttributedHTML(
        _ html: String?,
        useRichRenderer: Bool,
        allowRemoteContent: Bool
    ) -> Bool {
        guard let html, !html.isEmpty else { return false }
        guard !useRichRenderer else { return false }
        return allowRemoteContent || !MessageRemoteContentDetector.hasRemoteAssets(html)
    }
}

struct MessageRemoteContentRenderState: Equatable, Sendable {
    /// Also true when no remote asset was recognized. That is not consent, so a
    /// web view must follow `hasConsent` instead.
    let allowsRemoteContent: Bool
    /// The reader allowed remote content for this message, its sender or all mail.
    let hasConsent: Bool
    let isBlocked: Bool
    let senderDomain: String?
    let trustedSenderSource: TrustedSenderSource?
    let report: MessageRemoteContentAssetReport
}

enum MessageRemoteContentRenderPolicy {
    static func state(
        html: String,
        report preparedReport: MessageRemoteContentAssetReport? = nil,
        senderEmail: String,
        useRichRenderer: Bool = true,
        allowRemoteContentDefault: Bool,
        allowRemoteContentForTrustedSenders: Bool = false,
        trustedSenders: TrustedSenderEvaluator = .empty,
        senderAuthenticationFailed: Bool = false,
        loadOnce: Bool,
        policy: RemoteContentPolicy
    ) -> MessageRemoteContentRenderState {
        let report = preparedReport ?? MessageRemoteContentDetector.remoteAssetReport(html)
        let hosts = report.hosts
        let hasRemoteAssets = report.hasRemoteAssets
        // Settings disables both automatic remote-image preferences while rich HTML
        // rendering is off; enforce the same gate here so disabled toggles cannot
        // auto-fetch remote assets in the native importer. Explicit per-message
        // "Load Images" (loadOnce) and sender/domain allowlists still apply.
        let effectiveAllowRemoteDefault = useRichRenderer && allowRemoteContentDefault
        let effectiveAllowTrustedSenders = useRichRenderer && allowRemoteContentForTrustedSenders
        let allowedByPolicy = policy.allows(senderEmail: senderEmail, resourceHost: nil)
            || (!hosts.isEmpty && hosts.allSatisfy { policy.allows(senderEmail: senderEmail, resourceHost: $0) })
        let trustedSenderSource = effectiveAllowTrustedSenders
            ? trustedSenders.trustSource(
                for: senderEmail,
                senderAuthenticationFailed: senderAuthenticationFailed
            )
            : nil
        let hasConsent = effectiveAllowRemoteDefault
            || loadOnce
            || allowedByPolicy
            || trustedSenderSource != nil
        let allowsRemoteContent = !hasRemoteAssets || hasConsent

        return MessageRemoteContentRenderState(
            allowsRemoteContent: allowsRemoteContent,
            hasConsent: hasConsent,
            isBlocked: hasRemoteAssets && !allowsRemoteContent,
            senderDomain: RemoteContentPolicy.senderDomain(for: senderEmail),
            trustedSenderSource: trustedSenderSource,
            report: report
        )
    }
}

struct MessageRemoteContentPrivacyCopy: Equatable, Sendable {
    let title: String
    let explanation: String
    let primaryActionTitle: String
}

enum MessageRemoteContentPrivacyPresentation {
    static func resolve(_ report: MessageRemoteContentAssetReport) -> MessageRemoteContentPrivacyCopy {
        let trackers = MessageTrackerNote.text(trackerCount: report.likelyTrackerCount)
        // A message whose only pictures are trackers has nothing else to show.
        let images = report.assetCount > report.likelyTrackerCount || trackers == nil
            ? String(localized: "Images are not loaded", bundle: .module)
            : nil
        return MessageRemoteContentPrivacyCopy(
            title: [images, trackers].compactMap(\.self).joined(separator: " · "),
            explanation: String(
                localized: "Loading them tells \(hostSummary(report.hosts)) that you opened this message, and roughly where you are.",
                bundle: .module
            ),
            primaryActionTitle: String(localized: "Load Images", bundle: .module)
        )
    }

    private static func hostSummary(_ hosts: [String]) -> String {
        guard !hosts.isEmpty else { return String(localized: "the sender", bundle: .module) }
        if hosts.count == 1 {
            return hosts[0]
        }
        if hosts.count <= 3 {
            return list(hosts)
        }
        let leading = hosts.prefix(3).joined(separator: ", ")
        let remaining = hosts.count - 3
        return remaining == 1
            ? String(localized: "\(leading), and 1 other site", bundle: .module)
            : String(localized: "\(leading), and \(remaining) other sites", bundle: .module)
    }

    private static func list(_ values: [String]) -> String {
        guard let last = values.last else { return "" }
        let leading = values.dropLast()
        if leading.isEmpty { return last }
        let first = leading[leading.startIndex]
        if leading.count == 1 {
            return String(localized: "\(first) and \(last)", bundle: .module)
        }
        // Callers pass at most three hosts, so the list here is exactly three.
        let second = leading[leading.index(after: leading.startIndex)]
        return String(localized: "\(first), \(second), and \(last)", bundle: .module)
    }
}
