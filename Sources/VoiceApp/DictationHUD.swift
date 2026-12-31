import AppKit
import SwiftUI

@MainActor
final class DictationHUDController: ObservableObject {
    static let enabledKey = "dictationHUDEnabled"
    static let positionKey = "dictationHUDPosition"

    @Published private(set) var level: Float = 0
    private(set) var panel: NonActivatingPanel?
    private let defaults: UserDefaults
    private let screen: @MainActor () -> NSRect
    private var screenObserver: NSObjectProtocol?
    private var position: HUDPosition = .bottom

    init(defaults: UserDefaults = .standard,
         screen: @escaping @MainActor () -> NSRect = { FocusPrivacy.intendedScreen() }) {
        self.defaults = defaults
        self.screen = screen
    }

    private var enabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
    private var preferredPosition: HUDPosition {
        HUDPosition(rawValue: defaults.string(forKey: Self.positionKey) ?? "") ?? .bottom
    }

    func begin() {
        dismiss()
        guard enabled else { return }
        let panel = NonActivatingPanel(size: RecordingWaveform.size)
        panel.ignoresMouseEvents = true
        panel.contentView = NSHostingView(rootView: Indicator(hud: self))
        self.panel = panel
        positionPanel()
        panel.orderFrontRegardless()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.positionPanel() }
        }
    }

    func updateLevel(_ value: Float) {
        guard panel != nil else { return }
        guard enabled else { dismiss(); return }
        if preferredPosition != position { positionPanel() }
        let next = value.isFinite ? min(1, max(0, value)) : 0
        if next != level { level = next }
    }

    func dismiss() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        level = 0
    }

    private func positionPanel() {
        guard let panel else { return }
        position = preferredPosition
        panel.setFrame(position.frame(size: RecordingWaveform.size, in: screen()), display: true)
    }

    private struct Indicator: View {
        @ObservedObject var hud: DictationHUDController

        var body: some View { RecordingWaveform(level: hud.level) }
    }
}

struct DictationHUDSettings: View {
    @AppStorage(DictationHUDController.enabledKey) private var enabled = true
    @AppStorage(DictationHUDController.positionKey) private var position = HUDPosition.bottom.rawValue

    var body: some View {
        Section {
            Toggle("Show waveform while recording", isOn: $enabled).toggleStyle(.switch)
            Picker("Position", selection: $position) {
                ForEach(HUDPosition.allCases) { Text($0.title).tag($0.rawValue) }
            }.disabled(!enabled)
        } header: { SectionTitle("Recording indicator") }
        footer: { Text("The waveform disappears when recording stops. No transcript pops up.").font(.caption).foregroundStyle(Theme.textSecondary) }
    }
}
