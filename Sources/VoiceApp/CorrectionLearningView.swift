import AppKit
import Combine
import SwiftUI
import VoiceAppCore

struct CorrectionLearningSection: View {
    @EnvironmentObject private var learning: CorrectionLearning
    @State private var bundleID = ""
    let openReview: () -> Void

    var body: some View {
        Section {
            Toggle("Suggest dictionary fixes after paste", isOn: $learning.isEnabled)
                .toggleStyle(.switch)
            Text("Off by default. In approved apps, VoiceApp can observe only its verified pasted text for up to 10 seconds. Secure or unsupported fields use manual correction.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
            HStack {
                TextField("App bundle ID to approve", text: $bundleID)
                Button("Approve app") {
                    learning.approveApp(bundleID)
                    bundleID = ""
                }.disabled(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ForEach(learning.approvedApps, id: \.self) { app in
                HStack {
                    Text(app)
                    Spacer()
                    Button("Remove") { learning.removeApp(app) }
                }
            }
            if learning.approvedApps.isEmpty {
                Text("No apps approved.").foregroundStyle(Theme.textSecondary)
            }
            Button("Review dictionary correction…", action: openReview)
        } header: {
            SectionTitle("Learn from corrections")
        } footer: {
            Text("Cloud correction exclusions also block observation. Observations stay in memory and are never sent to a model or saved in history. Confirmed dictionary terms follow your existing cloud correction settings.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }
}

private struct CorrectionReviewView: View {
    @ObservedObject var learning: CorrectionLearning
    @State private var original = ""
    @State private var replacement = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionTitle("Review dictionary correction")
            if let suggestion = learning.suggestion {
                LabeledContent("Misheard", value: suggestion.original)
                LabeledContent("Use instead", value: suggestion.replacement)
                Text("Saving makes this replacement apply to future matching dictations. Confirmed terms follow your existing cloud correction settings and can be sent to your selected provider when cloud correction is enabled.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                HStack {
                    Button("Dismiss") { learning.dismiss() }
                    Spacer()
                    Button("Save dictionary correction") { Task { await learning.confirm(id: suggestion.id) } }
                }.disabled(learning.isSaving)
            } else {
                Text("Enter the misheard term and your correction. Review both before saving. No other app is read by this action.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                TextField("Misheard term", text: $original)
                TextField("Correct term", text: $replacement)
                Button("Review correction") {
                    learning.proposeManual(original: original, replacement: replacement)
                    original = ""
                    replacement = ""
                }.disabled(original.isEmpty || replacement.isEmpty)
            }
            if let message = learning.message {
                Text(message).font(.callout).foregroundStyle(Theme.textSecondary)
            }
        }
        .textFieldStyle(.roundedBorder)
        .buttonStyle(NeonButtonStyle())
        .padding(22)
        .frame(width: 480)
        .background(Theme.background)
        .foregroundStyle(Theme.textPrimary)
        .tint(Theme.neon)
        .preferredColorScheme(.dark)
        .onDisappear {
            original = ""
            replacement = ""
            learning.dismiss()
        }
    }
}

private struct ObservationStatusView: View {
    @ObservedObject var learning: CorrectionLearning
    let openReview: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let deadline = learning.observationDeadline {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Watching pasted text · \(max(0, Int(ceil(deadline.timeIntervalSince(context.date)))))s")
                }
                Button("Stop") { learning.stopObservation() }
            } else if learning.suggestion != nil {
                Text("Dictionary correction ready")
                Button("Review…", action: openReview)
                Button("Dismiss") { learning.dismiss() }
            }
        }
        .font(.callout)
        .padding(12)
        .background(Theme.background)
        .foregroundStyle(Theme.textPrimary)
        .tint(Theme.neon)
        .preferredColorScheme(.dark)
    }
}

@MainActor
final class CorrectionLearningWindowController: NSObject, ObservableObject, NSWindowDelegate {
    private let learning: CorrectionLearning
    private var reviewWindow: NSWindow?
    private var statusPanel: NSPanel?
    private var changes: AnyCancellable?

    init(learning: CorrectionLearning) {
        self.learning = learning
        super.init()
        changes = learning.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateStatus() }
        }
    }

    func showReview() {
        learning.stopObservation()
        if reviewWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: CorrectionReviewView(learning: learning)))
            window.title = "Dictionary correction"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            reviewWindow = window
        }
        NSApp.activate()
        reviewWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        learning.dismiss()
        reviewWindow = nil
    }

    private func updateStatus() {
        guard learning.observationDeadline != nil || learning.suggestion != nil else {
            statusPanel?.orderOut(nil)
            return
        }
        if statusPanel == nil {
            let panel = NonActivatingPanel(size: NSSize(width: 440, height: 48))
            panel.contentView = NSHostingView(rootView: ObservationStatusView(learning: learning, openReview: { [weak self] in self?.showReview() }))
            statusPanel = panel
        }
        guard let panel = statusPanel else { return }
        let hudPosition = UserDefaults.standard.string(forKey: DictationHUDController.positionKey)
        let position: HUDPosition = hudPosition == HUDPosition.top.rawValue ? .bottom : .top
        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrame(position.frame(size: panel.frame.size, in: frame), display: true)
        }
        panel.orderFrontRegardless()
    }
}
