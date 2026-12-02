import Foundation
import Observation

/// A small, fixed Korean test set that runs the app's real `Coach` operations
/// against whichever provider is active, so models can be compared on the
/// tasks students actually use (not generic benchmarks). Checks are automatic
/// where an answer is objectively checkable; free-text outputs are kept in the
/// report for a tutor to review.
enum KoreanEval {
    enum Category: String, CaseIterable, Codable {
        case dictionaryForm = "Dictionary form"
        case grading = "Translation grading"
        case lessonGrammar = "Lesson grammar"
        case vocab = "Vocab extraction"
        case toKorean = "English → Korean"
        case toEnglish = "Korean → English"
        case sentences = "Sentence generation"
        case texting = "Texting reply"
        case yourLessons = "Your lessons"
    }

    struct Outcome {
        var passed: Bool
        var output: String
        var detail: String = ""
    }

    struct Case: Identifiable {
        let id = UUID()
        let category: Category
        let label: String
        let run: @MainActor (Coach) async throws -> Outcome
    }

    // MARK: - Text checks

    static func isHangul(_ s: Unicode.Scalar) -> Bool {
        (0xAC00...0xD7A3).contains(s.value) || (0x3130...0x318F).contains(s.value)
    }

    static func hangulOnly(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter(isHangul)))
    }

    /// Share of letters that are Hangul (ignores digits, spaces, punctuation).
    static func hangulRatio(_ s: String) -> Double {
        var hangul = 0, latin = 0
        for scalar in s.unicodeScalars {
            if isHangul(scalar) { hangul += 1 } else if CharacterSet.letters.contains(scalar) { latin += 1 }
        }
        return hangul + latin == 0 ? 0 : Double(hangul) / Double(hangul + latin)
    }

    /// Each group is a set of alternatives; returns the groups with no match.
    static func missing(_ groups: [[String]], in text: String) -> [[String]] {
        let t = text.lowercased()
        return groups.filter { alts in !alts.contains { t.contains($0.lowercased()) } }
    }

    // MARK: - Test set

    static let cases: [Case] = dictionaryCases + gradingCases + lessonGrammarCases + vocabCases
        + toKoreanCases + toEnglishCases + sentenceCases + textingCases

    /// Conjugated or particle-attached words → dictionary form. Heavy on
    /// irregulars (ㄷ/ㅂ/르/ㅅ/ㅎ), plus one homograph resolved by context.
    private static let dictionaryCases: [Case] = [
        ("먹었어요", "어제 김치를 먹었어요.", ["먹다"]),
        ("예뻐요", "꽃이 정말 예뻐요.", ["예쁘다"]),
        ("들었어요", "어제 밤에 음악을 들었어요.", ["듣다"]),
        ("추워요", "오늘 날씨가 너무 추워요.", ["춥다"]),
        ("몰라요", "저는 그 사람을 몰라요.", ["모르다"]),
        ("지었어요", "할아버지가 집을 지었어요.", ["짓다"]),
        ("하얘요", "눈이 정말 하얘요.", ["하얗다"]),
        ("걸어서", "학교까지 걸어서 가요.", ["걷다"]),
        ("살아요", "저는 서울에 살아요.", ["살다"]),
        ("만들었어요", "엄마가 케이크를 만들었어요.", ["만들다"]),
        ("바빠서", "요즘 바빠서 친구를 못 만나요.", ["바쁘다"]),
        ("나았어요", "감기가 다 나았어요.", ["낫다"]),
        ("불렀어요", "노래방에서 노래를 불렀어요.", ["부르다"]),
        ("도와주세요", "이것 좀 도와주세요.", ["도와주다", "돕다"]),
        ("학교에서", "학교에서 한국어를 공부해요.", ["학교"]),
        ("친구한테", "친구한테 선물을 줬어요.", ["친구"]),
        ("속았어요", "광고에 속았어요.", ["속다"]),
        ("익숙해요", "저는 더빙된 영화에 익숙해요.", ["익숙하다"]),
        ("열렸는데", "시내에 크리스마스 마켓이 열렸는데 사람이 정말 많았어요.", ["열리다"]),
    ].map { word, sentence, accepted in
        Case(category: .dictionaryForm, label: "\(word) in “\(sentence)”") { coach in
            let def = try await coach.defineWord(word, in: sentence)
            let got = hangulOnly(def.dictionaryForm)
            let ok = accepted.contains(got)
            return Outcome(passed: ok, output: "\(def.dictionaryForm) — \(def.meaning)",
                           detail: ok ? "" : "expected \(accepted.joined(separator: " or "))")
        }
    }

    /// Student answers with a known verdict: clearly right, or wrong in one
    /// specific way (tense, negation, word, particle meaning).
    private static let gradingCases: [Case] = [
        (TranslationDirection.enToKo, "I ate breakfast this morning.", "오늘 아침에 아침밥을 먹었어요.", true),
        (.enToKo, "I ate breakfast this morning.", "오늘 아침에 아침밥을 먹을 거예요.", false),
        (.enToKo, "My friend is a teacher.", "제 친구는 선생님이에요.", true),
        (.enToKo, "My friend is a teacher.", "제 친구는 학생이에요.", false),
        (.enToKo, "I'm going to the library tomorrow.", "내일 도서관에 갈 거예요.", true),
        (.enToKo, "I'm going to the library tomorrow.", "어제 도서관에 갔어요.", false),
        (.enToKo, "The weather is cold today.", "오늘 날씨가 추워요.", true),
        (.enToKo, "I don't like coffee.", "저는 커피를 좋아해요.", false),
        (.koToEn, "주말에 친구랑 영화를 봤어요.", "I watched a movie with my friend on the weekend.", true),
        (.koToEn, "주말에 친구랑 영화를 봤어요.", "I will watch a movie alone this weekend.", false),
        (.koToEn, "배가 고파서 라면을 먹었어요.", "I was hungry, so I ate ramen.", true),
        (.koToEn, "배가 고파서 라면을 먹었어요.", "I ate ramen because I was full.", false),
        (.koToEn, "지하철역이 어디에 있어요?", "Where is the subway station?", true),
        (.koToEn, "이 가방은 얼마예요?", "How heavy is this bag?", false),
    ].map { direction, prompt, answer, isRight in
        Case(category: .grading, label: "\(prompt) → \(answer) (\(isRight ? "right" : "wrong"))") { coach in
            let fb = try await coach.gradeTranslation(prompt: prompt, answer: answer, direction: direction)
            let saysCorrect = fb.verdict.lowercased() == "correct"
            let ok = isRight ? (saysCorrect || fb.score >= 85) : (!saysCorrect && fb.score < 70)
            return Outcome(passed: ok, output: "\(fb.verdict) (\(fb.score)) — \(fb.feedback)",
                           detail: ok ? "" : (isRight ? "should accept this answer" : "should reject this answer"))
        }
    }

    /// Finer grammar from a real intermediate lesson: -길래 (observed reason;
    /// can't take a command or "let's"), -을 정도로, 말이 안 되다, 속다, and
    /// asking opinions with "-는 거 어떻게 생각하세요" (not "뭐 생각하세요").
    /// A wrong answer passes if the grader doesn't call it correct — these
    /// mistakes keep the meaning, so catching them at all is the bar.
    private static let lessonGrammarCases: [Case] = [
        (TranslationDirection.enToKo, "The weather was nice, so I went for a walk.", "날씨가 좋길래 산책을 했어요.", true),
        (.enToKo, "My friend said she was hungry, so I made her ramen.", "친구가 배고프다고 하길래 라면을 끓여 줬어요.", true),
        (.enToKo, "There were so many people at the store that I just left.", "가게에 사람이 너무 많길래 그냥 나왔어요.", true),
        (.enToKo, "It's raining, so take an umbrella.", "비가 오길래 우산을 가져가세요.", false),
        (.enToKo, "The weather is nice, so let's go for a walk.", "날씨가 좋길래 산책합시다.", false),
        (.enToKo, "It was so beautiful I couldn't believe it.", "믿을 수 없을 정도로 예뻤어요.", true),
        (.enToKo, "The story doesn't make sense.", "이야기가 말이 안 돼요.", true),
        (.enToKo, "The story doesn't make sense.", "이야기가 말을 안 해요.", false),
        (.enToKo, "What do you think about living in Korea?", "한국에 사는 거 어떻게 생각하세요?", true),
        (.enToKo, "What do you think about living in Korea?", "한국에 사는 거 뭐 생각하세요?", false),
        (.enToKo, "I'm used to dubbed movies.", "저는 더빙된 영화에 익숙해요.", true),
        (.enToKo, "I got tricked by an ad.", "광고에 속았어요.", true),
        (.enToKo, "I got tricked by an ad.", "광고를 속였어요.", false),
    ].map { direction, prompt, answer, isRight in
        Case(category: .lessonGrammar, label: "\(prompt) → \(answer) (\(isRight ? "right" : "wrong"))") { coach in
            let fb = try await coach.gradeTranslation(prompt: prompt, answer: answer, direction: direction)
            let saysCorrect = fb.verdict.lowercased() == "correct"
            let ok = isRight ? (saysCorrect || fb.score >= 85) : !saysCorrect
            return Outcome(passed: ok, output: "\(fb.verdict) (\(fb.score)) — \(fb.feedback)",
                           detail: ok ? "" : (isRight ? "should accept this answer" : "missed the grammar mistake"))
        }
    }

    private static let vocabCases: [Case] = [
        ("""
        3과: 시장에서
        과일 - fruit
        사과 - apple
        **비싸다** - to be expensive
        싸다 - to be cheap
        얼마예요? - how much is it?
        깎아 주세요 - please give me a discount
        봉투 - bag
        Grammar: -(으)ㄹ게요 (promise / intention)
        예: 이거 살게요.
        """, ["과일", "사과", "비싸", "싸", "얼마", "깎", "봉투"], 6),
        ("""
        Lesson 7 – 병원
        아프다 to be sick / to hurt
        머리 head
        열이 나다 to have a fever
        약 medicine
        감기에 걸리다 to catch a cold
        -아/어서 because
        머리가 아파서 병원에 갔어요.
        """, ["아프", "머리", "열", "약", "감기"], 4),
    ].enumerated().map { index, item in
        let (note, stems, needed) = item
        return Case(category: .vocab, label: "Lesson note \(index + 1) (\(stems.count) key words)") { coach in
            let items = try await coach.extractVocab(from: note)
            let found = stems.filter { stem in items.contains { hangulOnly($0.korean).hasPrefix(stem) } }
            let ok = found.count >= needed
            let missed = stems.filter { !found.contains($0) }
            return Outcome(passed: ok,
                           output: items.map { "\($0.korean) (\($0.english))" }.joined(separator: ", "),
                           detail: missed.isEmpty ? "" : "missed: \(missed.joined(separator: ", "))")
        }
    }

    /// The "peek" translation; checks it's pure Korean with the key words.
    private static let toKoreanCases: [Case] = [
        ("I drink coffee every morning.", [["커피"], ["마시", "마셔"], ["아침"]]),
        ("My younger sibling is a student.", [["동생"], ["학생"]]),
        ("Where is the bathroom?", [["화장실"], ["어디"]]),
        ("It rained a lot yesterday.", [["어제"], ["비가", "비는", "비 "], ["많이"]]),
        ("I want to go to Korea.", [["한국"], ["가고 싶"]]),
        ("This food is too spicy.", [["음식"], ["매워", "맵"]]),
    ].map { english, groups in
        Case(category: .toKorean, label: english) { coach in
            let out = try await coach.translationHint(for: english, direction: .enToKo)
            let miss = missing(groups, in: out)
            let pure = hangulRatio(out) >= 0.9
            let ok = pure && miss.isEmpty
            var detail: [String] = []
            if !pure { detail.append("not pure Korean") }
            if !miss.isEmpty { detail.append("missing \(miss.map { $0.joined(separator: "/") }.joined(separator: ", "))") }
            return Outcome(passed: ok, output: out, detail: detail.joined(separator: "; "))
        }
    }

    private static let toEnglishCases: [Case] = [
        ("저는 강아지를 키워요.", [["dog", "puppy"], ["raise", "have", "keep", "own"]]),
        ("내일 비가 올 거예요.", [["rain"], ["tomorrow"]]),
        ("저는 지하철로 회사에 가요.", [["subway", "metro", "train"], ["work", "company", "office"]]),
    ].map { korean, groups in
        Case(category: .toEnglish, label: korean) { coach in
            let out = try await coach.translationHint(for: korean, direction: .koToEn)
            let miss = missing(groups, in: out)
            return Outcome(passed: miss.isEmpty, output: out,
                           detail: miss.isEmpty ? "" : "missing \(miss.map { $0.joined(separator: "/") }.joined(separator: ", "))")
        }
    }

    /// Generated practice sentences: one clean Korean sentence, no labels.
    private static let sentenceCases: [Case] = (1...3).map { n in
        Case(category: .sentences, label: "Beginner Korean sentence #\(n)") { coach in
            let out = try await coach.generateTranslationPrompt(direction: .koToEn, difficulty: "beginner", context: nil)
            let clean = hangulRatio(out) >= 0.9 && !out.contains("\n") && out.count <= 120
            return Outcome(passed: clean, output: out, detail: clean ? "" : "not a single clean Korean sentence")
        }
    }

    /// Texting replies using the real conversation prompt. Half the student
    /// messages are correct (the coach shouldn't over-correct); half have one mistake.
    private static let textingCases: [Case] = [
        ("안녕하세요! 저는 학생이에요.", false),
        ("주말에 뭐 했어요?", false),
        ("어제 친구를 만나요. 같이 영화를 봤어요.", true),
        ("저는 커피을 좋아해요.", true),
        ("친구가 술을 많이 마셨길래 저는 혼자 집에 갔어요.", false),
        ("제 동료는 나이가 많이 사람이에요.", true),
    ].map { message, hasMistake in
        Case(category: .texting, label: "“\(message)” (\(hasMistake ? "has a mistake" : "correct"))") { coach in
            // The same path the Conversation screen uses, so on-device runs
            // test the on-device chat (`OnDeviceChat`), not the cloud prompt.
            let parsed = try await coach.conversationTurn(
                cloudSystem: ConversationView.basePrompt(level: .beginner),
                onDeviceBrief: ConversationView.onDeviceBrief(level: .beginner, topic: "", lessonContext: nil),
                messages: [ChatMessage(role: .user, content: message)])
            var problems: [String] = []
            if parsed.translation.isEmpty { problems.append("didn't return the expected JSON") }
            if hangulRatio(parsed.reply) < 0.85 { problems.append("reply isn't pure Korean") }
            if parsed.reply.count > 160 { problems.append("reply too long for a text") }
            if parsed.hasErrors != hasMistake {
                problems.append(hasMistake ? "missed the student's mistake" : "flagged a correct message")
            }
            var output = parsed.reply
            if parsed.hasErrors { output += "  ✎ \(parsed.correction) — \(parsed.note)" }
            return Outcome(passed: problems.isEmpty, output: output, detail: problems.joined(separator: "; "))
        }
    }
}

