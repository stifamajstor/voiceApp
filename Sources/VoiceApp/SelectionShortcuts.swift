import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    static let selectionPreview = Self("selectionPreview")
    static let selectionDestination = Self("selectionDestination")
    static let pasteSelectionPreview = Self("pasteSelectionPreview")
    static let cancelSelectionPreview = Self("cancelSelectionPreview")
}

@MainActor
final class SelectionShortcuts {
    static let names: [KeyboardShortcuts.Name] = [
        .selectionPreview, .selectionDestination, .pasteSelectionPreview, .cancelSelectionPreview
    ]
    static let titles = ["Selection + voice — toggle", "Choose preview destination", "Paste preview", "Cancel preview"]

    private var registered = false
    private var filters: [KeyboardShortcuts.Name: KeyPressFilter] = [:]

    func register(controller: SelectionPreviewController) {
        guard !registered else { return }
        registered = true
        let actions: [() -> Void] = [
            { [weak controller] in controller?.toggleRecording() },
            { [weak controller] in controller?.chooseDestination() },
            { [weak controller] in Task { await controller?.pastePreview() } },
            { [weak controller] in controller?.cancel() }
        ]
        for (name, action) in zip(Self.names, actions) {
            KeyboardShortcuts.onKeyDown(for: name) { [weak self] in
                guard let self else { return }
                var filter = self.filters[name] ?? KeyPressFilter()
                let accepted = filter.registerDown()
                self.filters[name] = filter
                if accepted { action() }
            }
            KeyboardShortcuts.onKeyUp(for: name) { [weak self] in self?.filters[name]?.registerUp() }
        }
    }
}

struct SelectionPreviewSettings: View {
    var body: some View {
        Section {
            ForEach(Array(zip(SelectionShortcuts.names, SelectionShortcuts.titles)), id: \.0) { name, title in
                ValidatedShortcutRecorder(title, name: name)
            }
        } header: { SectionTitle("Selection + voice") }
        footer: {
            Text("Shortcuts start unbound. Select text and use Selection + voice, then press again to review. Focus another field, choose the destination and explicitly paste. Normal dictation never reads selections.")
        }
    }
}
