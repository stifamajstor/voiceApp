import AppKit
import Foundation
import VoiceAppCore

@MainActor
protocol DictationTranscribing: AnyObject {
    var isReady: Bool { get }
    var selectedModelID: String { get }
    func transcribe(_ samples: [Float]) async throws -> String
}

extension ModelManager: DictationTranscribing {}

/// Orchestrates hotkey -> record -> transcribe -> cloud correct -> paste.
///
/// Capture stays busy through transcription, correction and paste. A shortcut during
/// correction plays Basso when feedback sounds are enabled; its key-up cannot cancel another recording.
@MainActor
final class DictationController: ObservableObject {
    typealias State = DictationSessionCoordinator.State

    @Published private(set) var state: State = .idle {
        didSet { hotkeys.setRecording(state == .recording || selectionPreview.isRecording) }
    }
    let hud: DictationHUDController
    let selectionPreview: SelectionPreviewController
    private let selectionShortcuts = SelectionShortcuts()

    /// Recordings shorter than this are treated as accidental taps and dropped.
    static let minimumDuration: TimeInterval = 0.3
    /// Safety net for a lost key-up / forgotten toggle session.
    static let maximumDuration: TimeInterval = 300
    private static let errorDisplayDuration: Duration = .seconds(3)

    enum HoldSource { case shortcut, modifier }
    private var holdSource: HoldSource = .shortcut
    private var cleanupMode: DictationCleanupMode = .verbatim
    private var recordingAppBundleID: String?
    private var recordingAppName: String?

    private let modelManager: any DictationTranscribing
    private let delivery: DictationDelivery
    private let history: DictationHistory
    struct PasteTarget {
        let app: NSRunningApplication?
        let learning: CorrectionLearning?
        var field: SelectionDestination? = nil
    }
    typealias Paste = @MainActor (String, PasteTarget, Bool, @MainActor () throws -> Void) async throws -> Void
    private let paste: Paste
    private let correctionLearning: CorrectionLearning?
    let session = DictationSessionCoordinator()
    private let recorder: any AudioRecording
    private let defaults: UserDefaults
    private let microphoneGranted: () -> Bool
    private let microphoneUndetermined: () -> Bool
    private let repasteDestination: @MainActor () throws -> SelectionDestination?
    private let frontmostApplication: () -> NSRunningApplication?
    private let hotkeys = HotkeyManager()
    private let modifierHotkeys = ModifierHotkeyMonitor()

    private var started = false
    private var isRequestingMicrophone = false
    private var errorClearTask: Task<Void, Never>?
    private var maxDurationTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private(set) var transcriptionTask: Task<Void, Never>?
    var isQuitting = false {
        didSet {
            if isQuitting {
                cancelRecording()
                selectionPreview.cancel()
                hud.dismiss()
            }
        }
    }
    private var promptedAccessibilityThisLaunch = false

    init(
        modelManager: any DictationTranscribing,
        history: DictationHistory,
        dictionary: UserDictionary,
        cloudCorrection: any CloudCorrecting,
        correctionLearning: CorrectionLearning? = nil,
        recorder: (any AudioRecording)? = nil,
        hud: DictationHUDController? = nil,
        defaults: UserDefaults = .standard,
        microphoneGranted: @escaping () -> Bool = { Permissions.microphoneGranted },
        microphoneUndetermined: @escaping () -> Bool = { Permissions.microphoneUndetermined },
        frontmostApplication: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
        repasteDestination: @escaping @MainActor () throws -> SelectionDestination? = {
            guard Permissions.accessibilityGranted else { return nil }
            return try SelectionAccessibility.chooseDestination(excluding: nil)
        },
        paste: @escaping Paste = { text, target, keep, validate in
            try await TextInserter.insert(text, keepOnClipboard: keep, targetProcessID: target.app?.processIdentifier,
                                          appBundleID: target.app?.bundleIdentifier, correctionLearning: target.learning,
                                          validate: validate,
                                          validateTarget: target.field.map { field in { field.isCurrent } })
        }
    ) {
        self.modelManager = modelManager
        self.hud = hud ?? DictationHUDController(defaults: defaults)
        self.history = history
        self.paste = paste
        self.recorder = recorder ?? AudioRecorder()
        self.defaults = defaults
        self.microphoneGranted = microphoneGranted
        self.microphoneUndetermined = microphoneUndetermined
        self.frontmostApplication = frontmostApplication
        self.repasteDestination = repasteDestination
        self.selectionPreview = SelectionPreviewController(modelManager: modelManager)
        self.correctionLearning = correctionLearning
        self.delivery = DictationDelivery(
            history: history,
            dictionary: dictionary,
            cloudCorrection: cloudCorrection
        )
        self.recorder.onInterrupted = { [weak self] message in
            guard let self, self.cancelRecording() else { return }
            self.showError(message)
        }
        selectionPreview.recordingChanged = { [weak self] recording in
            guard let self else { return }
            if recording { self.hud.dismiss() }
            self.hotkeys.setRecording(recording || self.state == .recording)
        }
        selectionPreview.canBeginCapture = { [weak self] in
            guard let self else { return false }
            return !self.isQuitting && !self.isRequestingMicrophone && self.session.canBeginRecording()
        }
    }

