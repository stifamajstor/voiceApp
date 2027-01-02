import AppKit
import SwiftUI
import VoiceAppCore

struct CorrectionLearningSection: View {
    @EnvironmentObject private var learning: CorrectionLearning
    @EnvironmentObject private var cloud: CloudCorrectionService
    @State private var bundleID = ""
    let openReview: () -> Void

    var body: some View {
        Section {
            Toggle("Suggest dictionary fixes after paste", isOn: $learning.isEnabled)
                .toggleStyle(.switch)
            Text("Turn this on and approve an app. After VoiceApp pastes a dictation there, fix one word within 10 seconds. VoiceApp checks only the text it pasted in supported fields.")
                .font(.callout).foregroundStyle(Theme.textSecondary)
            Label("When the book appears in the menu bar, open it to review the change. Only Save adds it to your dictionary.", systemImage: "book.closed.fill")
                .font(.callout).foregroundStyle(Theme.textSecondary)
            if learning.suggestion != nil {
                HStack {
                    Button("Review dictionary correction…", action: openReview)
                        .buttonStyle(NeonButtonStyle(prominent: true))
                    Text("Suggestions pause until you save or dismiss this one.")
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                }
            }
            HStack {
                Text("Approved apps")
                Spacer()
                Menu("Approve app…") {
                    let apps = RunningAppOption.available()
                    if apps.isEmpty { Text("No other running apps") }
                    ForEach(apps) { app in
                        let excluded = cloud.isAppExcluded(bundleID: app.bundleID)
                        let label = excluded ? "\(app.name) (excluded)" : "\(app.name) (\(app.bundleID))"
                        Button(label) {
                            learning.approveApp(app.bundleID)
                        }
                        .disabled(excluded || learning.approvedApps.contains(app.bundleID.lowercased()))
                    }
                }
                .fixedSize()
            }
            DisclosureGroup("Enter a bundle ID manually") {
                HStack {
                    TextField("Bundle ID", text: $bundleID, prompt: Text("com.apple.TextEdit"))
                        .textFieldStyle(.roundedBorder)
                    Button("Approve") {
                        learning.approveApp(bundleID)
                        bundleID = ""
                    }
                    .buttonStyle(NeonButtonStyle())
                    .disabled(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            ForEach(learning.approvedApps, id: \.self) { app in
                HStack {
                    VStack(alignment: .leading) {
                        if let name = RunningAppOption.appName(for: app) { Text(name) }
                        Text(app).font(.caption).foregroundStyle(Theme.textSecondary)
                        if cloud.isAppExcluded(bundleID: app) {
                            Text("Blocked by Cloud correction exclusions").font(.caption).foregroundStyle(Theme.warning)
                        }
                    }
                    Spacer()
                    Button("Remove", role: .destructive) { learning.removeApp(app) }
                        .buttonStyle(NeonButtonStyle())
                }
            }
            if learning.suggestion == nil {
                Button("Correct a term manually…", action: openReview)
                    .buttonStyle(NeonButtonStyle())
            }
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
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                    GridRow {
                        Text("Heard").foregroundStyle(Theme.textSecondary)
                        Text(verbatim: suggestion.original)
                    }
                    GridRow {
                        Text("Use instead").foregroundStyle(Theme.textSecondary)
                        Text(verbatim: suggestion.replacement).bold()
                    }
                }
                Text("VoiceApp will use this spelling in future matching dictations, regardless of capitalization. If cloud correction is on, your provider may receive saved terms.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                HStack {
                    Button("Dismiss") { learning.dismiss() }
                    Spacer()
                    Button(learning.isSaving ? "Saving…" : "Save to dictionary") {
                        Task { await learning.confirm(id: suggestion.id) }
                    }
                    .buttonStyle(NeonButtonStyle(prominent: true))
                }.disabled(learning.isSaving)
            } else {
                Text("Enter the misheard term and your correction. Review both before saving. No other app is read by this action.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                TextField("Misheard term", text: $original)
                TextField("Correct term", text: $replacement)
                Button("Review correction") {
                    learning.proposeManual(original: original, replacement: replacement)
                    if learning.suggestion != nil {
                        original = ""
                        replacement = ""
                    }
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
        .fixedSize(horizontal: false, vertical: true)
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

    init(learning: CorrectionLearning) {
        self.learning = learning
        super.init()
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

    func windowDidResignKey(_ notification: Notification) {
        // A later suggestion must not reveal its words in a background review window.
        reviewWindow?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        learning.dismiss()
        reviewWindow = nil
    }
}
