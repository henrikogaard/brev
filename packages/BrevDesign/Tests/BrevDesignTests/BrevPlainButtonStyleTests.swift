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
@testable import BrevDesign
import BrevThemes
import SwiftUI
import Testing

/// Draws a black label on white off screen, so the grey level is the fade that is really shown.
@MainActor
@Suite("Brev plain button style")
struct BrevPlainButtonStyleTests {
    @Test("Increase Contrast fades a disabled label once", arguments: [0.45, 0.5])
    func disabledWithIncreasedContrast(standard: Double) throws {
        let grey = try Self.grey(isDisabled: true, contrast: .increased, standard: standard)
        #expect(abs(grey - (1 - BrevStateOpacity.disabled(increasedContrast: true))) < 0.02)
    }

    @Test("the normal look of a disabled plain button is unchanged")
    func disabledWithStandardContrast() throws {
        let drawn = try Self.grey(isDisabled: true, contrast: .standard, standard: 0.45)
        let plain = try Self.grey(of: Button {} label: { Self.label }.buttonStyle(.plain).opacity(0.45).disabled(true))
        #expect(drawn == plain)
    }

    @Test("an enabled label is not faded", arguments: [ColorSchemeContrast.standard, .increased])
    func enabled(contrast: ColorSchemeContrast) throws {
        #expect(try Self.grey(isDisabled: false, contrast: contrast, standard: 0.45) < 0.01)
    }

    private static var label: some View {
        Rectangle().fill(Color.black).frame(width: 20, height: 20)
    }

    private static func grey(isDisabled: Bool, contrast: ColorSchemeContrast, standard: Double) throws -> Double {
        try grey(of: Button {} label: { label }
            .brevPlainButtonStyle(disabledOpacity: standard)
            .disabled(isDisabled)
            .environment(\._colorSchemeContrast, contrast))
    }

    private static func grey(of view: some View) throws -> Double {
        let image = try #require(ImageRenderer(content: view.background(Color.white)).cgImage)
        let color = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 10, y: 10))
        return Double(color.redComponent)
    }
}
#endif
