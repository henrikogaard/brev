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
import BrevCalendar
import BrevSettings
import SwiftUI

/// Created only by a new account's mailbox-selection completion. Keep the
/// model stable while the presenting scene or Settings sheet re-renders.
@MainActor
struct AccountSourceSetup: Identifiable {
    let account: BrevAccount
    let model: PIMSourceSettingsModel
    let kinds: [PIMSourceKind]
    nonisolated var id: BrevAccount.ID { account.id }

    init?(session: AppSession, account: BrevAccount, canAuthorizeGoogle: Bool) {
        guard let coordinator = session.pimSourceCoordinator,
              let collections = session.pimCollectionService else { return nil }
        let enableGoogle: ((BrevAccount.ID, PIMSourceKind, Bool) async throws -> Void)?
        switch account.backendIdentifier {
        case BrevAccount.gmailAPIBackendIdentifier where canAuthorizeGoogle:
            enableGoogle = { [weak session] accountID, kind, allowEditing in
                guard let session, session.backends[accountID] != nil else { throw CancellationError() }
                _ = try await session.enableGooglePIMFeature(accountID: accountID, kind: kind, allowEditing: allowEditing)
            }
        case BrevAccount.imapSMTPBackendIdentifier, BrevAccount.jmapBackendIdentifier:
            // DAV support is established by the user's own server and credentials.
            enableGoogle = nil
        default:
            return nil
        }
        self.account = account
        model = PIMSourceSettingsModel(
            coordinator: coordinator,
            collectionService: collections,
            eventSyncService: session.pimEventSyncService,
            contactSyncService: session.pimContactSyncService,
            taskSyncService: session.pimTaskSyncService,
            googleFeatureHandler: enableGoogle
        )
        kinds = model.supportedSyncKinds
        guard !kinds.isEmpty else { return nil }
    }
}

public extension View {
    /// Presents source setup in the active account host after the mail sheets close.
    @MainActor
    func accountSourceOnboarding(session: AppSession, isAvailable: Bool) -> some View {
        let setup = isAvailable && !session.isSigningIn ? session.pendingSourceSetup : nil
        return sheet(item: Binding(
            get: { setup },
            set: { value in
                if value == nil, let setup { session.finishSourceSetup(for: setup.id) }
            }
        )) { item in
            PIMSourceOnboardingView(account: item.account, model: item.model, kinds: item.kinds) {
                session.finishSourceSetup(for: item.id)
            }
            .brevRootAppearance(session: session)
        }
    }
}
