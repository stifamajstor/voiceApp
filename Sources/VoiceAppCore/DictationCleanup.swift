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
    private static let fillerPatterns: [NSRegularExpression] = {
        let hesitation = #"(?:uh+|ah+|erm+|ähm*|um+)"#
        let englishCue = #"(?:I|we|you|they|he|she|(?-i:it|It)|can|could|would|should|please|the|this|that|these|those|my|our|your|a|to|with|for|and|but|everything|just|how|what|when|where|why|if|is|are|there|open|run|send|show|let|okay)"#
        let sentenceStart = #"(?:^|(?<=[.!?] ))"#
        return [
            sentenceStart + hesitation + #"(?:, +| +(?="# + englishCue + #"\b))"#,
            sentenceStart + #"ähm* +(?=(?:ich|wir|bitte)\b)"#,
            #", +"# + hesitation + #",(?= )"#,
            #"(?<=\b(?:I|we|you|they|he|she|I was|we were|can|could|would|should|please|need|want|think|have|and|but|if|uh|ah) )um+,? +(?=\p{L})"#,
            #"(?<!\d )(?<= )(?:uh+|ah+|erm+|ähm*),? +(?=\p{L})"#,
            #"(?<= )um+,? +(?="# + englishCue + #"\b)"#
        ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    }()

    private static let stutterPatterns = [
        #"(?i)(?<![\w'’\-])(I|we|you|they|he|she|it|this|these|those|same|need|want|might|could|would|should|the|to|a|an|for|from|with|my|your|our|their|and|or|but|if|when|of|just|still)( +\1)(?![\w'’\-])"#,
        #"(?i)(?<![\w'’\-])(I|the|these|this|those)(, +\1)(?![\w'’\-])"#
    ].map { try! NSRegularExpression(pattern: $0) }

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

        for _ in 0..<3 {
            let previousCount = editCount
            for pattern in fillerPatterns {
                let whole = NSRange(result.startIndex..<result.endIndex, in: result)
                remove(pattern.matches(in: result, range: whole).map(\.range))
            }
            if previousCount == editCount { break }
        }

        for _ in 0..<4 {
            let previousCount = editCount
            for pattern in stutterPatterns {
                let matches = pattern.matches(in: result, range: NSRange(result.startIndex..<result.endIndex, in: result))
                remove(matches.map { $0.range(at: 2) })
            }
            if previousCount == editCount { break }
        }

        let leadIn = #"(?i)(?:^|(?<=[.!?] ))((?:I need|I want|Can you|Could you)(?: to)?)"#
        let restart = try! NSRegularExpression(pattern: leadIn + #" *(?:—|--|\.\.\.) *\1\b"#)
        let restarts = restart.matches(in: result, range: NSRange(result.startIndex..<result.endIndex, in: result))
        remove(restarts.map { NSRange(location: $0.range.location, length: $0.range.length - $0.range(at: 1).length) })

        // A comma can mark emphasis. Require another word and keep the first lead-in's capitalization.
        let commaRestart = try! NSRegularExpression(pattern: leadIn + #"(, +\1)(?= +\p{L})"#)
        let commaRestarts = commaRestart.matches(in: result, range: NSRange(result.startIndex..<result.endIndex, in: result))
        let excluded = protected + literals
        remove(commaRestarts.compactMap { match in
            guard !excluded.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { return nil }
            return match.range(at: 2)
        })

        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, editCount < 64 else { return unchanged }
        return DictationCleanupResult(text: result, protectedRanges: protected.compactMap { Range($0, in: result) })
    }
}