    /// Registers the global hotkeys. Idempotent.
    func start() {
        guard !started else { return }
        started = true
        MicrophoneSelection.shared.startMonitoring()
        selectionShortcuts.register(controller: selectionPreview)
        hotkeys.register(
            onPushToTalkDown: { [weak self] in self?.pushToTalkDown() },
            onPushToTalkUp: { [weak self] in self?.pushToTalkUp() },
            onToggle: { [weak self] in self?.toggle() },
            onNoteDown: { [weak self] in self?.beginRecording(trigger: .notePushToTalk) },
            onNoteUp: { [weak self] in
                guard let self, self.session.activeTrigger == .notePushToTalk else { return }
                self.finishRecording()
            },
            onNoteToggle: { [weak self] in self?.toggle(trigger: .noteToggle) },
            onRepaste: { [weak self] in self?.repasteLastDictation() },
            onCancel: { [weak self] in self?.cancelRecording() }
        )
        modifierHotkeys.onPushToTalkDown = { [weak self] in self?.beginRecording(trigger: .pushToTalk, source: .modifier) }
        modifierHotkeys.onPushToTalkUp = { [weak self] in self?.pushToTalkUp(source: .modifier) }
        modifierHotkeys.onPushToTalkCancel = { [weak self] in self?.cancelPushToTalk() }
        modifierHotkeys.onToggle = { [weak self] in self?.toggle() }
        modifierHotkeys.onEscape = { [weak self] in self?.cancelRecording() ?? false }
        modifierHotkeys.start()
    }

    // MARK: Hotkey handlers

    private func pushToTalkDown() {
        // While capture or delivery is busy, a new press cannot start another recording;
        // because no session is attributed to push-to-talk, its key-up will be ignored as well.
        beginRecording(trigger: .pushToTalk)
    }

    func pushToTalkUp(source: HoldSource = .shortcut) {
        guard source == holdSource else { return }
        guard session.state == .recording, session.activeTrigger == .pushToTalk else { return }
        finishRecording()
    }

    /// The push-to-talk modifier turned out to be part of a key combo: discard, don't transcribe.
    private func cancelPushToTalk() {
        guard holdSource == .modifier else { return }
        guard session.state == .recording, session.activeTrigger == .pushToTalk else { return }
        cancelRecording()
    }

    @discardableResult
    func cancelRecording() -> Bool {
        if selectionPreview.isRecording {
            selectionPreview.cancel()
            return true
        }
        guard session.state == .recording else { return false }
        maxDurationTask?.cancel()
        maxDurationTask = nil
        _ = try? recorder.stop()
        levelTask?.cancel()
        hud.dismiss()
        session.cancelRecording()
        state = session.state
        return true
    }

    private func toggle(trigger: CaptureTrigger = .toggle) {
        switch session.state {
        case .recording:
            // Only the toggle shortcut may end a toggle session; while push-to-talk is held the
            // press is ignored (the user is already in a hold-to-talk gesture).
            if session.activeTrigger == trigger { finishRecording() }
        default:
            beginRecording(trigger: trigger)
        }
    }

    // MARK: Recording

