// swift-tools-version: 5.9
//
// Tuist/Package.swift — external SPM dependencies for the Brev workspace.

import PackageDescription

#if TUIST
import ProjectDescription
import ProjectDescriptionHelpers

let packageSettings = PackageSettings(
    productTypes: [
        "Sparkle": .framework
    ]
)
#endif

let package = Package(
    name: "BrevDependencies",
    dependencies: [
        // Sparkle installs updates in signed builds and Package.resolved is not
        // committed, so pin one version here and in THIRD_PARTY_LICENSES.md.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")
    ]
)
