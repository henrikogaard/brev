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

#if os(macOS)
import AppKit
#endif
import BrevAI
import BrevBackend
import BrevCalendar
import BrevSettings
import BrevThemes
import Foundation
import Observation

public enum IMAPOAuthProvider: Sendable, Hashable {
    case google
    case microsoft
}

/// Per ADR-0066: the app-level session state. Holds the currently
/// active `MailBackend` (or `nil` when no account is signed in),
/// the cross-platform `AccountStore`, and the active theme.
///
/// `LoginCoordinator` is injected by the app target. It returns a
/// fresh `MailBackend` plus its `BrevAccount` when interactive account
/// setup is available. Keeping the coordinator behind a closure means
/// `BrevMail` stays provider-agnostic.
@MainActor
@Observable
public final class AppSession {
    public var backend: (any MailBackend)?
    public private(set) var backends: [BrevAccount.ID: any MailBackend] = [:]
    public private(set) var aiBackends: [BrevAccount.ID: any AIBackend] = [:] {
        didSet { aiBackendsGeneration &+= 1 }
    }

    /// Monotonic generation incremented whenever `aiBackends` reloads or changes, so
    /// long-lived AI surfaces (such as Assistant) refresh credentials even when the
    /// provider identifier stays the same.
    public private(set) var aiBackendsGeneration = 0
    public var aiBackend: (any AIBackend)?
    /// Currently enabled local AI provider profiles surfaced to the chat header engine switcher (zero network).
    public private(set) var availableAIProviders: [AIProviderConfiguration] = []
    /// Session-owned local cache and scheduler for opt-in proactive zero-network on-device triage.
    public let onDeviceThreadTriageStore = OnDeviceThreadTriageStore()
    public var theme: BrevTheme {
        didSet {
            ThemePreferences.save(theme, defaults: themeDefaults)
        }
    }

    public var signInError: String?
    public var isSigningIn = false
    public var isRestoringSession = false
    public var canRetrySessionRestore = false
    /// True when native Gmail setup failed in a way that permits an explicit
    /// Google IMAP/XOAUTH2 retry through the injected fallback coordinator.
    public private(set) var canUseGoogleIMAPFallback = false
    /// True when native Microsoft 365 (Graph) setup failed in a way that permits
    /// an explicit Microsoft IMAP/XOAUTH2 retry through the injected fallback coordinator.
    public private(set) var canUseMicrosoftIMAPFallback = false
    public private(set) var pendingInitialMailboxSelectionAccountID: BrevAccount.ID?
    private(set) var pendingSourceSetup: AccountSourceSetup?
    /// The optional source step must finish before the privacy walkthrough starts.
    public var pendingSourceSetupAccountID: BrevAccount.ID? { pendingSourceSetup?.id }

    /// Set to the email address of an IMAP/SMTP account that failed to restore
    /// due to an authentication error. Used by `LoginView` to surface an
    /// "Update password" affordance pre-filled with the account's email.
    public private(set) var authFailedIMAPAccountEmail: String?
    /// Backend identifier of the account recorded in
    /// `authFailedIMAPAccountEmail`. Lets the recovery UI offer Google sign-in
    /// for native Gmail accounts instead of the IMAP password sheet.
    public private(set) var authFailedAccountBackendIdentifier: String?
    /// Per-account restore error messages for accounts that failed to restore
    /// while at least one other account connected successfully.
    public private(set) var accountRestoreErrors: [BrevAccount.ID: String] = [:]

    public let accountStore: any AccountStore
    public let tokenStore: any TokenStore
    /// Owns the macOS background fetch cadence while the "Keep checking mail
    /// in the background" setting is on (ADR-0075). Inert until the app
    /// target calls `start(interval:)`.
    public let backgroundMail: BackgroundMailCoordinator
    /// Session-owned throttled, power/network-aware recent-mail and attachment
    /// indexer. Strictly inert and zero-network while `BackgroundIndexingSettings.isEnabled` is false.
    public let backgroundIndexing: BackgroundRecentIndexingCoordinator
    private var backgroundIndexingSettingsObserver: NSObjectProtocol?
    private var backgroundIndexingPowerObserver: NSObjectProtocol?
    private var backgroundIndexingSyncObserver: NSObjectProtocol?
    private var backgroundIndexingInvalidationObserver: NSObjectProtocol?
    /// Handles opaque incoming wakes from an opted-in self-hosted push relay
    /// or JMAP WebPush subscription (#11). Ignores wakes when disabled.
    public let pushWakeCoordinator: PushWakeCoordinator
    /// Session-owned coordinator delivering scene-less new-mail alerts,
    /// cross-device notification dismissals, and background badge updates.
    public let notificationCoordinator: NewMailNotificationCoordinator
    private struct PendingJMAPVerificationChallenge {
        let subscriptionID: String
        let verificationCode: String
        let receivedAt: Date
    }

    private static let maxBufferedJMAPChallenges = 8
    private static let bufferedJMAPChallengeTTL: TimeInterval = 5 * 60
    private var bufferedJMAPVerificationChallenges: [String: PendingJMAPVerificationChallenge] = [:]
    private var pushRelaySettingsStore: SettingsPersistenceStore = .standard
    private var pushRelaySecretStore: any PushRelaySecretStore = PushRelayKeychainSecretStore()
    private var pushRelayClient = PushRelayClient()
    private var pushRelayNow: () -> Date = { Date() }
    private var pushRelayObservedDefaults: UserDefaults = .standard
    private var pushRelaySettingsObserverToken: AppSessionNotificationObserverToken?
    /// Session-owned executor for Mark-as-read and Archive notification
    /// actions (#307, ADR-0075). Works even when no mail window is open.
    public let notificationActionExecutor: NotificationActionExecutor
    #if os(macOS)
    /// App-sandbox-safe reverse-mux Unix domain socket host for `brev-agent-bridge` (Slice 5).
    /// Inert until explicitly started by the user's Local CLI Agents workflow.
    public private(set) var acpBridgeHost = ACPBridgeHost()
    private var activeACPClient: ACPClient?
    private var activeACPSessionID: String?
    private var activeACPHarnessID: String?
    private var activeACPBackend: ACPAgentBackend?
    private var activeACPBridgeConnectionGeneration: UInt64?
    private var acpBridgeHandlersRegistered = false
    private var lastObservedAgentAccessSettings: AgentAccessSettings?

    /// Sweeps unlocked/abandoned private local-AI prompt temp directories on macOS launch (#304).
    public static func cleanupAbandonedLocalAIPromptFiles() {
        DefaultLocalModelInferenceRuntime.cleanupAbandonedPromptDirectories()
    }

    /// Synchronously terminates active local-AI subprocesses and deletes their prompt temp files on app quit (#304).
    public static func terminateLocalAIAndCleanupPromptFiles() {
        DefaultLocalModelInferenceRuntime.terminateActiveAndCleanupAll()
    }

    /// Session-owned presenter for the opt-in macOS new-mail drop-down panel (#307).
    public let newMailPanelController = NewMailDropDownPanelController()
    private var backgroundPanelSubscriptionTasks: [BrevAccount.ID: (identity: ObjectIdentifier, task: Task<Void, Never>)] = [:]
    private var panelSettingsObserver: NSObjectProtocol?
    #endif
    /// Pending Reply route triggered from a macOS drop-down panel when no mail
    /// window was mounted; consumed once the main window opens (#307).
    public static var pendingPanelReplyRoute: NotificationMailRoute?
    /// Callback installed by the macOS app shell to open/reveal the main window
    /// when a windowless panel's Reply action fires (#307).
    public var openMainWindowForPanelReply: (@MainActor () -> Void)?
    /// Returns and clears any pending windowless panel Reply route.
    public static func takePendingPanelReplyRoute() -> NotificationMailRoute? {
        defer { pendingPanelReplyRoute = nil }
        return pendingPanelReplyRoute
    }

    /// Posted when the user clicks Reply on a session-presented drop-down panel
    /// so the app shell reveals a mail window and opens a reply composer (#307).
    public static let didRequestPanelReplyNotification = Notification.Name(
        "eu.brevmail.notifications.panelReplyRequested"
    )
    private var restoreAccountsTask: Task<Void, Never>?
    private var hasCompletedInitialRestore = false
    /// Session-owned floating panel presenter for sign-in codes and links (#239, ADR-0088).
    public let signInCodePanelController: SignInCodePanelController
    /// Session-owned lock-screen-safe iOS sign-in notification presenter (#239, ADR-0088).
    public let signInCodeNotificationPresenter: SignInCodeNotificationPresenter
    /// Session-owned arrival controller for opted-in, trust-assessed accounts (#239, ADR-0088).
    public let signInCodeArrivalController: SignInCodeArrivalController
    /// Session-owned opt-in CoreSpotlight indexer for cached mail headers.
    public let spotlightIndexer: CoreSpotlightIndexer
    private var spotlightSettingsObserver: NSObjectProtocol?
    private let notificationCenter: NotificationCenter
    /// Session-owned approval coordinator for local MCP change tools (#305, ADR-0095).
    /// Starts with `canDisplayUI = false` until a mailbox window attaches a sheet host.
    public let mcpApprovalCoordinator = MCPApprovalCoordinator(canDisplayUI: false)
    /// Session-owned local MCP broker operating strictly on opted-in accounts (#305, ADR-0095).
    public private(set) var localMCPBroker: LocalMCPBroker?
    /// Session-owned encrypted sandboxed persistent agent memory store.
    public let agentMemoryStore: AgentMemoryStore
    /// Session-owned shared Mail + Calendar + Tasks + Cleanup + Memory tool runtime.
    public private(set) var mailboxToolRuntime: MailboxToolRuntime?
    /// Session-owned optional zero-network on-device Daily Brief generator.
    public let proactiveDailyBriefGenerator = ProactiveDailyBriefGenerator()
    #if os(macOS)
    private var localMCPServer: LocalMCPUnixSocketServer?
    private var agentAccessSettingsObserver: NSObjectProtocol?
    private var signInCodeSubscriptionTasks: [BrevAccount.ID: (identity: ObjectIdentifier, task: Task<Void, Never>)] = [:]
    private var signInCodeSettingsObserver: NSObjectProtocol?
    /// Tracks whether at least one main mailbox window is currently observing
    /// backend change streams so the session never opens a second competing
    /// IMAP IDLE connection while a window is open (#239, ADR-0088).
    private var openMailboxWindowCount = 0
    /// Whether macOS is currently asleep according to `sleepWakeCoordinator`.
    public private(set) var isSystemAsleep = false
    private var sleepWakeCoordinator: MacSleepWakeCoordinator?
    private var sleepWakeGeneration = 0
    #endif

    private var isSleepSuspended: Bool {
        #if os(macOS)
        isSystemAsleep
        #else
        false
        #endif
    }

    /// Session-owned periodic sync loop for PIM sources the user opted into
    /// sync (`PIMSource.syncEnabled`). Inert until a view or the app target
    /// calls `start(interval:)` with the configured fetch interval.
    public let pimSyncScheduler: PIMSyncScheduler
    private let themeDefaults: UserDefaults
    private let aiSettingsDefaults: UserDefaults

    public struct LoginResult {
        public let backend: any MailBackend
        public let account: BrevAccount
        public let aiBackend: (any AIBackend)?

        public init(
            backend: any MailBackend,
            account: BrevAccount,
            aiBackend: (any AIBackend)? = nil
        ) {
            self.backend = backend
            self.account = account
            self.aiBackend = aiBackend
        }
    }

    /// Performs platform-specific account setup. Returns the connected
    /// backend (already `connect()`ed) and the account it belongs to.
    /// Throws on cancellation or auth failure.
    public typealias LoginCoordinator = @MainActor () async throws -> LoginResult
    public typealias IMAPAccountSetupCoordinator =
        @MainActor (IMAPAccountSetupRequest) async throws -> LoginResult
    public typealias IMAPAccountValidationCoordinator =
        @MainActor (IMAPAccountSetupRequest) async throws -> Void
    /// Provisions and connects a native JMAP account from a validated setup request.
    public typealias JMAPAccountSetupCoordinator =
        @MainActor (JMAPAccountSetupRequest) async throws -> LoginResult
    /// Drives the OAuth2 account provisioning flow for Gmail and Outlook.
    ///
    /// The closure receives an `IMAPOAuthSetupRequest` carrying the access token
    /// obtained from `GoogleOAuthFlow` or `OutlookOAuthFlow`, provisions the IMAP
    /// account, and returns a connected `LoginResult`.
    public typealias IMAPOAuthSetupCoordinator =
        @MainActor (IMAPOAuthSetupRequest) async throws -> LoginResult
    public typealias IMAPOAuthBrowserCoordinator =
        @MainActor (IMAPOAuthProvider) async throws -> LoginResult
    /// Provisions a Google account after the shared OAuth flow has verified its
    /// identity. The result is kept intact so a provider API connector can use
    /// the stable subject, hosted domain, granted scopes, and token together.
    /// When this coordinator is absent, Google uses the existing IMAP/SMTP
    /// provisioning path.
    public typealias GoogleOAuthAccountProvisioningCoordinator =
        @MainActor (GoogleOAuthResult) async throws -> LoginResult
    /// Completes the injected Google OAuth flow and account provisioning path.
    /// This keeps the session coordinator provider-neutral while allowing the
    /// app factory to choose a Gmail API connector for Google accounts.
    public typealias GoogleOAuthLoginCoordinator =
        @MainActor () async throws -> LoginResult
    /// Provisions a Microsoft 365 account after the shared OAuth flow completes.
    /// When absent, Microsoft OAuth continues through the standards IMAP/SMTP path.
    public typealias MicrosoftOAuthAccountProvisioningCoordinator =
        @MainActor (OutlookOAuthResult) async throws -> LoginResult
    /// Completes the injected Microsoft Graph OAuth flow and provisioning path.
    public typealias MicrosoftOAuthLoginCoordinator =
        @MainActor () async throws -> LoginResult
    public typealias IMAPAccountDiscoveryCoordinator =
        @MainActor (String) async throws -> MailAccountDiscoveryResult
    /// Runs a fresh Google authorization extending the account's grant to
    /// cover the enabled PIM feature, validates identity and granted scopes,
    /// and swaps the credential — or throws, leaving mail sign-in untouched.
    public typealias GooglePIMEnablementCoordinator =
        @MainActor (BrevAccount.ID, PIMSourceKind, _ write: Bool) async throws -> Void
    public typealias RestoreCoordinator = @MainActor (BrevAccount) async throws -> LoginResult?
    public typealias DemoLoginCoordinator = @MainActor () async throws -> LoginResult
    public typealias CardDAVContactSyncStarter =
        @MainActor (ContactsSyncCoordinator, CardDAVConfiguration, String) -> Void

    /// Called when the user signs out: lets the host clear any
    /// non-Brev-owned state (revoke tokens server-side, etc).
    public typealias SignOutCoordinator = @MainActor (BrevAccount) async throws -> Void
    public typealias AccountDataCleanup = @MainActor (BrevAccount.ID) async -> Void
    public typealias AIProviderAssignmentCleanup = @MainActor (BrevAccount.ID) async -> Void
    public typealias PendingMutationCleanup = @MainActor (BrevAccount.ID) async -> Void

