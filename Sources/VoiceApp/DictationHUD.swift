import AppKit
import SwiftUI
import VoiceAppCore

struct DictationReview: Equatable {
    let original: String
    let final: String

    struct Part: Equatable {
        let text: String
        let changed: Bool
    }

    var parts: [Part] {
        let finalWords = Self.tokens(String(final.prefix(4_000)))
        let originalWords = Self.tokens(String(original.prefix(4_000)))
        guard finalWords.count <= 512, originalWords.count <= 512 else {
            return [Part(text: String(final.prefix(4_000)), changed: final != original)]
        }
        let inserted = Set(finalWords.difference(from: originalWords).compactMap { change -> Int? in
            if case .insert(let offset, _, _) = change { return offset }
            return nil
        })
        return finalWords.enumerated().map { Part(text: $0.element, changed: inserted.contains($0.offset)) }
    }

    private static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        for character in text {
            if let last = result.last, last.last?.isWhitespace == character.isWhitespace {
                result[result.count - 1].append(character)
            } else { result.append(String(character)) }
        }
        return result
    }
}

@MainActor
final class DictationHUDController: ObservableObject {
    enum Phase: Equatable {
        case hidden, recording, transcribing, correcting
        case finished(DictationReview?)
        case failure(String)
    }

    static let enabledKey = "dictationHUDEnabled"
    static let positionKey = "dictationHUDPosition"
    static let excludedAppsKey = "dictationHUDExcludedApps"

    @Published private(set) var phase: Phase = .hidden
    @Published private(set) var level: Float = 0
    @Published var showsOriginal = false
    private(set) var panel: NonActivatingPanel?
    private let defaults: UserDefaults
    private let allowsText: @MainActor () -> Bool
    private let screen: @MainActor () -> NSRect
    private let copy: @MainActor (String) -> Void
    private let presentsPanel: Bool
    private let resultDuration: Duration
    private var allowedAtStart = false
    private var timeout: Task<Void, Never>?
    private var privacyWatch: Task<Void, Never>?
    private var displayFrame: NSRect?
    private var screenObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard, presentsPanel: Bool = true,
         resultDuration: Duration = .seconds(10),
         allowsText: @escaping @MainActor () -> Bool = { FocusPrivacy.allowsHUDText() },
         screen: @escaping @MainActor () -> NSRect = { FocusPrivacy.intendedScreen() },
         copy: @escaping @MainActor (String) -> Void = { TextInserter.copy($0) }) {
        self.defaults = defaults
        self.presentsPanel = presentsPanel
        self.resultDuration = resultDuration
        self.allowsText = allowsText
        self.screen = screen
        self.copy = copy
        if presentsPanel {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.phase != .hidden else { return }
                    self.displayFrame = self.screen()
                    self.positionPanel()
                }
            }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    var enabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    func begin() {
        dismiss()
        guard enabled else { return }
        allowedAtStart = allowsText()
        if presentsPanel { displayFrame = screen() }
        transition(to: .recording)
    }

    func updateLevel(_ value: Float) {
        guard phase == .recording else { return }
        level = value.isFinite ? min(1, max(0, value)) : 0
    }

    func transcribing() {
        guard phase == .recording else { return }
        transition(to: .transcribing)
    }
    func correcting() {
        guard phase == .transcribing else { return }
        transition(to: .correcting)
    }

    func finish(original: String, final: String) {
        guard hasActiveSession else { return }
        guard enabled else { dismiss(); return }
        let review = allowedAtStart && allowsText() ? DictationReview(original: original, final: final) : nil
        transition(to: .finished(review), expires: true)
    }

    func finishWithoutText() {
        guard hasActiveSession else { return }
        transition(to: .finished(nil), expires: true)
    }
    func fail(_ message: String) { transition(to: .failure(message), expires: true) }

    private var hasActiveSession: Bool {
        switch phase {
        case .recording, .transcribing, .correcting: return true
        default: return false
        }
    }

    func copyOriginal() {
        guard enabled, allowsText(), case .finished(let review?) = phase else { return }
        copy(review.original)
    }

    func dismiss() {
        timeout?.cancel()
        timeout = nil
        privacyWatch?.cancel()
        privacyWatch = nil
        phase = .hidden
        level = 0
        showsOriginal = false
        allowedAtStart = false
        displayFrame = nil
        panel?.orderOut(nil)
    }

    func refreshPreferences() {
        guard enabled else { dismiss(); return }
        if case .finished(.some) = phase, !allowsText() { phase = .finished(nil) }
        positionPanel()
    }

    private func transition(to next: Phase, expires: Bool = false) {
        guard enabled else { dismiss(); return }
        timeout?.cancel()
        phase = next
        if presentsPanel {
            if panel == nil {
                let panel = NonActivatingPanel(size: NSSize(width: 380, height: 244))
                panel.contentView = NSHostingView(rootView: DictationHUDView(hud: self))
                self.panel = panel
            }
            positionPanel()
            panel?.orderFrontRegardless()
        }
        if expires {
            timeout = Task { [weak self, resultDuration] in
                try? await Task.sleep(for: resultDuration)
                guard !Task.isCancelled else { return }
                self?.dismiss()
            }
        }
        if presentsPanel, privacyWatch == nil {
            privacyWatch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self else { return }
                    self.refreshPreferences()
                }
            }
        }
    }

    private func positionPanel() {
        guard let panel else { return }
        let position = HUDPosition(rawValue: defaults.string(forKey: Self.positionKey) ?? "") ?? .bottom
        let frame = displayFrame ?? screen()
        displayFrame = frame
        panel.setFrame(position.frame(size: NSSize(width: 380, height: height), in: frame), display: true)
    }

    var height: CGFloat {
        switch phase {
        case .finished(.some): return 244
        case .failure: return 156
        default: return 130
        }
    }
}

