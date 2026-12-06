import Foundation

// MARK: - DTOs

/// One hanja character as the model describes it.
struct HanjaCharInfo: Codable, Hashable, Sendable {
    /// The character itself, e.g. 學.
    var hanja: String
    /// Its Korean reading (음), e.g. 학.
    var reading: String
    /// Its Korean gloss word (훈), e.g. 배울 — together "배울 학".
    var meaning: String
    /// A short English gloss, e.g. "learn, study".
    var english: String

    init(hanja: String, reading: String, meaning: String = "", english: String = "") {
        self.hanja = hanja
        self.reading = reading
        self.meaning = meaning
        self.english = english
    }

    private enum CodingKeys: String, CodingKey { case hanja, character, reading, meaning, english }

    /// Tolerant: only the character itself is required.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys) -> String {
            ((try? c.decode(String.self, forKey: k)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        hanja = str(.hanja).isEmpty ? str(.character) : str(.hanja)
        reading = str(.reading)
        meaning = str(.meaning)
        english = str(.english)
        guard hanja.count == 1, Hanja.isHanja(hanja.first!) else {
            throw DecodingError.dataCorruptedError(forKey: .hanja, in: c, debugDescription: "not one hanja")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hanja, forKey: .hanja)
        try c.encode(reading, forKey: .reading)
        try c.encode(meaning, forKey: .meaning)
        try c.encode(english, forKey: .english)
    }
}

/// The model's hanja for one word: the word written with hanja, plus what
/// each character means.
struct HanjaAnnotation: Decodable, Hashable, Sendable {
    var word: String
    var hanja: String
    var characters: [HanjaCharInfo]

    init(word: String, hanja: String, characters: [HanjaCharInfo] = []) {
        self.word = word
        self.hanja = hanja
        self.characters = characters
    }

    private enum CodingKeys: String, CodingKey { case word, hanja, characters }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        word = ((try? c.decode(String.self, forKey: .word)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        hanja = (try? c.decode(String.self, forKey: .hanja)) ?? ""
        characters = (try? c.decode([LossyCharInfo].self, forKey: .characters))?.compactMap(\.value) ?? []
    }

    /// Decodes a batch, skipping malformed entries instead of failing all of them.
    static func decodeBatch(_ raw: String) -> [HanjaAnnotation] {
        struct Lossy: Decodable {
            var value: HanjaAnnotation?
            init(from decoder: Decoder) throws { value = try? HanjaAnnotation(from: decoder) }
        }
        return (LLMJSON.decode([Lossy].self, from: raw) ?? []).compactMap(\.value)
    }
}

/// Decodes one character, or nothing when it's malformed.
struct LossyCharInfo: Decodable {
    var value: HanjaCharInfo?
    init(from decoder: Decoder) throws { value = try? HanjaCharInfo(from: decoder) }
}

// MARK: - Hanja text

/// Hanja (Chinese characters as used in Korean). A word's hanja is stored as
/// the word itself with each Sino-Korean syllable replaced by its character and
/// native syllables left in Hangul — 先生님 for 선생님 — so it always lines up
/// with the Korean one syllable to one character.
enum Hanja {
    static func isHanja(_ character: Character) -> Bool {
        !character.unicodeScalars.isEmpty && character.unicodeScalars.allSatisfy(isHanjaScalar)
    }

    static func isHanjaScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return true
        default: return false
        }
    }

    static func containsHanja(_ text: String) -> Bool { text.contains(where: isHanja) }

    /// The distinct characters in `text`, in order of first appearance.
    static func characters(in text: String) -> [String] {
        var seen = Set<Character>()
        return text.filter { isHanja($0) && seen.insert($0).inserted }.map(String.init)
    }

    // MARK: 두음법칙

    private static let base: UInt32 = 0xAC00
    private static let initialN = 2, initialR = 5, initialSilent = 11
    /// ㅑ ㅒ ㅕ ㅖ ㅛ ㅠ ㅣ — the vowels before which ㄴ and ㄹ drop to ㅇ.
    private static let yVowels: Set<Int> = [2, 3, 6, 7, 12, 17, 20]

    /// The form a reading takes at the start of a word under the initial-sound
    /// rule (두음법칙): 녀 → 여, 력 → 역, 래 → 내. Anything else is unchanged.
    static func initialForm(_ reading: String) -> String {
        let scalars = Array(reading.precomposedStringWithCanonicalMapping.unicodeScalars)
        guard scalars.count == 1, Hangul.isSyllable(scalars[0]) else { return reading }
        let index = Int(scalars[0].value - base)
        var initial = index / 588
        let medial = (index % 588) / 28, final = index % 28
        if initial == initialR {
            initial = yVowels.contains(medial) ? initialSilent : initialN
        } else if initial == initialN, yVowels.contains(medial) {
            initial = initialSilent
        } else {
            return reading
        }
        let value = base + UInt32(initial * 588 + medial * 28 + final)
        return Unicode.Scalar(value).map { String(Character($0)) } ?? reading
    }

