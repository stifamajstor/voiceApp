import AppKit
import SwiftUI
import XCTest
@testable import VoiceApp

@MainActor
final class SelectionPreviewTests: XCTestCase {
    func testRetryAfterNoSpeechKeepsDisplayedSelection() async {
        let fixture = PreviewFixture()
        let original = fixture.selectionText
        let controller = fixture.makeController()
        controller.toggleRecording()
        fixture.selectionText = "different selection"
        for result in ["", " \n", " [BLANK_AUDIO]\n", "(silence)"] {
            fixture.transcript = result
            controller.toggleRecording()
            await controller.transcriptionTask?.value
            guard case .retry(let source, .noSpeech) = controller.phase else { return XCTFail("Expected retry") }
            XCTAssertEqual(source?.text, original)
            XCTAssertFalse(controller.isBusy)
            controller.retryRecording()
            XCTAssertTrue(controller.isRecording)
        }
        fixture.transcript = "Summarize"
        controller.toggleRecording()
        await controller.transcriptionTask?.value
        guard case .preview(let draft, nil) = controller.phase else { return XCTFail("Expected preview") }
        XCTAssertEqual(draft.prompt, "Instruction:\nSummarize\n\nSelected text (verbatim):\n" + original)
        XCTAssertEqual(draft.source?.field, fixture.sourceField)
        XCTAssertEqual(fixture.selectionReads, 1)
        XCTAssertTrue(fixture.pasted.isEmpty)
    }

    func testShortRecordingStopsOnceAndKeepsSelectionForRetry() async {
        let fixture = PreviewFixture()
        fixture.sampleCount = 100
        let controller = fixture.makeController()
        controller.toggleRecording()
        controller.toggleRecording()
        XCTAssertEqual(fixture.recordingsStopped, 1)
        XCTAssertNil(controller.transcriptionTask)
        guard case .retry(let source, .tooShort) = controller.phase else { return XCTFail("Expected retry") }
        XCTAssertEqual(source?.text, fixture.selectionText)
        controller.canBeginCapture = { false }
        controller.retryRecording()
        controller.continueWithVoiceOnly()
        XCTAssertEqual(fixture.recordingsStarted, 1)
        controller.canBeginCapture = { true }
        fixture.sampleCount = 8_000
        controller.retryRecording()
        controller.finishRecording()
        await controller.transcriptionTask?.value
        guard case .preview(let draft, nil) = controller.phase else { return XCTFail("Expected preview") }
        XCTAssertEqual(draft.source?.text, fixture.selectionText)
        XCTAssertEqual(fixture.selectionReads, 1)
        XCTAssertEqual(fixture.recordingsStopped, 2)
    }

    func testFreshShortcutReplacesRetrySnapshotAndCancelDiscardsIt() async {
        let fixture = PreviewFixture()
        fixture.transcript = ""
        let controller = fixture.makeController()
        await fixture.record(controller)
        fixture.selectionText = "new selection"
        await fixture.record(controller)
        guard case .retry(let source, _) = controller.phase else { return XCTFail("Expected retry") }
        XCTAssertEqual(source?.text, "new selection")
        XCTAssertEqual(fixture.selectionReads, 2)
        controller.cancel()
        controller.retryRecording()
        guard case .idle = controller.phase else { return XCTFail("Cancel must discard retry") }
        XCTAssertEqual(fixture.recordingsStarted, 2)
        XCTAssertEqual(fixture.recordingsStopped, 2)
    }

    func testChoosingVoiceOnlyFromRetryDropsSelectionAcrossAttempts() async {
        let fixture = PreviewFixture()
        fixture.transcript = ""
        let controller = fixture.makeController()
        await fixture.record(controller)
        controller.continueWithVoiceOnly()
        controller.finishRecording()
        await controller.transcriptionTask?.value
        guard case .retry(nil, .noSpeech) = controller.phase else { return XCTFail("Expected voice-only retry") }
        fixture.transcript = "New prompt"
        controller.retryRecording()
        controller.finishRecording()
        await controller.transcriptionTask?.value
        guard case .preview(let draft, nil) = controller.phase else { return XCTFail("Expected preview") }
        XCTAssertEqual(draft.prompt, "New prompt")
        XCTAssertEqual(fixture.selectionReads, 1)
    }

