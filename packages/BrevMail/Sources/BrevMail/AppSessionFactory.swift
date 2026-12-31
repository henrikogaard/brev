/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the following conditions:

 The above copyright notice and this permission notice shall be included in all
 copies or substantial portions of the Software.

 THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 SOFTWARE.
 */

import AuthenticationServices
import BrevAI
import BrevBackend
import BrevCalendar
import BrevJMAP
import BrevSettings
import Foundation

/// Errors raised when app-factory wiring cannot safely remove a provider account.
public enum AppSessionFactoryError: Error, Sendable, Equatable, LocalizedError {
    /// Native Gmail cleanup is unavailable, so account state must be retained.
    case missingGoogleOAuthRemovalCoordinator
    /// Native Microsoft Graph cleanup is unavailable, so account state must be retained.
    case missingMicrosoftOAuthRemovalCoordinator

    /// Safe user-facing error text.
    public var errorDescription: String? {
        String(localized: "Brev couldn't remove this account. Restart Brev and try again.", bundle: .module)
    }
}

/// Builds the app-level session shared by the macOS and iOS targets.
@MainActor
private final class PersistentMockBackendRegistry {
    private var backends: [BrevAccount.ID: MockBackend] = [:]

    func make(_ factory: @MainActor () -> any MailBackend) -> any MailBackend {
        let backend = factory()
        if let mock = backend as? MockBackend {
            backends[mock.account.id] = mock
        }
        return backend
    }

    func login(_ factory: @MainActor () -> any MailBackend) async throws -> AppSession.LoginResult {
        let backend = factory()
        do {
            try await backend.connect()
        } catch {
            await backend.disconnect()
            throw error
        }
        if let mock = backend as? MockBackend {
            backends[mock.account.id] = mock
        }
        return AppSession.LoginResult(backend: backend, account: backend.account)
    }

    func purge(accountID: BrevAccount.ID) async throws -> Bool {
        guard let backend = backends[accountID] else { return false }
        try await backend.purgePersistentState()
        backends[accountID] = nil
        return true
    }
}

public enum AppSessionFactory {
    /// Platform-owned values needed to finish the shared session bootstrap.
    public struct Configuration {
        public let applicationSupportURL: URL
        public let oauthPresentationAnchor: @MainActor () throws -> ASPresentationAnchor
        public let localSearchIndex: IMAPAccountConnector.LocalSearchIndexFactory?
        public let isDemoModeRequested: @MainActor () -> Bool
        public let makeDemoBackend: @MainActor () -> any MailBackend
        /// Optional provider connector for native Google API accounts. When
        /// absent, Google OAuth continues through the IMAP/SMTP fallback.
        public let googleOAuthAccountProvisioningCoordinator:
            AppSession.GoogleOAuthAccountProvisioningCoordinator?
        /// Restores a native Google backend for a stored Gmail API account.
        public let googleOAuthRestoreCoordinator:
            (@MainActor (BrevAccount) async throws -> AppSession.LoginResult?)?
        /// Clears native Google account state during sign-out/removal.
        public let googleOAuthRemovalCoordinator:
            (@MainActor (BrevAccount.ID) async throws -> Void)?
        /// Enables a PIM feature on a Google account through fresh
        /// authorization (ADR-0072). Absent, Google enablement is
        /// unavailable and the settings row stays inert.
        public let googlePIMEnablementCoordinator:
            AppSession.GooglePIMEnablementCoordinator?
        /// Resolves a Google access token for a linked account so PIM
        /// collection discovery can ride the shared grant (ADR-0072).
        /// Absent, Google collection refresh reports unavailable.
        public let googlePIMAccessTokenProvider:
            (@Sendable (BrevAccount.ID) async throws -> String)?
        /// Authorizes and installs the `drive.file` grant on a
        /// Google account for the attachment feature (#14). Absent,
        /// Drive actions stay inert.
        public let googleDriveEnablementCoordinator:
            ((BrevAccount.ID) async throws -> Void)?
        /// Authorizes and installs the Gmail `gmail.settings.basic` grant on a
        /// Google account when the user confirms the prompt for auto-reply,
        /// server rules or Block Sender. Absent, those writes stay unavailable.
        public let googleMailSettingsEnablementCoordinator:
            (@MainActor (BrevAccount.ID) async throws -> Void)?
        /// Reads the stored Google grant for scope checks (#14).
        /// Absent, the Drive feature is unavailable.
        public let googleDriveConfigurationProvider:
            (@Sendable (BrevAccount.ID) async -> GoogleOAuthAccountConfiguration?)?
        /// The Picker developer key and app ID Tuist injects from the
        /// build environment; empty when unconfigured.
        public let googleDrivePickerDeveloperKey: String
        public let googleDrivePickerAppID: String
        /// Creates the durable local-mail backend (ADR-0077). Defaults to a
        /// Maildir store under `applicationSupportURL/LocalFolders`; tests can
        /// inject a temporary root.
        public let localBackendFactory: (@Sendable () -> LocalMailBackend)?
        /// Optional override for provisioning a native JMAP account. When nil,
        /// `AppSessionFactory` uses `JMAPAccountConnector.standard(...)`.
        public let jmapAccountSetupCoordinator: AppSession.JMAPAccountSetupCoordinator?
        /// Optional override for restoring stored native JMAP accounts.
        public let jmapRestoreCoordinator:
            (@MainActor (BrevAccount) async throws -> AppSession.LoginResult?)?
        /// Optional override for removing stored native JMAP accounts.
        public let jmapRemovalCoordinator:
            (@MainActor (BrevAccount.ID) async throws -> Void)?
        /// Optional provider connector for native Microsoft 365 (Graph) accounts. When
        /// absent, Microsoft OAuth continues through the IMAP/SMTP fallback.
        public let microsoftOAuthAccountProvisioningCoordinator:
            AppSession.MicrosoftOAuthAccountProvisioningCoordinator?
        /// Restores a native Microsoft Graph backend for a stored Microsoft 365 account.
        public let microsoftOAuthRestoreCoordinator:
            (@MainActor (BrevAccount) async throws -> AppSession.LoginResult?)?
        /// Clears native Microsoft Graph account state during sign-out/removal.
        public let microsoftOAuthRemovalCoordinator:
            (@MainActor (BrevAccount.ID) async throws -> Void)?
        /// Delegated Microsoft Graph OAuth scopes injected by the app target.
        public let microsoftOAuthScopes: [String]?

