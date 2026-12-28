// swift-tools-version: 5.10
//
// BrevMail — composite mail UI (folder sidebar, message list, reading
// pane, compose, search). Sits one rung above the design / theme /
// backend primitives; the only consumers are `apps/iOS` and
// `apps/macOS`. See ADR-0011.

import PackageDescription

// The CI guard runs after the complete Debug suite. Only its first PR attempt
// needs a smaller test module. Keep all product targets and dependencies intact.
let environment = Context.environment
let releaseGuardOnly = environment["BREV_CI_RELEASE_GUARD"] == "1"
    && environment["GITHUB_EVENT_NAME"] == "pull_request"
    && environment["GITHUB_RUN_ATTEMPT"] == "1"

let package = Package(
    name: "BrevMail",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(name: "BrevMail", targets: ["BrevMail"])
    ],
    dependencies: [
        .package(path: "../BrevBackend"),
        .package(path: "../BrevCrypto"),
        .package(path: "../BrevDesign"),
        .package(path: "../BrevJMAP"),
        .package(path: "../BrevMicrosoftGraph"),
        .package(path: "../BrevPlugins"),
        .package(path: "../BrevSettings"),
        .package(path: "../BrevThemes"),
        .package(path: "../BrevAvatars"),
        .package(path: "../BrevWidgets"),
        .package(path: "../BrevCalendar"),
        .package(path: "../BrevAI"),
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", from: "1.17.0")
    ],
    targets: [
        .target(
            name: "BrevMail",
            dependencies: [
                "BrevBackend",
                "BrevCrypto",
                "BrevDesign",
                "BrevJMAP",
                "BrevPlugins",
                "BrevSettings",
                "BrevThemes",
                "BrevAvatars",
                "BrevWidgets",
                "BrevCalendar",
                "BrevAI",
                .product(name: "BrevAgentKit", package: "BrevAI", condition: .when(platforms: [.macOS]))
            ],
            path: "Sources/BrevMail",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "BrevMailTests",
            dependencies: [
                "BrevMail",
                "BrevBackend",
                "BrevJMAP",
                "BrevMicrosoftGraph",
                "BrevAI",
                .product(name: "BrevAgentKit", package: "BrevAI", condition: .when(platforms: [.macOS])),
                "BrevThemes",
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing")
            ],
            path: releaseGuardOnly ? "Tests/BrevMailTests/ReleaseGuard" : "Tests/BrevMailTests",
            exclude: releaseGuardOnly ? [] : ["__Snapshots__"]
        )
    ]
)
