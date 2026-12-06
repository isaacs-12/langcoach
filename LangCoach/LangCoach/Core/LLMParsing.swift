import Foundation

/// Tolerant handling of "raw JSON in a text reply" — the structured-output
/// pattern every coaching call uses (see CLAUDE.md). Models occasionally wrap
/// the JSON in markdown fences or a sentence of preamble despite instructions.
enum LLMJSON {
    /// Removes a surrounding ```…``` fence if present.
    static func stripFences(_ s: String) -> String {
        var text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let range = text.range(of: "\n") {
                text = String(text[range.upperBound...])
            }
            if let close = text.range(of: "```", options: .backwards) {
                text = String(text[..<close.lowerBound])
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The JSON payload inside a reply: fences stripped, and any prose before
    /// the first `{`/`[` or after the matching final `}`/`]` dropped.
    static func payload(_ raw: String) -> String {
        let text = stripFences(raw)
        guard let start = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return text }
        let closer: Character = text[start] == "{" ? "}" : "]"
        guard let end = text.lastIndex(of: closer), end > start else { return text }
        return String(text[start...end])
    }

    static func decode<T: Decodable>(_ type: T.Type, from raw: String) -> T? {
        guard let data = payload(raw).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

// MARK: - DTOs

struct ExtractedVocab: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var korean: String
    var english: String
    var reading: String = ""
    var example: String = ""

    private enum CodingKeys: String, CodingKey { case korean, english, reading, example }

    init(korean: String, english: String, reading: String = "", example: String = "") {
        self.korean = korean
        self.english = english
        self.reading = reading
        self.example = example
    }

    /// Tolerant: `reading`/`example` are routinely omitted by the fast model.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        korean = try c.decode(String.self, forKey: .korean)
        english = (try? c.decode(String.self, forKey: .english)) ?? ""
        reading = (try? c.decode(String.self, forKey: .reading)) ?? ""
        example = (try? c.decode(String.self, forKey: .example)) ?? ""
    }
}

/// A context-aware dictionary lookup for one tapped Korean word. Decoded
/// tolerantly: any missing key falls back to "" so a partial response from the
/// fast model still yields something showable rather than throwing.
struct WordDefinition: Hashable, Sendable {
    var word: String
    var dictionaryForm: String
    var reading: String
    var partOfSpeech: String
    var meaning: String
    var note: String
    /// The dictionary form with hanja in place of its Sino-Korean syllables
    /// (see `Hanja`): "" for a native word, nil when hanja wasn't looked up.
    var hanja: String? = nil
    /// What each character in `hanja` means, as the model described them.
    var characters: [HanjaCharInfo] = []
}

extension WordDefinition: Decodable {
    private enum CodingKeys: String, CodingKey {
        case word, dictionaryForm, reading, partOfSpeech, meaning, note, hanja, characters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys) -> String { (try? c.decode(String.self, forKey: k)) ?? "" }
        word = str(.word)
        dictionaryForm = str(.dictionaryForm)
        reading = str(.reading)
        partOfSpeech = str(.partOfSpeech)
        meaning = str(.meaning)
        note = str(.note)
        hanja = try? c.decode(String.self, forKey: .hanja)
        characters = (try? c.decode([LossyCharInfo].self, forKey: .characters))?.compactMap(\.value) ?? []
    }
}

enum TranslationDirection: String, CaseIterable, Identifiable, Codable, Sendable {
    case enToKo
    case koToEn

    var id: String { rawValue }
    var label: String { self == .enToKo ? "English → Korean" : "Korean → English" }
    var shortLabel: String { self == .enToKo ? "EN → KO" : "KO → EN" }
    var sourceLabel: String { self == .enToKo ? "English" : "Korean" }
    var targetLabel: String { self == .enToKo ? "Korean" : "English" }
    var instruction: String {
        self == .enToKo ? "from English into Korean" : "from Korean into English"
    }
}

struct TranslationFeedback: Codable, Equatable, Sendable {
    var score: Int
    var verdict: String
    var corrected: String
    var feedback: String

    init(score: Int, verdict: String, corrected: String, feedback: String) {
        self.score = score
        self.verdict = verdict
        self.corrected = corrected
        self.feedback = feedback
    }

    private enum CodingKeys: String, CodingKey { case score, verdict, corrected, feedback }

    /// Tolerant: accepts a numeric string or float score and missing prose keys.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let i = try? c.decode(Int.self, forKey: .score) {
            score = i
        } else if let d = try? c.decode(Double.self, forKey: .score) {
            score = Int(d.rounded())
        } else if let s = try? c.decode(String.self, forKey: .score), let d = Double(s.filter { $0.isNumber || $0 == "." }) {
            score = Int(d.rounded())
        } else {
            throw DecodingError.dataCorruptedError(forKey: .score, in: c, debugDescription: "missing score")
        }
        score = min(100, max(0, score))
        verdict = (try? c.decode(String.self, forKey: .verdict)) ?? (score >= 90 ? "correct" : score >= 60 ? "close" : "incorrect")
        corrected = (try? c.decode(String.self, forKey: .corrected)) ?? ""
        feedback = (try? c.decode(String.self, forKey: .feedback)) ?? ""
    }
}

/// One conversation reply from the coach, parsed from its JSON envelope.
struct ConversationReply: Equatable, Sendable {
    var reply: String
    var translation: String
    var hasErrors: Bool
    var correction: String
    var note: String