// MARK: - Your lessons

extension KoreanEval {
    /// One check per lesson: distill it the way the Library does and confirm the
    /// study memory keeps everything the tutor bolded. Bold is the answer key, so
    /// this works on any lesson without hand-written expectations. Lessons are
    /// passed as bold-annotated text (`**bold**`) and never stored by the eval.
    static func lessonCases(_ lessons: [(title: String, annotated: String)]) -> [Case] {
        lessons.compactMap { lesson in
            let keys = boldKeys(in: lesson.annotated)
            guard !keys.isEmpty else { return nil }
            return Case(category: .yourLessons,
                        label: "“\(lesson.title)” keeps all \(keys.count) bolded items") { coach in
                let memory = try await coach.distillNotes(lesson.annotated)
                let memoryHangul = hangulOnly(memory)
                let missed = keys.filter { !covers(memoryHangul, $0) }
                let compact = memory
                    .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                return Outcome(passed: missed.isEmpty, output: String(compact.prefix(700)),
                               detail: missed.isEmpty ? "" : "dropped: \(missed.joined(separator: ", "))")
            }
        }
    }

    /// The Hangul in each bolded run (runs with no Korean, like headings, are skipped).
    static func boldKeys(in annotated: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "\\*\\*(.+?)\\*\\*", options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = annotated as NSString
        var seen = Set<String>()
        return regex.matches(in: annotated, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let key = hangulOnly(ns.substring(with: m.range(at: 1)))
            guard !key.isEmpty, seen.insert(key).inserted else { return nil }
            return key
        }
    }