    func testSyntheticRetryPanelShowsMultilineSelection() async throws {
        let fixture = PreviewFixture()
        fixture.selectionText = String(repeating: "    print(\"synthetic\")\n", count: 25)
        fixture.transcript = ""
        let controller = fixture.makeController()
        await fixture.record(controller)
        guard case .retry = controller.phase else { return XCTFail("Expected retry") }
        let panel = NonActivatingPanel(size: NSSize(width: 520, height: 480))
        defer { panel.close() }
        panel.contentView = NSHostingView(rootView: SelectionPreviewView(controller: controller))
        try SyntheticUIEvidence.render(try XCTUnwrap(panel.contentView), named: "selection-retry")
    }

    func testPendingPreviewSurvivesShortcutAndCannotPasteDuringOtherDelivery() async {
        let fixture = PreviewFixture()
        let controller = fixture.makeController()
        await fixture.record(controller)
        fixture.selectionError = SelectionAccessError.noSelection
        controller.toggleRecording()
        XCTAssertEqual(fixture.selectionReads, 1)
        controller.chooseDestination()
        controller.canBeginCapture = { false }
        await controller.pastePreview()
        XCTAssertTrue(fixture.pasted.isEmpty)
        controller.canBeginCapture = { true }
        await controller.pastePreview()
        XCTAssertEqual(fixture.pasted.count, 1)
        controller.cancel()
    }

    func testInterruptedSelectionDoesNotTranscribeOrLeaveEscapeArmed() {
        let fixture = PreviewFixture()
        let controller = fixture.makeController()
        var armed = false
        controller.recordingChanged = { armed = $0 }
        controller.toggleRecording()
        XCTAssertTrue(armed)
        controller.interruptRecording("Input lost")
        controller.finishRecording()
        XCTAssertFalse(armed)
        XCTAssertEqual(fixture.recordingsStopped, 1)
        XCTAssertNil(controller.transcriptionTask)
        guard case .unavailable("Input lost") = controller.phase else { return XCTFail("Expected capture failure") }
    }

    func testExplicitSelectionPreservesCodeAndOnlyPastesAfterDestinationAndCommand() async {
        let fixture = PreviewFixture()
        let code = "\tfunc sample() {\n    print(\"quoted `text`\")\n}\n"
        fixture.selectionText = code
        let controller = fixture.makeController()
        XCTAssertEqual(fixture.selectionReads, 0)
        controller.toggleRecording()
        XCTAssertEqual(fixture.selectionReads, 1)
        XCTAssertTrue(fixture.pasted.isEmpty)
        controller.finishRecording()
        await controller.transcriptionTask?.value
        guard case .preview(let draft, nil) = controller.phase else { return XCTFail("Expected review") }
        XCTAssertEqual(draft.source?.text, code)
        XCTAssertEqual(draft.instruction, "Explain this code")
        XCTAssertEqual(draft.prompt, "Instruction:\nExplain this code\n\nSelected text (verbatim):\n" + code)
        await controller.pastePreview()
        XCTAssertTrue(fixture.pasted.isEmpty)
        controller.chooseDestination()
        XCTAssertTrue(fixture.pasted.isEmpty)
        await controller.pastePreview()
        await controller.pastePreview()
        XCTAssertEqual(fixture.pasted, [draft.prompt])
        XCTAssertEqual(fixture.selectionReads, 1)
        XCTAssertEqual(fixture.selectionText, code)
        if case .pasted = controller.phase {} else { XCTFail("Expected pasted state") }
        controller.cancel()
    }