struct DictationHUDView: View {
    @ObservedObject var hud: DictationHUDController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.neon)
                Text(title).font(.system(size: 14, weight: .semibold))
                Spacer()
                Button(action: hud.dismiss) { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(.plain).help("Dismiss dictation feedback")
                    .accessibilityLabel("Dismiss dictation feedback")
            }
            if hud.phase == .recording {
                HStack(alignment: .center, spacing: 4) {
                    ForEach(0..<28) { index in
                        Capsule().fill(Theme.neon.opacity(index < Int(hud.level * 28) ? 1 : 0.16))
                            .frame(height: 8 + CGFloat(index % 5) * 5)
                    }
                }
                .frame(height: 36)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Microphone activity")
                .accessibilityValue("\(Int(hud.level * 100)) percent")
            } else if case .finished(let review?) = hud.phase {
                ScrollView {
                    Group {
                        if hud.showsOriginal { Text(String(review.original.prefix(4_000))) }
                        else { highlighted(review) }
                    }
                    .font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button(hud.showsOriginal ? "Show result" : "Show original") { hud.showsOriginal.toggle() }
                        .buttonStyle(NeonButtonStyle())
                    Spacer()
                    Button("Copy original", action: hud.copyOriginal).buttonStyle(NeonButtonStyle())
                }
                Text("Highlighted words changed. Copy original to restore it yourself.")
                    .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            } else {
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .padding(18).frame(width: 380, height: hud.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.background.opacity(0.98)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.neon.opacity(0.22)))
        .foregroundStyle(Theme.textPrimary).preferredColorScheme(.dark)
    }

    private func highlighted(_ review: DictationReview) -> Text {
        review.parts.reduce(Text("")) { result, part in
            result + Text(part.text).foregroundColor(part.changed ? Theme.neon : Theme.textPrimary)
                .bold(part.changed)
        }
    }

    private var title: String {
        switch hud.phase {
        case .hidden: return "VoiceApp"
        case .recording: return "Listening"
        case .transcribing: return "Transcribing"
        case .correcting: return "Correcting"
        case .finished: return "Dictation finished"
        case .failure: return "Dictation needs attention"
        }
    }

    private var symbol: String {
        switch hud.phase {
        case .recording: return "mic.fill"
        case .transcribing: return "waveform"
        case .correcting: return "text.badge.checkmark"
        case .failure: return "exclamationmark.triangle"
        default: return "checkmark.circle"
        }
    }

    private var detail: String {
        switch hud.phase {
        case .transcribing: return "Turning your recording into text on this Mac."
        case .correcting: return "Reviewing this dictation before delivery."
        case .finished: return "Text is hidden for this context."
        case .failure(let message): return message
        default: return "Speak naturally. Your keyboard focus stays in your app."
        }
    }
}

struct DictationHUDSettings: View {
    @AppStorage(DictationHUDController.enabledKey) private var enabled = true
    @AppStorage(DictationHUDController.positionKey) private var position = HUDPosition.bottom.rawValue

    var body: some View {
        Section {
            Toggle("Show dictation panel", isOn: $enabled).toggleStyle(.switch)
            Picker("Panel position", selection: $position) {
                ForEach(HUDPosition.allCases) { Text($0.title).tag($0.rawValue) }
            }.disabled(!enabled)
        } header: { SectionTitle("Dictation panel") }
        footer: { Text("The panel never takes keyboard focus. Text is hidden in secure fields and apps excluded from cloud correction.") }
    }
}