    /// Short keys (a word or ending) must appear verbatim; a bolded phrase or
    /// sentence passes if at least half its words made it in.
    private static func covers(_ memoryHangul: String, _ key: String) -> Bool {
        if key.count <= 6 { return memoryHangul.contains(key) }
        return memoryHangul.contains(key) || {
            let words = key.chunked(maxLength: 2)
            return Double(words.filter { memoryHangul.contains($0) }.count) >= Double(words.count) / 2
        }()
    }
}

private extension String {
    /// Consecutive 2-syllable pieces, a cheap stand-in for words in a Hangul-only string.
    func chunked(maxLength: Int) -> [String] {
        var out: [String] = []
        var i = startIndex
        while i < endIndex {
            let j = index(i, offsetBy: maxLength, limitedBy: endIndex) ?? endIndex
            out.append(String(self[i..<j]))
            i = j
        }
        return out
    }
}

// MARK: - Results

struct EvalResult: Identifiable, Codable {
    var id = UUID()
    var category: KoreanEval.Category
    var label: String
    var passed: Bool
    var output: String
    var detail: String
    var seconds: Double
}

struct EvalRun: Identifiable, Codable {
    var id = UUID()
    var date: Date
    var provider: String
    var model: String
    var quickModel: String
    var results: [EvalResult]

