import SwiftUI
import VoiceAppCore

struct CorrectionBenchmarkView: View {
    @ObservedObject var correction: CloudCorrectionService
    let canRun: Bool

    var body: some View {
        let run = correction.benchmark
        let plan = correction.benchmarkPlan
        let isOpenAI = correction.selectedProvider == .openAI
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Speed & accuracy", systemImage: "gauge.with.dots.needle.67percent")
                    .fontWeight(.medium)
                Spacer()
                if let run, run.isRunning {
                    Text("\(run.completed) of \(run.total)").monospacedDigit()
                    Button("Stop") { correction.cancelBenchmark() }
                        .buttonStyle(NeonButtonStyle())
                } else {
                    Button(run == nil ? "Compare models" : "Run again") { correction.startBenchmark() }
                        .buttonStyle(NeonButtonStyle())
                        .disabled(!canRun || correction.isCorrecting || correction.isRefreshingModels || correction.isTesting || plan.total == 0)
                }
            }
            if let run, run.isRunning {
                ProgressView(value: Double(run.completed), total: Double(run.total))
                    .tint(Theme.neon)
            }
            Group {
                if correction.isCorrecting {
                    Text("Finish dictating before comparing models.")
                } else if plan.total == 0 {
                    Text("Save an API key and refresh the available models to compare them.")
                } else if isOpenAI {
                    Text("\(plan.total) paid requests across Standard and Fast, even if Fast mode is off. Uses sample sentences only.")
                } else {
                    Text("\(plan.total) paid requests using sample sentences only. Compares up to three available models.")
                }
            }
            .font(.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let run {
                results(run)
            }
            if let message = correction.benchmarkError {
                Text(message).foregroundStyle(Theme.warning).font(.caption)
            }
        }
        .onDisappear {
            if correction.benchmark?.isRunning == true { correction.cancelBenchmark() }
        }
    }

    private func results(_ run: CorrectionBenchmark) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Model")
                    Text("Avg. time").gridColumnAlignment(.trailing)
                    Text("Under 2 s").gridColumnAlignment(.trailing)
                    Text("Correct").gridColumnAlignment(.trailing)
                }
                .foregroundStyle(Theme.textSecondary)
                ForEach(run.rows) { row in
                    GridRow {
                        HStack(spacing: 5) {
                            Text(row.model.displayName).lineLimit(1).help(row.model.id)
                            if let tier = row.tier {
                                Text(tier == .fast ? "Fast" : "Standard")
                                    .foregroundStyle(tier == .fast ? Theme.neon : Theme.textSecondary)
                                if row.unconfirmedTier > 0 { Text("*").foregroundStyle(Theme.warning) }
                            }
                            Spacer(minLength: 0)
                        }
                        Text(row.averageMilliseconds.map { "\($0) ms" } ?? "—")
                        Text(row.attempts == 0 ? "—" : "\(row.onTime)/\(row.attempts)")
                        Text(row.attempts == 0 ? "—" : "\(row.correct)/\(row.attempts)")
                    }
                }
            }
            .monospacedDigit()
            if run.rows.contains(where: { $0.unconfirmedTier > 0 }) {
                Text("* OpenAI didn’t confirm the requested speed for every reply.").foregroundStyle(Theme.warning)
            }
            if run.rows.contains(where: { $0.failures > 0 }) {
                Text("Some requests failed or exceeded 5 seconds. They count as misses and are excluded from average time.")
                    .foregroundStyle(Theme.warning)
            }
            Text("Correct counts exact matches, including late replies. Dictation uses the local result after 2 seconds. Your settings stay unchanged.")
                .foregroundStyle(Theme.textSecondary)
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }
}
