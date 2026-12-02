// swift-tools-version: 5.10
//
// BrevMicrosoftGraph — Native Microsoft 365 / Exchange Graph v1.0 mail backend.

import PackageDescription

let package = Package(
    name: "BrevMicrosoftGraph",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(name: "BrevMicrosoftGraph", targets: ["BrevMicrosoftGraph"])
    ],
    dependencies: [
        .package(path: "../BrevBackend")
    ],
    targets: [
        .target(
            name: "BrevMicrosoftGraph",
            dependencies: ["BrevBackend"],
            path: "Sources/BrevMicrosoftGraph",
            resources: [.process("Resources")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "BrevMicrosoftGraphTests",
            dependencies: ["BrevMicrosoftGraph", "BrevBackend"],
            path: "Tests/BrevMicrosoftGraphTests"
        )
    ]
)