    /// Whether a syllable of a word can be written with a character that reads
    /// `reading` — exactly, or through the initial-sound rule (which also turns
    /// 률/렬 into 율/열 mid-word, as in 비율).
    static func syllable(_ syllable: Character, matches reading: String) -> Bool {
        let s = String(syllable)
        guard !reading.isEmpty else { return false }
        return s == reading || initialForm(s) == initialForm(reading)
    }

    // MARK: Lining up

    /// Lines the model's hanja up with a Korean word, returning the word with
    /// its Sino-Korean syllables in hanja ("先生님" for 선생님) — or "" when the
    /// hanja doesn't fit the word, since a wrong character teaches the wrong
    /// thing. `readings` maps each character to its Korean reading.
    ///
    /// Accepts the full mixed form (先生님) or just the hanja part (先生), which
    /// is fitted at the start or end of the word.
    static func align(korean: String, hanja raw: String, readings: [String: String]) -> String {
        let word = Array(korean.trimmingCharacters(in: .whitespacesAndNewlines))
        let given = Array(raw.filter { isHanja($0) || $0 == " " || Hangul.containsHangul(String($0)) }
            .trimmingCharacters(in: .whitespaces))
        guard !word.isEmpty, given.contains(where: isHanja) else { return "" }

        func fits(_ candidate: [Character]) -> Bool {
            guard candidate.count == word.count else { return false }
            return zip(candidate, word).allSatisfy { written, syllable in
                guard isHanja(written) else { return written == syllable }
                return Self.syllable(syllable, matches: readings[String(written)] ?? "")
            }
        }

        if given.count == word.count {
            return fits(given) ? String(given) : ""
        }
        guard given.count < word.count, given.allSatisfy(isHanja) else { return "" }
        for offset in [0, word.count - given.count] {
            let candidate = Array(word[..<offset]) + given + Array(word[(offset + given.count)...])
            if fits(candidate) { return String(candidate) }
        }
        return ""
    }
}

// MARK: - Roots

/// One of the learner's words, for working out the roots they share.
struct RootWord: Hashable, Sendable {
    var id: String
    var korean: String
    var english: String
    /// The word with hanja in place of its Sino-Korean syllables; "" for none.
    var hanja: String
}

/// Which of the learner's words use which characters.
struct HanjaIndex: Sendable {
    /// A character becomes a root worth studying once this many words use it.
    static let rootThreshold = 2

    private(set) var wordsByCharacter: [String: [RootWord]] = [:]
    /// Characters in order of first appearance, for stable tie-breaking.
    private var order: [String] = []
    /// Every word once, native ones (no hanja) included — they make good
    /// same-sound contrasts and wrong answers.
    let words: [RootWord]

    /// Pass only words whose hanja has been looked up: one with `hanja` ""
    /// counts as native Korean.
    init(_ words: [RootWord]) {
        var seenWords = Set<String>()
        self.words = words.filter { !$0.korean.isEmpty && seenWords.insert($0.korean).inserted }
        for word in self.words {
            for character in Hanja.characters(in: word.hanja) {
                if wordsByCharacter[character] == nil { order.append(character) }
                wordsByCharacter[character, default: []].append(word)
            }
        }
    }

    func words(for character: String) -> [RootWord] { wordsByCharacter[character] ?? [] }

    /// Characters used by at least `rootThreshold` words, most-used first.
    var roots: [String] {
        order.enumerated()
            .filter { words(for: $0.element).count >= Self.rootThreshold }
            .sorted { a, b in
                let ca = words(for: a.element).count, cb = words(for: b.element).count
                return ca == cb ? a.offset < b.offset : ca > cb
            }
            .map(\.element)
    }

    /// Characters only one word uses so far.
    var seenOnce: [String] { order.filter { words(for: $0).count == 1 } }

    /// The learner's words that have a syllable reading like `character` but
    /// written with a different character — or none, when it's native Korean.
    /// "Same sound, different root": 학 in 학대 (虐) is not 학 in 학교 (學).
    func soundAlikes(of character: String, reading: String) -> [(word: RootWord, character: String)] {
        var out: [(RootWord, String)] = []
        for word in words {
            let korean = Array(word.korean)
            let mixed = word.hanja.isEmpty ? korean : Array(word.hanja)
            guard mixed.count == korean.count, !mixed.contains(where: { String($0) == character }) else { continue }
            if let index = korean.indices.first(where: { Hanja.syllable(korean[$0], matches: reading) }) {
                out.append((word, Hanja.isHanja(mixed[index]) ? String(mixed[index]) : ""))
            }
        }
        return out
    }