    private let loginCoordinator: LoginCoordinator?
    private let imapAccountSetupCoordinator: IMAPAccountSetupCoordinator?
    private let imapAccountValidationCoordinator: IMAPAccountValidationCoordinator?
    private let jmapAccountSetupCoordinator: JMAPAccountSetupCoordinator?
    private let imapOAuthSetupCoordinator: IMAPOAuthSetupCoordinator?
    private let imapOAuthBrowserCoordinator: IMAPOAuthBrowserCoordinator?
    private let googleOAuthLoginCoordinator: GoogleOAuthLoginCoordinator?
    private let googleOAuthIsConfigured: Bool?
    private let microsoftOAuthLoginCoordinator: MicrosoftOAuthLoginCoordinator?
    private let microsoftOAuthIsConfigured: Bool?
    private let imapAccountDiscoveryCoordinator: IMAPAccountDiscoveryCoordinator?
    private let restoreCoordinator: RestoreCoordinator?
    private let demoLoginCoordinator: DemoLoginCoordinator?
    private let googlePIMEnablementCoordinator: GooglePIMEnablementCoordinator?
    private let googleMailSettingsEnablementCoordinator: (@MainActor (BrevAccount.ID) async throws -> Void)?
    private let cardDAVContactSyncStarter: CardDAVContactSyncStarter
    private let signOutCoordinator: SignOutCoordinator
    private let accountDataCleanup: AccountDataCleanup
    private let aiProviderAssignmentCleanup: AIProviderAssignmentCleanup
    private let aiProviderBackendResolver: AIProviderBackendResolver
    private let pendingMutationCleanup: PendingMutationCleanup
    private var builtInAIBackends: [BrevAccount.ID: any AIBackend] = [:]
    private var nextSignInRequestID = 0
    private var activeSignInRequest: AppSessionSignInRequest?
    private var nextRestoreRequestID = 0
    private var activeRestoreRequest: AppSessionRestoreRequest?
    private var signingOutAccountIDs: Set<BrevAccount.ID> = []

    public var canUseDemoAccount: Bool {
        demoLoginCoordinator != nil
    }

    public var canUseInteractiveSignIn: Bool {
        loginCoordinator != nil
    }

    public var canUseIMAPAccountSetup: Bool {
        imapAccountSetupCoordinator != nil
    }

    public var canValidateIMAPAccountSetup: Bool {
        imapAccountValidationCoordinator != nil
    }

    /// Whether the session can add or repair a native JMAP account.
    public var canUseJMAPAccountSetup: Bool {
        jmapAccountSetupCoordinator != nil
    }

    /// Whether the account awaiting re-authentication uses the native JMAP
    /// backend and needs an API token update rather than an IMAP password sheet.
    public var authFailureRequiresJMAPTokenUpdate: Bool {
        authFailedAccountBackendIdentifier == BrevAccount.jmapBackendIdentifier
    }

    public var canUseIMAPOAuthSetup: Bool {
        imapOAuthSetupCoordinator != nil
    }

    public var canStartIMAPOAuthBrowserSetup: Bool {
        imapOAuthBrowserCoordinator != nil
    }

    /// Whether the host can start a Google-native or browser-based sign-in.
    /// The UI consumes this provider-neutral capability instead of inspecting
    /// the coordinator implementation or backend type.
    public var canStartGoogleSignIn: Bool {
        guard googleOAuthIsConfigured != false else { return false }
        return googleOAuthLoginCoordinator != nil || imapOAuthBrowserCoordinator != nil
    }

    /// Advertise all three services only when an available sign-in route can offer them.
    var offersOrganizerSetup: Bool {
        guard pimSourceCoordinator != nil, pimCollectionService != nil,
              pimEventSyncService != nil, pimContactSyncService != nil, pimTaskSyncService != nil else { return false }
        return canUseIMAPAccountSetup || canUseJMAPAccountSetup
            || (canStartNativeGoogleSignIn && googlePIMEnablementCoordinator != nil)
    }

    /// Whether Google sign-in will provision the native Gmail API backend
    /// instead of the standards-based IMAP OAuth route.
    public var canStartNativeGoogleSignIn: Bool {
        guard googleOAuthIsConfigured != false else { return false }
        return googleOAuthLoginCoordinator != nil
    }

    /// Whether the account awaiting re-authentication uses the native Gmail
    /// API backend, whose grant is repaired through Google sign-in rather than
    /// a password update.
    public var authFailureRequiresGoogleSignIn: Bool {
        authFailedAccountBackendIdentifier == BrevAccount.gmailAPIBackendIdentifier
    }

    /// Whether the re-authentication repair action can start Google sign-in
    /// that provisions the native Gmail backend again. Without the native
    /// connector, Google sign-in would create a sibling IMAP account instead
    /// of repairing the failed one.
    public var canStartGoogleReauthentication: Bool {
        authFailureRequiresGoogleSignIn && canStartNativeGoogleSignIn
    }

    /// True only when the host checked the OAuth configuration and found
    /// it unusable — the sign-in affordance is then replaced by setup
    /// guidance instead of disappearing silently (issue #2).
    public var googleOAuthConfigIsInvalid: Bool {
        googleOAuthIsConfigured == false
    }

    /// Whether the host can start a native Microsoft 365 (Graph) or Microsoft IMAP OAuth sign-in.
    public var canStartMicrosoftSignIn: Bool {
        guard microsoftOAuthIsConfigured != false else { return false }
        return microsoftOAuthLoginCoordinator != nil || imapOAuthBrowserCoordinator != nil
    }

    /// Whether Microsoft sign-in will provision the native Microsoft Graph backend
    /// instead of the standards-based IMAP/SMTP OAuth route.
    public var canStartNativeMicrosoftSignIn: Bool {
        guard microsoftOAuthIsConfigured != false else { return false }
        return microsoftOAuthLoginCoordinator != nil
    }

    /// Whether the account awaiting re-authentication uses the native Microsoft Graph backend.
    public var authFailureRequiresMicrosoftSignIn: Bool {
        authFailedAccountBackendIdentifier == BrevAccount.microsoftGraphBackendIdentifier
    }

    /// Whether the re-authentication repair action can start native Microsoft Graph sign-in.
    public var canStartMicrosoftReauthentication: Bool {
        authFailureRequiresMicrosoftSignIn && canStartNativeMicrosoftSignIn
    }

    public var canDiscoverIMAPSettings: Bool {
        imapAccountDiscoveryCoordinator != nil
    }

    /// The synthetic "On My Mac" / "On My iPhone" backend (ADR-0077), always
    /// registered when constructed — hidden from `visibleBackends` until it
    /// has at least one folder.
    public let localBackend: LocalMailBackend?

    /// Serial owner of PIM source lifecycle (ADR-0072). Settings reads and
    /// mutates Calendar/Contacts sources through it; nil only in sessions
    /// built without PIM support (tests, minimal fixtures).
    public let pimSourceCoordinator: PIMSourceCoordinator?

    /// Owns collection discovery and the cached collection list per PIM
    /// source (ADR-0072). Nil in sessions built without PIM support.
    public let pimCollectionService: PIMCollectionService?

    /// Owns event sync and the cached event set per calendar source
    /// (ADR-0072). Nil in sessions built without PIM support.
    public let pimEventSyncService: PIMEventSyncService?

    /// Owns contact sync and the cached contact set per contacts source
    /// (ADR-0072). Nil in sessions built without PIM support.
    public let pimContactSyncService: PIMContactSyncService?
    /// Composer-only cache lookup for mail providers without a contact service.
    let composeContactLookup: PIMContactLookupAdapter?

    /// Owns task sync and the cached task set per tasks source
    /// (ADR-0072 #12). Nil in sessions built without PIM support.
    public let pimTaskSyncService: PIMTaskSyncService?

    /// Owns event create/update/delete against writable calendar sources
    /// (ADR-0072 #7). Nil in sessions built without PIM write support.
    public let pimEventWriteService: PIMEventWriteService?

    /// Owns contact create/update/delete against writable contacts
    /// sources (ADR-0072 #9). Nil in sessions built without PIM write
    /// support.
    public let pimContactWriteService: PIMContactWriteService?

    /// Owns task create/update/delete/move against writable tasks
    /// sources (ADR-0072 #12). Nil in sessions built without PIM write
    /// support.
    public let pimTaskWriteService: PIMTaskWriteService?

    /// Persistent per-source offline PIM write queue for Calendar, Contacts,
    /// and Tasks (docs/design/calendar-contacts-tasks.md).
    public let pimOfflineWriteQueue: PIMOfflineWriteQueue?

    /// Replays queued offline PIM writes in FIFO order on reconnect and
    /// before PIM sync passes.
    public let pimOfflineWriteReplayer: PIMOfflineWriteReplayer?

    /// The opt-in Google Drive attachment feature (#14): scope state,
    /// the enablement coordinator, and account-scoped file operations.
    /// Nil in sessions without a Google configuration provider.
    public let googleDriveFeature: GoogleDriveFeature?

    /// Local folders, refreshed by `refreshLocalFolders()`.
    public private(set) var localFolders: [Folder] = []
    /// Whether the local account has folders — drives `visibleBackends`.
    public private(set) var hasLocalFolders = false
    private var localFoldersRefreshTask: Task<Void, Never>?
    private var localFoldersRefreshGeneration: UInt64 = 0

    public var isSigningOut: Bool {
        !signingOutAccountIDs.isEmpty
    }

    public var visibleBackends: [any MailBackend] {
        backends.values
            .filter {
                // ADR-0077 decision 1: the local account is only visible
                // once it has at least one folder.
                $0.account.id != LocalMailBackend.accountID || hasLocalFolders
            }
            .sorted { lhs, rhs in
                let lhsIsLocal = lhs.account.id == LocalMailBackend.accountID
                let rhsIsLocal = rhs.account.id == LocalMailBackend.accountID
                if lhsIsLocal != rhsIsLocal {
                    // Place "On My Mac" / "On My iPhone" after real mail accounts
                    // (matching Apple Mail) so it never steals first-account chrome.
                    return !lhsIsLocal
                }
                return lhs.account.emailAddress.localizedCaseInsensitiveCompare(
                    rhs.account.emailAddress
                ) == .orderedAscending
            }
    }