        /// Creates the platform dependencies for the shared session factory.
        ///
        /// - Parameters:
        ///   - applicationSupportURL: The app-specific support directory.
        ///   - oauthPresentationAnchor: Resolves the active platform window for OAuth.
        ///   - localSearchIndex: Creates the optional app-owned local search index.
        ///   - isDemoModeRequested: Reports whether developer demo mode is enabled.
        ///   - makeDemoBackend: Creates a fresh demo backend for sign-in affordances.
        ///   - googleOAuthAccountProvisioningCoordinator: Provisions a verified
        ///     Google OAuth result through a native provider backend when one is
        ///     available.
        ///   - googleOAuthRestoreCoordinator: Restores stored Gmail API accounts.
        ///   - googleOAuthRemovalCoordinator: Removes stored Gmail API account state.
        ///   - googlePIMEnablementCoordinator: Authorizes and installs a PIM
        ///     feature grant on a Google account (ADR-0072).
        ///   - googlePIMAccessTokenProvider: Resolves the account's Google
        ///     access token for PIM collection discovery.
        public init(
            applicationSupportURL: URL,
            oauthPresentationAnchor: @escaping @MainActor () throws -> ASPresentationAnchor,
            localSearchIndex: IMAPAccountConnector.LocalSearchIndexFactory? = nil,
            isDemoModeRequested: @escaping @MainActor () -> Bool = {
                #if DEBUG
                DeveloperSettings.isDemoModeRequested(isDeveloperBuild: true)
                #else
                false
                #endif
            },
            makeDemoBackend: @escaping @MainActor () -> any MailBackend = { MockBackend() },
            googleOAuthAccountProvisioningCoordinator:
            AppSession.GoogleOAuthAccountProvisioningCoordinator? = nil,
            googleOAuthRestoreCoordinator:
            (@MainActor (BrevAccount) async throws -> AppSession.LoginResult?)? = nil,
            googleOAuthRemovalCoordinator:
            (@MainActor (BrevAccount.ID) async throws -> Void)? = nil,
            googlePIMEnablementCoordinator:
            AppSession.GooglePIMEnablementCoordinator? = nil,
            googlePIMAccessTokenProvider:
            (@Sendable (BrevAccount.ID) async throws -> String)? = nil,
            googleDriveEnablementCoordinator:
            ((BrevAccount.ID) async throws -> Void)? = nil,
            googleMailSettingsEnablementCoordinator:
            (@MainActor (BrevAccount.ID) async throws -> Void)? = nil,
            googleDriveConfigurationProvider:
            (@Sendable (BrevAccount.ID) async -> GoogleOAuthAccountConfiguration?)? = nil,
            googleDrivePickerDeveloperKey: String = "",
            googleDrivePickerAppID: String = "",
            localBackendFactory: (@Sendable () -> LocalMailBackend)? = nil,
            jmapAccountSetupCoordinator: AppSession.JMAPAccountSetupCoordinator? = nil,
            jmapRestoreCoordinator:
            (@MainActor (BrevAccount) async throws -> AppSession.LoginResult?)? = nil,
            jmapRemovalCoordinator:
            (@MainActor (BrevAccount.ID) async throws -> Void)? = nil,
            microsoftOAuthAccountProvisioningCoordinator:
            AppSession.MicrosoftOAuthAccountProvisioningCoordinator? = nil,
            microsoftOAuthRestoreCoordinator:
            (@MainActor (BrevAccount) async throws -> AppSession.LoginResult?)? = nil,
            microsoftOAuthRemovalCoordinator:
            (@MainActor (BrevAccount.ID) async throws -> Void)? = nil,
            microsoftOAuthScopes: [String]? = nil
        ) {
            self.applicationSupportURL = applicationSupportURL
            self.oauthPresentationAnchor = oauthPresentationAnchor
            self.localSearchIndex = localSearchIndex
            self.isDemoModeRequested = isDemoModeRequested
            self.makeDemoBackend = makeDemoBackend
            self.googleOAuthAccountProvisioningCoordinator =
                googleOAuthAccountProvisioningCoordinator
            self.googleOAuthRestoreCoordinator = googleOAuthRestoreCoordinator
            self.googleOAuthRemovalCoordinator = googleOAuthRemovalCoordinator
            self.googlePIMEnablementCoordinator = googlePIMEnablementCoordinator
            self.googlePIMAccessTokenProvider = googlePIMAccessTokenProvider
            self.googleDriveEnablementCoordinator = googleDriveEnablementCoordinator
            self.googleMailSettingsEnablementCoordinator = googleMailSettingsEnablementCoordinator
            self.googleDriveConfigurationProvider = googleDriveConfigurationProvider
            self.googleDrivePickerDeveloperKey = googleDrivePickerDeveloperKey
            self.googleDrivePickerAppID = googleDrivePickerAppID
            self.localBackendFactory = localBackendFactory
            self.jmapAccountSetupCoordinator = jmapAccountSetupCoordinator
            self.jmapRestoreCoordinator = jmapRestoreCoordinator
            self.jmapRemovalCoordinator = jmapRemovalCoordinator
            self.microsoftOAuthAccountProvisioningCoordinator =
                microsoftOAuthAccountProvisioningCoordinator
            self.microsoftOAuthRestoreCoordinator = microsoftOAuthRestoreCoordinator
            self.microsoftOAuthRemovalCoordinator = microsoftOAuthRemovalCoordinator
            self.microsoftOAuthScopes = microsoftOAuthScopes
        }
    }

