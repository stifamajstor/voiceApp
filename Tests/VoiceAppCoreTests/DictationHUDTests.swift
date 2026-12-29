import AppKit
import XCTest
@testable import VoiceApp

@MainActor
final class DictationHUDTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "DictationHUDTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testDisabledIndicatorDoesNotReadFocusOrReopenDuringCapture() {
        let defaults = defaults()
        defaults.set(false, forKey: DictationHUDController.enabledKey)
        var screenReads = 0
        let hud = DictationHUDController(defaults: defaults, screen: {
            screenReads += 1
            return NSRect(x: 0, y: 0, width: 800, height: 600)
        })
        hud.begin()
        XCTAssertNil(hud.panel)
        XCTAssertEqual(screenReads, 0)
        defaults.set(true, forKey: DictationHUDController.enabledKey)
        hud.begin()
        XCTAssertTrue(hud.panel?.isVisible == true)
        defaults.set(false, forKey: DictationHUDController.enabledKey)
        hud.updateLevel(0.7)
        XCTAssertNil(hud.panel)
        defaults.set(true, forKey: DictationHUDController.enabledKey)
        hud.updateLevel(0.8)
        XCTAssertNil(hud.panel)
    }

    func testMicrophoneActivityRespondsToSyntheticAudioAndSilence() {
        func level(_ sample: Float) -> Float {
            [Float](repeating: sample, count: 160).withUnsafeBufferPointer {
                AudioRecorder.normalizedMicrophoneLevel($0)
            }
        }
        XCTAssertEqual(level(0), 0)
        XCTAssertGreaterThan(level(0.1), level(0.01))
        XCTAssertEqual(level(1), 1)
        XCTAssertEqual(level(.nan), 0)
    }

    func testWaveformTracksPlacementAndIgnoresClicksUntilDismissed() async throws {
        let defaults = defaults()
        let display = NSRect(x: 0, y: 0, width: 800, height: 600)
        let hud = DictationHUDController(defaults: defaults, screen: { display })
        hud.begin()
        defer { hud.dismiss() }
        let panel = try XCTUnwrap(hud.panel)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertLessThanOrEqual(panel.frame.width, 120)
        XCTAssertLessThanOrEqual(panel.frame.height, 40)
        XCTAssertEqual(panel.frame.midX, display.midX)
        let view = try XCTUnwrap(panel.contentView)
        try SyntheticUIEvidence.render(view, named: "waveform-quiet")
        for position in HUDPosition.allCases {
            defaults.set(position.rawValue, forKey: DictationHUDController.positionKey)
            hud.updateLevel(0.8)
            XCTAssertEqual(panel.frame, position.frame(size: panel.frame.size, in: display))
        }
        try await Task.sleep(for: .milliseconds(160))
        try SyntheticUIEvidence.render(view, named: "waveform-speaking")
        hud.dismiss()
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.contentView)
        hud.begin()
        XCTAssertEqual(hud.level, 0)
    }
}