    public init(
        theme: BrevTheme? = nil,
        initialSignInError: String? = nil,
        backend: (any MailBackend)? = nil,
        aiBackend: (any AIBackend)? = nil,
        localBackend: LocalMailBackend? = nil,
        accountStore: any AccountStore,
        tokenStore: any TokenStore,
        themeDefaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default,
        loginCoordinator: LoginCoordinator? = nil,
        imapAccountSetupCoordinator: IMAPAccountSetupCoordinator? = nil,
        imapAccountValidationCoordinator: IMAPAccountValidationCoordinator? = nil,
        jmapAccountSetupCoordinator: JMAPAccountSetupCoordinator? = nil,
        imapOAuthSetupCoordinator: IMAPOAuthSetupCoordinator? = nil,
        imapOAuthBrowserCoordinator: IMAPOAuthBrowserCoordinator? = nil,
        googleOAuthLoginCoordinator: GoogleOAuthLoginCoordinator? = nil,
        googleOAuthIsConfigured: Bool? = nil,
        microsoftOAuthLoginCoordinator: MicrosoftOAuthLoginCoordinator? = nil,
        microsoftOAuthIsConfigured: Bool? = nil,
        imapAccountDiscoveryCoordinator: IMAPAccountDiscoveryCoordinator? = nil,
        restoreCoordinator: RestoreCoordinator? = nil,
        demoLoginCoordinator: DemoLoginCoordinator? = nil,
        cardDAVContactSyncStarter: @escaping CardDAVContactSyncStarter = { coordinator, configuration, token in
            Task {
                try? await coordinator.sync(
                    configuration: configuration,
                    credential: .bearer(token: token)
                )
            }
        },
        signOutCoordinator: @escaping SignOutCoordinator = { _ in },
        accountDataCleanup: @escaping AccountDataCleanup = { _ in },
        pimSourceCoordinator: PIMSourceCoordinator? = nil,
        pimCollectionService: PIMCollectionService? = nil,
        pimEventSyncService: PIMEventSyncService? = nil,
        pimContactSyncService: PIMContactSyncService? = nil,
        pimTaskSyncService: PIMTaskSyncService? = nil,
        pimEventWriteService: PIMEventWriteService? = nil,
        pimContactWriteService: PIMContactWriteService? = nil,
        pimTaskWriteService: PIMTaskWriteService? = nil,
        pimOfflineWriteQueue: PIMOfflineWriteQueue? = nil,
        pimOfflineWriteReplayer: PIMOfflineWriteReplayer? = nil,
        googleDriveFeature: GoogleDriveFeature? = nil,
        googlePIMEnablementCoordinator: GooglePIMEnablementCoordinator? = nil,
        googleMailSettingsEnablementCoordinator: (@MainActor (BrevAccount.ID) async throws -> Void)? = nil,
        aiProviderAssignmentCleanup: @escaping AIProviderAssignmentCleanup = { accountID in
            try? AIProviderAccountAssignmentStore().removeAccount(accountID)
        },
        aiProviderBackendResolver: AIProviderBackendResolver = AIProviderBackendResolver(),
        pendingMutationCleanup: @escaping PendingMutationCleanup = { _ in },
        backgroundIndexing backgroundIndexingCoordinator: BackgroundRecentIndexingCoordinator? = nil,
        spotlightIndexer: CoreSpotlightIndexer = CoreSpotlightIndexer(),
        agentMemoryStore: AgentMemoryStore? = nil,
        aiSettingsDefaults: UserDefaults = .standard
    ) {
        self.aiSettingsDefaults = aiSettingsDefaults
        let useIsolatedMemory = ProcessInfo.processInfo.environment["BREV_USE_MOCK"] == "1"
        self.agentMemoryStore = agentMemoryStore ?? (
            useIsolatedMemory
                ? AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
                : .shared
        )
        self.pimSourceCoordinator = pimSourceCoordinator
        self.pimCollectionService = pimCollectionService
        self.pimEventSyncService = pimEventSyncService
        self.pimContactSyncService = pimContactSyncService
        if let pimSourceCoordinator, let pimContactSyncService {
            composeContactLookup = PIMContactLookupAdapter(coordinator: pimSourceCoordinator, syncService: pimContactSyncService)
        } else {
            composeContactLookup = nil
        }
        self.pimTaskSyncService = pimTaskSyncService
        self.pimEventWriteService = pimEventWriteService
        self.pimContactWriteService = pimContactWriteService
        self.pimTaskWriteService = pimTaskWriteService
        self.pimOfflineWriteQueue = pimOfflineWriteQueue
        self.pimOfflineWriteReplayer = pimOfflineWriteReplayer
        self.googleDriveFeature = googleDriveFeature
        self.googlePIMEnablementCoordinator = googlePIMEnablementCoordinator
        self.googleMailSettingsEnablementCoordinator = googleMailSettingsEnablementCoordinator
        self.themeDefaults = themeDefaults
        self.notificationCenter = notificationCenter
        self.theme = theme ?? ThemePreferences.load(defaults: themeDefaults)
        signInError = initialSignInError
        self.backend = backend
        self.aiBackend = aiBackend
        self.accountStore = accountStore
        self.tokenStore = tokenStore
        self.loginCoordinator = loginCoordinator
        self.imapAccountSetupCoordinator = imapAccountSetupCoordinator
        self.imapAccountValidationCoordinator = imapAccountValidationCoordinator
        self.jmapAccountSetupCoordinator = jmapAccountSetupCoordinator
        self.imapOAuthSetupCoordinator = imapOAuthSetupCoordinator
        self.imapOAuthBrowserCoordinator = imapOAuthBrowserCoordinator
        self.googleOAuthLoginCoordinator = googleOAuthLoginCoordinator
        self.googleOAuthIsConfigured = googleOAuthIsConfigured
        self.microsoftOAuthLoginCoordinator = microsoftOAuthLoginCoordinator
        self.microsoftOAuthIsConfigured = microsoftOAuthIsConfigured
        self.imapAccountDiscoveryCoordinator = imapAccountDiscoveryCoordinator
        self.restoreCoordinator = restoreCoordinator
        self.demoLoginCoordinator = demoLoginCoordinator
        self.cardDAVContactSyncStarter = cardDAVContactSyncStarter
        self.signOutCoordinator = signOutCoordinator
        self.accountDataCleanup = accountDataCleanup
        self.aiProviderAssignmentCleanup = aiProviderAssignmentCleanup
        self.aiProviderBackendResolver = aiProviderBackendResolver
        self.pendingMutationCleanup = pendingMutationCleanup
        self.localBackend = localBackend
        backgroundMail = BackgroundMailCoordinator()
        backgroundIndexing = backgroundIndexingCoordinator ?? BackgroundRecentIndexingCoordinator()
        pushWakeCoordinator = PushWakeCoordinator()
        notificationCoordinator = NewMailNotificationCoordinator()
        notificationActionExecutor = NotificationActionExecutor()
        let panelController = SignInCodePanelController()
        let notificationPresenter = SignInCodeNotificationPresenter()
        signInCodePanelController = panelController
        signInCodeNotificationPresenter = notificationPresenter
        #if os(iOS)
        let arrivalPresenter: any SignInCodePresenting = notificationPresenter
        #else
        let arrivalPresenter: any SignInCodePresenting = panelController
        #endif
        signInCodeArrivalController = SignInCodeArrivalController(
            settings: { SignInCodeSettings.load(from: .standard) },
            presenter: arrivalPresenter
        )
        self.spotlightIndexer = spotlightIndexer
        pimSyncScheduler = PIMSyncScheduler()
        spotlightSettingsObserver = NotificationCenter.default.addObserver(
            forName: .brevSpotlightIndexingSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let indexer = self?.spotlightIndexer else { return }
                await indexer.handleSettingsChanged()
            }
        }
        panelController.themeProvider = { [weak self] in self?.theme ?? .brevMonoLight }
        let afterUse = SignInCodeAfterUseDispatcher(
            settings: { SignInCodeSettings.load(from: .standard) },
            executor: notificationActionExecutor
        )
        panelController.stateController.onUsed = { message in
            Task { await afterUse.apply(to: message) }
        }
        // Awaited by the iOS action handler, so the move or flag finishes before completion.
        notificationPresenter.onUsed = { message in
            await afterUse.apply(to: message)
        }
        notificationPresenter.backgroundReextractor = { [weak self] route in
            await self?.reextractSignInCodeForNotificationAction(route: route)
        }
        backgroundMail.backendsProvider = { [weak self] in self?.visibleBackends ?? [] }
        backgroundMail.onRefreshCompleted = { [weak self] in
            guard let self, !isSleepSuspended else { return }
            backgroundIndexing.reconcile()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await notificationCoordinator.refreshUnreadBadge(backends: visibleBackends)
            }
        }
        backgroundIndexing.backendsProvider = { [weak self] in self?.visibleBackends ?? [] }
        backgroundIndexingSettingsObserver = notificationCenter.addObserver(
            forName: .brevBackgroundIndexingSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !isSleepSuspended else { return }
                backgroundIndexing.reconcile()
            }
        }
        backgroundIndexingPowerObserver = notificationCenter.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !isSleepSuspended else { return }
                backgroundIndexing.handleEnvironmentChanged()
            }
        }
        backgroundIndexingSyncObserver = notificationCenter.addObserver(
            forName: .brevForegroundMailDidSync,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !isSleepSuspended else { return }
                backgroundIndexing.notifyNewHeadersAvailable()
            }
        }
        backgroundIndexingInvalidationObserver = notificationCenter.addObserver(
            forName: .brevBackgroundAttachmentIndexDidInvalidate,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let accountID = note.userInfo?["accountID"] as? String
            Task { @MainActor [weak self] in
                guard let self, let accountID else { return }
                backgroundIndexing.invalidateAttachmentProgress(accountID: accountID)
            }
        }
        pushWakeCoordinator.backendsProvider = { [weak self] in self?.visibleBackends ?? [] }
        pushWakeCoordinator.ensureAccountsRestored = { [weak self] in
            await self?.ensureAccountsRestored()
        }
        pushWakeCoordinator.onJMAPVerificationChallenge = { [weak self] subscriptionID, verificationCode in
            guard let self else { return }
            await handleJMAPVerificationChallenge(
                subscriptionID: subscriptionID,
                verificationCode: verificationCode
            )
        }
        installPushRelaySettingsObserver()
        notificationActionExecutor.backendsProvider = { [weak self] in self?.visibleBackends ?? [] }
        notificationActionExecutor.prepareBackends = { [weak self] in
            await self?.ensureAccountsRestored()
        }
        let calendarSnapshotProvider: @Sendable () async -> MailboxToolCalendarSnapshot = { [weak self] in
            await self?.cachedCalendarSnapshot() ?? .empty
        }
        mailboxToolRuntime = MailboxToolRuntime(
            backendsProvider: { [weak self] in self?.visibleBackends ?? [] },
            calendarProvider: calendarSnapshotProvider,
            memoryStore: self.agentMemoryStore,
            semanticSearchIndex: MailSearchExecution.sharedSemanticSearchIndex
        )
        let broker = LocalMCPBroker(
            backendsProvider: { [weak self] in self?.visibleBackends ?? [] },
            settingsProvider: { [aiSettingsDefaults] in AgentAccessSettings.load(from: aiSettingsDefaults) },
            auditStore: .shared,
            approvalCoordinator: mcpApprovalCoordinator,
            calendarProvider: calendarSnapshotProvider,
            memoryStore: self.agentMemoryStore,
            semanticSearchIndex: MailSearchExecution.sharedSemanticSearchIndex
        )
        localMCPBroker = broker
        #if os(macOS)
        localMCPServer = LocalMCPUnixSocketServer(broker: broker)
        agentAccessSettingsObserver = notificationCenter.addObserver(
            forName: .brevAgentAccessSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reconcileLocalMCPServer()
            }
        }
        reconcileLocalMCPServer()
        #endif
        pimSyncScheduler.sourcesProvider = { [weak self] in
            guard let coordinator = self?.pimSourceCoordinator else { return [] }
            let sources = try? await coordinator.allSources()
            return sources ?? []
        }
        pimSyncScheduler.syncSource = { [weak self] source in
            await self?.syncPIMSource(source)
        }
        if let backend {
            backends[backend.account.id] = backend
            if let aiBackend {
                builtInAIBackends[backend.account.id] = aiBackend
                aiBackends[backend.account.id] = aiBackend
            }
        }
        if let localBackend {
            backends[localBackend.account.id] = localBackend
        }
        refreshLocalFolders()
    }

    /// Reads already-cached local calendar events and tasks across connected PIM sources with zero network calls.
    public func cachedCalendarSnapshot() async -> MailboxToolCalendarSnapshot {
        await MailboxToolCalendarSnapshot.loadCached(
            coordinator: pimSourceCoordinator,
            collectionService: pimCollectionService,
            eventSyncService: pimEventSyncService,
            taskSyncService: pimTaskSyncService,
            userEmails: Set(visibleBackends.map(\.account.emailAddress))
        )
    }

    /// Installs session-owned async Mark-as-read and Archive handlers on the
    /// shared notification delegate so notification actions drain after cold
    /// launch and keep working when no main window is open (#307, ADR-0075).
    public func installNotificationActionHandlers(on delegate: BrevNotificationDelegate) {
        let executor = notificationActionExecutor
        let signInPresenter = signInCodeNotificationPresenter
        delegate.onMarkRead = { route in
            _ = await executor.markRead(route: route)
        }
        delegate.onArchive = { route in
            _ = await executor.archive(route: route)
        }
        delegate.onCopySignInCode = { route in
            _ = await signInPresenter.handleCopyCodeAction(route: route)
        }
        delegate.onOpenSignInLink = { route in
            _ = await signInPresenter.handleOpenLinkAction(route: route)
        }
    }

    private func reextractSignInCodeForNotificationAction(
        route: NotificationMailRoute
    ) async -> SignInCodePresentation? {
        await ensureAccountsRestored()
        guard let backend = backends[route.accountID],
              backend.extendedCapabilities.contains(.trustedSignInAssessment),
              let assessor = backend as? any SignInTrustAssessing
        else { return nil }
        let hasDeliveredProvenance = signInCodeNotificationPresenter.hasValidDeliveredProvenance(
            accountID: route.accountID,
            messageID: route.messageID
        )
        let assessment: SignInTrustAssessment
        if hasDeliveredProvenance {
            assessment = await assessor.signInTrustAssessmentForDeliveredNotification(for: route.messageID)
        } else {
            assessment = await assessor.signInTrustAssessment(for: route.messageID)
        }
        guard case .pass = assessment else {
            return nil
        }
        guard let body = try? await backend.body(for: route.messageID),
              let plainText = body.plainText,
              let candidate = SignInCodeDetector.detect(in: plainText)
        else { return nil }
        let content: SignInCodePresentation.Content
        switch candidate {
        case .code(let code):
            content = .code(code)
        case .link(let destination, let host):
            content = .link(destination: destination, host: host)
        }
        var sender = ""
        let folderList = await (try? backend.folders()) ?? []
        if let folder = folderList.first(where: { $0.id == route.folderID && $0.role == .inbox }) {
            let headers = await (try? backend.messages(in: folder, pageToken: nil).headers) ?? []
            if let header = headers.first(where: { $0.id == route.messageID }) {
                let name = header.from.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                sender = name.isEmpty ? header.from.email : name
            }
        }
        return SignInCodePresentation(
            accountID: route.accountID,
            messageID: route.messageID,
            folderID: route.folderID,
            sender: sender,
            content: content,
            timeout: SignInCodeSettings.panelTimeout,
            sourceID: route.sourceID
        )
    }

    /// Ensures stored accounts have been restored at least once, coalescing
    /// concurrent callers (for example a scene-less cold iOS notification
    /// action and the SwiftUI scene startup task) into one restore pass (#307).
    public func ensureAccountsRestored() async {
        if let existing = restoreAccountsTask {
            await existing.value
            return
        }
        if hasCompletedInitialRestore {
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await restoreAllAccounts()
            hasCompletedInitialRestore = true
            #if os(macOS)
            syncBackgroundPanelSubscriptions()
            #endif
        }
        restoreAccountsTask = task
        await task.value
        restoreAccountsTask = nil
    }

    /// Replays pending offline mutations across every currently connected backend
    /// and queued offline PIM writes across Calendar, Contacts, and Tasks.
    /// Owned at the session lifecycle level so windowless macOS offline actions
    /// drain on reconnect without requiring a mounted mail window (#307, ADR-0075).
    public func replayOfflineMutationsForAllBackends() async {
        let connected = visibleBackends
        for backend in connected {
            await backend.replayOfflineMutations()
        }
        await pimOfflineWriteReplayer?.replayAllPendingWrites()
    }

    /// Reconfigures the push relay verification dependencies and `.brevPushRelaySettingsDidChange`
    /// observer target for isolated unit tests (#11).
    func configurePushRelayVerificationForTesting(
        defaults: UserDefaults,
        secretStore: any PushRelaySecretStore,
        client: PushRelayClient,
        now: @escaping () -> Date = { Date() }
    ) {
        pushRelaySettingsStore = SettingsPersistenceStore(defaults: defaults)
        pushRelaySecretStore = secretStore
        pushRelayClient = client
        pushRelayNow = now
        pushRelayObservedDefaults = defaults
        installPushRelaySettingsObserver()
    }

    private func installPushRelaySettingsObserver() {
        let pushRelayObserver = NotificationCenter.default.addObserver(
            forName: .brevPushRelaySettingsDidChange,
            object: pushRelayObservedDefaults,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.consumeBufferedJMAPVerificationChallengeIfNeeded()
            }
        }
        pushRelaySettingsObserverToken = AppSessionNotificationObserverToken(pushRelayObserver)
    }

    /// Completes an incoming RFC 8620 §7.2.2 JMAP `PushVerification` challenge when it
    /// matches this device's active `.pendingVerification` JMAP subscription, or briefly
    /// buffers early challenges (bounded count/TTL, cleared on disable) until registration
    /// persists the new subscription (#11).
    func handleJMAPVerificationChallenge(
        subscriptionID: String,
        verificationCode: String,
        settingsStore: SettingsPersistenceStore? = nil,
        secretStore: (any PushRelaySecretStore)? = nil,
        client: PushRelayClient? = nil,
        now: (() -> Date)? = nil
    ) async {
        let resolvedStore = settingsStore ?? pushRelaySettingsStore
        let resolvedSecretStore = secretStore ?? pushRelaySecretStore
        let resolvedClient = client ?? pushRelayClient
        let resolvedNow = now ?? pushRelayNow

        let currentTime = resolvedNow()
        pruneExpiredJMAPVerificationChallenges(now: currentTime)

        let settings = resolvedStore.pushRelaySettings()
        guard settings.isEnabled else {
            bufferedJMAPVerificationChallenges.removeAll()
            return
        }

        guard let active = settings.activeRegistration,
              active.mode == .jmapWebPush,
              active.state == .pendingVerification,
              active.subscriptionID == subscriptionID
        else {
            // Buffer early unmatched challenge in case the JMAP server delivered
            // PushVerification before `register()` finished persisting `sub-new`.
            bufferJMAPVerificationChallenge(
                subscriptionID: subscriptionID,
                verificationCode: verificationCode,
                receivedAt: currentTime
            )
            return
        }

        bufferedJMAPVerificationChallenges.removeValue(forKey: subscriptionID)
        do {
            let bearerToken = try active.endpointOrigin.flatMap {
                try resolvedSecretStore.bearerToken(forOrigin: $0)
            }
            let verified = try await resolvedClient.verifyJMAPSubscription(
                endpointURLString: active.endpointURLString,
                subscriptionID: active.subscriptionID,
                verificationCode: verificationCode,
                bearerToken: bearerToken
            )
            // Re-read persisted settings after awaiting network so a concurrent
            // disable or target switch is never overwritten.
            var latest = resolvedStore.pushRelaySettings()
            guard latest.isEnabled,
                  var latestActive = latest.activeRegistration,
                  latestActive.mode == .jmapWebPush,
                  latestActive.subscriptionID == subscriptionID
            else {
                return
            }
            latestActive.state = verified.state
            latestActive.registeredAt = resolvedNow()
            latest.activeRegistration = latestActive
            latest.lastRegistrationError = nil
            resolvedStore.save(latest)
        } catch {
            var latest = resolvedStore.pushRelaySettings()
            guard latest.activeRegistration?.subscriptionID == subscriptionID else { return }
            latest.lastRegistrationError = error.localizedDescription
            resolvedStore.save(latest)
        }
    }

    /// Consumes any buffered RFC 8620 §7.2.2 JMAP `PushVerification` challenge matching
    /// the newly persisted `.pendingVerification` subscription, or clears the buffer if
    /// closed-app push has been turned off.
    func consumeBufferedJMAPVerificationChallengeIfNeeded(
        settingsStore: SettingsPersistenceStore? = nil,
        secretStore: (any PushRelaySecretStore)? = nil,
        client: PushRelayClient? = nil,
        now: (() -> Date)? = nil
    ) async {
        let resolvedStore = settingsStore ?? pushRelaySettingsStore
        let resolvedSecretStore = secretStore ?? pushRelaySecretStore
        let resolvedClient = client ?? pushRelayClient
        let resolvedNow = now ?? pushRelayNow

        let currentTime = resolvedNow()
        pruneExpiredJMAPVerificationChallenges(now: currentTime)

        let settings = resolvedStore.pushRelaySettings()
        guard settings.isEnabled else {
            bufferedJMAPVerificationChallenges.removeAll()
            return
        }
        guard let active = settings.activeRegistration,
              active.mode == .jmapWebPush,
              active.state == .pendingVerification,
              let buffered = bufferedJMAPVerificationChallenges.removeValue(forKey: active.subscriptionID)
        else {
            return
        }
        await handleJMAPVerificationChallenge(
            subscriptionID: buffered.subscriptionID,
            verificationCode: buffered.verificationCode,
            settingsStore: resolvedStore,
            secretStore: resolvedSecretStore,
            client: resolvedClient,
            now: resolvedNow
        )
    }

    private func pruneExpiredJMAPVerificationChallenges(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.bufferedJMAPChallengeTTL)
        bufferedJMAPVerificationChallenges = bufferedJMAPVerificationChallenges.filter {
            $0.value.receivedAt >= cutoff
        }
    }

    private func bufferJMAPVerificationChallenge(
        subscriptionID: String,
        verificationCode: String,
        receivedAt: Date
    ) {
        bufferedJMAPVerificationChallenges[subscriptionID] = PendingJMAPVerificationChallenge(
            subscriptionID: subscriptionID,
            verificationCode: verificationCode,
            receivedAt: receivedAt
        )
        while bufferedJMAPVerificationChallenges.count > Self.maxBufferedJMAPChallenges {
            guard let oldestKey = bufferedJMAPVerificationChallenges
                .min(by: { $0.value.receivedAt < $1.value.receivedAt })?.key
            else {
                break
            }
            bufferedJMAPVerificationChallenges.removeValue(forKey: oldestKey)
        }
    }

    private final class AppSessionNotificationObserverToken: @unchecked Sendable {
        private let token: NSObjectProtocol

        init(_ token: NSObjectProtocol) {
            self.token = token
        }

        deinit {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// Attaches session-scoped reconnect mutation replay and background indexing
    /// network-metering awareness to `monitor` and starts it.
    public func startReconnectMutationReplay(monitor: NetworkReachabilityMonitor) {
        attachNetworkMonitor(monitor)
        monitor.onReconnect = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.replayOfflineMutationsForAllBackends()
            }
        }
        monitor.start()
    }

    /// Connects `monitor` to session-owned background recent-mail indexing so it
    /// automatically pauses on offline, cellular/expensive, or Low Data Mode paths.
    public func attachNetworkMonitor(_ monitor: NetworkReachabilityMonitor) {
        backgroundIndexing.environmentProvider = { [weak monitor] in
            BackgroundIndexingEnvironmentSnapshot(
                isOnline: monitor?.isOnline ?? true,
                isExpensiveNetwork: monitor?.isExpensive ?? false,
                isConstrainedNetwork: monitor?.isConstrained ?? false,
                isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
        }
        monitor.onPathChange = { [weak self] in
            guard let self, !isSleepSuspended else { return }
            backgroundIndexing.handleEnvironmentChanged()
        }
        if !isSleepSuspended {
            backgroundIndexing.reconcile()
        }
    }

    #if os(macOS)
    /// Starts observing macOS sleep and wake notifications so live change
    /// streams and periodic sync timers pause cleanly before sleep and
    /// reconnect, refresh deltas, and replay queued mail/PIM mutations after wake.
    public func startSleepWakeLifecycle(
        notificationCenter workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        wakeDebounceDuration: Duration = MacSleepWakeCoordinator.defaultWakeDebounce
    ) {
        guard sleepWakeCoordinator == nil else { return }
        let coordinator = MacSleepWakeCoordinator(
            notificationCenter: workspaceCenter,
            wakeDebounceDuration: wakeDebounceDuration,
            onWillSleep: { [weak self] in
                self?.handleSystemWillSleep()
            },
            onDidWake: { [weak self] in
                await self?.handleSystemDidWake()
            }
        )
        sleepWakeCoordinator = coordinator
        coordinator.start()
    }

    /// Stops observing macOS sleep and wake notifications and cancels pending wake work.
    public func stopSleepWakeLifecycle() {
        sleepWakeGeneration &+= 1
        sleepWakeCoordinator?.stop()
        sleepWakeCoordinator = nil
        isSystemAsleep = false
    }

    /// Pauses sleep-sensitive live streams and periodic sync timers without
    /// discarding queued offline mutations or presenting transient errors.
    func handleSystemWillSleep() {
        guard !isDemoOnlySession else { return }
        sleepWakeGeneration &+= 1
        isSystemAsleep = true
        for (_, entry) in backgroundPanelSubscriptionTasks {
            entry.task.cancel()
        }
        backgroundPanelSubscriptionTasks.removeAll()
        for (_, entry) in signInCodeSubscriptionTasks {
            entry.task.cancel()
        }
        signInCodeSubscriptionTasks.removeAll()
        backgroundMail.suspendForSleep()
        pimSyncScheduler.suspendForSleep()
        backgroundIndexing.stop()
        notificationCenter.post(name: .brevSystemWillSleep, object: nil)
    }

    /// Re-establishes live streams, forces delta refresh on live accounts,
    /// replays queued offline mail and PIM writes, and resumes periodic sync.
    func handleSystemDidWake() async {
        guard !Task.isCancelled else { return }
        sleepWakeGeneration &+= 1
        let generation = sleepWakeGeneration
        isSystemAsleep = false
        guard !isDemoOnlySession else { return }
        backgroundMail.resumeAfterWake()
        pimSyncScheduler.resumeAfterWake()
        syncBackgroundPanelSubscriptions()
        syncSignInCodeArrivalSubscriptions()
        notificationCenter.post(name: .brevSystemDidWake, object: nil)

        let isStillCurrentWake: @MainActor () -> Bool = {
            !Task.isCancelled && !self.isSystemAsleep && self.sleepWakeGeneration == generation
        }

        let liveBackends = visibleBackends.filter {
            $0.account.backendIdentifier != BrevAccount.demoBackendIdentifier
        }
        for backend in liveBackends {
            guard isStillCurrentWake() else { return }
            await backend.replayOfflineMutations()
        }
        guard isStillCurrentWake() else { return }
        await pimOfflineWriteReplayer?.replayAllPendingWrites()

        guard isStillCurrentWake() else { return }
        if !liveBackends.isEmpty {
            if backgroundMail.isActive {
                await backgroundMail.refreshNow()
            } else {
                _ = await MailFetchScheduler.performBackgroundRefresh(backends: liveBackends)
            }
        }
        guard isStillCurrentWake() else { return }
        if pimSyncScheduler.isActive {
            await pimSyncScheduler.syncNowAll()
        }
        guard isStillCurrentWake() else { return }
        backgroundIndexing.reconcile()
    }

    private var isDemoOnlySession: Bool {
        !visibleBackends.isEmpty
            && visibleBackends.allSatisfy {
                $0.account.backendIdentifier == BrevAccount.demoBackendIdentifier
            }
    }

    /// Keeps session-scoped event subscriptions aligned with connected backends
    /// strictly while BOTH background mail checking and the opt-in drop-down
    /// panel are enabled (#307, ADR-0075). Tracks backend object identity so
    /// reauthentication replaces the watcher cleanly, and cancels all watchers
    /// immediately when either preference is off.
    public func syncBackgroundPanelSubscriptions() {
        if panelSettingsObserver == nil {
            panelSettingsObserver = notificationCenter.addObserver(
                forName: .brevNotificationSettingsDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncBackgroundPanelSubscriptions()
                }
            }
        }
        let settings = NotificationSettings.load()
        guard !isSystemAsleep,
              settings.backgroundMailEnabled,
              settings.notificationsEnabled || settings.newMailPanelEnabled || settings.badgeEnabled
        else {
            for (_, entry) in backgroundPanelSubscriptionTasks {
                entry.task.cancel()
            }
            backgroundPanelSubscriptionTasks.removeAll()
            return
        }
        let activeByID = Dictionary(
            uniqueKeysWithValues: visibleBackends.map { ($0.account.id, ObjectIdentifier($0)) }
        )
        for (id, entry) in backgroundPanelSubscriptionTasks
            where activeByID[id] != entry.identity {
            entry.task.cancel()
            backgroundPanelSubscriptionTasks.removeValue(forKey: id)
        }
        for backend in visibleBackends {
            let accountID = backend.account.id
            let identity = ObjectIdentifier(backend)
            if backgroundPanelSubscriptionTasks[accountID]?.identity == identity {
                continue
            }
            let task = Task { @MainActor [weak self] in
                for await event in backend.subscribeToChanges() {
                    guard !Task.isCancelled, let self else { break }
                    await notificationCoordinator.handleBackendEvent(
                        event,
                        from: backend,
                        allBackends: visibleBackends
                    )
                    if case .messagesAdded(let folderID, let messageIDs) = event {
                        await presentDropDownPanelIfEligible(
                            folderID: folderID,
                            messageIDs: messageIDs,
                            backend: backend
                        )
                    }
                }
            }
            backgroundPanelSubscriptionTasks[accountID] = (identity: identity, task: task)
        }
    }

    private func presentDropDownPanelIfEligible(
        folderID: String,
        messageIDs: [String],
        backend: any MailBackend
    ) async {
        let settings = NotificationSettings.load()
        guard settings.newMailPanelEnabled, !messageIDs.isEmpty else { return }
        // Same gate as alerts: only unread Inbox arrivals, never sent mail,
        // drafts, spam or trash.
        let folders = await (try? backend.folders()) ?? []
        let inboxFolderID = folders.first(where: { $0.role == .inbox })?.id
        guard NewMailNotificationPolicy.isEligibleLiveArrival(
            folderID: folderID,
            inboxFolderID: inboxFolderID,
            preview: nil
        ) else { return }
        let cachedProvider = backend.extendedCapabilities.contains(.cachedMessageHeaders)
            ? backend.extensionService(CachedMessageHeaderProviding.self)
            : nil
        var candidate: (id: String, preview: MessageHeader?)?
        for id in messageIDs {
            let header = await cachedProvider?.cachedMessageHeader(messageID: id, folderID: folderID)
            if NewMailNotificationPolicy.isEligibleLiveArrival(
                folderID: folderID,
                inboxFolderID: inboxFolderID,
                preview: header
            ) {
                candidate = (id, header)
                break
            }
        }
        guard let candidate else { return }
        let messageID = candidate.id
        let preview = candidate.preview
        let route = NotificationMailRoute(
            accountID: backend.account.id,
            folderID: folderID,
            messageID: messageID
        )
        guard let payload = NewMailPanelPolicy.payload(
            settings: settings,
            route: route,
            correspondent: preview?.from ?? Correspondent(name: nil, email: ""),
            subject: preview?.subject ?? "",
            snippet: preview?.snippet ?? "",
            receivedAt: preview?.date ?? Date()
        ) else { return }

        let canArchive = NotificationActionExecutor.archiveDestinationFolder(in: folders) != nil
        let executor = notificationActionExecutor
        newMailPanelController.present(
            payload: payload,
            theme: theme,
            canArchive: canArchive,
            onArchive: {
                Task { _ = await executor.archive(route: route) }
            },
            onMarkRead: {
                Task { _ = await executor.markRead(route: route) }
            },
            onReply: { [weak self] in
                Self.pendingPanelReplyRoute = route
                NSApplication.shared.activate()
                self?.openMainWindowForPanelReply?()
                NotificationCenter.default.post(
                    name: Self.didRequestPanelReplyNotification,
                    object: route
                )
            }
        )
    }
    #endif

    /// Runs one sync pass for a PIM source through the service matching its
    /// kind. Returns a failure summary, or `nil` on success — and `nil` when
    /// the session has no service for the source's kind (a session wiring
    /// gap, not a provider failure the user can act on).
    private func syncPIMSource(_ source: PIMSource) async -> String? {
        // Replay any pending offline writes for this source before pulling
        // remote state so optimistic local changes commit cleanly first.
        _ = await pimOfflineWriteReplayer?.replayPendingWrites(for: source.id)
        do {
            if source.status == .failed {
                try await pimCollectionService?.retryMissingDiscovery(for: source.id)
                guard try await pimSourceCoordinator?.source(id: source.id)?.syncEnabled == true else { return nil }
            }
            switch source.kind {
            case .calendar:
                guard let pimEventSyncService else { return nil }
                return try await pimEventSyncService.syncNow(sourceID: source.id)
                    .failures.first?.message
            case .contacts:
                guard let pimContactSyncService else { return nil }
                return try await pimContactSyncService.syncNow(sourceID: source.id)
                    .failures.first?.message
            case .tasks:
                guard let pimTaskSyncService else { return nil }
                return try await pimTaskSyncService.syncNow(sourceID: source.id)
                    .failures.first?.message
            }
        } catch {
            return error.localizedDescription
        }
    }

    /// Refreshes the cached local-folder list and the visibility flag the
    /// sidebar uses for the synthetic local account (ADR-0077 decision 1).
    /// Call after local folder create/rename/delete and after imports.
    public func refreshLocalFolders() {
        guard let localBackend else { return }
        localFoldersRefreshTask?.cancel()
        localFoldersRefreshGeneration &+= 1
        let generation = localFoldersRefreshGeneration
        localFoldersRefreshTask = Task { [weak self] in
            let refreshed = await (try? localBackend.folders()) ?? []
            guard let self,
                  !Task.isCancelled,
                  localFoldersRefreshGeneration == generation else { return }
            localFolders = refreshed
            hasLocalFolders = !refreshed.isEmpty
        }
    }

    /// Refreshes the account-scoped AI routes after local provider settings change.
    ///
    /// This reads device-local metadata and Keychain secrets only. Constructing a
    /// route never contacts an AI endpoint; endpoints are contacted only by an
    /// explicit compose, summary, or mailbox-chat action.
    public func reloadConfiguredAIBackends() async {
        availableAIProviders = await aiProviderBackendResolver.availableEnabledProviders()
        var resolved = await aiProviderBackendResolver.backends(
            forAccountIDs: Array(backends.keys),
            builtInBackends: builtInAIBackends
        )
        #if os(macOS)
        if !acpBridgeHandlersRegistered {
            acpBridgeHandlersRegistered = true
            let connectionChanged: @Sendable () async -> Void = { [weak self] in
                await self?.acpBridgeConnectionDidChange()
            }
            await acpBridgeHost.setConnectionHandlers(onConnected: connectionChanged, onDisconnected: connectionChanged)
        }
        if LocalACPAgentSettings.load(from: aiSettingsDefaults).isBridgeListenerEnabled {
            // Restore bridge listener automatically on app startup without requiring Settings to open first.
            try? await acpBridgeHost.start()
        }
        // Starting the listener can suspend while Settings activates a new agent.
        let localACPSettings = LocalACPAgentSettings.load(from: aiSettingsDefaults)
        if localACPSettings.isBridgeListenerEnabled {
            if let persistedHarnessID = localACPSettings.activeHarnessID,
               !persistedHarnessID.isEmpty {
                let participatingAccountIDs = backends.keys.filter {
                    localACPSettings.includes(accountID: $0)
                }
                let currentBridgeGeneration = await acpBridgeHost.activeBridgeConnectionGeneration
                let bridgeConnected = await acpBridgeHost.isBridgeConnected && currentBridgeGeneration != nil
                if !backends.isEmpty, participatingAccountIDs.isEmpty {
                    if activeACPClient != nil || activeACPBackend != nil {
                        await teardownActiveACPSession(clearPersistedSelection: false)
                    }
                } else {
                    let isLiveReusable: Bool
                    if bridgeConnected,
                       let currentBridgeGeneration,
                       let liveBackend = activeACPBackend,
                       activeACPHarnessID == persistedHarnessID,
                       activeACPBridgeConnectionGeneration == currentBridgeGeneration {
                        isLiveReusable = await liveBackend.isHealthy()
                    } else {
                        isLiveReusable = false
                    }

                    if isLiveReusable, let liveBackend = activeACPBackend {
                        for accountID in participatingAccountIDs {
                            resolved[accountID] = liveBackend
                        }
                    } else if bridgeConnected,
                              let rehydrated = try? await spawnAndStoreACPHarness(
                                  persistedHarnessID,
                                  settings: localACPSettings
                              ) {
                        for accountID in participatingAccountIDs {
                            resolved[accountID] = rehydrated
                        }
                    } else if activeACPClient != nil || activeACPBackend != nil {
                        await teardownActiveACPSession(clearPersistedSelection: false)
                    }
                }
            } else if activeACPClient != nil || activeACPBackend != nil {
                await teardownActiveACPSession(clearPersistedSelection: false)
            }
        } else if activeACPClient != nil || activeACPBackend != nil {
            await teardownActiveACPSession(clearPersistedSelection: false)
        }
        #endif
        aiBackends = resolved
        aiBackend = backend.flatMap { aiBackends[$0.account.id] }
        onDeviceThreadTriageStore.clearAll()
    }

    /// Switches the active AI provider for `accountID` (or the active account) locally in one click.
    public func selectActiveAIProvider(_ providerID: AIProviderID, forAccountID accountID: String? = nil) async {
        guard let selectedBackend = await aiProviderBackendResolver.backend(for: providerID) else { return }
        if let targetAccountID = accountID ?? backend?.account.id {
            let assignmentStore = AIProviderAccountAssignmentStore(defaults: aiSettingsDefaults)
            var assignments = (try? assignmentStore.load()) ?? AIProviderAccountAssignments()
            assignments.assign(providerID: providerID, toAccountID: targetAccountID)
            try? assignmentStore.save(assignments)

            #if os(macOS)
            var acpSettings = LocalACPAgentSettings.load(from: aiSettingsDefaults)
            if acpSettings.activeHarnessID != nil {
                let othersStillParticipate = acpSettings.exclude(
                    accountID: targetAccountID,
                    knownAccountIDs: backends.keys
                )
                acpSettings.save(to: aiSettingsDefaults)
                if !othersStillParticipate {
                    if activeACPClient != nil || activeACPBackend != nil {
                        await teardownActiveACPSession(clearPersistedSelection: true)
                    }
                } else {
                    await activeACPBackend?.invalidateSessions(forAccountID: targetAccountID)
                    await localMCPBroker?.revokeSessionScopes(forAccountID: targetAccountID)
                }
            } else if activeACPClient != nil || activeACPBackend != nil {
                await teardownActiveACPSession(clearPersistedSelection: true)
            }
            #endif
            var updated = aiBackends
            #if os(macOS)
            if activeACPBackend == nil {
                // Rebuild routes for all accounts so no sibling account keeps pointing at a closed ACP backend.
                let fresh = await aiProviderBackendResolver.backends(
                    forAccountIDs: Array(backends.keys),
                    builtInBackends: builtInAIBackends
                )
                for (acctID, existing) in updated where existing.capabilities.contains(.externalAgentSession) {
                    updated[acctID] = fresh[acctID]
                }
            }
            #endif
            updated[targetAccountID] = selectedBackend
            aiBackends = updated
            if backend?.account.id == targetAccountID {
                aiBackend = selectedBackend
            }
        } else {
            #if os(macOS)
            await teardownActiveACPSession(clearPersistedSelection: true)
            #endif
            var rebuilt = await aiProviderBackendResolver.backends(
                forAccountIDs: Array(backends.keys),
                builtInBackends: builtInAIBackends
            )
            for accountID in backends.keys {
                rebuilt[accountID] = selectedBackend
            }
            aiBackends = rebuilt
            aiBackend = selectedBackend
        }
    }

    #if os(macOS)
    func acpBridgeConnectionDidChange() async {
        // A first connection can race with manual activation. Only restore a saved agent
        // or retire a live one when its underlying connection actually changed.
        let generation = await acpBridgeHost.activeBridgeConnectionGeneration
        guard generation != activeACPBridgeConnectionGeneration,
              activeACPBackend != nil || LocalACPAgentSettings.load(from: aiSettingsDefaults).activeHarnessID != nil
        else { return }
        await reloadConfiguredAIBackends()
    }

    /// Builds the macOS Settings controller bridging `ACPBridgeHost`, detected local CLI harnesses,
    /// ACP authentication (`authenticate`), and direct loopback server attach (`127.0.0.1`).
    public func localCLIAgentsController() -> LocalCLIAgentsSettingsController {
        LocalCLIAgentsSettingsController(
            load: { [weak self] in
                guard let self else {
                    return LocalCLIAgentsSettingsSnapshot(isBridgeConnected: false)
                }
                return await buildLocalCLIAgentsSnapshot(probeServers: false)
            },
            setBridgeListenerEnabled: { [weak self] enabled in
                guard let self else {
                    return LocalCLIAgentsSettingsSnapshot(isBridgeConnected: false)
                }
                var settings = LocalACPAgentSettings.load(from: aiSettingsDefaults)
                settings.isBridgeListenerEnabled = enabled
                if !enabled {
                    settings.activeHarnessID = nil
                    settings.participatingAccountIDs = nil
                }
                settings.save(to: aiSettingsDefaults)
                if enabled {
                    try await acpBridgeHost.start()
                } else {
                    await teardownActiveACPSession(clearPersistedSelection: false)
                    await acpBridgeHost.stop()
                    await reloadConfiguredAIBackends()
                }
                return await buildLocalCLIAgentsSnapshot(probeServers: false)
            },
            refreshAgents: { [weak self] in
                guard let self else {
                    return LocalCLIAgentsSettingsSnapshot(isBridgeConnected: false)
                }
                return await buildLocalCLIAgentsSnapshot(probeServers: false)
            },
            probeLocalServers: { [weak self] in
                guard let self else {
                    return LocalCLIAgentsSettingsSnapshot(isBridgeConnected: false)
                }
                return await buildLocalCLIAgentsSnapshot(probeServers: true)
            },
            activateHarness: { [weak self] harnessID in
                guard let self else {
                    return LocalCLIAgentsSettingsSnapshot(isBridgeConnected: false)
                }
                return try await activateLocalACPHarness(harnessID)
            },
            authenticateHarness: { [weak self] harnessID in
                guard let self else { throw ACPError.bridgeNotConnected }
                return try await authenticateLocalACPHarness(harnessID)
            },
            updateSettings: { [weak self] updated in
                guard let self else {
                    return LocalCLIAgentsSettingsSnapshot(isBridgeConnected: false, settings: updated)
                }
                // Merge ONLY Settings-editable preference fields into freshly loaded routing settings
                // so a stale Settings snapshot can never overwrite concurrent per-account route changes
                // (`participatingAccountIDs`), `activeHarnessID`, or `isBridgeListenerEnabled`.
                var current = LocalACPAgentSettings.load(from: aiSettingsDefaults)
                current.customCommand = updated.customCommand
                current.customArguments = updated.customArguments
                current.mistralVibePreferSubscriptionAuth = updated.mistralVibePreferSubscriptionAuth
                current.save(to: aiSettingsDefaults)
                return await buildLocalCLIAgentsSnapshot(probeServers: false)
            },
            attachLocalServer: { [weak self] server in
                guard let self else { throw ACPError.bridgeNotConnected }
                return try await attachDirectLoopbackServer(server)
            }
        )
    }

    private func buildLocalCLIAgentsSnapshot(probeServers: Bool) async -> LocalCLIAgentsSettingsSnapshot {
        let settings = LocalACPAgentSettings.load(from: aiSettingsDefaults)
        if settings.isBridgeListenerEnabled {
            try? await acpBridgeHost.start()
        }
        let connected = await acpBridgeHost.isBridgeConnected
        let hello = await acpBridgeHost.connectedBridgeHello
        let detected = await connected ? ((try? acpBridgeHost.detectAgents()) ?? []) : []
        let localServers = probeServers ? await ACPLocalServerProbe.probeKnownLocalServers() : []
        let socketPath = await acpBridgeHost.socketURL.path
        return LocalCLIAgentsSettingsSnapshot(
            isBridgeConnected: connected,
            bridgePID: hello?.bridgePID,
            installCommand: ACPBridgeSocketConfiguration.installCommand(
                socketPath: socketPath
            ),
            uninstallCommand: ACPBridgeSocketConfiguration.uninstallCommand(),
            detectedAgents: detected,
            localServers: localServers,
            settings: settings
        )
    }

    private func teardownActiveACPSession(clearPersistedSelection: Bool) async {
        let client = activeACPClient
        let sessionID = activeACPSessionID
        let backendToInvalidate = activeACPBackend
        activeACPClient = nil
        activeACPSessionID = nil
        activeACPHarnessID = nil
        activeACPBackend = nil
        activeACPBridgeConnectionGeneration = nil
        await localMCPBroker?.revokeAllSessionScopes()
        await backendToInvalidate?.invalidateAllSessions()
        if let client {
            await client.close()
        }
        if let sessionID {
            await acpBridgeHost.stopAgent(sessionID: sessionID)
        }
        if clearPersistedSelection {
            var settings = LocalACPAgentSettings.load(from: aiSettingsDefaults)
            if settings.activeHarnessID != nil || settings.participatingAccountIDs != nil {
                settings.activeHarnessID = nil
                settings.participatingAccountIDs = nil
                settings.save(to: aiSettingsDefaults)
            }
        }
    }

    private func spawnAndStoreACPHarness(
        _ harnessID: String,
        settings: LocalACPAgentSettings
    ) async throws -> ACPAgentBackend {
        // Validate and spawn the replacement harness BEFORE tearing down any working
        // active ACP session so a failed spawn leaves existing routes and active state intact.
        let detected = await (try? acpBridgeHost.detectAgents()) ?? []
        let match = detected.first { $0.id == harnessID }
        let sessionID = "chat-\(UUID().uuidString.prefix(8))"
        guard let spec = ACPHarnessCatalog.spawnSpec(
            sessionID: sessionID,
            harnessID: harnessID,
            detectedAgent: match,
            settings: settings
        ) else {
            throw ACPError.invalidJSONRPC("Harness '\(harnessID)' is not configured or installed.")
        }
        guard let bridgeGeneration = await acpBridgeHost.activeBridgeConnectionGeneration else {
            throw ACPError.bridgeNotConnected
        }
        let (transport, scratchCWD) = try await acpBridgeHost.spawnAgent(spec)
        guard await acpBridgeHost.activeBridgeConnectionGeneration == bridgeGeneration else {
            throw ACPError.transportClosed
        }
        let client = ACPClient(transport: transport)
        let displayName = match?.displayName
            ?? ACPHarnessCatalog.descriptor(for: harnessID)?.displayName
            ?? spec.command
        let helperPath = AgentAccessSocketConfiguration.defaultHelperPath()
        let socketPath = AgentAccessSocketConfiguration.defaultSocketURL().path
        let fallbackMCPSpec = ACPMCPServerSpec.brevMCP(
            helperPath: helperPath,
            socketPath: socketPath
        )
        let broker = localMCPBroker
        let sessionMCPServerProvider: @Sendable (String?) async -> ACPMCPServerSpec = { accountID in
            guard let broker else { return fallbackMCPSpec }
            // Session-scoped account allow-list (empty set fails closed when no account is bound).
            let allowed: Set<String> = accountID.map { [$0] } ?? []
            let token = await broker.registerSessionScope(allowedAccountIDs: allowed)
            return ACPMCPServerSpec.brevMCP(
                helperPath: helperPath,
                socketPath: socketPath,
                sessionToken: token
            )
        }
        let acpBackend = ACPAgentBackend(
            identifier: "acp-\(harnessID)",
            displayName: displayName,
            client: client,
            sessionCWD: scratchCWD,
            brevMCPServer: fallbackMCPSpec,
            sessionMCPServerProvider: sessionMCPServerProvider
        )

        let previousClient = activeACPClient
        let previousSessionID = activeACPSessionID
        let previousBackend = activeACPBackend
        let previousBridgeGeneration = activeACPBridgeConnectionGeneration
        activeACPClient = client
        activeACPSessionID = sessionID
        activeACPHarnessID = harnessID
        activeACPBackend = acpBackend
        activeACPBridgeConnectionGeneration = bridgeGeneration

        // Tear down the replaced session only after the replacement is live and stored.
        if previousClient != nil || previousSessionID != nil || previousBackend != nil {
            await localMCPBroker?.revokeAllSessionScopes()
            await previousBackend?.invalidateAllSessions()
            if let previousClient {
                await previousClient.close()
            }
            if let previousSessionID, previousBridgeGeneration == bridgeGeneration {
                await acpBridgeHost.stopAgent(sessionID: previousSessionID)
            }
        }
        return acpBackend
    }

    private func activateLocalACPHarness(_ harnessID: String) async throws -> LocalCLIAgentsSettingsSnapshot {
        var settings = LocalACPAgentSettings.load(from: aiSettingsDefaults)
        let acpBackend = try await spawnAndStoreACPHarness(harnessID, settings: settings)
        settings.activeHarnessID = harnessID
        settings.participatingAccountIDs = backends.isEmpty ? nil : Set(backends.keys)
        settings.save(to: aiSettingsDefaults)

        var updated = aiBackends
        for accountID in backends.keys {
            updated[accountID] = acpBackend
        }
        aiBackends = updated
        aiBackend = backend.flatMap { aiBackends[$0.account.id] }
        return await buildLocalCLIAgentsSnapshot(probeServers: false)
    }

    private func authenticateLocalACPHarness(_ harnessID: String) async throws -> String {
        let settings = LocalACPAgentSettings.load(from: aiSettingsDefaults)
        let detected = await (try? acpBridgeHost.detectAgents()) ?? []
        let match = detected.first { $0.id == harnessID }
        let sessionID = "auth-\(UUID().uuidString.prefix(8))"
        guard let spec = ACPHarnessCatalog.spawnSpec(
            sessionID: sessionID,
            harnessID: harnessID,
            detectedAgent: match,
            settings: settings
        ) else {
            throw ACPError.invalidJSONRPC("Harness '\(harnessID)' is not installed.")
        }
        let (transport, _) = try await acpBridgeHost.spawnAgent(spec)
        let client = ACPClient(transport: transport)
        defer { Task { await client.close() } }

        let initResult = try await client.initialize()
        guard let firstMethod = initResult.authMethods.first else {
            return String(
                localized: "This CLI agent is already authenticated or manages sign-in in Terminal.",
                bundle: .module
            )
        }
        try await client.authenticate(methodID: firstMethod.id)
        return String(
            localized: "Authenticated via \(firstMethod.name).",
            bundle: .module
        )
    }

    private func attachDirectLoopbackServer(_ server: ACPLocalServerDetection) async throws -> String {
        let providerKind: AIProviderKind = switch server.id {
        case "ollama": .ollamaLocal
        case "lm-studio": .lmStudio
        default: .customOpenAICompatible
        }
        let discoveredModelID: String?
        let preloaded = server.modelIDs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        if let preloaded {
            discoveredModelID = preloaded
        } else {
            discoveredModelID = await (try? AIProviderModelDiscovery.fetchModels(
                kind: providerKind,
                baseURL: server.baseURL,
                apiKey: nil
            ).map { $0.id.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty })
        }
        guard let modelID = discoveredModelID, !modelID.isEmpty else {
            throw ACPError.invalidJSONRPC(
                String(
                    localized: "No compatible models were advertised by \(server.displayName) at \(server.baseURL.absoluteString).",
                    bundle: .module
                )
            )
        }
        let id = AIProviderID("local-server-\(server.id)")
        guard let config = AIProviderConfiguration(
            id: id,
            kind: providerKind,
            displayName: server.displayName,
            endpointURL: server.baseURL,
            modelID: modelID,
            isEnabled: true,
            isDefault: true,
            assignedAccountID: nil
        ) else {
            throw ACPError.invalidJSONRPC("Invalid loopback server URL.")
        }

        let store = AIProviderConfigurationStore(defaults: aiSettingsDefaults)
        var configs = (try? store.load()) ?? []
        configs.removeAll { $0.id == id }
        configs = configs.map { item in
            var copy = item
            copy.isDefault = false
            return copy
        }
        configs.append(config)
        try store.save(configs)

        // Update explicit account assignments so accounts with prior overrides or
        // built-in AI backends switch immediately to the attached local server.
        let assignmentStore = AIProviderAccountAssignmentStore(defaults: aiSettingsDefaults)
        var assignments = (try? assignmentStore.load()) ?? AIProviderAccountAssignments()
        for accountID in backends.keys {
            assignments.assign(providerID: id, toAccountID: accountID)
        }
        try assignmentStore.save(assignments)

        await teardownActiveACPSession(clearPersistedSelection: true)
        await reloadConfiguredAIBackends()
        return String(
            localized: "Attached \(server.displayName) directly on \(server.baseURL.absoluteString).",
            bundle: .module
        )
    }
    #endif

    public func signIn(requestInitialMailboxSelection: Bool = true) async {
        guard let loginCoordinator,
              !isSigningIn,
              !isSigningOut else { return }
        invalidateRestore()
        let request = startSignInRequest(kind: .interactive)
        isSigningIn = true
        signInError = nil
        canRetrySessionRestore = false
        let existingAccountIDs = await storedAccountIDs()
        do {
            let result = try await loginCoordinator()
            let isNewAccount = !existingAccountIDs.contains(result.account.id)
            guard canApplySignInResponse(request) else {
                await discard(result)
                return
            }
            await install(result)
            if isNewAccount && requestInitialMailboxSelection {
                pendingInitialMailboxSelectionAccountID = result.account.id
            }
            finishSignIn(request)
        } catch is CancellationError {
            guard canApplySignInResponse(request) else { return }
            // User dismissed; not an error.
            finishSignIn(request)
        } catch {
            guard canApplySignInResponse(request) else { return }
            signInError = AppSessionPresentation.signInErrorMessage(for: error)
            finishSignIn(request)
        }
    }

    public func signIn(
        with request: IMAPAccountSetupRequest,
        requestInitialMailboxSelection: Bool = true
    ) async {
        guard let imapAccountSetupCoordinator,
              !isSigningIn,
              !isSigningOut else { return }
        invalidateRestore()
        let signInRequest = startSignInRequest(kind: .interactive)
        isSigningIn = true
        signInError = nil
        canRetrySessionRestore = false
        let existingAccountIDs = await storedAccountIDs()
        do {
            let result = try await imapAccountSetupCoordinator(request)
            let isNewAccount = !existingAccountIDs.contains(result.account.id)
            guard canApplySignInResponse(signInRequest) else {
                await discard(result)
                return
            }
            await install(result)
            if isNewAccount && requestInitialMailboxSelection {
                pendingInitialMailboxSelectionAccountID = result.account.id
            }
            finishSignIn(signInRequest)
        } catch is CancellationError {
            guard canApplySignInResponse(signInRequest) else { return }
            finishSignIn(signInRequest)
        } catch {
            guard canApplySignInResponse(signInRequest) else { return }
            signInError = AppSessionPresentation.signInErrorMessage(for: error)
            finishSignIn(signInRequest)
        }
    }

    /// Connects and installs a native JMAP account from a user-submitted setup request.
    public func signIn(
        with request: JMAPAccountSetupRequest,
        requestInitialMailboxSelection: Bool = true
    ) async {
        guard let jmapAccountSetupCoordinator,
              !isSigningIn,
              !isSigningOut else { return }
        invalidateRestore()
        let signInRequest = startSignInRequest(kind: .interactive)
        isSigningIn = true
        signInError = nil
        canRetrySessionRestore = false
        let existingAccountIDs = await storedAccountIDs()
        do {
            let result = try await jmapAccountSetupCoordinator(request)
            let isNewAccount = !existingAccountIDs.contains(result.account.id)
            guard canApplySignInResponse(signInRequest) else {
                await discard(result)
                return
            }
            await install(result)
            if isNewAccount && requestInitialMailboxSelection {
                pendingInitialMailboxSelectionAccountID = result.account.id
            }
            finishSignIn(signInRequest)
        } catch is CancellationError {
            guard canApplySignInResponse(signInRequest) else { return }
            finishSignIn(signInRequest)
        } catch {
            guard canApplySignInResponse(signInRequest) else { return }
            signInError = AppSessionPresentation.signInErrorMessage(for: error)
            finishSignIn(signInRequest)
        }
    }

    /// Signs in using a completed OAuth2 flow result (Gmail or Outlook).
    ///
    /// The caller must have already obtained an access token from `GoogleOAuthFlow`
    /// or `OutlookOAuthFlow` and constructed an `IMAPOAuthSetupRequest` carrying
    /// the provider's IMAP/SMTP server settings. This method provisions the IMAP
    /// account, connects it, and adds it to the multi-source workspace.
    public func signIn(
        withOAuthRequest request: IMAPOAuthSetupRequest,
        requestInitialMailboxSelection: Bool = true
    ) async {
        guard let imapOAuthSetupCoordinator,
              !isSigningIn,
              !isSigningOut else { return }
        invalidateRestore()
        let signInRequest = startSignInRequest(kind: .interactive)
        isSigningIn = true
        signInError = nil
        canRetrySessionRestore = false
        let existingAccountIDs = await storedAccountIDs()
        do {
            let result = try await imapOAuthSetupCoordinator(request)
            let isNewAccount = !existingAccountIDs.contains(result.account.id)
            guard canApplySignInResponse(signInRequest) else {
                await discard(result)
                return
            }
            await install(result)
            if isNewAccount && requestInitialMailboxSelection {
                pendingInitialMailboxSelectionAccountID = result.account.id
            }
            finishSignIn(signInRequest)
        } catch is CancellationError {
            guard canApplySignInResponse(signInRequest) else { return }
            finishSignIn(signInRequest)
        } catch {
            guard canApplySignInResponse(signInRequest) else { return }
            signInError = AppSessionPresentation.signInErrorMessage(for: error)
            finishSignIn(signInRequest)
        }
    }

    public func signInWithIMAPOAuthProvider(
        _ provider: IMAPOAuthProvider,
        requestInitialMailboxSelection: Bool = true,
        useIMAPFallback: Bool = false
    ) async {
        guard !isSigningIn,
              !isSigningOut else { return }
        guard imapOAuthBrowserCoordinator != nil
            || (provider == .google && googleOAuthLoginCoordinator != nil)
            || (provider == .microsoft && microsoftOAuthLoginCoordinator != nil) else {
            signInError = String(localized: "OAuth sign-in is not available in this build.", bundle: .module)
            return
        }
        invalidateRestore()
        let signInRequest = startSignInRequest(kind: .interactive)
        isSigningIn = true
        signInError = nil
        canUseGoogleIMAPFallback = false
        canUseMicrosoftIMAPFallback = false
        canRetrySessionRestore = false
        let existingAccountIDs = await storedAccountIDs()
        do {
            let result: LoginResult
            if provider == .google, !useIMAPFallback, let googleOAuthLoginCoordinator {
                result = try await googleOAuthLoginCoordinator()
            } else if provider == .microsoft, !useIMAPFallback, let microsoftOAuthLoginCoordinator {
                result = try await microsoftOAuthLoginCoordinator()
            } else if let imapOAuthBrowserCoordinator {
                result = try await imapOAuthBrowserCoordinator(provider)
            } else {
                // The guard above covers this path; keep the fallback explicit
                // so a future provider cannot accidentally invoke another
                // provider's native connector.
                throw MailBackendError.backendSpecific(
                    message: "OAuth sign-in is not available in this build."
                )
            }
            let isNewAccount = !existingAccountIDs.contains(result.account.id)
            guard canApplySignInResponse(signInRequest) else {
                await discard(result)
                return
            }
            await install(result)
            if isNewAccount && requestInitialMailboxSelection {
                pendingInitialMailboxSelectionAccountID = result.account.id
            }
            finishSignIn(signInRequest)
        } catch is CancellationError {
            guard canApplySignInResponse(signInRequest) else { return }
            finishSignIn(signInRequest)
        } catch GoogleOAuthFlowError.userCancelled, OutlookOAuthFlowError.userCancelled {
            // Dismissing the OAuth sheet is a cancellation, not a failure —
            // finish quietly instead of surfacing a danger-tone error banner.
            guard canApplySignInResponse(signInRequest) else { return }
            finishSignIn(signInRequest)
        } catch {
            guard canApplySignInResponse(signInRequest) else { return }
            canUseGoogleIMAPFallback = provider == .google
                && !useIMAPFallback
                && imapOAuthBrowserCoordinator != nil
                && isNativeGoogleFallbackEligible(error)
            canUseMicrosoftIMAPFallback = provider == .microsoft
                && !useIMAPFallback
                && imapOAuthBrowserCoordinator != nil
                && isNativeGoogleFallbackEligible(error)
            signInError = AppSessionPresentation.signInErrorMessage(for: error)
            finishSignIn(signInRequest)
        }
    }

    /// Retries a failed native Gmail sign-in explicitly through Google
    /// IMAP/XOAUTH2. This keeps admin-blocked or unavailable Gmail API access
    /// from silently changing the provider mode.
    public func signInWithGoogleIMAPFallback(
        requestInitialMailboxSelection: Bool = true
    ) async {
        guard canUseGoogleIMAPFallback else { return }
        await signInWithIMAPOAuthProvider(
            .google,
            requestInitialMailboxSelection: requestInitialMailboxSelection,
            useIMAPFallback: true
        )
    }

    /// Retries a failed native Microsoft 365 (Graph) sign-in explicitly through
    /// Microsoft IMAP/XOAUTH2 without silently changing provider mode.
    public func signInWithMicrosoftIMAPFallback(
        requestInitialMailboxSelection: Bool = true
    ) async {
        guard canUseMicrosoftIMAPFallback else { return }
        await signInWithIMAPOAuthProvider(
            .microsoft,
            requestInitialMailboxSelection: requestInitialMailboxSelection,
            useIMAPFallback: true
        )
    }

    /// Cancels the active interactive sign-in and ignores any result that
    /// arrives after the user has returned to the account chooser.
    public func cancelSignIn() {
        guard isSigningIn else { return }
        invalidateSignIn()
        signInError = nil
        canUseGoogleIMAPFallback = false
        canUseMicrosoftIMAPFallback = false
    }

    private func isNativeGoogleFallbackEligible(_ error: any Error) -> Bool {
        (error as? any IMAPFallbackEligibleError)?.isIMAPFallbackEligible == true
    }

    public func discoverIMAPSettings(
        forEmailAddress emailAddress: String
    ) async throws -> MailAccountDiscoveryResult {
        guard let imapAccountDiscoveryCoordinator else {
            throw MailAccountAutodiscoveryError.invalidEmailAddress
        }
        return try await imapAccountDiscoveryCoordinator(emailAddress)
    }

    public func validateIMAPAccountSetup(
        _ request: IMAPAccountSetupRequest
    ) async throws {
        guard let imapAccountValidationCoordinator else {
            throw MailBackendError.backendSpecific(
                message: IMAPAccountSetupPresentation.connectionTestUnavailableMessage
            )
        }
        try await imapAccountValidationCoordinator(request)
    }

    public func signInWithDemo() async {
        guard let demoLoginCoordinator else { return }
        guard !isSigningOut else { return }
        guard activeSignInRequest?.kind != .demo else { return }
        ContactsAccessPolicy.disableForDemoMailbox()
        invalidateRestore()
        let request = startSignInRequest(kind: .demo)
        isSigningIn = true
        signInError = nil
        canRetrySessionRestore = false

        do {
            let result = try await demoLoginCoordinator()
            guard canApplySignInResponse(request) else {
                await discard(result)
                restoreContactsAccessIfNoDemoMailboxRemains()
                return
            }
            await install(result)
            finishSignIn(request)
        } catch is CancellationError {
            guard canApplySignInResponse(request) else { return }
            restoreContactsAccessIfNoDemoMailboxRemains()
            finishSignIn(request)
        } catch {
            guard canApplySignInResponse(request) else { return }
            signInError = AppSessionPresentation.signInErrorMessage(for: error)
            restoreContactsAccessIfNoDemoMailboxRemains()
            finishSignIn(request)
        }
    }

    public func restoreCurrentAccount() async {
        guard backend == nil,
              !isSigningIn,
              !isRestoringSession,
              let restoreCoordinator
        else {
            return
        }
        // Claim synchronously before any await so a concurrent re-entry is
        // rejected by the guard above instead of starting a second restore.
        isRestoringSession = true

        guard let account = await accountStore.current else {
            canRetrySessionRestore = false
            isRestoringSession = false
            return
        }
        if account.backendIdentifier == BrevAccount.demoBackendIdentifier {
            await purgeStoredAccount(account)
            canRetrySessionRestore = false
            isRestoringSession = false
            return
        }
        guard !signingOutAccountIDs.contains(account.id) else {
            canRetrySessionRestore = false
            isRestoringSession = false
            return
        }

        let request = startRestoreRequest()
        // isRestoringSession was already claimed synchronously above.
        signInError = nil
        canRetrySessionRestore = false

        do {
            guard let result = try await restoreCoordinator(account) else {
                guard canApplyRestoreResponse(request) else { return }
                signInError = Self.incompleteStoredAccountMessage
                canRetrySessionRestore = true
                finishRestore(request)
                return
            }
            guard canApplyRestoreResponse(request) else {
                await discard(result)
                return
            }
            await install(result)
            finishRestore(request)
        } catch is CancellationError {
            guard canApplyRestoreResponse(request) else { return }
            // Restore is best-effort; a user cancellation is not an error.
            finishRestore(request)
        } catch {
            guard canApplyRestoreResponse(request) else { return }
            if Self.isAuthenticationRequired(error) {
                if shouldPurgeStoredAccountAfterAuthenticationFailure(account) {
                    await purgeStoredAccount(account)
                    canRetrySessionRestore = false
                } else {
                    canRetrySessionRestore = true
                    authFailedIMAPAccountEmail = account.emailAddress
                    authFailedAccountBackendIdentifier = account.backendIdentifier
                }
            } else {
                canRetrySessionRestore = true
            }
            signInError = AppSessionPresentation.restoreErrorMessage(for: error)
            finishRestore(request)
        }
    }

    /// Restores all stored accounts that are not yet connected.
    ///
    /// Unlike `restoreCurrentAccount()`, which only restores the account
    /// recorded as "current" in the account store, this method iterates
    /// every stored account and attempts a restore for each one. Failures
    /// for individual accounts are recorded in `accountRestoreErrors` so
    /// the UI can surface them without hiding a partially-working session.
    public func restoreAllAccounts() async {
        guard !isSigningIn, !isRestoringSession, restoreCoordinator != nil else { return }
        let startedAt = Date()
        defer {
            MailUIPerformanceDiagnostics.logStartupReady(
                surface: .sessionRestore,
                usableContent: !visibleBackends.isEmpty,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: startedAt)
            )
        }
        // Claim the restore synchronously, before any `await`. The guard above
        // reads `isRestoringSession`, but it was previously only set *after* the
        // two awaits below, so a second call arriving while this one was
        // suspended slipped through and ran a concurrent restore of the same
        // accounts (double `restoreCoordinator` calls). Setting it now closes
        // that window; reset on every early return.
        isRestoringSession = true

        let storedAccounts = await accountStore.accounts
        var toRestore: [BrevAccount] = []
        var restorableCount = 0
        for account in storedAccounts {
            if account.backendIdentifier == BrevAccount.demoBackendIdentifier {
                // Stale preview record (e.g. written by an older build or
                // left over from a demo-session removal) — purge instead
                // of surfacing a permanent restore error.
                await purgeStoredAccount(account)
            } else {
                restorableCount += 1
                if backends[account.id] == nil && !signingOutAccountIDs.contains(account.id) {
                    toRestore.append(account)
                }
            }
        }

        guard !toRestore.isEmpty else {
            if restorableCount == 0 { canRetrySessionRestore = false }
            isRestoringSession = false
            return
        }

        // Restore the previously-active account first so UI can present a usable
        // mailbox ASAP. Remaining accounts restore afterward with bounded
        // concurrency so multi-account startup does not scale fully serially.
        let previousCurrentID = await accountStore.current?.id
        var preferredAccount: BrevAccount?
        if let idx = toRestore.firstIndex(where: { $0.id == previousCurrentID }) {
            preferredAccount = toRestore.remove(at: idx)
        }

        let request = startRestoreRequest()
        signInError = nil
        canRetrySessionRestore = false

        if let preferredAccount {
            await restoreOneAccount(preferredAccount, request: request, preserveAsCurrent: true)
        }

        let remaining = toRestore
        let maxConcurrentSecondaryRestores = 2
        var nextIndex = 0
        while nextIndex < remaining.count {
            guard canApplyRestoreResponse(request) else { break }
            let end = min(nextIndex + maxConcurrentSecondaryRestores, remaining.count)
            let batch = Array(remaining[nextIndex ..< end])
            nextIndex = end
            await withTaskGroup(of: Void.self) { group in
                for account in batch {
                    group.addTask { @MainActor in
                        await self.restoreOneAccount(
                            account,
                            request: request,
                            preserveAsCurrent: false
                        )
                    }
                }
                await group.waitForAll()
            }
        }

        // Ensure the preferred account remains focused after secondary installs.
        if let previousCurrentID,
           let preferredBackend = backends[previousCurrentID],
           canApplyRestoreResponse(request) {
            backend = preferredBackend
            aiBackend = aiBackends[previousCurrentID]
            await accountStore.setCurrent(previousCurrentID)
        }

        finishRestore(request)
    }

    private func restoreOneAccount(
        _ account: BrevAccount,
        request: AppSessionRestoreRequest,
        preserveAsCurrent: Bool
    ) async {
        guard canApplyRestoreResponse(request) else { return }
        do {
            guard let restoreCoordinator else { return }
            guard let result = try await restoreCoordinator(account) else {
                let message = Self.incompleteStoredAccountMessage
                accountRestoreErrors[account.id] = message
                signInError = message
                canRetrySessionRestore = true
                return
            }
            guard canApplyRestoreResponse(request) else {
                await discard(result)
                return
            }
            await install(result, makeCurrent: preserveAsCurrent)
        } catch is CancellationError {
            return
        } catch {
            guard canApplyRestoreResponse(request) else { return }
            let message = AppSessionPresentation.restoreErrorMessage(for: error)
            if Self.isAuthenticationRequired(error) {
                if shouldPurgeStoredAccountAfterAuthenticationFailure(account) {
                    await purgeStoredAccount(account)
                } else {
                    authFailedIMAPAccountEmail = account.emailAddress
                    authFailedAccountBackendIdentifier = account.backendIdentifier
                    accountRestoreErrors[account.id] = message
                    canRetrySessionRestore = true
                }
            } else {
                accountRestoreErrors[account.id] = message
                canRetrySessionRestore = true
            }
            signInError = message
        }
    }

    /// Clears all per-account restore error messages.
    ///
    /// Call this when the user dismisses the account-error alert so it
    /// does not re-appear during the current session.
    public func clearAccountRestoreErrors() {
        accountRestoreErrors = [:]
    }

    private static let incompleteStoredAccountMessage = String(
        localized: "Saved account settings are incomplete. Add the account again or update it in Settings.",
        bundle: .module
    )

    private static func isAuthenticationRequired(_ error: any Error) -> Bool {
        if case MailBackendError.authenticationRequired = error {
            return true
        }
        if case IMAPClientError.authenticationFailed = error {
            return true
        }
        return false
    }

    private func shouldPurgeStoredAccountAfterAuthenticationFailure(_ account: BrevAccount) -> Bool {
        // Preserve IMAP/SMTP accounts when authentication fails so the user can
        // fix credentials and retry without losing configuration. Legacy/remote
        // OAuth accounts are not preserved here because they usually require a
        // fresh sign-in flow.
        account.backendIdentifier != BrevAccount.imapSMTPBackendIdentifier
            && account.backendIdentifier != BrevAccount.gmailAPIBackendIdentifier
            && account.backendIdentifier != BrevAccount.jmapBackendIdentifier
    }

    private func purgeStoredAccount(_ account: BrevAccount) async {
        await accountDataCleanup(account.id)
        await tokenStore.clearToken(for: account.id)
        await accountStore.remove(account.id)
        MailboxSourcePreferencesStorage.removeAccount(account.id)
        FolderVisibilityPreferencesStorage.removeAccount(account.id)
        FolderAliasPreferencesStorage.removeAccount(account.id)
        FolderAppearancePreferences.removeAccount(account.id)
        LocalMessageWorkflowStateStorage.removeAccount(account.id)
        SettingsPersistenceStore.standard.removeAccountScopedState(accountID: account.id)
        await spotlightIndexer.purgeAccount(accountID: account.id)
        await MailSearchExecution.sharedSemanticSearchIndex.clear(accountID: account.id)
        await mailboxToolRuntime?.clearSemanticIndex(accountID: account.id)
        await localMCPBroker?.clearSemanticIndex(accountID: account.id)
        await pendingMutationCleanup(account.id)
        await aiProviderAssignmentCleanup(account.id)
        #if os(macOS)
        await cleanupACPAndBrokerState(forRemovedAccountID: account.id)
        #endif
    }

    public func signOut() async {
        guard let account = backend?.account else {
            invalidateSignIn()
            invalidateRestore()
            signInError = nil
            canRetrySessionRestore = false
            aiBackends.removeAll()
            builtInAIBackends.removeAll()
            onDeviceThreadTriageStore.clearAll()
            return
        }
        await signOut(account: account)
    }

    public func signOut(account: BrevAccount) async {
        cancelSignInCodeArrival(accountID: account.id, removeConsent: false)
        backgroundIndexing.cancelAccount(account.id, clearProgress: false)
        await endAccountSession(
            account,
            shouldRunSignOutCoordinator: true,
            deleteLinkedSourceCache: false
        )
    }

    #if os(macOS)
    /// Starts or stops the user-private Unix domain socket server to match
    /// `AgentAccessSettings.isEnabled` (off by default, ADR-0095 §1), and
    /// revokes/invalidates external ACP sessions whenever consent changes.
    public func reconcileLocalMCPServer() {
        let settings = AgentAccessSettings.load(from: aiSettingsDefaults)
        let previous = lastObservedAgentAccessSettings
        lastObservedAgentAccessSettings = settings
        if settings.isEnabled {
            try? localMCPServer?.start()
        } else {
            localMCPServer?.stop()
        }
        if let previous, previous != settings {
            Task { @MainActor [weak self] in
                await self?.invalidateExternalAgentSessionsForConsentChange(
                    previous: previous,
                    current: settings
                )
            }
        }
    }

    /// Reconciles local MCP state and awaits ACP session/token invalidation immediately.
    func reconcileLocalMCPServerAndSessions() async {
        let settings = AgentAccessSettings.load(from: aiSettingsDefaults)
        let previous = lastObservedAgentAccessSettings
        lastObservedAgentAccessSettings = settings
        if settings.isEnabled {
            try? localMCPServer?.start()
        } else {
            localMCPServer?.stop()
        }
        if let previous, previous != settings {
            await invalidateExternalAgentSessionsForConsentChange(
                previous: previous,
                current: settings
            )
        }
    }

    private func invalidateExternalAgentSessionsForConsentChange(
        previous: AgentAccessSettings,
        current: AgentAccessSettings
    ) async {
        let globalPermissionsChanged =
            !current.isEnabled
                || previous.isEnabled != current.isEnabled
                || previous.allowCalendarAndTasksRead != current.allowCalendarAndTasksRead
                || previous.allowAgentMemoryRead != current.allowAgentMemoryRead
        if globalPermissionsChanged {
            await localMCPBroker?.revokeAllSessionScopes()
            await activeACPBackend?.invalidateAllSessions()
            return
        }
        let changedAccounts = previous.enabledAccountIDs.symmetricDifference(current.enabledAccountIDs)
        for accountID in changedAccounts {
            await localMCPBroker?.revokeSessionScopes(forAccountID: accountID)
            await activeACPBackend?.invalidateSessions(forAccountID: accountID)
        }
    }

    private func cleanupACPAndBrokerState(forRemovedAccountID accountID: String) async {
        var acpSettings = LocalACPAgentSettings.load(from: aiSettingsDefaults)
        if acpSettings.activeHarnessID != nil {
            let remaining = acpSettings.exclude(accountID: accountID, knownAccountIDs: backends.keys)
            acpSettings.save(to: aiSettingsDefaults)
            if !remaining, activeACPClient != nil || activeACPBackend != nil {
                await teardownActiveACPSession(clearPersistedSelection: true)
                return
            }
        }
        await activeACPBackend?.invalidateSessions(forAccountID: accountID)
        await localMCPBroker?.revokeSessionScopes(forAccountID: accountID)
    }

    /// Replaces the bridge host instance for isolated unit testing.
    func setACPBridgeHostForTesting(_ host: ACPBridgeHost) {
        acpBridgeHost = host
        acpBridgeHandlersRegistered = false
    }
    #endif

    /// Cancels in-flight sign-in code inspections and hides any visible panel
    /// for `accountID` (ADR-0088 §5, §11).
    public func cancelSignInCodeArrival(
        accountID: BrevAccount.ID,
        removeConsent: Bool = false
    ) {
        signInCodeArrivalController.cancel(accountID: accountID)
        if removeConsent {
            var consent = SignInCodeSettings.load(from: .standard)
            consent.removeAccountOverride(accountID: accountID, from: .standard)
            #if os(macOS)
            signInCodeSubscriptionTasks.removeValue(forKey: accountID)?.task.cancel()
            #endif
        } else {
            #if os(macOS)
            syncSignInCodeArrivalSubscriptions()
            #endif
        }
    }

    #if os(macOS)
    /// Records mailbox window lifecycle transitions so session-owned sign-in
    /// arrival subscriptions run ONLY when no mailbox window owns the single
    /// per-account event stream (preventing competing IMAP IDLE workers) AND
    /// only for accounts that have both `.trustedSignInAssessment`, explicit
    /// sign-in consent, and `backgroundMailEnabled` (#239, ADR-0088, ADR-0075).
    public func mailboxWindowDidOpen() {
        openMailboxWindowCount += 1
        mcpApprovalCoordinator.canDisplayUI = openMailboxWindowCount > 0
        syncSignInCodeArrivalSubscriptions()
    }

    public func mailboxWindowDidClose() {
        openMailboxWindowCount = max(0, openMailboxWindowCount - 1)
        mcpApprovalCoordinator.canDisplayUI = openMailboxWindowCount > 0
        syncSignInCodeArrivalSubscriptions()
    }

    public func syncSignInCodeArrivalSubscriptions() {
        syncSignInCodeArrivalSubscriptions(
            notificationSettings: NotificationSettings.load(),
            signInCodeSettings: SignInCodeSettings.load(from: .standard)
        )
    }

    func syncSignInCodeArrivalSubscriptions(
        notificationSettings: NotificationSettings,
        signInCodeSettings: SignInCodeSettings
    ) {
        if signInCodeSettingsObserver == nil {
            signInCodeSettingsObserver = notificationCenter.addObserver(
                forName: .brevNotificationSettingsDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncSignInCodeArrivalSubscriptions()
                }
            }
        }
        guard !isSystemAsleep,
              openMailboxWindowCount == 0,
              notificationSettings.backgroundMailEnabled else {
            for (_, entry) in signInCodeSubscriptionTasks {
                entry.task.cancel()
            }
            signInCodeSubscriptionTasks.removeAll()
            return
        }
        let eligible = visibleBackends.filter { backend in
            guard backend.extendedCapabilities.contains(.trustedSignInAssessment) else { return false }
            let override = signInCodeSettings.accountOverride(for: backend.account.id)
            return override.codesEnabled || override.linksEnabled
        }
        let activeByID = Dictionary(
            uniqueKeysWithValues: eligible.map { ($0.account.id, ObjectIdentifier($0)) }
        )
        for (id, entry) in signInCodeSubscriptionTasks where activeByID[id] != entry.identity {
            entry.task.cancel()
            signInCodeSubscriptionTasks.removeValue(forKey: id)
        }
        for backend in eligible {
            let accountID = backend.account.id
            let identity = ObjectIdentifier(backend)
            if signInCodeSubscriptionTasks[accountID]?.identity == identity {
                continue
            }
            let task = Task { @MainActor [weak self] in
                if let assessor = backend as? any SignInTrustAssessing {
                    await assessor.focusInboxForBackgroundSubscription()
                }
                for await event in backend.subscribeToChanges() {
                    guard !Task.isCancelled, let self else { break }
                    if case .messagesAdded = event {
                        signInCodeArrivalController.handle(event, from: backend)
                    }
                }
            }
            signInCodeSubscriptionTasks[accountID] = (identity: identity, task: task)
        }
    }
    #endif

    /// Removes the account and every PIM source linked to it (ADR-0072).
    ///
    /// Linked sources are never silently orphaned: they are removed with
    /// the account. `deleteLinkedSourceCache` carries the user's explicit
    /// cache choice from the removal dialog — kept caches stay readable
    /// but disconnected, deleted caches are wiped. Unsent source drafts
    /// always die with the source; provider data is never touched.
    public func removeAccount(
        _ account: BrevAccount,
        deleteLinkedSourceCache: Bool = false
    ) async {
        cancelSignInCodeArrival(accountID: account.id, removeConsent: true)
        backgroundIndexing.cancelAccount(account.id, clearProgress: true)
        await endAccountSession(
            account,
            shouldRunSignOutCoordinator: true,
            deleteLinkedSourceCache: deleteLinkedSourceCache
        )
    }

    /// PIM sources linked to a mail account (ADR-0072). The account-removal
    /// dialog lists these so they are removed with an explicit cache choice
    /// instead of silently orphaned.
    public func linkedPIMSources(for accountID: BrevAccount.ID) async -> [PIMSource] {
        guard let pimSourceCoordinator else { return [] }
        return await (try? pimSourceCoordinator.linkedSources(accountID: accountID)) ?? []
    }

    /// Enables a PIM feature on a Google mail account (ADR-0072).
    ///
    /// Runs the injected fresh-authorization coordinator first — it asks for
    /// the union of the account's grant and the feature's scopes, validates
    /// identity and granted scopes, and only then swaps the credential. A
    /// cancelled, mismatched, or partial authorization throws before any
    /// source record exists and never touches the working mail credential.
    /// Enablement is idempotent per account and kind.
    @discardableResult
    public func enableGooglePIMFeature(
        accountID: BrevAccount.ID,
        kind: PIMSourceKind,
        allowEditing: Bool
    ) async throws -> PIMSource {
        guard let pimSourceCoordinator else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "PIM sources are unavailable in this session.", bundle: .module)
            )
        }
        if let existing = try await pimSourceCoordinator.googleSource(
            accountID: accountID,
            kind: kind
        ) {
            return existing
        }
        guard let googlePIMEnablementCoordinator else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "Google PIM authorization is unavailable in this session.", bundle: .module)
            )
        }
        try await googlePIMEnablementCoordinator(accountID, kind, allowEditing)
        try Task.checkCancellation()
        let storedEmailAddress = await accountStore.accounts.first { $0.id == accountID }?.emailAddress
        let displayName = backends[accountID]?.account.emailAddress
            ?? storedEmailAddress
            ?? accountID
        return try await pimSourceCoordinator.connectGoogleSource(
            kind: kind,
            accountID: accountID,
            displayName: displayName,
            syncEnabled: true,
            writeEnabled: allowEditing
        )
    }

    /// Shared by Settings and the in-place Edit prompt on all three detail panes.
    var pimEditingAccess: PIMEditingAccess? {
        guard let pimSourceCoordinator else { return nil }
        return PIMEditingAccess(coordinator: pimSourceCoordinator, authorizeGoogle: googlePIMEnablementCoordinator)
    }

    /// Grants editing on an already-connected Google PIM source (#7).
    ///
    /// Re-authorizes the account with the write scopes for the feature
    /// added to the union the connector already holds, then flips the
    /// source capability to include .write. A declined, mismatched, or
    /// partial authorization throws before the capability changes — the
    /// source stays read-only and the mail grant is untouched.
    @discardableResult
    public func enableGooglePIMWriteFeature(
        accountID: BrevAccount.ID,
        kind: PIMSourceKind
    ) async throws -> PIMSource {
        guard let access = pimEditingAccess,
              let source = try await access.coordinator.googleSource(accountID: accountID, kind: kind) else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "Connect the source before enabling editing.", bundle: .module)
            )
        }
        return try await access.enable(source)
    }

    /// Grants an additional account permission after the user confirmed the
    /// prompt that `AccountPermissionRequiredError` triggered.
    ///
    /// Runs the provider's incremental-consent flow, which swaps the stored
    /// token and scopes; the live backend reads both per request, so the
    /// caller can retry the action right after this returns.
    public func grantAccountPermission(
        accountID: BrevAccount.ID,
        kind: AccountPermissionRequiredError.Kind
    ) async throws {
        switch kind {
        case .mailSettings:
            guard let googleMailSettingsEnablementCoordinator else {
                throw MailBackendError.backendSpecific(
                    message: String(localized: "Mail settings authorization is unavailable in this session.", bundle: .module)
                )
            }
            try await googleMailSettingsEnablementCoordinator(accountID)
        }
    }

    /// Re-authorizes an already-connected Google PIM source (#7).
    ///
    /// Unlike `enableGooglePIMFeature` — which returns the existing
    /// source without touching OAuth — this always runs the
    /// authorization flow: reconnect is exactly the moment the grant
    /// must be re-obtained. The requested scope union preserves the
    /// source's current write grant so reconnect never downgrades
    /// editing to read-only.
    @discardableResult
    public func reauthorizeGooglePIMSource(
        accountID: BrevAccount.ID,
        kind: PIMSourceKind
    ) async throws -> PIMSource {
        guard let pimSourceCoordinator else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "PIM sources are unavailable in this session.", bundle: .module)
            )
        }
        guard let source = try await pimSourceCoordinator.googleSource(
            accountID: accountID,
            kind: kind
        ) else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "Connect the source before re-authorizing it.", bundle: .module)
            )
        }
        guard let googlePIMEnablementCoordinator else {
            throw MailBackendError.backendSpecific(
                message: String(localized: "Google PIM authorization is unavailable in this session.", bundle: .module)
            )
        }
        try await googlePIMEnablementCoordinator(
            accountID, kind, source.enabledCapabilities.contains(.write)
        )
        return source
    }

    /// How the host completes re-authentication for a rejected credential.
    public enum ReauthenticationRecovery: Equatable, Sendable {
        /// Google sign-in was started for a native Gmail account; the host
        /// presents no credential sheet.
        case googleSignInStarted
        /// Microsoft sign-in was started for a native Microsoft Graph account;
        /// the host presents no credential sheet.
        case microsoftSignInStarted
        /// The host presents the IMAP/password setup sheet.
        case credentialsRequired
    }

    /// Signals that the account needs to re-authenticate without
    /// disconnecting or removing it.
    ///
    /// Native Gmail API and Microsoft Graph accounts start OAuth sign-in
    /// because a password cannot repair their OAuth grant; every other account
    /// is recorded in `authFailedIMAPAccountEmail` for the caller's "Update
    /// password" sheet.
    /// - Returns: the repair surface the caller must present.
    @discardableResult
    public func reauthenticate(account: BrevAccount) -> ReauthenticationRecovery {
        authFailedIMAPAccountEmail = account.emailAddress
        authFailedAccountBackendIdentifier = account.backendIdentifier
        if canStartGoogleReauthentication {
            Task { await signInWithIMAPOAuthProvider(.google) }
            return .googleSignInStarted
        }
        if canStartMicrosoftReauthentication {
            Task { await signInWithIMAPOAuthProvider(.microsoft) }
            return .microsoftSignInStarted
        }
        return .credentialsRequired
    }

    /// Removes every PIM source linked to a removed mail account. Removal is
    /// local-only and best-effort: a source that fails stays listed in
    /// Settings → Calendar & Contacts for explicit removal. Linked Google
    /// sources carry no credential of their own, so the shared mail grant is
    /// never touched here — the account token teardown above handles it.
    private func removeLinkedPIMSources(
        for accountID: BrevAccount.ID,
        deleteCachedContent: Bool
    ) async {
        guard let pimSourceCoordinator else { return }
        let linked = await (try? pimSourceCoordinator.linkedSources(accountID: accountID)) ?? []
        for source in linked {
            try? await pimSourceCoordinator.removeSource(
                id: source.id,
                deleteCachedContent: deleteCachedContent
            )
        }
    }

    private func endAccountSession(
        _ account: BrevAccount,
        shouldRunSignOutCoordinator: Bool,
        deleteLinkedSourceCache: Bool
    ) async {
        guard signingOutAccountIDs.insert(account.id).inserted else { return }
        defer { signingOutAccountIDs.remove(account.id) }
        invalidateSignIn()
        invalidateRestore()
        signInError = nil
        canRetrySessionRestore = false
        accountRestoreErrors[account.id] = nil
        let shouldRestoreNextAccount = backend?.account.id == account.id
        if let existing = backends.removeValue(forKey: account.id) {
            await existing.disconnect()
        }
        aiBackends[account.id] = nil
        builtInAIBackends[account.id] = nil
        onDeviceThreadTriageStore.clearAll()
        if backend?.account.id == account.id {
            backend = nil
            aiBackend = nil
        }
        finishInitialMailboxSelection(for: account.id)
        finishSourceSetup(for: account.id)
        if shouldRunSignOutCoordinator {
            do {
                try await signOutCoordinator(account)
            } catch {
                // Keep the account record and provider credentials so the user
                // can retry cleanup. The backend is disconnected above, but
                // removal is not reported as successful until provider-owned
                // local data has been deleted.
                signInError = AppSessionPresentation.restoreErrorMessage(for: error)
                canRetrySessionRestore = true
                accountRestoreErrors[account.id] = signInError
                restoreContactsAccessIfNoDemoMailboxRemains()
                return
            }
        }
        await accountDataCleanup(account.id)
        await tokenStore.clearToken(for: account.id)
        await accountStore.remove(account.id)
        MailboxSourcePreferencesStorage.removeAccount(account.id)
        FolderVisibilityPreferencesStorage.removeAccount(account.id)
        FolderAliasPreferencesStorage.removeAccount(account.id)
        FolderAppearancePreferences.removeAccount(account.id)
        LocalMessageWorkflowStateStorage.removeAccount(account.id)
        SettingsPersistenceStore.standard.removeAccountScopedState(accountID: account.id)
        await spotlightIndexer.purgeAccount(accountID: account.id)
        await MailSearchExecution.sharedSemanticSearchIndex.clear(accountID: account.id)
        await mailboxToolRuntime?.clearSemanticIndex(accountID: account.id)
        await localMCPBroker?.clearSemanticIndex(accountID: account.id)
        await pendingMutationCleanup(account.id)
        await aiProviderAssignmentCleanup(account.id)
        #if os(macOS)
        await cleanupACPAndBrokerState(forRemovedAccountID: account.id)
        #endif
        await removeLinkedPIMSources(
            for: account.id,
            deleteCachedContent: deleteLinkedSourceCache
        )
        if shouldRestoreNextAccount {
            if let next = visibleBackends.first {
                backend = next
                aiBackend = aiBackends[next.account.id]
                await accountStore.setCurrent(next.account.id)
            } else if await accountStore.current != nil {
                await restoreCurrentAccount()
            }
        }
        restoreContactsAccessIfNoDemoMailboxRemains()
    }

    /// Flushes every connected backend's deferred local-cache writes. Called
    /// before process suspension or termination so debounced disk writes are
    /// not lost when the app goes away without a `disconnect()`.
    public func flushLocalCaches() async {
        for backend in backends.values {
            await backend.flushLocalCaches()
        }
    }

    public func finishInitialMailboxSelection(for accountID: BrevAccount.ID) {
        guard pendingInitialMailboxSelectionAccountID == accountID else { return }
        pendingInitialMailboxSelectionAccountID = nil
        guard let account = backends[accountID]?.account else { return }
        pendingSourceSetup = AccountSourceSetup(
            session: self,
            account: account,
            canAuthorizeGoogle: googlePIMEnablementCoordinator != nil
        )
    }

    /// Finishes or skips source setup without changing any source preferences.
    public func finishSourceSetup(for accountID: BrevAccount.ID) {
        guard pendingSourceSetupAccountID == accountID else { return }
        pendingSourceSetup = nil
    }

    private func install(_ result: LoginResult, makeCurrent: Bool = true) async {
        if let existing = backends[result.account.id],
           (existing as AnyObject) !== (result.backend as AnyObject) {
            await existing.disconnect()
        }
        // Demo/preview accounts are session-scoped: nothing can restore a
        // "demo" record on the next launch, and persisting one surfaces a
        // permanent restore error + "settings are incomplete" banner.
        if result.account.backendIdentifier != BrevAccount.demoBackendIdentifier {
            await accountStore.add(result.account)
        }
        backends[result.account.id] = result.backend
        #if os(macOS)
        syncBackgroundPanelSubscriptions()
        #endif
        if let aiBackend = result.aiBackend {
            builtInAIBackends[result.account.id] = aiBackend
        } else {
            builtInAIBackends[result.account.id] = nil
        }
        await reloadConfiguredAIBackends()
        if makeCurrent {
            await accountStore.setCurrent(result.account.id)
            backend = result.backend
            aiBackend = aiBackends[result.account.id]
        } else if backend == nil {
            await accountStore.setCurrent(result.account.id)
            backend = result.backend
            aiBackend = aiBackends[result.account.id]
        }
        canRetrySessionRestore = false
        accountRestoreErrors[result.account.id] = nil
        if authFailedIMAPAccountEmail == result.account.emailAddress {
            authFailedIMAPAccountEmail = nil
            authFailedAccountBackendIdentifier = nil
        }
        injectCardDAVContactSync(result.backend)
        #if os(macOS)
        syncSignInCodeArrivalSubscriptions()
        #endif
    }

    private func restoreContactsAccessIfNoDemoMailboxRemains() {
        guard !backends.values.contains(where: { $0.account.backendIdentifier == "demo" }) else {
            return
        }
        ContactsAccessPolicy.restoreAfterDemoMailbox()
    }

    private func injectCardDAVContactSync(_ backend: any MailBackend) {
        // #10: the shared PIM contact cache is the primary autocomplete
        // source for every backend; the legacy CardDAV REPORT lookup
        // stays as the fallback for sessions whose PIM sources are not
        // synced yet.
        let syncable = backend as? (any CardDAVContactSyncSupporting)
        var fallback: (any ContactLookupProviding)?
        if let syncable,
           let carddavConfig = CalDAVDiscovery
           .discover(for: syncable.emailAddressForCardDAV).carddav,
           let token = syncable.bearerTokenForCardDAV {
            let coordinator = ContactsSyncCoordinator()
            fallback = CardDAVContactLookupAdapter(coordinator: coordinator)
            cardDAVContactSyncStarter(coordinator, carddavConfig, token)
        }
        let provider: (any ContactLookupProviding)?
        if let pimCoordinator = pimSourceCoordinator,
           let pimContacts = pimContactSyncService {
            provider = PIMContactLookupAdapter(
                coordinator: pimCoordinator,
                syncService: pimContacts,
                fallback: fallback
            )
        } else {
            provider = fallback
        }
        guard let provider else { return }
        // CardDAV-capable backends document the setter on that
        // protocol; calling through it keeps the witness on the
        // concrete backend when MailBackend conformance is inherited
        // without an override.
        if let syncable {
            syncable.setContactLookupProvider(provider)
        } else {
            backend.setContactLookupProvider(provider)
        }
    }

    private func storedAccountIDs() async -> Set<BrevAccount.ID> {
        await Set(accountStore.accounts.map(\.id))
    }

    private func discard(_ result: LoginResult) async {
        if backends.values.contains(where: { ($0 as AnyObject) === (result.backend as AnyObject) }) {
            return
        }
        await result.backend.disconnect()
    }

    private func startSignInRequest(
        kind: AppSessionSignInRequest.Kind
    ) -> AppSessionSignInRequest {
        nextSignInRequestID += 1
        let request = AppSessionSignInRequest(
            id: nextSignInRequestID,
            kind: kind
        )
        activeSignInRequest = request
        return request
    }

    private func canApplySignInResponse(_ request: AppSessionSignInRequest) -> Bool {
        AppSessionSignInResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeSignInRequest
        )
    }

    private func invalidateSignIn() {
        activeSignInRequest = nil
        isSigningIn = false
    }

    private func finishSignIn(_ request: AppSessionSignInRequest) {
        guard activeSignInRequest == request else { return }
        activeSignInRequest = nil
        isSigningIn = false
    }

    private func startRestoreRequest() -> AppSessionRestoreRequest {
        nextRestoreRequestID += 1
        let request = AppSessionRestoreRequest(id: nextRestoreRequestID)
        activeRestoreRequest = request
        return request
    }

    private func canApplyRestoreResponse(_ request: AppSessionRestoreRequest) -> Bool {
        AppSessionRestoreResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeRestoreRequest
        )
    }

    private func invalidateRestore() {
        activeRestoreRequest = nil
        isRestoringSession = false
    }

    private func finishRestore(_ request: AppSessionRestoreRequest) {
        guard activeRestoreRequest == request else { return }
        activeRestoreRequest = nil
        isRestoringSession = false
    }
}