    #if DEBUG
    // Demo sessions may preview settings without DNS, autoconfig or a live mail provider.
    @MainActor
    private static let offlineDiscovery: AppSession.IMAPAccountDiscoveryCoordinator = { emailAddress in
        MailAccountAutodiscovery.profile(forEmailAddress: emailAddress)
            ?? MailAccountAutodiscovery.manualFallback(forEmailAddress: emailAddress)
    }

    /// Creates synthetic mail without production credentials, stores or provider coordinators.
    /// - Parameters:
    ///   - themeDefaults: Isolated defaults suite for test-only appearance settings.
    ///   - mockPersistenceDirectory: Optional app-owned directory for isolated scheduled-send fixtures.
    @MainActor
    public static func makeIsolatedMock(
        themeDefaults: UserDefaults = .standard,
        mockPersistenceDirectory: URL? = nil
    ) -> AppSession {
        let registry = PersistentMockBackendRegistry()
        let makeMock: @MainActor () -> any MailBackend = {
            let extraCount = MockBackend.configuredExtraMessageCount
            let seeded = MockBackend.highVolumeSeed(
                extraCount: extraCount,
                baseFolders: MockBackend.previewFolders,
                baseMessages: MockBackend.previewMessages,
                accountEmail: BrevAccount.preview.emailAddress
            )
            return MockBackend(
                capabilities: .full.union(.smtpOAuth),
                folders: seeded.folders,
                messagesByFolder: seeded.messagesByFolder,
                persistenceDirectory: mockPersistenceDirectory
            )
        }
        let mock = registry.make(makeMock)
        let secrets = IsolatedMockSecretStore()
        return AppSession(
            backend: mock,
            accountStore: InMemoryAccountStore(accounts: [mock.account], current: mock.account),
            tokenStore: secrets,
            themeDefaults: themeDefaults,
            loginCoordinator: { try await registry.login(makeMock) },
            googleOAuthIsConfigured: false,
            imapAccountDiscoveryCoordinator: offlineDiscovery,
            demoLoginCoordinator: { try await registry.login(makeMock) },
            signOutCoordinator: { account in _ = try await registry.purge(accountID: account.id) },
            aiProviderAssignmentCleanup: { _ in },
            aiProviderBackendResolver: AIProviderBackendResolver(defaults: themeDefaults, secretStore: secrets),
            agentMemoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        )
    }
    #endif

