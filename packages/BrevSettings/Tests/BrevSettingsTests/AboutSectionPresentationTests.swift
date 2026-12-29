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

@testable import BrevSettings
import Testing

@Suite("AboutSectionPresentation")
struct AboutSectionPresentationTests {
    @Test("About metadata names the author, the provider and the Brev repository")
    func aboutMetadataNamesAuthorProviderAndRepository() {
        #expect(AboutSectionPresentation.infoRows == [
            AboutSectionInfoRow(label: "Author", value: "Henrik Øgård"),
            AboutSectionInfoRow(label: "Provided by", value: "Ogard Labs AS"),
            AboutSectionInfoRow(label: "License", value: "MIT"),
        ])
        #expect(AboutSectionPresentation.authorName == "Henrik Øgård")
        #expect(AboutSectionPresentation.repositoryURL.absoluteString == "https://github.com/henrikogaard/brev")
    }

    @Test("The Mac app carries Sparkle's licence and its bundled notices")
    func sparkleLicenseIsBundled() throws {
        let license = try #require(AboutSectionPresentation.sparkleLicense)
        for notice in ["Andy Matuschak", "bsdiff 4.3", "sais-lite", "Orson Peters", "Mark Hamlin"] {
            #expect(license.contains(notice), "Missing notice: \(notice)")
        }
    }

    @Test("About version ignores Xcode xctest runner bundle metadata")
    func aboutVersionIgnoresXCTestRunnerMetadata() {
        let xctestVersion = AboutSectionPresentation.displayVersion(
            bundleIdentifier: "com.apple.dt.xctest.tool",
            infoDictionary: [
                "CFBundleShortVersionString": "27.2",
                "CFBundleVersion": "25435"
            ]
        )
        #expect(xctestVersion == "0.0 (0)")

        let appVersion = AboutSectionPresentation.displayVersion(
            bundleIdentifier: "no.ogard.brev",
            infoDictionary: [
                "CFBundleShortVersionString": "1.2.3",
                "CFBundleVersion": "45"
            ]
        )
        #expect(appVersion == "1.2.3 (45)")
    }

    @Test("the licence has no line breaks inside its paragraphs")
    func unwrappedLicense() {
        #expect(AboutSectionPresentation.unwrapped("""
        Copyright (c) 2014 C.W. Betts.
        All rights reserved.

        Permission is hereby granted, free of charge, to any person
        obtaining a copy.

        Redistribution is permitted provided that the following conditions
        are met:
        1. Redistributions of source code must retain the above copyright
           notice, this list of conditions and the following disclaimer.
        2. Redistributions in binary form are fine.
        """) == """
        Copyright (c) 2014 C.W. Betts.
        All rights reserved.

        Permission is hereby granted, free of charge, to any person obtaining a copy.

        Redistribution is permitted provided that the following conditions are met:
        1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
        2. Redistributions in binary form are fine.
        """)
    }
}
