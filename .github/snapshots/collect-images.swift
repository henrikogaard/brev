// Put the expected, actual and difference images of failed snapshots side by side.
//
// Usage: swift collect-images.swift <actual directory> <reference directory> <output directory>

import CoreImage
import Foundation

let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0, isDirectory: true) }
guard paths.count == 3 else { fatalError("expected three directories") }
let (actualRoot, referenceRoot, outputRoot) = (paths[0], paths[1], paths[2])
let files = FileManager.default
let context = CIContext(options: [.useSoftwareRenderer: true])
let suites = try files.contentsOfDirectory(at: actualRoot, includingPropertiesForKeys: nil)
var count = 0

for suite in suites {
    let output = outputRoot.appendingPathComponent(suite.lastPathComponent)
    try files.createDirectory(at: output, withIntermediateDirectories: true)
    for actual in try files.contentsOfDirectory(at: suite, includingPropertiesForKeys: nil) where actual.pathExtension == "png" {
        let name = actual.deletingPathExtension().lastPathComponent
        let expected = referenceRoot
            .appendingPathComponent(suite.lastPathComponent)
            .appendingPathComponent(actual.lastPathComponent)
        try files.copyItem(at: actual, to: output.appendingPathComponent("\(name).actual.png"))
        try files.copyItem(at: expected, to: output.appendingPathComponent("\(name).expected.png"))
        guard let before = CIImage(contentsOf: expected), let after = CIImage(contentsOf: actual) else {
            fatalError("cannot read \(name)")
        }
        // Identical pixels turn black. The exposure lifts faint differences.
        let difference = after
            .applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: before])
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 3])
        try context.writePNGRepresentation(
            of: difference,
            to: output.appendingPathComponent("\(name).diff.png"),
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
        count += 1
    }
}

print("\(count) mismatched snapshots collected in \(outputRoot.path)")