    /// Creates a session with persistent account, credential, cache, and sync wiring.
    @MainActor
    public static func makeDefault(configuration: Configuration) -> AppSession {
        // ADR-0072: one serial owner for every PIM source. Records live in
        // Application Support/Brev, credentials only as Keychain references.
        let pimBrevDirectory = configuration.applicationSupportURL
            .appendingPathComponent("Brev", isDirectory: true)
        let pimLocalDataStore = FilePIMSourceLocalDataStore(
            rootURL: pimBrevDirectory.appendingPathComponent("PIMSources", isDirectory: true)
        )
        #if DEBUG
        // Demo mode keeps DAV credentials in memory — stub DAV sources
        // must never prompt for the real login Keychain.
        let davCredentials: any CalDAVCredentialStore = configuration.isDemoModeRequested()
            ? InMemoryCalDAVCredentialStore()
            : CalDAVKeychainCredentialStore()
        #else
        let davCredentials: any CalDAVCredentialStore = CalDAVKeychainCredentialStore()
        #endif
        let pimOfflineWriteQueue = PIMOfflineWriteQueue(
            localDataStore: pimLocalDataStore
        )
        let pimSourceCoordinator = PIMSourceCoordinator(
            store: JSONPIMSourceStore(
                fileURL: pimBrevDirectory.appendingPathComponent("pim-sources.json")
            ),
            credentials: davCredentials,
            localData: pimLocalDataStore,
            offlineWriteQueue: pimOfflineWriteQueue
        )
        // The JSON stores cache reads in memory per instance, so every
        // consumer must share one instance — a write through a second
        // instance would stay invisible to readers for the session.
        let pimCollectionStore = JSONPIMCollectionStore(
            localDataStore: pimLocalDataStore
        )
        let pimEventStore = JSONPIMEventStore(
            localDataStore: pimLocalDataStore
        )
        let pimContactStore = JSONPIMContactStore(
            localDataStore: pimLocalDataStore
        )
        let pimTaskStore = JSONPIMTaskStore(
            localDataStore: pimLocalDataStore
        )
        // ADR-0072 #6: collection discovery rides the same credential
        // paths — DAV sources via their Keychain reference, Google sources
        // via the linked account's shared grant.
        let pimCollectionService = PIMCollectionService(
            coordinator: pimSourceCoordinator,
            store: pimCollectionStore,
            credentials: davCredentials,
            googleAccessToken: configuration.googlePIMAccessTokenProvider
        )
        // ADR-0072 #6: event sync rides the same credential paths and
        // per-source data directories; cursors live under the wiped-on-
        // removal cursor directory.
        let pimEventSyncService = PIMEventSyncService(
            coordinator: pimSourceCoordinator,
            collectionStore: pimCollectionStore,
            eventStore: pimEventStore,
            cursorStore: JSONPIMSyncCursorStore(
                localDataStore: pimLocalDataStore
            ),
            credentials: davCredentials,
            googleAccessToken: configuration.googlePIMAccessTokenProvider
        )

        // ADR-0072 #8: contacts sync rides the same credential paths and
        // per-source data directories; cursors live under the wiped-on-
        // removal cursor directory.
        let pimContactSyncService = PIMContactSyncService(
            coordinator: pimSourceCoordinator,
            collectionStore: pimCollectionStore,
            contactStore: pimContactStore,
            cursorStore: JSONPIMContactSyncCursorStore(
                localDataStore: pimLocalDataStore
            ),
            credentials: davCredentials,
            googleAccessToken: configuration.googlePIMAccessTokenProvider
        )

        // ADR-0072 #7: event writes ride the same credential paths —
        // Google via the linked account grant (calendar.events scope),
        // CalDAV via the Keychain reference. The service only acts on
        // sources whose .write capability the user explicitly enabled.
        let pimEventWriteService = PIMEventWriteService(
            coordinator: pimSourceCoordinator,
            collectionStore: pimCollectionStore,
            eventStore: pimEventStore,
            credentials: davCredentials,
            offlineQueue: pimOfflineWriteQueue,
            googleAccessToken: configuration.googlePIMAccessTokenProvider
        )

        // ADR-0072 #9: contact writes ride the same credential paths —
        // Google via the linked account grant (contacts scope), CardDAV
        // via the Keychain reference. The service only acts on sources
        // whose .write capability the user explicitly enabled.
        let pimContactWriteService = PIMContactWriteService(
            coordinator: pimSourceCoordinator,
            contactStore: pimContactStore,
            credentials: davCredentials,
            offlineQueue: pimOfflineWriteQueue,
            googleAccessToken: configuration.googlePIMAccessTokenProvider
        )

        // ADR-0072 #12: task sync rides the same credential paths —
        // Google via the linked account grant (tasks.readonly scope),
        // CalDAV via the Keychain reference on VTODO-capable collections.
        let pimTaskSyncService = PIMTaskSyncService(
            coordinator: pimSourceCoordinator,
            collectionStore: pimCollectionStore,
            taskStore: pimTaskStore,
            cursorStore: JSONPIMSyncCursorStore(
                localDataStore: pimLocalDataStore
            ),
            credentials: davCredentials,
            googleAccessToken: configuration.googlePIMAccessTokenProvider
        )

        // ADR-0072 #12: task writes ride the same credential paths —
        // Google via the linked account grant (tasks scope), CalDAV via
        // the Keychain reference on VTODO-capable collections. The
        // service only acts on sources whose .write capability the user
        // explicitly enabled.
        let pimTaskWriteService = PIMTaskWriteService(
            coordinator: pimSourceCoordinator,
            collectionStore: pimCollectionStore,
            taskStore: pimTaskStore,
            credentials: davCredentials,
            offlineQueue: pimOfflineWriteQueue,
            googleAccessToken: configuration.googlePIMAccessTokenProvider
        )
        let pimOfflineWriteReplayer = PIMOfflineWriteReplayer(
            queue: pimOfflineWriteQueue,
            coordinator: pimSourceCoordinator,
            eventWriteService: pimEventWriteService,
            contactWriteService: pimContactWriteService,
            taskWriteService: pimTaskWriteService
        )

        // ADR-0072 #14: Drive rides the shared Google grant — the
        // configuration provider reads stored scopes, the enablement
        // coordinator re-authorizes with drive.file unioned in, and
        // file calls resolve the account token per request.
        let googleDriveFeature: GoogleDriveFeature? =
            configuration.googleDriveConfigurationProvider.map { configurationProvider in
                GoogleDriveFeature(
                    configuration: configurationProvider,
                    enablement: configuration.googleDriveEnablementCoordinator,
                    accessToken: configuration.googlePIMAccessTokenProvider,
                    files: configuration.googlePIMAccessTokenProvider.map {
                        GoogleDriveFileService(
                            client: GoogleDriveClient(
                                uploadTransport:
                                GoogleDriveClient.makeUploadTransport()
                            ),
                            accessToken: $0
                        )
                    },
                    pickerDeveloperKey: configuration.googleDrivePickerDeveloperKey,
                    pickerAppID: configuration.googleDrivePickerAppID
                )
            }

        let mockRegistry = PersistentMockBackendRegistry()

        #if DEBUG
        if configuration.isDemoModeRequested() {
            let mock = mockRegistry.make(GalleryFixture.isOn ? { GalleryFixture.makeBackend() } : configuration.makeDemoBackend)
            if GalleryFixture.isOn {
                if ProcessInfo.processInfo.environment["BREV_GALLERY_AI"] == "1" {
                    UserDefaults.standard.register(defaults: ["ai.enabled": true, "ai.consentGiven": true])
                }
                let seeded = DispatchSemaphore(value: 0)
                Task.detached { try? await GalleryFixture.seed(brevDirectory: pimBrevDirectory); seeded.signal() }
                seeded.wait()
            }
            let store = InMemoryAccountStore(accounts: [mock.account], current: mock.account)
            return AppSession(
                backend: mock,
                aiBackend: GalleryFixture.isOn ? GalleryAI() : nil,
                accountStore: store,
                tokenStore: KeychainTokenStore(),
                loginCoordinator: { try await mockRegistry.login(configuration.makeDemoBackend) },
                imapAccountDiscoveryCoordinator: offlineDiscovery,
                signOutCoordinator: { account in
                    _ = try await mockRegistry.purge(accountID: account.id)
                },
                pimSourceCoordinator: pimSourceCoordinator,
                pimCollectionService: pimCollectionService,
                pimEventSyncService: pimEventSyncService,
                pimContactSyncService: pimContactSyncService,
                pimTaskSyncService: pimTaskSyncService,
                pimEventWriteService: pimEventWriteService,
                pimContactWriteService: pimContactWriteService,
                pimTaskWriteService: pimTaskWriteService,
                pimOfflineWriteQueue: pimOfflineWriteQueue,
                pimOfflineWriteReplayer: pimOfflineWriteReplayer,
                googleDriveFeature: googleDriveFeature,
                aiProviderAssignmentCleanup: cleanupAIProviderAssignment,
                agentMemoryStore: AgentMemoryStore(fileURL: nil, cipher: .ephemeral()),
                widgetSnapshotPublisher: .shared
            )
        }
        #endif

        let accountStore = UserDefaultsAccountStore()
        let configurationStore = UserDefaultsIMAPAccountConfigurationStore()
        let credentialStore = KeychainMailCredentialStore()
        let draftStagingStore = FileIMAPDraftStagingStore(
            rootDirectory: configuration.applicationSupportURL
                .appendingPathComponent("Brev/Drafts")
        )
        let tokenStore = KeychainTokenStore()
        let jmapConnector = JMAPAccountConnector.standard(
            configurationStore: UserDefaultsJMAPAccountConfigurationStore(),
            tokenStore: tokenStore
        )
        let connector = IMAPAccountConnector.standard(
            accountStore: accountStore,
            configurationStore: configurationStore,
            credentialStore: credentialStore,
            localSearchIndex: configuration.localSearchIndex,
            draftStagingStore: draftStagingStore,
            offlineMutationQueue: { id in OfflineMutationQueueStorage.queue(accountID: id) },
            offlineMutationConflictStore: { id in
                OfflineMutationQueueStorage.conflictStore(accountID: id)
            },
            tokenStore: tokenStore,
            // S/MIME signing/encryption is backed by the local Keychain store.
            outboundMessagePreparer: OutboundMessagePreparerFactory.makeStandard()
        )

        #if DEBUG
        let demoLoginCoordinator: AppSession.DemoLoginCoordinator? = {
            try await mockRegistry.login(configuration.makeDemoBackend)
        }
        #else
        let demoLoginCoordinator: AppSession.DemoLoginCoordinator? = nil
        #endif

        let localBackend = (configuration.localBackendFactory ?? {
            LocalMailBackend(
                // Deferred so session bootstrap never blocks first paint on
                // the index's SQLite open/migration; it is only needed for
                // search and attachment indexing.
                localSearchIndex: configuration.localSearchIndex.map { factory in
                    DeferredLocalSearchIndex { factory(LocalMailBackend.accountID) }
                },
                attachmentIndexConsent: AttachmentIndexConsentStore.shared
            )
        })()

        let googleOAuthLoginCoordinator: AppSession.GoogleOAuthLoginCoordinator? =
            configuration.googleOAuthAccountProvisioningCoordinator.map { provisioner in
                {
                    try await IMAPOAuthLoginFlow.makeGoogleLoginResult(
                        presentationAnchor: configuration.oauthPresentationAnchor,
                        accountProvisioner: provisioner
                    )
                }
            }

        let microsoftOAuthLoginCoordinator: AppSession.MicrosoftOAuthLoginCoordinator? =
            configuration.microsoftOAuthAccountProvisioningCoordinator.map { provisioner in
                {
                    try await IMAPOAuthLoginFlow.makeMicrosoftLoginResult(
                        presentationAnchor: configuration.oauthPresentationAnchor,
                        scopes: configuration.microsoftOAuthScopes,
                        accountProvisioner: provisioner
                    )
                }
            }

        return AppSession(
            localBackend: localBackend,
            accountStore: accountStore,
            tokenStore: tokenStore,
            imapAccountSetupCoordinator: { request in
                let connected = try await connector.provisionAndConnect(request)
                return AppSession.LoginResult(
                    backend: connected.backend,
                    account: connected.account
                )
            },
            imapAccountValidationCoordinator: { request in
                try await connector.validate(request)
            },
            jmapAccountSetupCoordinator: configuration.jmapAccountSetupCoordinator ?? { request in
                let connected = try await jmapConnector.provision(request)
                return AppSession.LoginResult(
                    backend: connected.backend,
                    account: connected.account
                )
            },
            imapOAuthSetupCoordinator: { request in
                let connected = try await connector.provisionAndConnectOAuth(request)
                return AppSession.LoginResult(
                    backend: connected.backend,
                    account: connected.account
                )
            },
            imapOAuthBrowserCoordinator: { provider in
                try await IMAPOAuthLoginFlow.makeLoginResult(
                    provider: provider,
                    connector: connector,
                    tokenStore: tokenStore,
                    presentationAnchor: configuration.oauthPresentationAnchor
                )
            },
            googleOAuthLoginCoordinator: googleOAuthLoginCoordinator,
            googleOAuthIsConfigured: OAuthClientConfiguration.shared.canStartGoogleOAuth,
            microsoftOAuthLoginCoordinator: microsoftOAuthLoginCoordinator,
            microsoftOAuthIsConfigured: OAuthClientConfiguration.shared.canStartMicrosoftOAuth,
            imapAccountDiscoveryCoordinator: { emailAddress in
                // Discovery is user-initiated from account setup (ADR-0028).
                await MailAccountAutodiscovery.discover(forEmailAddress: emailAddress)
            },
            restoreCoordinator: { account in
                if account.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier {
                    guard let googleOAuthRestoreCoordinator = configuration.googleOAuthRestoreCoordinator else {
                        return nil
                    }
                    return try await googleOAuthRestoreCoordinator(account)
                }
                if account.backendIdentifier == BrevAccount.microsoftGraphBackendIdentifier {
                    guard let microsoftOAuthRestoreCoordinator = configuration.microsoftOAuthRestoreCoordinator else {
                        return nil
                    }
                    return try await microsoftOAuthRestoreCoordinator(account)
                }
                if account.backendIdentifier == BrevAccount.jmapBackendIdentifier {
                    if let jmapRestoreCoordinator = configuration.jmapRestoreCoordinator {
                        return try await jmapRestoreCoordinator(account)
                    }
                    guard let connected = try await jmapConnector.restore(account) else { return nil }
                    return AppSession.LoginResult(
                        backend: connected.backend,
                        account: connected.account
                    )
                }
                guard let backend = try await connector.restore(account) else {
                    return nil
                }
                return AppSession.LoginResult(backend: backend, account: account)
            },
            demoLoginCoordinator: demoLoginCoordinator,
            signOutCoordinator: { account in
                if try await mockRegistry.purge(accountID: account.id) { return }
                if account.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier {
                    guard let coordinator = configuration.googleOAuthRemovalCoordinator else {
                        throw AppSessionFactoryError.missingGoogleOAuthRemovalCoordinator
                    }
                    try await coordinator(account.id)
                    return
                }
                if account.backendIdentifier == BrevAccount.microsoftGraphBackendIdentifier {
                    guard let coordinator = configuration.microsoftOAuthRemovalCoordinator else {
                        throw AppSessionFactoryError.missingMicrosoftOAuthRemovalCoordinator
                    }
                    try await coordinator(account.id)
                    return
                }
                if account.backendIdentifier == BrevAccount.jmapBackendIdentifier {
                    if let jmapRemovalCoordinator = configuration.jmapRemovalCoordinator {
                        try await jmapRemovalCoordinator(account.id)
                    } else {
                        try await jmapConnector.remove(accountID: account.id)
                    }
                    return
                }
                await connector.removeAccount(account.id)
            },
            providerAccessRevocationCheck: { account in
                await revokesProviderAccessOnRemoval(of: account, tokenStore: tokenStore, imapConnector: connector)
            },
            pimSourceCoordinator: pimSourceCoordinator,
            pimCollectionService: pimCollectionService,
            pimEventSyncService: pimEventSyncService,
            pimContactSyncService: pimContactSyncService,
            pimTaskSyncService: pimTaskSyncService,
            pimEventWriteService: pimEventWriteService,
            pimContactWriteService: pimContactWriteService,
            pimTaskWriteService: pimTaskWriteService,
            pimOfflineWriteQueue: pimOfflineWriteQueue,
            pimOfflineWriteReplayer: pimOfflineWriteReplayer,
            googleDriveFeature: googleDriveFeature,
            googlePIMEnablementCoordinator: configuration.googlePIMEnablementCoordinator,
            googleMailSettingsEnablementCoordinator: configuration.googleMailSettingsEnablementCoordinator,
            aiProviderAssignmentCleanup: cleanupAIProviderAssignment,
            widgetSnapshotPublisher: .shared
        )
    }