    func testMissingPermissionSecureInputAndMissingSelectionRequireExplicitVoiceOnly() async {
        for error in [SelectionAccessError.permission, .secureInput, .unavailable, .noSelection] {
            let fixture = PreviewFixture()
            fixture.selectionError = error
            let controller = fixture.makeController()
            controller.toggleRecording()
            guard case .unavailable(let reason) = controller.phase else { return XCTFail("Expected explicit refusal") }
            XCTAssertEqual(reason, error.localizedDescription)
            XCTAssertEqual(fixture.recordingsStarted, 0)
            XCTAssertTrue(fixture.pasted.isEmpty)
            controller.continueWithVoiceOnly()
            controller.finishRecording()
            await controller.transcriptionTask?.value
            guard case .preview(let draft, nil) = controller.phase else { return XCTFail("Expected voice-only preview") }
            XCTAssertNil(draft.source)
            XCTAssertEqual(draft.prompt, "Explain this code")
            XCTAssertEqual(fixture.selectionReads, 1)
            controller.cancel()
        }
    }

    func testCancelDiscardsSnapshotAndNewInvocationCannotReuseIt() async {
        let fixture = PreviewFixture()
        let controller = fixture.makeController()
        controller.toggleRecording()
        controller.cancel()
        XCTAssertEqual(fixture.recordingsStopped, 1)
        fixture.selectionError = SelectionAccessError.noSelection
        controller.toggleRecording()
        controller.continueWithVoiceOnly()
        controller.finishRecording()
        await controller.transcriptionTask?.value
        guard case .preview(let draft, nil) = controller.phase else { return XCTFail("Expected voice-only preview") }
        XCTAssertNil(draft.source)
        XCTAssertEqual(fixture.selectionReads, 2)
        XCTAssertTrue(fixture.pasted.isEmpty)
        controller.cancel()
    }

    func testSameSourceAndAnySelectedDestinationAreRefused() async {
        let fixture = PreviewFixture()
        let controller = fixture.makeController()
        await fixture.record(controller)
        fixture.destinationField = fixture.sourceField
        controller.chooseDestination()
        await controller.pastePreview()
        XCTAssertTrue(fixture.pasted.isEmpty)
        XCTAssertEqual(controller.message, SelectionAccessError.sourceDestination.localizedDescription)
        fixture.destinationField = PreviewFixture.field(processID: 2)
        fixture.destinationRange = CFRange(location: 1, length: 3)
        controller.chooseDestination()
        await controller.pastePreview()
        XCTAssertTrue(fixture.pasted.isEmpty)
        controller.cancel()
    }

    func testFocusOrDocumentChangeRequiresChoosingAgainAndNeverPastes() async {
        let fixture = PreviewFixture()
        let controller = fixture.makeController()
        await fixture.record(controller)
        controller.chooseDestination()
        fixture.destinationCurrent = false
        await controller.pastePreview()
        XCTAssertTrue(fixture.pasted.isEmpty)
        XCTAssertEqual(controller.message, SelectionAccessError.stale.localizedDescription)
        fixture.destinationCurrent = true
        await controller.pastePreview()
        XCTAssertTrue(fixture.pasted.isEmpty, "Returning to a field must not restore a stale destination")
        controller.chooseDestination()
        await controller.pastePreview()
        XCTAssertEqual(fixture.pasted.count, 1)
        controller.cancel()
    }

    func testPasteIsConsumedBeforeSuspensionAndCancelInvalidatesPendingPaste() async {
        let fixture = PreviewFixture()
        fixture.suspendPaste = true
        let controller = fixture.makeController()
        await fixture.record(controller)
        controller.chooseDestination()
        let first = Task { await controller.pastePreview() }
        for _ in 0..<30 where fixture.pasteGate == nil { await Task.yield() }
        XCTAssertNotNil(fixture.pasteGate)
        await controller.pastePreview()
        XCTAssertEqual(fixture.pasteCalls, 1)
        controller.cancel()
        fixture.pasteGate?.resume()
        fixture.pasteGate = nil
        await first.value
        XCTAssertTrue(fixture.pasted.isEmpty)
        if case .idle = controller.phase {} else { XCTFail("Canceled paste must stay canceled") }
    }