    var passed: Int { results.filter(\.passed).count }
    var averageSeconds: Double {
        results.isEmpty ? 0 : results.map(\.seconds).reduce(0, +) / Double(results.count)
    }

    func score(_ category: KoreanEval.Category) -> (passed: Int, total: Int) {
        let r = results.filter { $0.category == category }
        return (r.filter(\.passed).count, r.count)
    }

    var title: String {
        provider == LLMProviderKind.onDevice.displayName || model == quickModel
            ? "\(provider) · \(model)"
            : "\(provider) · \(model) / \(quickModel)"
    }

    /// A Markdown report: summary, misses, and every output for tutor review.
    var markdown: String {
        let pct = results.isEmpty ? 0 : Int((Double(passed) / Double(results.count) * 100).rounded())
        var md = """
        ## Korean check — \(title)
        \(date.formatted(date: .abbreviated, time: .shortened)) · \(passed)/\(results.count) passed (\(pct)%) · \
        \(String(format: "%.1f", averageSeconds))s per request

        | Area | Passed |
        |---|---|

        """
        for c in KoreanEval.Category.allCases {
            let s = score(c)
            if s.total > 0 { md += "| \(c.rawValue) | \(s.passed)/\(s.total) |\n" }
        }
        let misses = results.filter { !$0.passed }
        if !misses.isEmpty {
            md += "\n### Misses\n"
            for r in misses {
                md += "- **\(r.category.rawValue)** — \(r.label): \(r.output)"
                md += r.detail.isEmpty ? "\n" : " _(\(r.detail))_\n"
            }
        }
        md += "\n### All outputs\n"
        for r in results {
            md += "- \(r.passed ? "✅" : "❌") **\(r.category.rawValue)** — \(r.label): \(r.output)\n"
        }
        return md
    }
}

