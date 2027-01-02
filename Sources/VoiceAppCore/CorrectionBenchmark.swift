import Foundation

/// A small, reproducible comparison. No user text or saved dictionary entries enter the samples.
public struct CorrectionBenchmark: Sendable {
    struct Sample {
        let input: String
        let expected: String

        init(_ input: String, _ expected: String? = nil) {
            self.input = input
            self.expected = expected ?? input
        }
    }

    static let samples = [
        Sample("Please check whether the file is ready before the call."),
        Sample("Can you check the whether forecast for tomorrow?", "Can you check the weather forecast for tomorrow?"),
        Sample("I think maybe we should leave it at 3.5 for now."),
        Sample("Please make a backup of the entire hard dive.", "Please make a backup of the entire hard drive.")
    ]

    public struct Row: Identifiable, Sendable {
        public let model: CloudModelOption
        public let tier: OpenAIServiceTier?
        public var id: String { model.id + "/" + (tier?.rawValue ?? "") }

        public private(set) var attempts = 0
        public private(set) var correct = 0
        public private(set) var onTime = 0
        public private(set) var failures = 0
        public private(set) var unconfirmedTier = 0
        private var elapsed = Duration.zero

        init(model: CloudModelOption, tier: OpenAIServiceTier?) {
            self.model = model
            self.tier = tier
        }

        public var averageMilliseconds: Int? {
            let replies = attempts - failures
            guard replies > 0 else { return nil }
            return max(1, Int((elapsed / replies) / .milliseconds(1)))
        }

        mutating func record(_ response: CorrectionResponse, for sample: Sample, duration: Duration) {
            attempts += 1
            elapsed += duration
            if let tier, !tier.matches(response.serviceTier) { unconfirmedTier += 1 }
            if duration <= CloudCorrectionConfig.requestDeadline { onTime += 1 }
            let result = try? CorrectionEditValidator.apply(response.edits, to: sample.input, preservingVoice: true)
            if result == sample.expected { correct += 1 }
        }

        mutating func recordFailure() {
            attempts += 1
            failures += 1
        }
    }

    public private(set) var rows: [Row]
    public var total: Int { rows.count * Self.samples.count }
    public var completed: Int { rows.reduce(0) { $0 + $1.attempts } }
    public var isRunning: Bool { completed < total }

    init(provider: CloudProviderID, models: [CloudModelOption]) {
        switch provider {
        case .openAI:
            rows = models.filter { CloudCorrectionConfig.openAIAllowlistedModelIDs.contains($0.id) }
                .flatMap { [Row(model: $0, tier: .standard), Row(model: $0, tier: .fast)] }
        case .anthropic:
            rows = models.prefix(3).map { Row(model: $0, tier: nil) }
        }
    }

    @MainActor
    mutating func run(
        request: (Row, CorrectionPromptContext) async throws -> CorrectionResponse,
        progress: (Self) -> Void
    ) async throws {
        for (round, sample) in Self.samples.enumerated() {
            // Rotate the first variant to share connection warm-up and order effects.
            for offset in rows.indices {
                try Task.checkCancellation()
                let index = (round + offset) % rows.count
                let row = rows[index]
                let context = CorrectionPromptContext(text: sample.input, dictionaryTerms: [], appName: nil, openAITier: row.tier)
                let start = ContinuousClock.now
                do {
                    let response = try await request(row, context)
                    rows[index].record(response, for: sample, duration: start.duration(to: .now))
                } catch {
                    rows[index].recordFailure()
                }
                try Task.checkCancellation()
                progress(self)
            }
        }
    }
}
