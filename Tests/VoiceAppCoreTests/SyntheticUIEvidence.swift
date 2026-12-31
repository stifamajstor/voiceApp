import AppKit
import XCTest

@MainActor
enum SyntheticUIEvidence {
    static func render(_ view: NSView, named name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceAppNowSyntheticUI")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name + ".png"))
        print("Synthetic UI evidence: \(directory.appendingPathComponent(name + ".png").path)")
    }
}