    func beginRecording(trigger: CaptureTrigger, source: HoldSource = .shortcut) {
        guard !isQuitting, !selectionPreview.isBusy,
              session.canBeginRecording(onBusy: { self.playSound("Basso") }),
              !isRequestingMicrophone else { return }

        guard modelManager.isReady else {
            showError("No model ready — pick and download one in Settings")
            return
        }

        if microphoneUndetermined() {
            requestMicrophoneThenPrompt()
            return
        }
        guard microphoneGranted() else {
            showError("Microphone access denied — enable it in System Settings")
            return
        }

        do {
            try recorder.start()
        } catch {
            showError(error.localizedDescription)
            return
        }

        errorClearTask?.cancel()
        let app = frontmostApplication()
        holdSource = source
        cleanupMode = .saved(for: trigger, defaults: defaults)
        recordingAppBundleID = app?.bundleIdentifier
        recordingAppName = app?.localizedName
        session.beginRecording(trigger: trigger)
        state = session.state
        hud.begin()
        levelTask?.cancel()
        levelTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.session.state == .recording else { return }
                self.hud.updateLevel(self.recorder.microphoneLevel)
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        playSound("Tink")

        maxDurationTask?.cancel()
        maxDurationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maximumDuration))
            guard !Task.isCancelled else { return }
            self?.finishRecording()
        }
    }

    /// First use: the system prompt steals focus, so by the time it's answered the shortcut has
    /// long been released. Don't start recording behind the user's back; ask them to press again.
    private func requestMicrophoneThenPrompt() {
        isRequestingMicrophone = true
        Task { [weak self] in
            let granted = await Permissions.requestMicrophone()
            guard let self else { return }
            self.isRequestingMicrophone = false
            if granted {
                self.showError("Microphone enabled — press the shortcut again")
            } else {
                self.showError("Microphone access denied — enable it in System Settings")
            }
        }
    }

    func finishRecording() {
        guard session.state == .recording else { return }
        maxDurationTask?.cancel()
        maxDurationTask = nil

        let destination = session.activeTrigger?.destination ?? .dictation
        levelTask?.cancel()
        let samples: [Float]
        do { samples = try recorder.stop() }
        catch {
            session.cancelRecording()
            showError(error.localizedDescription)
            return
        }
        playSound("Pop")

        let duration = Double(samples.count) / AudioRecorder.targetSampleRate
        guard duration >= Self.minimumDuration else {
            session.discardShortRecording() // accidental tap
            state = session.state
            hud.dismiss()
            return
        }

        _ = session.beginTranscribing()
        state = session.state
        hud.transcribing()
        transcriptionTask = Task { [weak self] in
            defer { self?.transcriptionTask = nil }
            await self?.transcribeAndInsert(samples, durationSeconds: duration, destination: destination)
        }
    }

    // MARK: Transcription & Delivery

    func repasteLastDictation() {
        guard !isQuitting, !selectionPreview.isBusy, session.canBeginRecording(onBusy: { self.playSound("Basso") }) else { return }
        let candidate: DictationHistory.Recent
        do { candidate = try history.repasteCandidate() }
        catch { showError(error.localizedDescription); return }
        let app = frontmostApplication()
        let field: SelectionDestination?
        do { field = try repasteDestination() }
        catch { showError(error.localizedDescription); return }
        let target = PasteTarget(app: app, learning: nil, field: field)
        let keep = defaults.bool(forKey: TextInserter.keepOnClipboardKey)
        errorClearTask?.cancel()
        session.beginRepasting()
        state = session.state
        transcriptionTask = Task { [weak self] in
            defer { field?.cancel() }
            guard let self else { return }
            defer { self.transcriptionTask = nil }
            do {
                try await self.paste(candidate.text, target, keep) {
                    guard !self.isQuitting else { throw CancellationError() }
                    guard field?.isCurrent ?? true else { throw TextInserter.InsertError.destinationNoLongerValid }
                    try self.history.validateRepaste(candidate.id)
                }
                self.session.finishTranscribing()
                self.state = self.session.state
            } catch { self.showError(error.localizedDescription) }
        }
    }

    private func transcribeAndInsert(_ samples: [Float], durationSeconds: Double, destination: CaptureDestination) async {
        let modelID = modelManager.selectedModelID
        let rawText: String
        do {
            rawText = try await modelManager.transcribe(samples)
        } catch {
            showError("Transcription failed: \(error.localizedDescription)")
            return
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !DictationDelivery.isNonSpeechMarker(trimmed) else {
            showError("No speech detected")
            return
        }

        let target = frontmostApplication()
        let appBundleID = destination == .note ? recordingAppBundleID : target?.bundleIdentifier
        let appName = destination == .note ? recordingAppName : target?.localizedName
        let keepOnClipboard = defaults.bool(forKey: TextInserter.keepOnClipboardKey)

        var review: CompletedDictation?
        do {
            _ = try await delivery.deliver(
                rawText: rawText,
                appBundleID: appBundleID,
                appName: appName,
                modelID: modelID,
                durationSeconds: durationSeconds,
                destination: destination,
                cleanupMode: cleanupMode,
                willCorrect: {
                    self.session.beginCorrecting()
                    self.state = self.session.state
                    if !self.isQuitting { self.hud.correcting() }
                },
                didPrepare: { review = $0 }
            ) { text in
                guard !self.isQuitting else { return }
                let destination = PasteTarget(app: target, learning: self.correctionLearning)
                try await self.paste(text, destination, keepOnClipboard) {
                    guard !self.isQuitting else { throw CancellationError() }
                }
            }
            session.finishTranscribing()
            state = session.state
            if !isQuitting {
                if destination == .dictation, let review {
                    hud.finish(original: review.rawText, final: review.finalText)
                } else { hud.finishWithoutText() }
            }
        } catch {
            if case TextInserter.InsertError.accessibilityNotGranted = error,
               !promptedAccessibilityThisLaunch {
                promptedAccessibilityThisLaunch = true
                Permissions.promptAccessibility()
            }
            showError(error.localizedDescription)
        }
    }

    // MARK: Helpers

    private func showError(_ message: String) {
        errorClearTask?.cancel()
        session.setError(message)
        state = session.state
        if !isQuitting { hud.fail(message) }
        errorClearTask = Task { [weak self] in
            try? await Task.sleep(for: Self.errorDisplayDuration)
            guard !Task.isCancelled, let self, case .error = self.session.state else { return }
            self.session.clearErrorIfShowing()
            self.state = self.session.state
        }
    }

    private func playSound(_ name: NSSound.Name) {
        guard defaults.object(forKey: "playFeedbackSounds") as? Bool ?? true else { return }
        guard let sound = NSSound(named: name) else { return }
        sound.stop()
        sound.play()
    }
}
