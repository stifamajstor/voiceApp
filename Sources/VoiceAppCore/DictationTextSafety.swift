import Foundation

enum DictationTextSafety {
    static let sensitiveWords = Set("""
    no not never neither nor without cannot can't don't doesn't didn't won't wouldn't shouldn't couldn't isn't aren't wasn't weren't hasn't haven't hadn't mustn't
    maybe perhaps possibly probably might may think believe guess unsure uncertain possible impossible likely unlikely certain
    lock unlock on off start stop allow deny include exclude accept refuse add drop increase decrease buy sell
    open close run send show keep put delete remove save submit cancel install update apply approve reject enable disable commit push deploy
    i you we they he she it me us them my your our their his her
    nein nicht nie kein keine keinen keinem keiner keines ohne vielleicht eventuell möglicherweise glaube denke
    ne nije nisam nismo nisu neće nemoj nikad bez možda vjerojatno mislim
    zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred thousand million billion first second third half quarter
    null eins ein zwei drei vier fünf sechs sieben acht neun zehn elf zwölf dreizehn vierzehn fünfzehn zwanzig dreißig hundert tausend
    nula jedan jedna jedno dva dvije tri četiri pet šest sedam osam devet deset jedanaest dvanaest dvadeset trideset sto tisuća
    monday tuesday wednesday thursday friday saturday sunday january february march april june july august september october november december today tomorrow yesterday
    montag dienstag mittwoch donnerstag freitag samstag sonntag januar februar märz april mai juni juli august september oktober november dezember heute morgen gestern
    ponedjeljak utorak srijeda četvrtak petak subota nedjelja siječanj veljača ožujak travanj svibanj lipanj srpanj kolovoz rujan listopad studeni prosinac danas sutra jučer
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let ordinaryCapitalizedWords = Set("""
    I A An The This That These Those It We You They My Your Our Please Can Could Would Will Should Open Close Run Send Show Keep Put Make Do If When And But So Also Well Um Uh Erm
    Ich Du Wir Ihr Bitte Kann Könnte Öffne Ähm Äh Ja Ti Mi Vi Molim Otvori
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func literalRanges(in text: String) -> [NSRange] {
        matches(#"(?s)"[^"]*(?:"|$)|“[^”]*(?:”|$)|„[^“]*(?:“|$)|«[^»]*(?:»|$)|`[^`]*(?:`|$)|(?<![\p{L}\p{N}])'(?:[^']|'(?=\p{L}))*(?:'|$)|‘(?:[^’]|’(?=\p{L}))*(?:’|$)"#, in: text)
        + matches(#"(?<!\S)\S*(?:[_/@=\\]|[a-z][A-Z])\S*|(?:https?://|www\.)\S+|\b[\p{L}\p{N}]+(?:\.[\p{L}\p{N}]+)+\b|--?[\p{L}][\p{L}-]*"#, in: text)
        + matches(#"\b(?:git|npm|npx|yarn|pnpm|php|swift|curl|ssh|sudo|rm|ls|cd) +[^\r\n.!?]+"#, in: text)
    }

    static func protectedRanges(in text: String) -> [NSRange] {
        var ranges = literalRanges(in: text)
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
            guard let word else { return }
            if isSensitive(word)
                || (word.first?.isUppercase == true && !ordinaryCapitalizedWords.contains(word)) {
                ranges.append(NSRange(range, in: text))
            }
        }
        return ranges
    }

    static func isSensitive(_ word: String) -> Bool {
        sensitiveWords.contains(word.lowercased()) || word.contains(where: \.isNumber)
    }

    static func matches(_ pattern: String, in text: String) -> [NSRange] {
        // Patterns are fixed and input is bounded by the correction/cleanup entry points.
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)).map(\.range)
    }

    static func validate(
        _ edit: CorrectionEdit,
        changedRange: Range<String.Index>,
        in text: String,
        protectedRanges: [NSRange]
    ) throws {
        let changed = NSRange(changedRange, in: text)
        if protectedRanges.contains(where: { NSIntersectionRange($0, changed).length > 0 }) {
            throw EditValidationError.protectedContent
        }
        let original = CorrectionEditValidator.wordTokens(in: edit.original)
        let replacement = CorrectionEditValidator.wordTokens(in: edit.replacement)
        guard original.count == replacement.count,
              edit.original.filter({ !$0.isLetter && !$0.isNumber })
                == edit.replacement.filter({ !$0.isLetter && !$0.isNumber }) else {
            throw EditValidationError.meaningChange
        }
        var changedWords = 0
        for (before, after) in zip(original, replacement) where before != after {
            changedWords += 1
            if before.lowercased() == "make", after.lowercased() == "mac" {
                let prefix = String(text[..<changedRange.lowerBound].suffix(64))
                guard !matches(#"(?i)\b(?:on|from|using|with|to) (?:my|your|our|the|this|a) $"#, in: prefix).isEmpty else {
                    throw EditValidationError.meaningChange
                }
            }
            guard !isSensitive(before), !isSensitive(after),
                  before.count <= 64, after.count <= 64,
                  distance(before.lowercased(), after.lowercased()) <= min(3, max(2, before.count / 3)) else {
                throw EditValidationError.meaningChange
            }
        }
        guard changedWords <= 2 else { throw EditValidationError.meaningChange }
    }

    private static func distance(_ lhs: String, _ rhs: String) -> Int {
        let right = Array(rhs)
        var previous = Array(0...right.count)
        for (row, left) in lhs.enumerated() {
            var current = [row + 1]
            for (column, right) in right.enumerated() {
                current.append(min(current[column] + 1, previous[column + 1] + 1,
                                   previous[column] + (left == right ? 0 : 1)))
            }
            previous = current
        }
        return previous.last ?? 0
    }
}
