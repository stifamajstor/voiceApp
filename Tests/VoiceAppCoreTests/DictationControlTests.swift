import AppKit
import XCTest
@testable import VoiceApp
@testable import VoiceAppCore

@MainActor
final class DictationControlTests: XCTestCase {
    func testLateReleaseOfCancelledHoldCannotEndAnotherGesture() async throws {
        try await withController { controller, _, _, model, _, _ in
            controller.beginRecording(trigger: .pushToTalk, source: .modifier)
            XCTAssertTrue(controller.cancelRecording())
            controller.beginRecording(trigger: .pushToTalk)
            controller.pushToTalkUp(source: .modifier)
            XCTAssertEqual(controller.state, .recording)
            XCTAssertTrue(controller.cancelRecording())
            XCTAssertEqual(model.transcriptions, 0)
        }
    }

    func testEscapeDuringModifierArmPreventsALateCapture() async throws {
        let monitor = ModifierHotkeyMonitor(keys: { (.rightOption, .none) })
        var starts = 0
        monitor.onPushToTalkDown = { starts += 1 }
        let down = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero,
            modifierFlags: .init(rawValue: 0x40), timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 61))
        let up = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero,
            modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 61))
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: 0.1, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        monitor.handle(down)
        XCTAssertFalse(monitor.handle(escape), "No recording yet, so Escape passes through")
        try await Task.sleep(for: .milliseconds(250))
        monitor.handle(up)
        XCTAssertEqual(starts, 0)
        let started = expectation(description: "The next clean modifier hold starts")
        monitor.onPushToTalkDown = { starts += 1; started.fulfill() }
        monitor.handle(down)
        await fulfillment(of: [started], timeout: 2)
        monitor.handle(up)
        XCTAssertEqual(starts, 1)
    }

    func testPastePreservesClipboardRestorationAndAccessibilityFallback() async throws {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("original clipboard", forType: .string)
        var posts = 0
        try await TextInserter.insert("repeated dictation", targetProcessID: 123, pasteboard: pasteboard,
            frontmostProcessID: { 123 }, accessibilityGranted: { true }, waitForModifiers: {},
            sendPaste: { posts += 1; return true })
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(pasteboard.string(forType: .string), "repeated dictation")
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(pasteboard.string(forType: .string), "original clipboard")

        try await TextInserter.insert("another dictation", targetProcessID: 123, pasteboard: pasteboard,
            frontmostProcessID: { 123 }, accessibilityGranted: { true }, waitForModifiers: {},
            sendPaste: { posts += 1; return true })
        pasteboard.clearContents()
        pasteboard.setString("copied elsewhere", forType: .string)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(pasteboard.string(forType: .string), "copied elsewhere")

        do {
            try await TextInserter.insert("manual paste", targetProcessID: 123, pasteboard: pasteboard,
                frontmostProcessID: { 123 }, accessibilityGranted: { false }, waitForModifiers: {},
                sendPaste: { posts += 1; return true })
            XCTFail("Expected Accessibility fallback")
        } catch {
            guard case TextInserter.InsertError.accessibilityNotGranted = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(posts, 2)
        XCTAssertEqual(pasteboard.string(forType: .string), "manual paste")
    }

    func testRepasteSendsOnceWithoutTranscriptionCorrectionOrAnotherHistoryEntry() async throws {
        try await withController { controller, history, repository, model, correction, setPaste in
            var sent: [String] = []
            setPaste { text, _, _, validate in try validate(); sent.append(text) }
            controller.repasteLastDictation()
            XCTAssertTrue(sent.isEmpty)
            XCTAssertNil(controller.transcriptionTask)
            await history.deliver(self.dictation("Completed dictation")) { _ in }
            await history.deliver(self.dictation("Private note"), destination: .note) { _ in
                XCTFail("Notes cannot paste")
            }
            await history.pendingSave?.value
            controller.repasteLastDictation()
            controller.repasteLastDictation()
            await controller.transcriptionTask?.value
            XCTAssertEqual(sent, ["Completed dictation"])
            XCTAssertEqual(model.transcriptions, 0)
            XCTAssertEqual(correction.requests, 0)
            let records = try await repository.records(query: "", limit: 10)
            let notes = try await repository.notes(query: "", remindersOnly: false, limit: 10)
            XCTAssertEqual(records.map(\.finalText), ["Completed dictation"])
            XCTAssertEqual(notes.map(\.text), ["Private note"])
            XCTAssertEqual(controller.state, .idle)
        }
    }

    func testDeletionDuringRepasteWaitLeavesClipboardUntouchedAndCannotRepasteDeletedText() async throws {
        try await withController { controller, history, repository, _, _, setPaste in
            await history.deliver(self.dictation("Delete this dictation")) { _ in }
            await history.pendingSave?.value
            let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
            defer { pasteboard.releaseGlobally() }
            pasteboard.setString("original clipboard", forType: .string)
            var posts = 0
            setPaste { text, _, _, validate in
                try await TextInserter.insert(text, targetProcessID: 123, pasteboard: pasteboard,
                    frontmostProcessID: { 123 }, accessibilityGranted: { true }, waitForModifiers: {
                        history.requestDeleteAll()
                        await history.confirmDeleteAll()?.value
                    }, sendPaste: { posts += 1; return true }, validate: validate)
            }
            controller.repasteLastDictation()
            await controller.transcriptionTask?.value
            XCTAssertEqual(posts, 0)
            XCTAssertEqual(pasteboard.string(forType: .string), "original clipboard")
            XCTAssertThrowsError(try history.repasteCandidate()) { XCTAssertTrue($0 is DictationHistory.RepasteUnavailable) }
            let records = try await repository.records(query: "", limit: 10)
            XCTAssertTrue(records.isEmpty)
            controller.repasteLastDictation()
            XCTAssertNil(controller.transcriptionTask)
            XCTAssertEqual(posts, 0)
            controller.beginRecording(trigger: .notePushToTalk)
            XCTAssertEqual(controller.state, .recording)
            controller.cancelRecording()
        }
    }

    func testRepasteTargetRaceUsesExistingClipboardFallback() async throws {
        try await withController { controller, history, repository, _, _, setPaste in
            await history.deliver(self.dictation("Paste in the intended editor")) { _ in }
            await history.pendingSave?.value
            let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
            defer { pasteboard.releaseGlobally() }
            var frontmost: pid_t = 123
            var posts = 0
            setPaste { text, _, _, validate in
                try await TextInserter.insert(text, targetProcessID: 123, pasteboard: pasteboard,
                    frontmostProcessID: { frontmost }, accessibilityGranted: { true },
                    waitForModifiers: { frontmost = 456 }, sendPaste: { posts += 1; return true }, validate: validate)
            }
            controller.repasteLastDictation()
            await controller.transcriptionTask?.value
            XCTAssertEqual(posts, 0)
            XCTAssertEqual(pasteboard.string(forType: .string), "Paste in the intended editor")
            XCTAssertEqual(controller.state, .error("Copied to clipboard — the target app changed"))
            let records = try await repository.records(query: "", limit: 10)
            XCTAssertEqual(records.count, 1)
        }
    }

    private func dictation(_ text: String) -> CompletedDictation {
        CompletedDictation(rawText: text, finalText: text, appBundleID: nil, appName: nil, modelID: "test", durationSeconds: 1)
    }

    func testRepasteRefusesAnotherFieldInTheSameAppAndReleasesObservation() async throws {
        var current = true
        var released = false
        let destination = SelectionDestination(
            field: SelectionField(processID: 42, appName: "Test", identity: .synthetic(UUID())),
            range: CFRange(location: 4, length: 0), validate: { current }, stopObserving: { released = true })
        try await withController(destination: destination) { controller, history, _, _, _, setPaste in
            await history.deliver(self.dictation("Only for this field")) { _ in }
            setPaste { _, target, _, validate in
                XCTAssertTrue(target.field === destination)
                XCTAssertNil(target.learning)
                try validate()
                current = false
                try validate()
                XCTFail("Pasted into a different field")
            }
            controller.repasteLastDictation()
            await controller.transcriptionTask?.value
            XCTAssertTrue(released)
            XCTAssertEqual(controller.state, .error(TextInserter.InsertError.destinationNoLongerValid.localizedDescription))
        }
    }

    func testReleaseHidesIndicatorBeforeTranscriptionAndKeepsCleanedDeliveryAndOriginalHistory() async throws {
        try await withController(cleanHold: true) { controller, history, repository, model, correction, setPaste in
            let raw = "Ah, I still see um those those words inside of the transcription."
            let cleaned = "I still see those words inside of the transcription."
            model.transcript = raw
            var pasted: [String] = []
            setPaste { text, _, _, validate in
                try validate()
                pasted.append(text)
            }
            for (trigger, expected) in [(CaptureTrigger.pushToTalk, cleaned), (.toggle, raw)] {
                controller.beginRecording(trigger: trigger)
                let indicator = try XCTUnwrap(controller.hud.panel)
                XCTAssertTrue(indicator.isVisible)
                if trigger == .pushToTalk { controller.pushToTalkUp() }
                else { controller.finishRecording() }
                XCTAssertFalse(indicator.isVisible)
                XCTAssertNil(controller.hud.panel)
                await controller.transcriptionTask?.value
                await history.pendingSave?.value
                XCTAssertEqual(controller.state, .idle)
                XCTAssertFalse(indicator.isVisible)
                XCTAssertNil(controller.hud.panel)
                let records = try await repository.records(query: "", limit: 1)
                XCTAssertEqual(records.first?.rawText, raw)
                XCTAssertEqual(records.first?.finalText, expected)
            }
            XCTAssertEqual(pasted, [cleaned, raw])
            XCTAssertEqual(correction.requests, 2)
        }
    }

    private func withController(
        destination: SelectionDestination? = nil,
        cleanHold: Bool = false,
        _ body: (DictationController, DictationHistory, SQLiteHistoryRepository,
                 CancellationModel, CancellationCorrection, (@escaping DictationController.Paste) -> Void) async throws -> Void
    ) async throws {
        let suite = "DictationControls.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: "playFeedbackSounds")
        if cleanHold {
            defaults.set(DictationCleanupMode.removeFillers.rawValue,
                         forKey: DictationCleanupMode.preferenceKey(for: .pushToTalk))
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let repository = SQLiteHistoryRepository(directory: directory)
        let history = DictationHistory(repository: repository, notifications: FakeNotifications(), defaults: defaults)
        await history.start().value
        let model = CancellationModel()
        let correction = CancellationCorrection()
        var paste: DictationController.Paste = { _, _, _, _ in XCTFail("Unexpected paste") }
        let controller = DictationController(modelManager: model, history: history,
            dictionary: UserDictionary(repository: repository), cloudCorrection: correction,
            recorder: CancellationRecorder(),
            hud: DictationHUDController(defaults: defaults, screen: { NSRect(x: 0, y: 0, width: 800, height: 600) }),
            defaults: defaults, microphoneGranted: { true },
            microphoneUndetermined: { false }, frontmostApplication: { nil }, repasteDestination: { destination },
            paste: { text, target, keep, validate in try await paste(text, target, keep, validate) })
        try await body(controller, history, repository, model, correction, { paste = $0 })
    }

    func testEscapeDiscardsEveryCaptureAndOriginalReleaseCannotReviveIt() async throws {
        for trigger: CaptureTrigger in [.pushToTalk, .toggle, .notePushToTalk, .noteToggle] {
            let suite = "RecordingCancellation.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(false, forKey: "playFeedbackSounds")
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer {
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: directory)
            }
            let repository = SQLiteHistoryRepository(directory: directory)
            let history = DictationHistory(repository: repository, notifications: FakeNotifications(), defaults: defaults)
            await history.start().value
            let recorder = CancellationRecorder()
            let model = CancellationModel()
            let correction = CancellationCorrection()
            var pastes = 0
            let controller = DictationController(modelManager: model, history: history,
                dictionary: UserDictionary(repository: repository), cloudCorrection: correction,
                recorder: recorder,
                hud: DictationHUDController(defaults: defaults, screen: { NSRect(x: 0, y: 0, width: 800, height: 600) }),
                defaults: defaults, microphoneGranted: { true },
                microphoneUndetermined: { false }, frontmostApplication: { nil }, repasteDestination: { nil },
                paste: { _, _, _, _ in pastes += 1 })
            let monitor = ModifierHotkeyMonitor(keys: { (.none, .none) })
            monitor.onEscape = { controller.cancelRecording() }
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))

            XCTAssertFalse(monitor.handle(escape), "Escape passes through when idle")
            controller.beginRecording(trigger: trigger)
            XCTAssertEqual(controller.state, .recording)
            XCTAssertTrue(monitor.handle(escape))
            controller.pushToTalkUp()
            controller.finishRecording()
            await controller.transcriptionTask?.value
            await history.pendingSave?.value
            XCTAssertEqual(controller.state, .idle)
            XCTAssertEqual(recorder.stops, 1)
            XCTAssertEqual(model.transcriptions, 0)
            XCTAssertEqual(correction.requests, 0)
            XCTAssertEqual(pastes, 0)
            XCTAssertTrue(history.recent.isEmpty)
            let records = try await repository.records(query: "", limit: 10)
            let notes = try await repository.notes(query: "", remindersOnly: false, limit: 10)
            XCTAssertTrue(records.isEmpty)
            XCTAssertTrue(notes.isEmpty)
            XCTAssertFalse(monitor.handle(escape))

            controller.beginRecording(trigger: .notePushToTalk)
            XCTAssertEqual(controller.state, .recording, "The next normal capture starts")
            controller.finishRecording()
            await controller.transcriptionTask?.value
            await history.pendingSave?.value
            XCTAssertEqual(model.transcriptions, 1)
            let nextNotes = try await repository.notes(query: "", remindersOnly: false, limit: 10)
            XCTAssertEqual(nextNotes.map(\.text), ["A normal note"])
            XCTAssertEqual(correction.requests, 0)

            controller.beginRecording(trigger: trigger)
            recorder.onInterrupted?("Microphone disconnected")
            controller.pushToTalkUp()
            controller.finishRecording()
            await controller.transcriptionTask?.value
            XCTAssertEqual(controller.state, .error("Microphone disconnected"))
            XCTAssertEqual(model.transcriptions, 1, "A disconnected capture is discarded")
            XCTAssertEqual(pastes, 0)
            controller.beginRecording(trigger: trigger)
            recorder.failAtStop = true
            controller.finishRecording()
            await controller.transcriptionTask?.value
            XCTAssertEqual(controller.state, .error(AudioRecorder.RecorderError.inputChanged.localizedDescription))
            XCTAssertEqual(model.transcriptions, 1)
            recorder.failAtStop = false
            controller.beginRecording(trigger: .notePushToTalk)
            XCTAssertEqual(controller.state, .recording)
            controller.cancelRecording()
        }
    }
}

@MainActor
private final class CancellationRecorder: AudioRecording {
    let microphoneLevel: Float = 0
    var onInterrupted: ((String) -> Void)?
    var stops = 0
    var failAtStop = false
    func start() throws {}
    func stop() throws -> [Float] {
        stops += 1
        if failAtStop { throw AudioRecorder.RecorderError.inputChanged }
        return [Float](repeating: 0.1, count: 16_000)
    }
}

@MainActor
private final class CancellationModel: DictationTranscribing {
    let isReady = true
    let selectedModelID = "isolated-test-model"
    var transcriptions = 0
    var transcript = "A normal note"
    func transcribe(_ samples: [Float]) async throws -> String {
        transcriptions += 1
        return transcript
    }
}

@MainActor
private final class CancellationCorrection: CloudCorrecting {
    var requests = 0
    func correct(_ text: String, dictionaryTerms: [String], protectedRanges: [Range<String.Index>],
                 appBundleID: String?, appName: String?) async -> CorrectionOutcome {
        requests += 1
        return CorrectionOutcome(outputText: text)
    }
}
