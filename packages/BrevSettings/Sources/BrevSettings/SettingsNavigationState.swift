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
import BrevPlugins
import Foundation
import Observation

/// Whether every build has a section or only some do.
public enum SettingsSectionAvailabilityKind: String, Sendable, Equatable {
    case shipped
    case capabilityGated
}

/// A stable link into Settings, for menus, the command palette and buttons
/// elsewhere in the app. Where it leads is `place`, so a page can be moved or
/// renamed without breaking the links to it.
public enum SettingsSection: String, Sendable, Hashable, CaseIterable, Identifiable {
    case accounts
    case appearance
    case notifications
    case mailboxView
    case compose
    case signature
    /// Message templates, snippets, and canned replies.
    case templates
    /// Which assistant Brev uses and what it may see.
    case aiWriter
    /// VIP senders.
    case vipAndReminders
    case followUps
    /// Senders whose images always load.
    case trustedSenders
    case blockedSenders
    /// Sets of mailboxes to switch between. Only the Mac has this as a page;
    /// iPhone and iPad open a sheet from the mailbox list.
    case profiles
    /// Saved search conditions, sidebar visibility, and display order.
    case smartViews
    /// Server-side and local mail rules.
    case rules
    /// Vacation auto-reply.
    case autoReply
    /// What the accounts are used for besides mail, and servers without mail.
    case calendarContacts
    /// Per-folder retention and auto-sync overrides.
    case folderSync
    /// Local mail cache, durable search index, and full-mail download controls.
    case mailStorage
    /// Local mail import/export tools.
    case importExport
    /// How Brev starts, opens links and shows the time.
    case general
    /// Global preference sync, separate from account storage.
    case preferenceSync
    case privacy
    /// Message encryption, certificates, and key management.
    case security
    /// macOS-only local MCP server access for user-controlled external agents (ADR-0095).
    case agentAccess
    case developer
    case updates
    case about

    public var id: String { rawValue }

    /// The name of the page the link opens, or of the setting on it.
    public var title: String {
        switch self {
        case .calendarContacts: String(localized: "Calendars, contacts and tasks", bundle: .module)
        case .importExport: String(localized: "Import and export", bundle: .module)
        case .preferenceSync: String(localized: "iCloud sync", bundle: .module)
        case .updates: String(localized: "Updates", bundle: .module)
        default: place.title
        }
    }

    public var availability: SettingsSectionAvailabilityKind {
        switch self {
        case .updates, .developer, .agentAccess:
            return .capabilityGated
        case .profiles:
            #if os(macOS)
            return .shipped
            #else
            return .capabilityGated
            #endif
        case .accounts, .appearance, .mailboxView, .signature, .compose,
             .templates, .vipAndReminders, .followUps, .trustedSenders, .blockedSenders, .smartViews, .rules,
             .autoReply, .folderSync, .mailStorage, .calendarContacts, .importExport, .general, .preferenceSync, .privacy,
             .security, .notifications, .aiWriter, .about:
            return .shipped
        }
    }

    /// Returns whether the section's name, page or settings match a query. The
    /// command palette uses this to find Settings pages by what is on them.
    public func matches(searchQuery query: String) -> Bool {
        SettingsSearch.matches(query, section: self)
    }
}

/// The Settings sections a build offers.
public struct SettingsSectionAvailability: Sendable, Equatable {
    public static let v1Default = SettingsSectionAvailability(
        visibleSections: SettingsSection.allCases.filter { $0.availability == .shipped }
    )

    public static let macOSDirectDownload = SettingsSectionAvailability(
        visibleSections: SettingsSection.allCases.filter {
            $0.availability == .shipped || $0 == .updates || $0 == .agentAccess
        }
    )

    public static let macOSDeveloperDirectDownload = SettingsSectionAvailability(
        visibleSections: SettingsSectionAvailability.macOSDirectDownload.visibleSections + [.developer]
    )

    public static let allVisible = SettingsSectionAvailability(visibleSections: SettingsSection.allCases)

    public let visibleSections: [SettingsSection]

    public init(visibleSections: [SettingsSection]) {
        var seen = Set<SettingsSection>()
        let uniqueSections = visibleSections.filter { section in
            seen.insert(section).inserted
        }
        self.visibleSections = uniqueSections.isEmpty ? [.accounts] : uniqueSections
    }

    public func contains(_ section: SettingsSection) -> Bool {
        visibleSections.contains(section)
    }

