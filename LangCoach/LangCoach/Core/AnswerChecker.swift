import Foundation

/// Grades a typed answer against known-good answers **without a network call**.
///
/// This is what makes drills and the offline sentence bank work on a plane. It
/// is deliberately forgiving about things a human tutor would wave through
/// (spacing, punctuation, capitalization, "a"/"the") and reports near-misses as
/// `close` so the learner sees the reference instead of a flat "wrong".
enum AnswerChecker {
    enum Verdict: String, Sendable { case correct, close, incorrect }
    enum Language: Sendable { case korean, english }

    struct Result: Equatable, Sendable {
        var verdict: Verdict
        /// 0…1 similarity to the closest accepted answer.
        var similarity: Double
        /// The accepted answer the attempt was closest to.
        var closest: String

        /// A 0–100 score comparable to the AI grader's.
        var score: Int { Int((similarity * 100).rounded()) }
    }

    static func check(_ answer: String, accepted: [String], language: Language) -> Result {
        let candidates = accepted.flatMap { alternatives(in: $0, language: language) }
        let attempt = normalize(answer, language: language)
        var best = Result(verdict: .incorrect, similarity: 0, closest: accepted.first ?? "")
        guard !attempt.isEmpty else { return best }

        for candidate in candidates {
            let target = normalize(candidate, language: language)
            guard !target.isEmpty else { continue }
            let similarity: Double
            if attempt == target {
                similarity = 1
            } else {
                switch language {
                case .korean:
                    similarity = TextDistance.similarity(Hangul.decompose(attempt), Hangul.decompose(target))
                case .english:
                    similarity = max(
                        TextDistance.similarity(Array(attempt), Array(target)),
                        tokenOverlap(attempt, target)
                    )
                }
            }
            if similarity > best.similarity {
                best = Result(verdict: .incorrect, similarity: similarity, closest: candidate)
            }
        }
        if best.similarity >= 0.999 {
            best.verdict = .correct
        } else if best.similarity >= closeThreshold(language) {
            best.verdict = .close
        }
        return best
    }

    private static func closeThreshold(_ language: Language) -> Double {
        language == .korean ? 0.8 : 0.72
    }

    /// Splits a glossary-style answer into the separate things a learner might
    /// type: "to eat; to have (a meal)" → ["to eat", "to have (a meal)",
    /// "to have", "eat", "have", …]. Korean answers only split on " / " and ";".
    static func alternatives(in answer: String, language: Language) -> [String] {
        let separators: [String] = language == .english ? [";", "/", ","] : [";", " / ", "\n"]
        var parts = [answer]
        for separator in separators {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        var out: [String] = [answer]
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            out.append(trimmed)
            let withoutParens = removingParentheticals(trimmed)
            if withoutParens != trimmed, !withoutParens.isEmpty { out.append(withoutParens) }
            // "(to) eat" style optional words: also accept with the parens' content kept.
            let unwrapped = trimmed.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
            if unwrapped != trimmed { out.append(unwrapped) }
            if language == .english {
                for base in [trimmed, withoutParens] {
                    let lowered = base.lowercased()
                    if lowered.hasPrefix("to "), lowered.count > 3 { out.append(String(base.dropFirst(3))) }
                }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    private static func removingParentheticals(_ s: String) -> String {
        var out = ""
        var depth = 0
        for ch in s {
            if ch == "(" || ch == "[" { depth += 1; continue }
            if ch == ")" || ch == "]" { depth = max(0, depth - 1); continue }
            if depth == 0 { out.append(ch) }
        }
        return out
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Canonical form for comparison. Korean drops all whitespace (spacing rules
    /// are genuinely hard and not what's being tested); English lowercases,
    /// strips punctuation and articles, and expands common contractions.
    static func normalize(_ text: String, language: Language) -> String {
        let folded = text.precomposedStringWithCanonicalMapping.lowercased()
        var kept = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || Hangul.isSyllable(scalar) {
                kept.append(scalar)
            } else if scalar == "'" || scalar == "’" {
                continue // "don't" → "dont", matched against the expanded form below
            } else {
                kept.append(" ")
            }
        }
        var words = String(kept).split(separator: " ").map(String.init)
        switch language {
        case .korean:
            return words.joined()
        case .english:
            words = words.flatMap { contractions[$0] ?? [$0] }
            words.removeAll { articles.contains($0) }
            return words.joined(separator: " ")
        }
    }

    private static let articles: Set<String> = ["a", "an", "the"]
    private static let contractions: [String: [String]] = [
        "im": ["i", "am"], "its": ["it", "is"], "dont": ["do", "not"], "doesnt": ["does", "not"],
        "didnt": ["did", "not"], "cant": ["can", "not"], "cannot": ["can", "not"],
        "wont": ["will", "not"], "isnt": ["is", "not"], "arent": ["are", "not"],
        "wasnt": ["was", "not"], "werent": ["were", "not"], "ill": ["i", "will"],
        "ive": ["i", "have"], "id": ["i", "would"], "youre": ["you", "are"],
        "theyre": ["they", "are"], "were": ["were"], "thats": ["that", "is"],
        "whats": ["what", "is"], "lets": ["let", "us"], "hes": ["he", "is"], "shes": ["she", "is"],
        "theres": ["there", "is"], "couldnt": ["could", "not"], "shouldnt": ["should", "not"],
        "wouldnt": ["would", "not"], "havent": ["have", "not"], "hasnt": ["has", "not"],
    ]

    /// Dice coefficient over word multisets — rewards the right words in a
    /// different order, which character edit distance punishes too hard.
    private static func tokenOverlap(_ a: String, _ b: String) -> Double {
        let ta = a.split(separator: " ").map(String.init)
        var remaining = b.split(separator: " ").map(String.init)
        let total = ta.count + remaining.count
        guard total > 0 else { return 1 }
        var shared = 0
        for token in ta {
            if let i = remaining.firstIndex(of: token) {
                remaining.remove(at: i)
                shared += 1
            }
        }
        return Double(2 * shared) / Double(total)
    }
}