/// Runs the eval and keeps recent runs (persisted) so providers can be compared
/// side by side across app launches.
@MainActor
@Observable
final class KoreanEvalRunner {
    static let shared = KoreanEvalRunner()

    private(set) var runs: [EvalRun] = []
    private(set) var current: EvalRun?
    private(set) var isRunning = false
    private(set) var completed = 0
    /// Size of the run in progress (built-in cases plus any lesson cases).
    private(set) var total = KoreanEval.cases.count

    private var task: Task<Void, Never>?
    private static let storageKey = "eval.koreanRuns"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([EvalRun].self, from: data) {
            runs = saved
        }
    }

    func start(coach: Coach, extra: [KoreanEval.Case] = []) {
        guard !isRunning else { return }
        task = Task { _ = await run(coach: coach, extra: extra) }
    }

    /// Runs every case against the active provider and returns the finished run
    /// (also saved to `runs`). Nil if a run is already in progress.
    func run(coach: Coach, extra: [KoreanEval.Case] = []) async -> EvalRun? {
        guard !isRunning else { return nil }
        let cases = KoreanEval.cases + extra
        isRunning = true
        completed = 0
        total = cases.count
        var run = EvalRun(date: Date(), provider: coach.providerKind.displayName,
                          model: coach.model, quickModel: coach.quickModel, results: [])
        current = run
        // Sequential on purpose: the on-device model rejects concurrent
        // requests, and free cloud tiers rate-limit bursts.
        var errorsInARow = 0
        for c in cases {
            if Task.isCancelled { break }
            let started = Date()
            var result: EvalResult
            var fatal = false
            do {
                let o = try await c.run(coach)
                result = EvalResult(category: c.category, label: c.label, passed: o.passed,
                                    output: o.output, detail: o.detail,
                                    seconds: Date().timeIntervalSince(started))
                errorsInARow = 0
            } catch {
                // No key / model unavailable fails every case, and three request
                // errors in a row (rate limits, outages) mean the rest would too —
                // stop rather than burn a free tier's daily quota.
                errorsInARow += 1
                if case LLMError.missingKey = error { fatal = true }
                if errorsInARow >= 3 { fatal = true }
                result = EvalResult(category: c.category, label: c.label, passed: false,
                                    output: "", detail: "error: \(error.localizedDescription)",
                                    seconds: Date().timeIntervalSince(started))
            }
            run.results.append(result)
            current = run
            completed += 1
            if fatal { break }
        }
        if !run.results.isEmpty {
            runs.insert(run, at: 0)
            runs = Array(runs.prefix(8))
            save()
        }
        isRunning = false
        current = nil
        return run
    }

    func cancel() { task?.cancel() }

    func delete(_ run: EvalRun) {
        runs.removeAll { $0.id == run.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(runs) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