    static func parse(_ raw: String) -> ConversationReply {
        let cleaned = LLMJSON.payload(raw)
        if let data = cleaned.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let reply = obj["reply"] as? String, !reply.isEmpty {
            let correction = (obj["correction"] as? String) ?? ""
            return ConversationReply(
                reply: reply,
                translation: (obj["translation"] as? String) ?? "",
                // Only flag an error when there's actually a fix to show.
                hasErrors: ((obj["hasErrors"] as? Bool) ?? false) && !correction.isEmpty,
                correction: correction,
                note: (obj["note"] as? String) ?? ""
            )
        }
        // Fallback: treat the whole thing as the reply.
        return ConversationReply(
            reply: LLMJSON.stripFences(raw), translation: "", hasErrors: false, correction: "", note: "")
    }
}

/// A sentence pair generated ahead of time for the offline practice bank.
struct GeneratedSentence: Decodable, Equatable, Sendable {
    var korean: String
    var english: String
    /// Other natural Korean phrasings that should also be accepted.
    var alternates: [String]
    /// A one-line grammar/usage note shown after answering.
    var note: String

    private enum CodingKeys: String, CodingKey { case korean, english, alternates, note }

    init(korean: String, english: String, alternates: [String] = [], note: String = "") {
        self.korean = korean
        self.english = english
        self.alternates = alternates
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        korean = try c.decode(String.self, forKey: .korean)
        english = try c.decode(String.self, forKey: .english)
        alternates = (try? c.decode([String].self, forKey: .alternates)) ?? []
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
    }

    /// Decodes a batch, skipping malformed or empty entries instead of failing
    /// the whole pack.
    static func decodeBatch(_ raw: String) -> [GeneratedSentence] {
        struct Lossy: Decodable {
            var value: GeneratedSentence?
            init(from decoder: Decoder) throws { value = try? GeneratedSentence(from: decoder) }
        }
        let items = LLMJSON.decode([Lossy].self, from: raw) ?? []
        return items.compactMap(\.value).filter {
            !$0.korean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.english.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

// MARK: - Study memory

/// The structured shape the distiller returns. Asking for JSON (rather than a
/// free-form 4-section blob) is far more reliable on the fast model, which
/// otherwise intermittently drops whole sections. Keys are optional so a
/// partial response still decodes.
struct DistilledMemory: Decodable, Equatable, Sendable {
    var keyStructure: String?
    var vocab: [String]?
    var grammar: [String]?
    var themes: [String]?

    var hasContent: Bool {
        !(vocab ?? []).isEmpty || !(grammar ?? []).isEmpty
            || !(themes ?? []).isEmpty || !(keyStructure ?? "").isEmpty
    }
}

/// The plain-text "study memory" format: rendered from `DistilledMemory`,
/// displayed as-is, sent as practice context, and parsed back for themes/vocab.
enum StudyMemory {
    /// Stable section headers `render` emits; used to detect where one block
    /// ends and the next begins.
    private static let headers = ["KEY STRUCTURE", "VOCAB", "GRAMMAR", "THEMES"]
    /// Markdown/list decoration the model sometimes adds despite instructions.
    private static let decoration = CharacterSet(charactersIn: " \t*#->•")

    static func render(_ m: DistilledMemory) -> String {
        func bullets(_ items: [String]?) -> String {
            (items ?? [])
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t-•")) }
                .filter { !$0.isEmpty }
                .map { "- \($0)" }
                .joined(separator: "\n")
        }
        let ks = (m.keyStructure ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let themes = (m.themes ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        return """
        KEY STRUCTURE: \(ks.isEmpty ? "none" : ks)

        VOCAB:
        \(bullets(m.vocab))

        GRAMMAR:
        \(bullets(m.grammar))

        THEMES: \(themes)
        """
    }

    /// The practice themes on the `THEMES:` line.
    static func themes(in memory: String) -> [String] {
        for line in memory.split(whereSeparator: \.isNewline) {
            let cleaned = line.trimmingCharacters(in: decoration)
            guard let range = cleaned.range(of: "THEMES", options: [.caseInsensitive, .anchored])
            else { continue }
            let list = cleaned[range.upperBound...].drop { $0 == ":" || $0 == "*" || $0 == " " }
            return list
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " *_")) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    /// The bulleted lines under a `NAME:` header, stripped of decoration,
    /// stopping at the next section header or blank gap.
    static func section(_ name: String, in memory: String) -> [String] {
        var out: [String] = []
        var inSection = false
        for raw in memory.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: decoration)
            if line.isEmpty {
                if inSection, !out.isEmpty { break }
                continue
            }
            let upper = line.uppercased()
            if let header = headers.first(where: { upper.hasPrefix($0) }) {
                inSection = (header == name.uppercased())
                continue
            }
            if inSection { out.append(line) }
        }
        return out
    }

    /// Splits a vocab line ("한국어 — English meaning") into its two sides.
    /// Returns nil when there's no recognizable separator or no Hangul on the left.
    static func vocabPair(_ entry: String) -> (korean: String, english: String)? {
        for separator in [" — ", " – ", " - ", "—", "–", ": ", " = "] {
            guard let range = entry.range(of: separator) else { continue }
            let korean = entry[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let english = entry[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !korean.isEmpty, !english.isEmpty, Hangul.containsHangul(korean) else { continue }
            return (korean, english)
        }
        return nil
    }
}
