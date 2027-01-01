import SwiftUI

struct SelectionPreviewView: View {
    @ObservedObject var controller: SelectionPreviewController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Selection + voice", systemImage: "text.quote").font(.headline).foregroundStyle(Theme.neon)
                Spacer()
                Button("Cancel", action: controller.cancel).buttonStyle(NeonButtonStyle())
            }
            switch controller.phase {
            case .idle:
                Text("Use the Selection + voice shortcut to begin.")
            case .unavailable(let reason):
                Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                Text("Nothing has been copied or changed. You can cancel or record a voice-only prompt.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                voiceOnlyButton
            case .retry(let source, let reason):
                Label(reason == .tooShort ? "Recording was too short." : "No spoken instruction was detected.",
                      systemImage: "mic.slash").foregroundStyle(Theme.warning)
                Text("Click Retry and wait for “Listening” before you speak. Press the shortcut when you’re done.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                sourcePreview(source)
                HStack {
                    Button(source == nil ? "Retry recording" : "Retry with selection", action: controller.retryRecording)
                        .buttonStyle(NeonButtonStyle(prominent: true))
                    if source != nil { voiceOnlyButton }
                }
            case .recording(let source):
                Label("Listening to your instruction", systemImage: "mic.fill").foregroundStyle(Theme.neon)
                Text("Speak now, then press the shortcut again or click Finish recording.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                sourcePreview(source)
                Button("Finish recording", action: controller.finishRecording).buttonStyle(NeonButtonStyle(prominent: true))
            case .transcribing(let source):
                Label("Transcribing your instruction locally…", systemImage: "waveform")
                sourcePreview(source)
            case .preview(let draft, let destination):
                Text("Prompt preview").font(.subheadline.weight(.semibold))
                ScrollView {
                    Text(draft.prompt).font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 10))
                if destination == nil {
                    Text("Place the cursor in a different field, then choose it as the destination.")
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                }
                if let destination {
                    Label("Destination: \(destination.field.appName)", systemImage: "cursorarrow.click")
                        .font(.caption).foregroundStyle(Theme.neon)
                }
                HStack {
                    Button("Choose focused destination", action: controller.chooseDestination)
                        .buttonStyle(NeonButtonStyle())
                    Spacer()
                    Button("Paste preview") { Task { await controller.pastePreview() } }
                        .buttonStyle(NeonButtonStyle(prominent: true)).disabled(destination == nil)
                }
            case .pasting:
                Label("Checking the destination and pasting once…", systemImage: "arrow.right.doc.on.clipboard")
            case .pasted:
                Label("Prompt pasted", systemImage: "checkmark.circle").foregroundStyle(Theme.neon)
            }
            if let message = controller.message {
                Text(message).font(.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Text("Selection stays in memory. No cloud correction, history, automatic paste or submission.")
                .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
        }
        .padding(20).frame(width: 520, height: 480, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.background.opacity(0.98)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.neon.opacity(0.22)))
        .foregroundStyle(Theme.textPrimary).preferredColorScheme(.dark)
    }

    private var voiceOnlyButton: some View {
        Button("Continue with voice only", action: controller.continueWithVoiceOnly)
            .buttonStyle(NeonButtonStyle())
    }

    @ViewBuilder
    private func sourcePreview(_ source: SelectionSource?) -> some View {
        if let source {
            Text("Selection from \(source.field.appName)").font(.caption).foregroundStyle(Theme.textSecondary)
            ScrollView {
                Text(source.text).font(.system(size: 12, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 240)
        } else {
            Text("Voice-only prompt. No selection will be included.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }
}