    func testBusyDictationPreventsSelectionReadsAndRecording() {
        let fixture = PreviewFixture()
        let controller = fixture.makeController()
        controller.canBeginCapture = { false }
        controller.toggleRecording()
        XCTAssertEqual(fixture.selectionReads, 0)
        XCTAssertEqual(fixture.recordingsStarted, 0)
        XCTAssertFalse(controller.isBusy)
    }

    func testCancelDuringTranscriptionDiscardsLateResultAndKeepsInferenceBusyUntilItFinishes() async {
        let fixture = PreviewFixture()
        fixture.suspendTranscription = true
        let controller = fixture.makeController()
        controller.toggleRecording()
        controller.finishRecording()
        let pending = controller.transcriptionTask
        for _ in 0..<30 where fixture.transcriptionGate == nil { await Task.yield() }
        XCTAssertNotNil(fixture.transcriptionGate)
        controller.cancel()
        XCTAssertTrue(controller.isBusy)
        controller.toggleRecording()
        XCTAssertEqual(fixture.selectionReads, 1)
        fixture.transcriptionGate?.resume(returning: "Late instruction must be discarded")
        fixture.transcriptionGate = nil
        await pending?.value
        XCTAssertFalse(controller.isBusy)
        if case .idle = controller.phase {} else { XCTFail("Late result must stay discarded") }
    }

    func testSyntheticPreviewHostsMultilinePromptWithoutBecomingKey() async throws {
        let fixture = PreviewFixture()
        let controller = fixture.makeController()
        await fixture.record(controller)
        let panel = NonActivatingPanel(size: NSSize(width: 520, height: 480))
        panel.contentView = NSHostingView(rootView: SelectionPreviewView(controller: controller))
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertEqual(panel.contentView?.bounds.width, 520)
        XCTAssertTrue(fixture.pasted.isEmpty)
        try SyntheticUIEvidence.render(try XCTUnwrap(panel.contentView), named: "selection-preview")
        panel.close()
        controller.cancel()
    }
}

@MainActor
private final class PreviewFixture {
    var selectionText = "    print(\"synthetic\")\n"
    var selectionError: Error?
    let sourceField = field(processID: 1)
    var destinationField = field(processID: 2)
    var destinationRange = CFRange(location: 5, length: 0)
    var destinationCurrent = true
    var selectionReads = 0
    var recordingsStarted = 0
    var recordingsStopped = 0
    var sampleCount = 8_000
    var transcript = "  Explain this code\n"
    var pasteCalls = 0
    var pasted: [String] = []
    var suspendPaste = false
    var pasteGate: CheckedContinuation<Void, Never>?
    var suspendTranscription = false
    var transcriptionGate: CheckedContinuation<String, Never>?

    static func field(processID: pid_t) -> SelectionField {
        SelectionField(processID: processID, appName: "Synthetic editor", identity: .synthetic(UUID()))
    }

    func makeController() -> SelectionPreviewController {
        SelectionPreviewController(dependencies: .init(
            captureSelection: {
                self.selectionReads += 1
                if let error = self.selectionError { throw error }
                return SelectionSource(text: self.selectionText, field: self.sourceField)
            },
            chooseDestination: { _ in
                SelectionDestination(field: self.destinationField, range: self.destinationRange,
                                     validate: { self.destinationCurrent })
            },
            startRecording: { self.recordingsStarted += 1 },
            stopRecording: {
                self.recordingsStopped += 1
                return [Float](repeating: 0.1, count: self.sampleCount)
            },
            transcribe: { _ in
                if self.suspendTranscription { return await withCheckedContinuation { self.transcriptionGate = $0 } }
                return self.transcript
            },
            paste: { prompt, destination in
                self.pasteCalls += 1
                if self.suspendPaste { await withCheckedContinuation { self.pasteGate = $0 } }
                guard destination.isCurrent else { throw SelectionAccessError.stale }
                self.pasted.append(prompt)
            },
            screen: { NSRect(x: 0, y: 0, width: 1200, height: 800) }
        ), presentsPanel: false)
    }

    func record(_ controller: SelectionPreviewController) async {
        controller.toggleRecording()
        controller.finishRecording()
        await controller.transcriptionTask?.value
    }
}
