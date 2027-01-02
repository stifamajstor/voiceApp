import AppKit
import SwiftUI
import VoiceAppCore

struct SelectionDraft {
    let source: SelectionSource?
    let instruction: String

    var prompt: String {
        guard let source else { return instruction }
        return "Instruction:\n" + instruction + "\n\nSelected text (verbatim):\n" + source.text
    }
}

@MainActor
final class SelectionPreviewController: ObservableObject {
    enum RetryReason {
        case tooShort, noSpeech
    }

    enum Phase {
        case idle
        case unavailable(String)
        case retry(SelectionSource?, RetryReason)
        case recording(SelectionSource?)
        case transcribing(SelectionSource?)
        case preview(SelectionDraft, SelectionDestination?)
        case pasting
        case pasted
    }

    struct Dependencies {
        var captureSelection: () throws -> SelectionSource
        var chooseDestination: (SelectionField?) throws -> SelectionDestination
        var startRecording: () throws -> Void
        var stopRecording: () throws -> [Float]
        var transcribe: ([Float]) async throws -> String
        var paste: (String, SelectionDestination) async throws -> Void
        var screen: () -> NSRect
    }

    @Published private(set) var phase: Phase = .idle {
        didSet { recordingChanged?(isRecording) }
    }
    var recordingChanged: ((Bool) -> Void)?
    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }
    @Published private(set) var message: String?
    private(set) var panel: NonActivatingPanel?
    var canBeginCapture: () -> Bool = { true }
    private let dependencies: Dependencies
    private let presentsPanel: Bool
    private(set) var transcriptionTask: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var generation = UUID()
    private var activeDestination: SelectionDestination?

    init(dependencies: Dependencies, presentsPanel: Bool = true) {
        self.dependencies = dependencies
        self.presentsPanel = presentsPanel
    }

    convenience init(modelManager: any DictationTranscribing) {
        let recorder = AudioRecorder()
        self.init(dependencies: Dependencies(
            captureSelection: { try SelectionAccessibility.captureSelection() },
            chooseDestination: { try SelectionAccessibility.chooseDestination(excluding: $0) },
            startRecording: {
                guard modelManager.isReady else { throw PreviewError.modelUnavailable }
                try recorder.start()
            },
            stopRecording: { try recorder.stop() },
            transcribe: { try await modelManager.transcribe($0) },
            paste: { prompt, destination in
                try await TextInserter.insert(prompt, targetProcessID: destination.field.processID,
                                              validateTarget: { destination.isCurrent })
            },
            screen: { FocusPrivacy.intendedScreen() }
        ))
        recorder.onInterrupted = { [weak self] reason in self?.interruptRecording(reason) }
    }

    func interruptRecording(_ reason: String) {
        guard isRecording else { return }
        cancel()
        phase = .unavailable(reason)
        present()
    }

    var isBusy: Bool {
        if transcriptionTask != nil { return true }
        switch phase {
        case .recording, .transcribing, .pasting: return true
        default: return false
        }
    }

    func toggleRecording() {
        if case .recording = phase { finishRecording(); return }
        guard !isBusy, canBeginCapture() else { return }
        if case .preview = phase {
            message = "Paste or cancel this preview before recording another instruction."
            return
        }
        cancel()
        do { beginRecording(source: try dependencies.captureSelection()) }
        catch { phase = .unavailable(error.localizedDescription); present() }
    }

    func retryRecording() {
        guard case .retry(let source, _) = phase, canBeginCapture() else { return }
        beginRecording(source: source)
    }

    func continueWithVoiceOnly() {
        switch phase {
        case .unavailable, .retry(.some, _):
            guard canBeginCapture() else { return }
            beginRecording(source: nil)
        default: return
        }
    }

    private func beginRecording(source: SelectionSource?) {
        message = nil
        do {
            try dependencies.startRecording()
            phase = .recording(source)
            present()
            timeout?.cancel()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(DictationController.maximumDuration))
                guard !Task.isCancelled else { return }
                self?.finishRecording()
            }
        } catch { phase = .unavailable(error.localizedDescription); present() }
    }

    func finishRecording() {
        guard case .recording(let source) = phase else { return }
        timeout?.cancel()
        let samples: [Float]
        do { samples = try dependencies.stopRecording() }
        catch {
            phase = .unavailable(error.localizedDescription)
            return
        }
        guard Double(samples.count) / AudioRecorder.targetSampleRate >= DictationController.minimumDuration else {
            phase = .retry(source, .tooShort)
            return
        }
        phase = .transcribing(source)
        let id = generation
        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            defer { self.transcriptionTask = nil }
            do {
                let raw = try await self.dependencies.transcribe(samples)
                guard !Task.isCancelled, self.generation == id,
                      case .transcribing(let currentSource) = self.phase else { return }
                let instruction = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !instruction.isEmpty, !DictationDelivery.isNonSpeechMarker(instruction) else {
                    self.phase = .retry(currentSource, .noSpeech)
                    return
                }
                self.phase = .preview(SelectionDraft(source: currentSource, instruction: instruction), nil)
                self.message = "Focus a different field, choose the destination shortcut, then use Paste preview."
            } catch {
                guard !Task.isCancelled, self.generation == id else { return }
                self.phase = .unavailable("Instruction transcription failed. \(error.localizedDescription)")
            }
        }
    }

    func chooseDestination() {
        guard case .preview(let draft, let previous) = phase else { return }
        previous?.cancel()
        phase = .preview(draft, nil)
        do {
            let destination = try dependencies.chooseDestination(draft.source?.field)
            guard destination.field != draft.source?.field else {
                destination.cancel()
                throw SelectionAccessError.sourceDestination
            }
            guard destination.range.length == 0, destination.isCurrent else {
                destination.cancel()
                throw SelectionAccessError.stale
            }
            phase = .preview(draft, destination)
            message = "Destination chosen. Use Paste preview to insert once."
        } catch { message = error.localizedDescription }
    }

    func pastePreview() async {
        guard canBeginCapture(), case .preview(let draft, let destination?) = phase else { return }
        guard destination.isCurrent else {
            destination.cancel()
            phase = .preview(draft, nil)
            message = SelectionAccessError.stale.localizedDescription
            return
        }
        let id = generation
        activeDestination = destination
        phase = .pasting
        do {
            try await dependencies.paste(draft.prompt, destination)
            guard generation == id else { return }
            phase = .pasted
            message = "Prompt pasted. The selection source was not edited."
        } catch {
            guard generation == id else { return }
            phase = .preview(draft, nil)
            message = error.localizedDescription
        }
        destination.cancel()
        activeDestination = nil
    }

    func cancel() {
        generation = UUID()
        if case .recording = phase { _ = try? dependencies.stopRecording() }
        if case .preview(_, let destination) = phase { destination?.cancel() }
        activeDestination?.cancel()
        activeDestination = nil
        transcriptionTask?.cancel()
        timeout?.cancel()
        timeout = nil
        phase = .idle
        message = nil
        panel?.orderOut(nil)
    }

    private func present() {
        guard presentsPanel else { return }
        if panel == nil {
            let panel = NonActivatingPanel(size: NSSize(width: 520, height: 480))
            panel.contentView = NSHostingView(rootView: SelectionPreviewView(controller: self))
            self.panel = panel
        }
        guard let panel else { return }
        panel.setFrame(HUDPosition.top.frame(size: panel.frame.size, in: dependencies.screen()), display: true)
        panel.orderFrontRegardless()
    }

    private enum PreviewError: LocalizedError {
        case modelUnavailable
        var errorDescription: String? {
            "No speech model is ready. Choose one in Settings."
        }
    }
}