    public func fallback(for section: SettingsSection) -> SettingsSection {
        contains(section) ? section : visibleSections[0]
    }
}

/// Where someone is in Settings, what they search for and how they got there.
@MainActor
@Observable
public final class SettingsNavigationState {
    public private(set) var availability: SettingsSectionAvailability
    private(set) var place: SettingsPlace
    /// An extension's page, shown instead of Brev's own.
    private(set) var extensionPage: RegisteredContribution?
    /// Whether a phone shows a page, or the list of them.
    private(set) var showsPage: Bool
    var searchText = ""
    /// The search result that led here. Two results can share a page, so the
    /// page alone does not say which one it was.
    private(set) var openedResult: SettingsSearchEntry?

    /// - Parameter showsPage: Whether a phone starts on the page and not on the list.
    public init(
        selected: SettingsSection = .accounts,
        availability: SettingsSectionAvailability = .v1Default,
        showsPage: Bool = false
    ) {
        self.availability = availability
        self.showsPage = showsPage
        place = availability.fallback(for: selected).place
    }

    /// Starts at a place, or as close to it as this build and the accounts allow.
    init(place: SettingsPlace, availability: SettingsSectionAvailability, accountIDs: Set<BrevAccount.ID>) {
        self.availability = availability
        self.place = place
        showsPage = true
        self.place = reachable(place)
        keepAccounts(accountIDs)
    }

    /// Opens the page a link leads to.
    public func select(_ section: SettingsSection) {
        go(to: availability.fallback(for: section).place)
    }

    /// Replaces what the build offers, and leaves a page that is gone.
    public func updateAvailability(_ availability: SettingsSectionAvailability) {
        self.availability = availability
        place = reachable(place)
    }

    /// Opens a sidebar page from its top.
    func open(_ page: SettingsPage) {
        go(to: SettingsPlace(page))
    }

    /// Opens a subpage of the page on screen.
    func open(_ subpage: SettingsSubpage) {
        go(to: SettingsPlace(place.page, path: place.path + [subpage]))
    }

    /// Opens what search found.
    func open(_ result: SettingsSearchEntry) {
        go(to: result.place)
        openedResult = result
    }

    /// Opens an extension's page.
    func open(_ extensionPage: RegisteredContribution) {
        openedResult = nil
        self.extensionPage = extensionPage
    }

    /// Goes to a place, or as close to it as this build allows.
    func go(to target: SettingsPlace) {
        place = reachable(target)
        extensionPage = nil
        openedResult = nil
        showsPage = true
    }

    /// Leaves the last subpage. Does nothing on a sidebar page.
    func back() {
        guard !place.path.isEmpty else { return }
        go(to: SettingsPlace(place.page, path: place.path.dropLast()))
    }

    /// Leaves the pages of accounts that are gone.
    func keepAccounts(_ accountIDs: Set<BrevAccount.ID>) {
        guard let index = place.path.firstIndex(where: { subpage in
            subpage.accountID.map { !accountIDs.contains($0) } ?? false
        }) else { return }
        go(to: SettingsPlace(place.page, path: Array(place.path[..<index])))
    }

    /// The row to scroll to on the page on screen.
    var searchTarget: String? {
        openedResult?.place == place ? openedResult?.row : nil
    }

    private func reachable(_ target: SettingsPlace) -> SettingsPlace {
        let pages = availability.visiblePages
        guard pages.contains(target.page) else { return SettingsPlace(pages.first ?? .accounts) }
        return SettingsPlace(target.page, path: Array(target.path.prefix { availability.contains($0) }))
    }

    // MARK: - Navigation stacks

    /// What a phone has on top of its list of pages.
    var phonePath: [SettingsRoute] {
        get { showsPage ? [.page(place.page)] + place.path.map(SettingsRoute.subpage) : [] }
        set {
            guard newValue != phonePath else { return }
            if case .page(let page)? = newValue.first {
                go(to: SettingsPlace(page, path: newValue.compactMap(\.subpage)))
            } else {
                showsPage = false
                openedResult = nil
            }
        }
    }

    /// What a tablet has on top of the page its sidebar shows.
    var tabletPath: [SettingsRoute] {
        get { place.path.map(SettingsRoute.subpage) }
        set {
            guard newValue != tabletPath else { return }
            go(to: SettingsPlace(place.page, path: newValue.compactMap(\.subpage)))
        }
    }
}
