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

import ProjectDescription
import ProjectDescriptionHelpers

// BrevMacOS — the macOS app target.
//
// Per ADR-0028 and ADR-0029, standards-first IMAP/SMTP account setup
// is the default shipping path. Native Gmail API accounts are added through
// the dedicated BrevGmail adapter; other providers remain IMAP/SMTP.
//
// Dependencies are intentionally limited to Brev-owned SPM packages,
// including the native Gmail API adapter, which build cleanly on macOS 14+.

let project = Project(
    name: "BrevMacOS",
    organizationName: "Brev",
    options: .options(defaultKnownRegions: ["en", "Base", "nb"]),
    packages: [
        .package(path: "../../packages/BrevAI"),
        .package(path: "../../packages/BrevBackend"),
        .package(path: "../../packages/BrevCalendar"),
        .package(path: "../../packages/BrevGmail"),
        .package(path: "../../packages/BrevJMAP"),
        .package(path: "../../packages/BrevMicrosoftGraph"),
        .package(path: "../../packages/BrevDesign"),
        .package(path: "../../packages/BrevMail"),
        .package(path: "../../packages/BrevPlugins"),
        .package(path: "../../packages/BrevSettings"),
        .package(path: "../../packages/BrevSyncEngine"),
        .package(path: "../../packages/BrevThemes"),
        .package(path: "../../packages/BrevWidgets"),
        .package(path: "../../Plugins/BrevExamplePlugin")
    ],
    settings: .settings(
        base: [
            "SWIFT_VERSION": BrevConstants.swiftVersion,
            "SWIFT_STRICT_CONCURRENCY": "complete",
            "MARKETING_VERSION": .string(BrevConstants.marketingVersion),
            "CURRENT_PROJECT_VERSION": .string(BrevConstants.buildNumber),
            "DEVELOPMENT_TEAM": .string(BrevConstants.teamID),
            "CODE_SIGN_STYLE": "Automatic",
            // Localization (ADR-0058): extract `String(localized:)` / SwiftUI
            // literals into the target's String Catalog on build.
            "SWIFT_EMIT_LOC_STRINGS": "YES",
            "LOCALIZATION_PREFERS_STRING_CATALOGS": "YES",
            "BREV_SPARKLE_PUBLIC_ED_KEY": "BREV_SPARKLE_PUBLIC_ED_KEY_PLACEHOLDER",
            // Release ring (ADR-0080): CI overrides both for `Brev Nightly`.
            "BREV_RELEASE_RING": "stable",
            "BREV_SPARKLE_FEED_URL": "https://henrikogaard.github.io/brev/appcast.xml",
            // Public platform-specific OAuth values are injected into Info.plist.
            // The build environment supplies Google's non-confidential Desktop
            // credential; PKCE/state/loopback checks remain the security boundary.
            "BREV_GOOGLE_OAUTH_MACOS_CLIENT_ID": .string(BrevConstants.googleMacOSOAuthClientID),
            "BREV_GOOGLE_OAUTH_MACOS_REDIRECT_URI": .string(BrevConstants.googleMacOSOAuthRedirectURI),
            "BREV_GOOGLE_OAUTH_MACOS_CALLBACK_SCHEME": .string(BrevConstants.googleMacOSOAuthCallbackScheme),
            "BREV_MICROSOFT_OAUTH_CLIENT_ID": .string(BrevConstants.microsoftOAuthClientID),
            "BREV_OPENAI_OAUTH_CLIENT_ID": .string(BrevConstants.openAIOAuthClientID),
            // Google Picker credentials for Drive attachments (#14).
            "BREV_GOOGLE_API_KEY": .string(BrevConstants.googleAPIKey),
            "BREV_GOOGLE_APP_ID": .string(BrevConstants.googleAppID)
        ],
        configurations: [
            .debug(name: "Debug"),
            .release(name: "Release")
        ]
    ),
    targets: [
        .target(
            name: "BrevMacOS",
            destinations: .macOS,
            product: .app,
            productName: "Brev",
            bundleId: BrevConstants.bundleIDPrefix,
            deploymentTargets: BrevConstants.macOSDeploymentTarget,
            infoPlist: .file(path: "Resources/Info.plist"),
            sources: ["Sources/**"],
            resources: [
                "Resources/AppIcon.icon",
                "Resources/AppIcon-Nightly.icon",
                "Resources/Assets.xcassets",
                "../Shared/Sounds/*.wav",
                "Resources/Localizable.xcstrings",
                "Resources/InfoPlist.xcstrings"
            ],
            entitlements: .file(path: "Resources/BrevMacOS.entitlements"),
            scripts: [
                .post(
                    script: """
                    mkdir -p "${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}/Helpers"
                    cp -f "${BUILT_PRODUCTS_DIR}/brev-mcp" "${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}/Helpers/brev-mcp"
                    """,
                    name: "Embed brev-mcp helper",
                    inputPaths: ["$(BUILT_PRODUCTS_DIR)/brev-mcp"],
                    outputPaths: ["$(TARGET_BUILD_DIR)/$(CONTENTS_FOLDER_PATH)/Helpers/brev-mcp"]
                ),
                .post(
                    script: """
                    mkdir -p "${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}/Helpers"
                    cp -f "${BUILT_PRODUCTS_DIR}/brev-agent-bridge" "${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}/Helpers/brev-agent-bridge"
                    """,
                    name: "Embed brev-agent-bridge helper",
                    inputPaths: ["$(BUILT_PRODUCTS_DIR)/brev-agent-bridge"],
                    outputPaths: ["$(TARGET_BUILD_DIR)/$(CONTENTS_FOLDER_PATH)/Helpers/brev-agent-bridge"]
                )
            ],
            dependencies: [
                .package(product: "BrevAI", type: .runtime),
                .package(product: "BrevBackend", type: .runtime),
                .package(product: "BrevCalendar", type: .runtime),
                .package(product: "BrevGmail", type: .runtime),
                .package(product: "BrevJMAP", type: .runtime),
                .package(product: "BrevMicrosoftGraph", type: .runtime),
                .package(product: "BrevDesign", type: .runtime),
                .package(product: "BrevExamplePlugin", type: .runtime),
                .package(product: "BrevMail", type: .runtime),
                .package(product: "BrevPlugins", type: .runtime),
                .package(product: "BrevSettings", type: .runtime),
                .package(product: "BrevSyncEngine", type: .runtime),
                .package(product: "BrevThemes", type: .runtime),
                .external(name: "Sparkle"),
                .target(name: "BrevMacWidgets"),
                .target(name: "BrevMCPHelper"),
                .target(name: "BrevAgentBridge")
            ],
            settings: .settings(
                base: [
                    "BREV_APP_PRODUCT_NAME": "Brev",
                    "BREV_APP_BUNDLE_ID": .string(BrevConstants.bundleIDPrefix),
                    // ADR-0080: nightly builds pass BREV_APP_ICON_NAME=AppIcon-Nightly.
                    "BREV_APP_ICON_NAME": "AppIcon",
                    "ASSETCATALOG_COMPILER_APPICON_NAME": "$(BREV_APP_ICON_NAME)",
                    "PRODUCT_NAME": "$(BREV_APP_PRODUCT_NAME)",
                    "PRODUCT_BUNDLE_IDENTIFIER": "$(BREV_APP_BUNDLE_ID)",
                    "PRODUCT_MODULE_NAME": "BrevMacOS"
                ],
                configurations: [
                    .debug(name: "Debug", settings: [
                        "CODE_SIGN_ENTITLEMENTS": "Resources/BrevMacOS.entitlements"
                    ]),
                    .release(name: "Release", settings: [
                        "CODE_SIGN_ENTITLEMENTS": "Resources/BrevMacOSRelease.entitlements",
                        // Developer ID signing is app-target-only. Keeping the
                        // profile here avoids applying it to SPM package targets.
                        "CODE_SIGN_STYLE": "Manual",
                        "CODE_SIGN_IDENTITY": "Developer ID Application",
                        "DEVELOPMENT_TEAM": .string(BrevConstants.teamID),
                        "PROVISIONING_PROFILE_SPECIFIER": "$(BREV_PROVISIONING_PROFILE_SPECIFIER)"
                    ])
                ]
            )
        ),
        // ADR-0083: the widget renders an App Group snapshot file and
        // links only the dependency-free BrevWidgets package — never
        // BrevBackend, Realm, or the network.
        .target(
            name: "BrevMacWidgets",
            destinations: .macOS,
            product: .appExtension,
            // Ring-aware: the release archive overrides BREV_APP_BUNDLE_ID
            // (nightly → eu.brevmail.brev.nightly), so the extension id
            // stays prefixed by whichever host id contains it.
            bundleId: "$(BREV_APP_BUNDLE_ID).macos.widgets",
            deploymentTargets: BrevConstants.macOSDeploymentTarget,
            infoPlist: .file(path: "BrevMacWidgets/Info.plist"),
            sources: ["BrevMacWidgets/**"],
            entitlements: .file(path: "BrevMacWidgets/BrevMacWidgets.entitlements"),
            dependencies: [
                .package(product: "BrevWidgets")
            ],
            settings: .settings(
                base: [
                    // ADR-0004: compile extensions in the application-extension
                    // context so extension-prohibited APIs are hard errors.
                    "APPLICATION_EXTENSION_API_ONLY": "YES",
                    "BREV_APP_BUNDLE_ID": .string(BrevConstants.bundleIDPrefix)
                ],
                configurations: [
                    .release(name: "Release", settings: [
                        // App-group entitlement ⇒ the extension needs its own
                        // Developer ID profile, not the host's. Same manual
                        // signing shape as the app target, own specifier env.
                        "CODE_SIGN_STYLE": "Manual",
                        "CODE_SIGN_IDENTITY": "Developer ID Application",
                        "DEVELOPMENT_TEAM": .string(BrevConstants.teamID),
                        "PROVISIONING_PROFILE_SPECIFIER": "$(BREV_WIDGET_PROVISIONING_PROFILE_SPECIFIER)"
                    ])
                ]
            )
        ),
        // ADR-0095: local-only stdio bridge (`brev-mcp`) embedded under
        // `Contents/Helpers/brev-mcp` so MCP clients launch the bundled helper.
        .target(
            name: "BrevMCPHelper",
            destinations: .macOS,
            product: .commandLineTool,
            productName: "brev-mcp",
            bundleId: "$(BREV_APP_BUNDLE_ID).mcp-helper",
            deploymentTargets: BrevConstants.macOSDeploymentTarget,
            sources: ["BrevMCPHelper/**"],
            settings: .settings(
                base: [
                    "BREV_APP_BUNDLE_ID": .string(BrevConstants.bundleIDPrefix),
                    "ENABLE_HARDENED_RUNTIME": "YES",
                    // Embedded `.commandLineTool` helpers must skip install so
                    // `xcodebuild archive` does not emit `Products/usr/local/bin/brev-mcp`
                    // alongside `Brev.app` and turn the archive into a Generic Xcode Archive.
                    "SKIP_INSTALL": "YES"
                ],
                configurations: [
                    .release(name: "Release", settings: [
                        "CODE_SIGN_STYLE": "Manual",
                        "CODE_SIGN_IDENTITY": "Developer ID Application",
                        "DEVELOPMENT_TEAM": .string(BrevConstants.teamID)
                    ])
                ]
            )
        ),
        // Sandbox-safe local ACP agent bridge (`brev-agent-bridge`) embedded under
        // `Contents/Helpers/brev-agent-bridge` so users can install a user LaunchAgent
        // bridging local ACP CLIs over Brev's `0600` Unix domain socket (`acp-bridge.sock`)
        // without relaxing `Brev.app`'s macOS App Sandbox.
        .target(
            name: "BrevAgentBridge",
            destinations: .macOS,
            product: .commandLineTool,
            productName: "brev-agent-bridge",
            bundleId: "$(BREV_APP_BUNDLE_ID).agent-bridge",
            deploymentTargets: BrevConstants.macOSDeploymentTarget,
            sources: ["BrevAgentBridge/**"],
            settings: .settings(
                base: [
                    "BREV_APP_BUNDLE_ID": .string(BrevConstants.bundleIDPrefix),
                    "ENABLE_HARDENED_RUNTIME": "YES",
                    "SKIP_INSTALL": "YES"
                ],
                configurations: [
                    .release(name: "Release", settings: [
                        "CODE_SIGN_STYLE": "Manual",
                        "CODE_SIGN_IDENTITY": "Developer ID Application",
                        "DEVELOPMENT_TEAM": .string(BrevConstants.teamID)
                    ])
                ]
            )
        )
    ],
    schemes: [
        .scheme(
            name: "BrevMacOS",
            shared: true,
            buildAction: .buildAction(targets: ["BrevMacOS"]),
            runAction: .runAction(configuration: "Debug", executable: "BrevMacOS")
        )
    ]
)