    /// Loads the account's configured compose signatures for the app root.
    public static func composeSignatureContext(for account: BrevAccount) -> ComposeSignatureContext {
        let settings = SettingsPersistenceStore.standard.signatureSettings()
        let signatureOptions = settings.signatures(forAccountID: account.id).map { signature in
            ComposeSignatureOption(
                id: signature.id,
                title: signature.name.isEmpty
                    ? String(localized: "Signature", bundle: .module)
                    : signature.name,
                body: signature.body
            )
        }
        return ComposeSignatureContext(
            selectedSignatureID: settings.defaultSignatureID(forAccountID: account.id),
            options: signatureOptions
        )
    }

    /// Resolves compose signing and encryption defaults from local settings.
    public static func composeSecurityDefaults(for _: BrevAccount) -> ComposeSecurityDefaultState {
        let encryptionSettings = EncryptionSettings.load()
        let keyMaterialSettings = SecurityKeyMaterialSettings.load()
        return ComposeSecurityDefaults.resolve(
            encryptionSettings: encryptionSettings,
            trustedSigningIdentityCount: keyMaterialSettings.trustedSigningRecordCount,
            trustedEncryptionIdentityCount: keyMaterialSettings.trustedEncryptionRecordCount
        )
    }

    /// Returns the number of locally trusted signing identities.
    public static func trustedSigningIdentityCount(for _: BrevAccount) -> Int {
        SecurityKeyMaterialSettings.load().trustedSigningRecordCount
    }

