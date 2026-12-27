import Foundation

public enum DictationCleanupMode: String, CaseIterable, Codable, Sendable {
    case verbatim
    case removeFillers

    public static func preferenceKey(for trigger: CaptureTrigger) -> String {
        switch trigger {
        case .pushToTalk: return "dictationCleanup.pushToTalk"
        case .toggle: return "dictationCleanup.toggle"
        case .notePushToTalk: return "dictationCleanup.notePushToTalk"
        case .noteToggle: return "dictationCleanup.noteToggle"
        }
    }

    public static func saved(for trigger: CaptureTrigger, defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: preferenceKey(for: trigger)).flatMap(Self.init(rawValue:)) ?? .verbatim
    }
}

public struct DictationCleanupResult {
    public let text: String
    public let protectedRanges: [Range<String.Index>]
}

public enum DictationCleanup {
    public static func apply(
        _ text: String,
        mode: DictationCleanupMode,
        protectedRanges: [Range<String.Index>] = []
    ) -> DictationCleanupResult {
        let unchanged = DictationCleanupResult(text: text, protectedRanges: protectedRanges)
        guard mode == .removeFillers,
              text.utf8.count <= CloudCorrectionConfig.maxTranscriptUTF8Bytes,
              CorrectionEditValidator.wordTokens(in: text).count <= CloudCorrectionConfig.maxTranscriptWords else { return unchanged }
        var result = text
        var protected = protectedRanges.map { NSRange($0, in: text) }
        var literals = DictationTextSafety.literalRanges(in: text)
        // A literal cue protects the following phrase without disabling cleanup earlier in the recording.
        literals += DictationTextSafety.matches(
            #"(?i)\b(?:type|say|word|literal|print|echo|called|named|write|string|variable|token|sage|sag|schreib|schreibe|wort|wörtlich|befehl|reci|riječ|doslovno|upiši|napiši)\b[^.!?\r\n]*"#,
            in: text)
        var editCount = 0

        func remove(_ candidates: [NSRange]) {
            let excluded = protected + literals
            let accepted = candidates.filter { candidate in
                !excluded.contains { NSIntersectionRange($0, candidate).length > 0 }
            }
            for range in accepted.reversed() {
                guard editCount < 64, let stringRange = Range(range, in: result) else { continue }
                let letters = result[stringRange].filter(\.isLetter)
                guard letters.count < 2 || !letters.allSatisfy(\.isUppercase) else { continue }
                result.removeSubrange(stringRange)
                func shifted(_ span: NSRange) -> NSRange {
                    NSRange(location: span.location - (NSMaxRange(range) <= span.location ? range.length : 0),
                            length: span.length)
                }
                protected = protected.map(shifted)
                literals = literals.map(shifted)
                editCount += 1
            }
        }

        let startFiller = #"(?i)(?:^|(?<=[.!?] ))(?:um|uh|erm|ähm|äh)(?:, +| +(?=(?:I|we|you|can|could|please|open|run|send|show|ich|wir|bitte)\b))"#
        remove(DictationTextSafety.matches(startFiller, in: result))
        // The trailing space remains in place so the neighbouring words cannot merge.
        remove(DictationTextSafety.matches(#"(?i), +(?:um|uh|erm|ähm|äh),(?= )"#, in: result))
        remove(DictationTextSafety.matches(#"(?i)(?<= )(?:uh|erm|ähm|äh), +"#, in: result))

        // English cues avoid treating the German preposition "um" as a hesitation.
        remove(DictationTextSafety.matches(
            #"(?i)(?<= )(?:um|uh|erm),? +(?=(?:the|we|you|they|please|this|that|my|our|your|a|an|to|with|for|and|but|can|could|would)\b)"#,
            in: result))

        let stutter = try! NSRegularExpression(pattern: #"(?<![\w'’\-])(need|want|might|the|to|a|an|for|from|with|my|your|our) +\1(?![\w'’\-])"#)
        for _ in 0..<4 {
            let matches = stutter.matches(in: result, range: NSRange(result.startIndex..<result.endIndex, in: result))
            if matches.isEmpty { break }
            remove(matches.map { NSRange(location: $0.range.location, length: $0.range.length - $0.range(at: 1).length) })
        }

        let restart = try! NSRegularExpression(pattern: #"(?i)(?:^|(?<=[.!?] ))((?:I need|I want|Can you|Could you)(?: to)?) *(?:—|--|\.\.\.) *\1\b"#)
        let restarts = restart.matches(in: result, range: NSRange(result.startIndex..<result.endIndex, in: result))
        remove(restarts.map { NSRange(location: $0.range.location, length: $0.range.length - $0.range(at: 1).length) })

        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, editCount < 64 else { return unchanged }
        return DictationCleanupResult(text: result, protectedRanges: protected.compactMap { Range($0, in: result) })
    }
}
