import AppKit
import SwiftUI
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

    func testProgressResultAndNewRecordingClearPriorContent() {
        var copies: [String] = []
        let hud = DictationHUDController(defaults: defaults(), presentsPanel: false,
                                         allowsText: { true }, copy: { copies.append($0) })
        hud.begin()
        XCTAssertEqual(hud.phase, .recording)
        hud.updateLevel(0.7)
        XCTAssertEqual(hud.level, 0.7)
        hud.transcribing()
        hud.correcting()
        XCTAssertEqual(hud.phase, .correcting)
        hud.finish(original: "hello MEC", final: "hello Mac")
        hud.copyOriginal()
        XCTAssertEqual(copies, ["hello MEC"])
        hud.showsOriginal = true
        hud.begin()
        XCTAssertEqual(hud.phase, .recording)
        XCTAssertFalse(hud.showsOriginal)
        XCTAssertEqual(hud.level, 0)
        hud.copyOriginal()
        XCTAssertEqual(copies.count, 1)
        hud.dismiss()
    }

    func testDisabledHUDDoesNotReadContextOrCopyAndCanBeDisabledMidRecording() {
        let defaults = defaults()
        defaults.set(false, forKey: DictationHUDController.enabledKey)
        var contextReads = 0
        let hud = DictationHUDController(defaults: defaults, presentsPanel: false,
            allowsText: { contextReads += 1; return true }, copy: { _ in XCTFail("Unexpected copy") })
        hud.begin()
        hud.transcribing()
        hud.correcting()
        hud.finish(original: "private", final: "private")
        XCTAssertEqual(hud.phase, .hidden)
        XCTAssertEqual(contextReads, 0)
        defaults.set(true, forKey: DictationHUDController.enabledKey)
        hud.begin()
        defaults.set(false, forKey: DictationHUDController.enabledKey)
        hud.refreshPreferences()
        XCTAssertEqual(hud.phase, .hidden)
    }

    func testSensitiveAndChangedContextsNeverExposeText() {
        var allowed = false
        var copies = 0
        let hud = DictationHUDController(defaults: defaults(), presentsPanel: false,
            allowsText: { allowed }, copy: { _ in copies += 1 })
        hud.begin()
        allowed = true
        hud.finish(original: "sensitive", final: "SENSITIVE")
        XCTAssertEqual(hud.phase, .finished(nil))
        hud.begin()
        allowed = false
        hud.finish(original: "sensitive", final: "SENSITIVE")
        XCTAssertEqual(hud.phase, .finished(nil))
        allowed = true
        hud.begin()
        hud.finish(original: "hello", final: "Hello")
        allowed = false
        hud.copyOriginal()
        hud.refreshPreferences()
        XCTAssertEqual(hud.phase, .finished(nil))
        XCTAssertEqual(copies, 0)
        hud.dismiss()
    }

    func testFailureAndTimeoutDismissAndCanceledTimeoutCannotDismissNewRecording() async throws {
        let hud = DictationHUDController(defaults: defaults(), presentsPanel: false,
            resultDuration: .milliseconds(20), allowsText: { true }, copy: { _ in })
        hud.fail("No microphone found")
        XCTAssertEqual(hud.phase, .failure("No microphone found"))
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(hud.phase, .hidden)
        hud.begin()
        hud.finish(original: "one", final: "One")
        hud.begin()
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(hud.phase, .recording)
        hud.dismiss()
    }

    func testChangedWordsPreserveWhitespaceAndExposeOriginal() {
        let review = DictationReview(original: "say  MEC\nplease", final: "say  Mac\nplease")
        XCTAssertEqual(review.parts.map(\.text).joined(), review.final)
        XCTAssertEqual(review.parts.filter(\.changed).map(\.text), ["Mac"])
        XCTAssertEqual(review.original, "say  MEC\nplease")
        XCTAssertTrue(DictationReview(original: "please please", final: "please").parts.allSatisfy { !$0.changed })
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

    func testDismissedSessionCannotReappearOnLaterProgressOrResult() {
        let hud = DictationHUDController(defaults: defaults(), presentsPanel: false,
                                         allowsText: { true }, copy: { _ in XCTFail("Stale copy") })
        hud.begin()
        hud.dismiss()
        hud.transcribing()
        hud.correcting()
        hud.finish(original: "old", final: "Old")
        hud.finishWithoutText()
        XCTAssertEqual(hud.phase, .hidden)
    }

    func testPlacementUsesSelectedDisplayAndClampsAfterMonitorRemoval() {
        let monitor = NSRect(x: -1600, y: 200, width: 1600, height: 900)
        for position in HUDPosition.allCases {
            let frame = position.frame(size: NSSize(width: 380, height: 244), in: monitor)
            XCTAssertTrue(monitor.contains(frame), "\(position)")
            let tiny = NSRect(x: 100, y: -400, width: 300, height: 200)
            XCTAssertTrue(tiny.contains(position.frame(size: NSSize(width: 380, height: 244), in: tiny)))
        }
    }

    func testSyntheticPanelCannotTakeKeyOrMainAndHostsHUD() throws {
        let hud = DictationHUDController(defaults: defaults(), presentsPanel: false,
            allowsText: { true }, copy: { _ in })
        hud.begin()
        let panel = NonActivatingPanel(size: NSSize(width: 380, height: hud.height))
        panel.contentView = NSHostingView(rootView: DictationHUDView(hud: hud))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(panel.hidesOnDeactivate)
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.contentView?.bounds.width, 380)
        hud.updateLevel(0.65)
        try SyntheticUIEvidence.render(try XCTUnwrap(panel.contentView), named: "hud-recording")
        hud.finish(original: "Explain this MEC error please.", final: "Explain this Mac error please.")
        panel.setContentSize(NSSize(width: 380, height: hud.height))
        try SyntheticUIEvidence.render(try XCTUnwrap(panel.contentView), named: "hud-result")
        hud.dismiss()
        panel.close()
    }
}
