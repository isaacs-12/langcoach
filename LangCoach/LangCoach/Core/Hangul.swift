import Foundation

/// Hangul utilities used for offline answer checking.
enum Hangul {
    private static let syllableBase: UInt32 = 0xAC00
    private static let syllableEnd: UInt32 = 0xD7A3
    private static let initials = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    private static let medials = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
    private static let finals: [Character?] = [nil] + Array("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ").map { Optional($0) }

    static func isSyllable(_ scalar: Unicode.Scalar) -> Bool {
        (syllableBase...syllableEnd).contains(scalar.value)
    }

    /// Whether `text` contains any Hangul syllable or compatibility jamo.
    static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { isSyllable($0) || (0x3131...0x318E).contains($0.value) }
    }

    /// Splits precomposed syllables into their compatibility jamo
    /// ("한" → "ㅎㅏㄴ"); everything else passes through unchanged. Comparing at
    /// the jamo level means one wrong vowel counts as one small mistake rather
    /// than a whole wrong character.
    static func decompose(_ text: String) -> [Character] {
        var out: [Character] = []
        out.reserveCapacity(text.count * 3)
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            guard isSyllable(scalar) else {
                out.append(Character(scalar))
                continue
            }
            let index = Int(scalar.value - syllableBase)
            out.append(initials[index / 588])
            out.append(medials[(index % 588) / 28])
            if let final = finals[index % 28] { out.append(final) }
        }
        return out
    }

    /// Whether the final syllable of `text` ends in a consonant (받침) — decides
    /// particle forms like 은/는 and 이/가. Nil when the last character isn't Hangul.
    static func endsWithConsonant(_ text: String) -> Bool? {
        guard let last = text.precomposedStringWithCanonicalMapping.unicodeScalars.last,
              isSyllable(last) else { return nil }
        return (last.value - syllableBase) % 28 != 0
    }
}

enum TextDistance {
    /// Levenshtein edit distance between two sequences.
    static func levenshtein<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// 1.0 for identical sequences, falling toward 0 as they diverge.
    static func similarity<T: Equatable>(_ a: [T], _ b: [T]) -> Double {
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(levenshtein(a, b)) / Double(longest)
    }
}
