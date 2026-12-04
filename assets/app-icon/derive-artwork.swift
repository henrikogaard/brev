#!/usr/bin/env swift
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

// Derives the Nightly artwork and the flat app icon sets from the release
// layers. Run through generate-icon-bundles.py from the repository root.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func load(_ path: String) -> CGImage {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let source = CGImageSourceCreateWithURL(url, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { fatalError("cannot read \(path)") }
    return image
}

func canvas(_ pixels: Int, opaque: Bool) -> CGContext {
    let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: pixels * 4, space: colorSpace, bitmapInfo: alpha.rawValue)!
    context.interpolationQuality = .high
    return context
}

func save(_ image: CGImage, _ path: String) {
    let url = URL(fileURLWithPath: path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("cannot write \(path)") }
}

/// Moves a neutral background to indigo. Every pixel keeps its own luma as the
/// base, so the brushed texture and the lighting stay; only fixed per-channel
/// offsets are added.
func indigo(_ image: CGImage, offsets: (Double, Double, Double)) -> CGImage {
    let side = image.width
    let context = canvas(side, opaque: true)
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    let bytes = context.data!.bindMemory(to: UInt8.self, capacity: side * side * 4)
    for index in stride(from: 0, to: side * side * 4, by: 4) {
        let luma = 0.2126 * Double(bytes[index]) + 0.7152 * Double(bytes[index + 1])
            + 0.0722 * Double(bytes[index + 2])
        for (channel, offset) in [offsets.0, offsets.1, offsets.2].enumerated() {
            bytes[index + channel] = UInt8(min(255, max(0, (luma + offset).rounded())))
        }
    }
    return context.makeImage()!
}

func composite(_ layers: [CGImage]) -> CGImage {
    let context = canvas(1024, opaque: true)
    for layer in layers {
        context.draw(layer, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    }
    return context.makeImage()!
}

/// Applies the squircle of the release composite to a square composite.
func masked(_ image: CGImage) -> CGImage {
    let context = canvas(1024, opaque: false)
    let bounds = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    context.draw(image, in: bounds)
    context.setBlendMode(.destinationIn)
    context.draw(load("assets/app-icon/light/full_masked.png"), in: bounds)
    return context.makeImage()!
}

/// Writes the PNGs an `.appiconset` lists in its Contents.json. macOS icons are
/// the squircle on the 824/1024 icon grid; iOS icons are full-bleed and opaque.
func writeIconSet(_ directory: String, artwork: CGImage, mac: Bool) {
    let data = FileManager.default.contents(atPath: "\(directory)/Contents.json")!
    let contents = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    for entry in contents["images"] as! [[String: String]] {
        let points = Double(entry["size"]!.split(separator: "x")[0])!
        let scale = Double(entry["scale"]!.dropLast())!
        let pixels = Int((points * scale).rounded())
        let context = canvas(pixels, opaque: !mac)
        let inset = mac ? Double(pixels) * 100 / 1024 : 0
        context.draw(artwork, in: CGRect(x: 0, y: 0, width: pixels, height: pixels).insetBy(dx: inset, dy: inset))
        save(context.makeImage()!, "\(directory)/\(entry["filename"]!)")
    }
}

for (mode, offsets) in [("light", (-14.0, -34.0, 24.0)), ("dark", (4.0, -10.0, 56.0))] {
    let background = indigo(load("assets/app-icon/\(mode)/background.png"), offsets: offsets)
    let full = composite([background, load("assets/app-icon/\(mode)/shadow.png"),
                          load("assets/app-icon/\(mode)/plane.png")])
    save(background, "assets/app-icon/nightly/\(mode)/background.png")
    save(full, "assets/app-icon/nightly/\(mode)/full.png")
    save(masked(full), "assets/app-icon/nightly/\(mode)/full_masked.png")
}

let macCatalog = "apps/macOS/Resources/Assets.xcassets"
writeIconSet("\(macCatalog)/AppIcon.appiconset",
             artwork: load("assets/app-icon/light/full_masked.png"), mac: true)
writeIconSet("\(macCatalog)/AppIcon-Nightly.appiconset",
             artwork: load("assets/app-icon/nightly/light/full_masked.png"), mac: true)
writeIconSet("apps/iOS/Resources/Assets.xcassets/AppIcon.appiconset",
             artwork: load("assets/app-icon/light/full.png"), mac: false)