    /// The syllable `character` stands for in `word` (학 for 學 in 학교).
    static func syllable(of character: String, in word: RootWord) -> String? {
        let mixed = Array(word.hanja), korean = Array(word.korean)
        guard mixed.count == korean.count,
              let index = mixed.firstIndex(where: { String($0) == character }) else { return nil }
        return String(korean[index])
    }
}

// MARK: - Root drills

/// A question about the characters in the learner's words.
struct RootQuestion: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        /// "학 in 학교 is 學. Which word uses the same 학?"
        case sharedRoot
        /// "學 learn + 者 person: what does 학자 mean?"
        case meaningFromRoots
    }

    struct Option: Hashable, Sendable {
        /// The Korean (shared roots) or the English meaning (meaning from roots).
        var title: String
        /// Shown under the title before answering — the meaning, for shared roots.
        var detail: String
        /// The word the option stands for, so its hanja can be shown afterwards.
        var word: RootWord
    }

    var id: Int
    var kind: Kind
    var word: RootWord
    /// The character asked about (shared roots); "" otherwise.
    var focus: String
    /// The syllable `focus` stands for in `word` (shared roots); "" otherwise.
    var syllable: String
    var options: [Option]
    var correctIndex: Int
}

/// Builds root drills from the learner's own words — no AI, no network.
enum RootDrill {
    static let optionCount = 4

    static func makeSession<G: RandomNumberGenerator>(
        words: [RootWord], count: Int, using rng: inout G
    ) -> [RootQuestion] {
        let index = HanjaIndex(words)
        var shared = sharedRootCandidates(index).shuffled(using: &rng)
        var meaning = index.words.filter { Hanja.containsHanja($0.hanja) }.shuffled(using: &rng)
        var questions: [RootQuestion] = []
        var usedWords = Set<String>()
        var preferShared = true
        while questions.count < count, !(shared.isEmpty && meaning.isEmpty) {
            let id = questions.count
            if preferShared, let pair = shared.popLast() {
                if usedWords.insert(pair.0.korean).inserted,
                   let q = sharedRoot(id: id, word: pair.0, character: pair.1, index: index, using: &rng) {
                    questions.append(q)
                    preferShared.toggle()
                }
            } else if let word = meaning.popLast() {
                if usedWords.insert(word.korean).inserted,
                   let q = meaningFromRoots(id: id, word: word, index: index, using: &rng) {
                    questions.append(q)
                    preferShared.toggle()
                }
            } else {
                preferShared.toggle()
            }
        }
        return questions
    }

    /// Every (word, character) pair where another word shares the character.
    private static func sharedRootCandidates(_ index: HanjaIndex) -> [(RootWord, String)] {
        index.roots.flatMap { character in index.words(for: character).map { ($0, character) } }
    }

    static func sharedRoot<G: RandomNumberGenerator>(
        id: Int, word: RootWord, character: String, index: HanjaIndex, using rng: inout G
    ) -> RootQuestion? {
        guard let syllable = HanjaIndex.syllable(of: character, in: word),
              let answer = index.words(for: character).filter({ $0.korean != word.korean }).randomElement(using: &rng)
        else { return nil }
        // Same-sound words with another character are the instructive wrong
        // answers; any other word fills the rest.
        let users = Set(index.words(for: character).map(\.korean))
        let alikes = index.soundAlikes(of: character, reading: syllable).map(\.word).shuffled(using: &rng)
        let others = index.words.filter { !users.contains($0.korean) }.shuffled(using: &rng)
        var seen = Set<String>()
        let wrong = (alikes + others).filter { seen.insert($0.korean).inserted }.prefix(optionCount - 1)
        guard !wrong.isEmpty else { return nil }
        let options = ([answer] + wrong).map { RootQuestion.Option(title: $0.korean, detail: $0.english, word: $0) }
            .shuffled(using: &rng)
        return RootQuestion(id: id, kind: .sharedRoot, word: word, focus: character, syllable: syllable,
                            options: options,
                            correctIndex: options.firstIndex { $0.word.korean == answer.korean } ?? 0)
    }

    static func meaningFromRoots<G: RandomNumberGenerator>(
        id: Int, word: RootWord, index: HanjaIndex, using rng: inout G
    ) -> RootQuestion? {
        let answer = word.english.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return nil }
        var seen: Set<String> = [answer.lowercased()]
        let wrong = index.words.shuffled(using: &rng).filter {
            let meaning = $0.english.trimmingCharacters(in: .whitespacesAndNewlines)
            return !meaning.isEmpty && seen.insert(meaning.lowercased()).inserted
        }.prefix(optionCount - 1)
        guard !wrong.isEmpty else { return nil }
        let options = ([word] + wrong).map { RootQuestion.Option(title: $0.english, detail: "", word: $0) }
            .shuffled(using: &rng)
        return RootQuestion(id: id, kind: .meaningFromRoots, word: word, focus: "", syllable: "",
                            options: options,
                            correctIndex: options.firstIndex { $0.word.korean == word.korean } ?? 0)
    }
}
