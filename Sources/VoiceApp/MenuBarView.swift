import AppKit
import KeyboardShortcuts
import SwiftUI
import VoiceAppCore

struct MenuBarView: View {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var modelManager: ModelManager
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var updater: Updater
    @EnvironmentObject private var history: DictationHistory
    @EnvironmentObject private var termination: HistoryTermination
    @EnvironmentObject private var correctionLearning: CorrectionLearning
    @Binding var settingsPage: SettingsPage
    let openHistory: () -> Void
    let openNotes: () -> Void
    var openCorrectionReview: () -> Void = {}
    let quit: () -> Void
    @AppStorage(TextInserter.keepOnClipboardKey) private var keepOnClipboard = false
    @AppStorage(DictationCleanupMode.preferenceKey(for: .pushToTalk)) private var holdCleanup = DictationCleanupMode.verbatim
    @AppStorage(DictationCleanupMode.preferenceKey(for: .toggle)) private var toggleCleanup = DictationCleanupMode.verbatim

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if correctionLearning.suggestion != nil {
                HStack {
                    Button("Review dictionary correction…", systemImage: "book.closed.fill", action: openCorrectionReview)
                        .buttonStyle(NeonButtonStyle(prominent: true))
                    Spacer()
                    Button("Dismiss") { correctionLearning.dismiss() }
                        .buttonStyle(.borderless)
                }
                .disabled(correctionLearning.isSaving)
            } else if let deadline = correctionLearning.observationDeadline {
                HStack {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Checking pasted text · \(max(0, Int(ceil(deadline.timeIntervalSince(context.date)))))s")
                    }
                    Spacer()
                    Button("Stop") { correctionLearning.stopObservation() }
                }
                .font(.callout)
            }
            VStack(alignment: .leading, spacing: 9) {
                modelSection
                Divider()
                shortcutRow("Hold to talk", name: .pushToTalk, modifier: .pushToTalk, cleanup: holdCleanup)
                shortcutRow("Tap to start/stop", name: .toggleToTalk, modifier: .toggleToTalk, cleanup: toggleCleanup)
            }
            .themeCard()
            recentSection
            toolsSection
            Divider()
            if termination.isQuitPending {
                Text("Finishing history work before quitting…")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            footer
        }
        .padding(14)
        .frame(width: 360)
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.textPrimary)
        .tint(Theme.neon)
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(dictationColor.opacity(0.12))
                Image(systemName: dictationSymbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(dictationColor)
                    .symbolEffect(.pulse, isActive: isBusy && !reduceMotion)
            }
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(dictationTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)
                    .help(dictationTitle)
                Text(statusDetail)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(3)
                    .help(statusDetail)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: dictation.state)
    }

    // MARK: - Model

    @ViewBuilder
    private var modelSection: some View {
        let downloaded = modelManager.downloadedModels
        if downloaded.isEmpty {
            Button {
                settingsPage = .models
                showSettings()
            } label: {
                Label("Choose a speech model in Settings…", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(NeonButtonStyle(prominent: true))
        } else {
            Picker("Speech model", selection: $modelManager.selectedModelID) {
                ForEach(downloaded) { model in
                    Text(model.displayName).tag(model.id)
                }
                // Keep the picker valid if the selected model isn't downloaded.
                if !downloaded.contains(where: { $0.id == modelManager.selectedModelID }) {
                    Text(modelManager.selectedModel?.displayName ?? "None")
                        .tag(modelManager.selectedModelID)
                }
            }
            .disabled(modelManager.loadState == .loading)
        }
    }

    // MARK: - Recent transcripts

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent dictations")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let last = history.recent.first {
                    Button {
                        TextInserter.copy(last.text)
                    } label: {
                        Label("Copy latest", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Theme.neon)
                    .keyboardShortcut("c")
                    .help("Copy the latest transcript to the clipboard (⌘C)")
                }
            }

            if history.recent.isEmpty {
                Text("Your last three dictations will appear here.")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                VStack(spacing: 2) {
                    ForEach(history.recent) { transcript in
                        TranscriptRow(transcript: transcript) {
                            TextInserter.copy(transcript.text)
                        }
                    }
                }
            }

            HStack {
                Button("History…", systemImage: "clock.arrow.circlepath", action: openHistory)
                Spacer()
                if !history.recent.isEmpty {
                    Button("Clear recent") { history.clearRecent() }
                        .help("Clear this list and disable re-paste until you dictate again. Saved history is kept.")
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)

            Divider()
            Text(history.savingDisclosure)
                .font(.caption)
                .foregroundStyle(history.storeError != nil || history.saveError != nil ? Theme.warning : Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $keepOnClipboard) {
                Text("Keep dictation on clipboard after pasting")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("When off, VoiceApp restores the previous clipboard after pasting.")
        }
        .themeCard()
    }

    // MARK: - Shortcuts

    private func shortcutRow(
        _ title: String, name: KeyboardShortcuts.Name, modifier: ModifierKey.Action, cleanup: DictationCleanupMode
    ) -> some View {
        let key = ModifierKey.current(for: modifier)
        let shortcut = KeyboardShortcuts.getShortcut(for: name)?.description
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(cleanup == .removeFillers ? "Speech cleanup on" : "Speech cleanup off")
                    .font(.caption)
                    .foregroundStyle(cleanup == .removeFillers ? Theme.ice : Theme.textSecondary)
                    .help("Speech cleanup removes clear fillers and accidental repetitions. Change it in Settings.")
            }
            Spacer(minLength: 0)
            if key == .none && shortcut == nil {
                Button("Set shortcut…") {
                    settingsPage = .shortcuts
                    showSettings()
                }
                    .controlSize(.small)
                    .accessibilityLabel("Set shortcut for \(title)")
            } else {
                HStack(spacing: 5) {
                    if key != .none { keyCap(key.title) }
                    if key != .none && shortcut != nil {
                        Text("or").font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    if let shortcut { keyCap(shortcut) }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func keyCap(_ trigger: String) -> some View {
        Text(trigger)
            .font(.caption.weight(.medium))
            .foregroundStyle(Theme.neon)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Theme.neon.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.neon.opacity(0.25)))
    }

    // MARK: - Notes and dictionary

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Notes…", systemImage: "note.text", action: openNotes)
                if history.pendingNoteOperations > 0 {
                    ProgressView().controlSize(.small).accessibilityLabel("Updating notes")
                }
                Spacer(minLength: 0)
                if correctionLearning.suggestion == nil {
                    Button("Correct a dictionary term…", systemImage: "book.closed", action: openCorrectionReview)
                }
            }
            .controlSize(.small)
            if let feedback = history.noteFeedback {
                Label(feedback, systemImage: "checkmark.circle").font(.caption).foregroundStyle(Theme.neon)
            }
            if let error = history.noteDeleteError ?? history.noteError {
                Text(error).font(.caption).foregroundStyle(Theme.warning)
            }
            if correctionLearning.suggestion == nil, let message = correctionLearning.message {
                Text(message).font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button("Settings…", systemImage: "gearshape", action: showSettings)
                .keyboardShortcut(",")
            Spacer(minLength: 0)
            Button("Check for Updates…", systemImage: "arrow.triangle.2.circlepath") {
                updater.checkForUpdates()
            }
            .foregroundStyle(updater.canCheckForUpdates ? Theme.ice : Theme.textSecondary)
            .disabled(!updater.canCheckForUpdates)
            .help("Check for updates (v\(updater.currentVersion))")
            Spacer(minLength: 0)
            Button("Quit", action: quit)
                .accessibilityLabel("Quit VoiceApp")
                .foregroundStyle(termination.isQuitPending ? Theme.textSecondary : Theme.textPrimary)
                .disabled(termination.isQuitPending)
                .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
    }

    /// Activate this menu bar app so Settings opens in front of the current application.
    private func showSettings() {
        NSApp.activate()
        openSettings()
        // The window is created asynchronously; order it front once it exists.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let settingsWindow = NSApp.windows.first {
                $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window"
            } ?? NSApp.windows.first { $0.isVisible && $0.level == .normal && $0.canBecomeKey }
            settingsWindow?.makeKeyAndOrderFront(nil)
            settingsWindow?.orderFrontRegardless()
        }
    }

    // MARK: - Dictation state presentation

    private var isBusy: Bool {
        dictation.state == .recording || dictation.state == .transcribing || dictation.state == .correcting
    }

    private var dictationTitle: String {
        switch dictation.state {
        case .idle:
            if modelManager.isReady { return "Ready to dictate" }
            if modelManager.loadState == .loading { return "Preparing dictation" }
            return modelManager.downloadedModels.isEmpty ? "Set up dictation" : "Model unavailable"
        case .recording: return "Recording…"
        case .transcribing: return "Transcribing…"
        case .correcting: return "Correcting…"
        case .error(let message): return message
        }
    }

    private var statusDetail: String {
        switch dictation.state {
        case .idle where modelManager.isReady: return "Dictation pastes text at your cursor."
        case .recording: return "Press Escape to discard this recording."
        default: return modelManager.statusDescription
        }
    }

    private var dictationSymbol: String {
        switch dictation.state {
        case .idle: return modelManager.isReady ? "mic" : "mic.slash"
        case .recording: return "mic.fill"
        case .transcribing: return "waveform"
        case .correcting: return "text.badge.checkmark"
        case .error: return "exclamationmark.triangle"
        }
    }

    private var dictationColor: Color {
        switch dictation.state {
        case .idle: return modelManager.isReady ? Theme.neon : Theme.textSecondary
        case .recording, .transcribing, .correcting: return Theme.neon
        case .error: return Theme.warning
        }
    }
}

/// One recent transcript; clicking anywhere on it copies the text.
private struct TranscriptRow: View {
    let transcript: DictationHistory.Recent
    let onCopy: () -> Void

    @State private var hovering = false
    @State private var copied = false
    @State private var copyCount = 0

    var body: some View {
        Button {
            onCopy()
            copied = true
            copyCount += 1
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(transcript.text)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(Theme.textPrimary)
                    Text(transcript.date, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.neon)
                    .opacity(hovering || copied ? 1 : 0.7)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovering ? Theme.surfaceHover : Theme.surface)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Copy this dictation to the clipboard")
        .onHover { hovering = $0 }
        .help(transcript.text)
        // Restarts on every click, so an older tap can't clear the checkmark of a newer one.
        .task(id: copyCount) {
            guard copyCount > 0 else { return }
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}