    /// Returns the number of locally trusted encryption identities.
    public static func trustedEncryptionIdentityCount(for _: BrevAccount) -> Int {
        SecurityKeyMaterialSettings.load().trustedEncryptionRecordCount
    }

    /// Whether the sign-out coordinator also revokes Brev's access at the provider.
    ///
    /// A native Gmail account needs only a stored token for that. Microsoft and
    /// JMAP accounts have no IMAP configuration, so the connector answers no.
    static func revokesProviderAccessOnRemoval(
        of account: BrevAccount,
        tokenStore: any TokenStore,
        imapConnector: IMAPAccountConnector
    ) async -> Bool {
        if account.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier {
            return await tokenStore.token(for: account.id) != nil
        }
        return await imapConnector.revokesAccessOnRemoval(account.id)
    }

    @MainActor
    private static func cleanupAIProviderAssignment(accountID: BrevAccount.ID) async {
        try? AIProviderAccountAssignmentStore().removeAccount(accountID)
    }
}

#if DEBUG
private actor IsolatedMockSecretStore: TokenStore, AIProviderSecretStore {
    private var tokens: [String: Token] = [:]
    private var apiKeys: [AIProviderID: String] = [:]

    func token(for accountID: String) -> Token? {
        tokens[accountID]
    }

    func setToken(_ token: Token, for accountID: String) {
        tokens[accountID] = token
    }

    func clearToken(for accountID: String) {
        tokens[accountID] = nil
    }

    func apiKey(for providerID: AIProviderID) -> String? {
        apiKeys[providerID]
    }

    func setAPIKey(_ apiKey: String, for providerID: AIProviderID) {
        apiKeys[providerID] = apiKey
    }

    func deleteAPIKey(for providerID: AIProviderID) {
        apiKeys[providerID] = nil
    }
}
#endif
