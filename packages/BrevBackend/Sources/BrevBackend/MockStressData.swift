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

public extension MockBackend {
    /// Opt-in synthetic message count configured via `BREV_MOCK_EXTRA_MESSAGES`
    /// for high-volume scroll/search evaluation (`0` by default so unit and
    /// snapshot tests remain deterministic).
    static var configuredExtraMessageCount: Int {
        guard let raw = ProcessInfo.processInfo.environment["BREV_MOCK_EXTRA_MESSAGES"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            let parsed = Int(raw),
            parsed > 0 else {
            return 0
        }
        return min(parsed, 25000)
    }

    /// Whether `BREV_MOCK_ATTACHED_DRAFT=1` asks for a draft with a file. UI tests use it, because the system file
    /// picker has no files to offer on a new simulator.
    static var isAttachedDraftRequested: Bool {
        ProcessInfo.processInfo.environment["BREV_MOCK_ATTACHED_DRAFT"] == "1"
    }

    /// Saves one synthetic message with an attached file in Drafts.
    /// - Returns: The saved draft.
    @discardableResult
    func saveAttachedDraft() async throws -> Draft {
        let id = UUID().uuidString
        let attachmentID = try await uploadAttachment(
            draftID: id,
            data: Data("Skis, wool socks, coffee\n".utf8),
            filename: "Packing list.txt",
            mimeType: "text/plain"
        )
        return try await save(draft: Draft(
            id: id,
            to: [Correspondent(name: "Kari Nordmann", email: "kari@example.org")],
            subject: "Packing list for Hemsedal",
            htmlBody: "Here is what we need for the trip.",
            attachmentIDs: [attachmentID]
        ))
    }

    /// Generates `extraCount` realistic synthetic messages spanning multiple
    /// senders, multi-message threads, Norwegian/English subjects, empty
    /// snippets, attachments, and HTML layout/data-table showcase emails.
    static func highVolumeSeed(
        extraCount: Int,
        baseFolders: [Folder],
        baseMessages: [String: [MessageHeader]],
        accountEmail: String,
        idPrefix: String = "stress"
    ) -> (folders: [Folder], messagesByFolder: [String: [MessageHeader]]) {
        guard extraCount > 0 else { return (baseFolders, baseMessages) }

        var byFolder = baseMessages
        let me = Correspondent(name: "Henrik Øgård", email: accountEmail)
        let now = Date()

        let showcaseInbox: [MessageHeader] = [
            MessageHeader(
                id: "\(idPrefix)-ms365-invoice",
                threadID: "\(idPrefix)-thread-ms365",
                folderID: "inbox",
                from: Correspondent(name: "Microsoft", email: "microsoft-noreply@microsoft.com"),
                to: [me],
                subject: "View your Microsoft 365 Business Basic invoice",
                snippet: "Sign in to the Microsoft 365 admin center to view your invoice for Stavanger Dykkerklubb.",
                date: now.addingTimeInterval(-420),
                isRead: false,
                hasAttachments: false,
                labels: ["\\Inbox", "\\Important"]
            ),
            MessageHeader(
                id: "\(idPrefix)-data-table",
                threadID: "\(idPrefix)-thread-q4-summary",
                folderID: "inbox",
                from: Correspondent(name: "Økonomi & Revisjon AS", email: "faktura@okonomi-revisjon.no"),
                to: [me],
                subject: "Kvartalsrapport Q4 — fakturagrunnlag og nøkkeltall",
                snippet: "Vedlagt oversikt over driftskostnader, lisenser og MVA-oppgjør for fjerde kvartal.",
                date: now.addingTimeInterval(-900),
                isRead: false,
                hasAttachments: true,
                labels: ["\\Inbox", "Finance"]
            ),
            MessageHeader(
                id: "\(idPrefix)-remote-images",
                threadID: "\(idPrefix)-thread-newsletter-hero",
                folderID: "inbox",
                from: Correspondent(name: "\"Porkbun Support Dept.\"", email: "support@porkbun.com"),
                to: [me],
                subject: "porkbun.com | domain renewal & DNSSEC report",
                snippet: "Your domains renewed cleanly with DNSSEC enabled. Click below to review receipts.",
                date: now.addingTimeInterval(-1500),
                isRead: true,
                hasAttachments: false,
                labels: ["\\Inbox"]
            ),
            MessageHeader(
                id: "\(idPrefix)-empty-snippet",
                threadID: "\(idPrefix)-thread-capacities",
                folderID: "inbox",
                from: Correspondent(name: "Capacities Feedback", email: "feedback@capacities.io"),
                to: [me],
                subject: "New comment on \"Formula Column\"",
                snippet: "",
                date: now.addingTimeInterval(-2100),
                isRead: true,
                hasAttachments: false,
                labels: ["\\Inbox"]
            )
        ]

        let senders: [(name: String?, email: String)] = [
            ("Stripe", "notifications@stripe.com"),
            ("Klarna", "noreply@klarna.no"),
            ("Linear", "notifications@linear.app"),
            ("GitHub", "noreply@github.com"),
            ("FINN", "varsel@finn.no"),
            ("Gigahost AS", "faktura@gigahost.no"),
            ("App Store Connect", "no_reply@email.apple.com"),
            ("Søren Ødegård", "soren.odegard@nordic-cloud.no"),
            ("Åse Bjørklund", "ase.bjorklund@stavanger-havn.no"),
            ("Håkon Vestergaard", "hakon@vestergaard-design.no"),
            ("Sigrid Moen", "sigrid.moen@example.org"),
            ("Sportfishtackle.no", "newsletter@sportfishtackle.no"),
            ("MENY", "trumf@meny.no"),
            ("Aurora", "security@auroradocs.eu"),
            ("Fussy", "cesca@getfussy.com"),
            (nil, "no-reply@ogard.cloud"),
            (nil, "no-reply@asendia.com"),
            ("HCL-051229", "alerts@fibaro.local"),
            ("Melvin Hagberg", "melvin@scape.studio"),
            ("Ann Lindholm", "ann@example.com"),
            ("Joann Solberg", "joann@example.com"),
            ("Marcus Rodriguez-Whitfield", "marcus.whitfield@northwind-energy.example")
        ]

        let subjectTemplates: [(subject: String, snippet: String)] = [
            ("Faktura #%d fra Gigahost AS", "Du har mottatt en ny faktura. Vedlagt finner du fakturagrunnlag og KID-nummer."),
            (
                "An API key for your Stripe account was rotated (#%d)",
                "If this was intentional, you can safely ignore this email."
            ),
            ("Upcoming due date for Wolt — order #%d", "Your payment of 410,77 kr is due this week. Open Klarna to review."),
            ("Nye annonser: guideline — treff #%d", "Hei Henrik! Du har nye treff i søket ditt på FINN Torget."),
            (
                "Linear checks failed: perf/search-scroll (#%d)",
                "You have 1 unread notification on Linear. Open your inbox to inspect CI."
            ),
            (
                "Hytte weekend in Hemsedal — logistics update #%d",
                "Updated packing list and ferry times for the Stavanger–Hemsedal drive."
            ),
            ("Kvittering for kjøp hos MENY #%d", "Takk for handelen! Trippel-Trumf bonus registrert på kontoen din."),
            (
                "[pve01] Host health change — node check #%d",
                "Host: pve01.ogard.cloud system/failed-units: all systemd units healthy."
            ),
            (
                "Fibaro System - Notification of battery status #%d",
                "Warning: device Temperatursensor in room Bad has low battery."
            ),
            (
                "Version 0.3.%d for Brev Mail has completed processing",
                "Your build is ready for TestFlight internal testing in App Store Connect."
            ),
            ("New comment on \"Formula Column\" (#%d)", ""),
            (
                "Kvartalsvis sikkerhetsrevisjon og tilgangslogg #%d",
                "Ingen avvik funnet i månedlig gjennomgang av IMAP/SMTP- og OAuth-klienter."
            ),
            (
                "Delivery Attempt for Your Order #%d",
                "Track Your Shipments online or schedule a pickup at your local post office."
            ),
            (
                "Microsoft 365 subscription renewal notice #%d",
                "Review your Microsoft 365 Business Basic billing preferences before renewal."
            )
        ]

        let existingFolderIDs = Set(baseFolders.map(\.id))
        var generatedByFolder: [String: [MessageHeader]] = [:]
        for idx in 0 ..< extraCount {
            let bucket = idx % 100
            let chosenFolderID: String
            if bucket < 60 {
                chosenFolderID = "inbox"
            } else if bucket < 80, existingFolderIDs.contains("archive") {
                chosenFolderID = "archive"
            } else if bucket < 90, existingFolderIDs.contains("sent") {
                chosenFolderID = "sent"
            } else if existingFolderIDs.contains("archive-newsletters") {
                chosenFolderID = "archive-newsletters"
            } else {
                chosenFolderID = "inbox"
            }

            let sender = senders[idx % senders.count]
            let template = subjectTemplates[(idx * 7 + idx / 5) % subjectTemplates.count]
            let isMultiMessageThread = (idx % 6 == 0) || (idx % 6 == 1) || (idx % 6 == 2 && (idx / 6) % 2 == 0)
            let threadGroup = idx / 6
            let threadID = isMultiMessageThread
                ? "\(idPrefix)-thread-group-\(chosenFolderID)-\(threadGroup)"
                : "\(idPrefix)-thread-\(idx)"

            let ageSeconds: TimeInterval
            if idx < 40 {
                ageSeconds = TimeInterval(3600 + idx * 900)
            } else if idx < 180 {
                ageSeconds = TimeInterval(86400 + (idx - 40) * 3200)
            } else {
                ageSeconds = TimeInterval(7 * 86400 + (idx - 180) * 7200)
            }

            let subject = String(format: template.subject, 1000 + idx)
            let snippet = (idx % 11 == 0) ? "" : template.snippet
            let isRead = (idx % 5 != 0)
            let hasAttachments = (idx % 7 == 0)
            let isFlagged = (idx % 17 == 0)
            var labels: [String] = []
            if chosenFolderID == "inbox" {
                labels.append("\\Inbox")
                if idx % 9 == 0 { labels.append("Work") }
                if idx % 13 == 0 { labels.append("Receipts") }
            }

            let header = MessageHeader(
                id: "\(idPrefix)-msg-\(idx)",
                threadID: threadID,
                folderID: chosenFolderID,
                from: Correspondent(name: sender.name, email: sender.email),
                to: [me],
                subject: subject,
                snippet: snippet,
                date: now.addingTimeInterval(-ageSeconds),
                isRead: isRead,
                isFlagged: isFlagged,
                hasAttachments: hasAttachments,
                labels: labels
            )
            generatedByFolder[chosenFolderID, default: []].append(header)
        }

        if idPrefix == "stress" {
            let existingInbox = byFolder["inbox"] ?? []
            byFolder["inbox"] = showcaseInbox + existingInbox + (generatedByFolder["inbox"] ?? [])
        } else {
            let existingInbox = byFolder["inbox"] ?? []
            byFolder["inbox"] = existingInbox + (generatedByFolder["inbox"] ?? [])
        }
        for (folderID, extras) in generatedByFolder where folderID != "inbox" {
            byFolder[folderID] = (byFolder[folderID] ?? []) + extras
        }

        let updatedFolders = baseFolders.map { folder -> Folder in
            guard let messages = byFolder[folder.id], !messages.isEmpty else { return folder }
            let unread = messages.reduce(into: 0) { count, msg in
                if !msg.isRead { count += 1 }
            }
            return Folder(
                id: folder.id,
                name: folder.name,
                role: folder.role,
                parentID: folder.parentID,
                unreadCount: unread,
                totalCount: max(folder.totalCount, messages.count)
            )
        }

        return (updatedFolders, byFolder)
    }

    /// Returns realistic rich HTML bodies for synthetic stress-test messages.
    static func stressBody(for messageID: String) -> MessageBody? {
        if messageID.hasSuffix("-ms365-invoice") {
            let html = """
            <table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0">
              <tr><td style="padding:12px 0;font-size:15px;font-weight:600;">Microsoft</td></tr>
              <tr><td>
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0">
                  <tr>
                    <th align="left" style="font-weight:normal;text-align:left;padding:0;">
                      <h1 style="margin:0 0 12px 0;font-size:26px;line-height:1.25;">Sign in to view your Microsoft 365 Business Basic invoice</h1>
                      <p style="margin:0 0 18px 0;">Your Microsoft 365 Business Basic invoice is now available in the Microsoft 365 admin center. Sign in to view it.</p>
                    </th>
                  </tr>
                  <tr>
                    <td style="padding:8px 0 20px 0;">
                      <table role="presentation" cellspacing="0" cellpadding="0" border="0">
                        <tr><td style="padding:10px 18px;border:1px solid #666;border-radius:6px;"><a href="https://admin.microsoft.com">View your invoice &gt;</a></td></tr>
                      </table>
                    </td>
                  </tr>
                  <tr>
                    <td style="padding:12px 0;">
                      <p>If you've already paid, disregard this email.</p>
                      <p>If you're set up to pay by credit card, no action is required—we'll charge your card within 24 hours of the invoice date.</p>
                      <p>To review changes made to this subscription, go to the subscription history in the Microsoft 365 admin center.</p>
                    </td>
                  </tr>
                  <tr>
                    <td style="padding:16px 0 8px 0;">
                      <h2 style="margin:0 0 10px 0;font-size:18px;">Additional resources</h2>
                      <ul>
                        <li>Learn more about your invoice</li>
                        <li>Learn more about how to navigate your invoices</li>
                        <li>Change the way you receive invoices</li>
                        <li>Change your payment method</li>
                        <li>Change your billing address</li>
                      </ul>
                    </td>
                  </tr>
                  <tr>
                    <td style="padding:16px 0;">
                      <h2 style="margin:0 0 10px 0;font-size:18px;">Account information</h2>
                      <p><strong>Organization name:</strong> Stavanger Dykkerklubb<br>
                      <strong>Domain:</strong> stavangerdykk.no<br>
                      <strong>Subscription name:</strong> Microsoft 365 Business Basic<br>
                      <strong>Subscription expiration date:</strong> November 1, 2027</p>
                    </td>
                  </tr>
                </table>
              </td></tr>
            </table>
            """
            return MessageBody(
                messageID: messageID,
                html: html,
                plainText: "Sign in to view your Microsoft 365 Business Basic invoice.\nOrganization: Stavanger Dykkerklubb\nDomain: stavangerdykk.no"
            )
        }

        if messageID.hasSuffix("-data-table") {
            let html = """
            <p>Hei Henrik,</p>
            <p>Her er kvartalsvis fakturagrunnlag og nøkkeltall for Q4:</p>
            <table>
              <thead>
                <tr>
                  <th>Kategori</th>
                  <th>Q3 (NOK)</th>
                  <th>Q4 (NOK)</th>
                  <th>Endring</th>
                </tr>
              </thead>
              <tbody>
                <tr><td>Skyinfrastruktur</td><td>14 200</td><td>13 850</td><td>-2,5%</td></tr>
                <tr><td>Programvarelisenser</td><td>8 940</td><td>9 120</td><td>+2,0%</td></tr>
                <tr><td>Domener &amp; DNS</td><td>1 650</td><td>1 650</td><td>0,0%</td></tr>
                <tr><td><strong>Totalt eks. MVA</strong></td><td><strong>24 790</strong></td><td><strong>24 620</strong></td><td><strong>-0,7%</strong></td></tr>
              </tbody>
            </table>
            <p>Gi beskjed dersom du ønsker bilagslisten eksportert som CSV.</p>
            """
            return MessageBody(
                messageID: messageID,
                html: html,
                plainText: "Hei Henrik,\nHer er kvartalsvis fakturagrunnlag og nøkkeltall for Q4."
            )
        }

        if messageID.hasSuffix("-remote-images") {
            let html = """
            <table role="presentation" width="100%" border="0" cellpadding="0" cellspacing="0">
              <tr><td><img src="https://cdn.example.org/porkbun-logo.png" alt="Porkbun" width="160" height="40"></td></tr>
              <tr><td style="padding-top:12px;">
                <p>Your domains renewed cleanly with DNSSEC enabled.</p>
                <p><img src="https://cdn.example.org/hero-banner.png" alt="Renewal Summary" width="600" height="180"></p>
                <p>No further action is required.</p>
              </td></tr>
            </table>
            """
            return MessageBody(
                messageID: messageID,
                html: html,
                plainText: "Your domains renewed cleanly with DNSSEC enabled."
            )
        }

        guard messageID.contains("-msg-") else { return nil }
        return MessageBody(
            messageID: messageID,
            html: """
            <p>Hei Henrik,</p>
            <p>Her er en oppdatering knyttet til melding <code>\(
                messageID
            )</code>. Dokumentasjon, fakturagrunnlag og neste steg ligger klare for gjennomgang.</p>
            <p>Vennlig hilsen,<br>Teamet</p>
            """,
            plainText: "Hei Henrik,\n\nHer er en oppdatering knyttet til melding \(messageID). Dokumentasjon, fakturagrunnlag og neste steg ligger klare for gjennomgang.\n\nVennlig hilsen,\nTeamet"
        )
    }
}
