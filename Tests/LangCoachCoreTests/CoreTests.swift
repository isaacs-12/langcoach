import XCTest
@testable import LangCoachCore

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

final class SRSTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testNewCardGoodThenGood() {
        var s = SRSState(dueDate: now)
        s = SRS.next(.good, from: s, now: now)
        XCTAssertEqual(s.intervalDays, 1)
        XCTAssertEqual(s.reps, 1)
        s = SRS.next(.good, from: s, now: now)
        XCTAssertEqual(s.intervalDays, 3)
        s = SRS.next(.good, from: s, now: now)
        XCTAssertEqual(s.intervalDays, 7.5, accuracy: 0.001)
        XCTAssertEqual(s.dueDate, now.addingTimeInterval(7.5 * 86_400))
    }

    func testLapseResetsAndFloorsEase() {
        var s = SRSState(dueDate: now, intervalDays: 30, ease: 1.35, reps: 5)
        s = SRS.next(.again, from: s, now: now)
        XCTAssertEqual(s.reps, 0)
        XCTAssertEqual(s.lapses, 1)
        XCTAssertEqual(s.ease, SRS.minEase)
        XCTAssertEqual(s.dueDate, now.addingTimeInterval(600))
        XCTAssertEqual(s.lastReviewed, now)
    }

    func testEasyGrowsFasterThanHard() {
        let s = SRSState(dueDate: now, intervalDays: 10, ease: 2.5, reps: 3)
        XCTAssertGreaterThan(SRS.next(.easy, from: s, now: now).intervalDays,
                             SRS.next(.good, from: s, now: now).intervalDays)
        XCTAssertGreaterThan(SRS.next(.good, from: s, now: now).intervalDays,
                             SRS.next(.hard, from: s, now: now).intervalDays)
    }

    func testLabels() {
        let s = SRSState(dueDate: now)
        XCTAssertEqual(SRS.intervalLabel(.again, from: s, now: now), "10m")
        XCTAssertEqual(SRS.intervalLabel(.good, from: s, now: now), "1d")
        XCTAssertEqual(SRS.intervalLabel(.easy, from: s, now: now), "4d")
        XCTAssertEqual(SRS.shortDuration(90 * 86_400), "3mo")
    }
}

final class HangulTests: XCTestCase {
    func testDecompose() {
        XCTAssertEqual(String(Hangul.decompose("한글")), "ㅎㅏㄴㄱㅡㄹ")
        XCTAssertEqual(String(Hangul.decompose("가a")), "ㄱㅏa")
    }

    func testFinalConsonant() {
        XCTAssertEqual(Hangul.endsWithConsonant("밥"), true)
        XCTAssertEqual(Hangul.endsWithConsonant("사과"), false)
        XCTAssertNil(Hangul.endsWithConsonant("abc"))
    }
}

final class AnswerCheckerTests: XCTestCase {
    func testEnglishIgnoresCaseAndArticles() {
        XCTAssertEqual(AnswerChecker.check("just a moment", accepted: ["Just a moment"], language: .english).verdict, .correct)
        XCTAssertEqual(AnswerChecker.check("Just moment", accepted: ["Just a moment"], language: .english).verdict, .correct)
    }

    func testKoreanIgnoresSpacingAndPunctuation() {
        let r = AnswerChecker.check("저는 학생 이에요", accepted: ["저는 학생이에요."], language: .korean)
        XCTAssertEqual(r.verdict, .correct)
    }

    func testKoreanNearMissIsClose() {
        // One wrong vowel (에 vs 애) out of many jamo.
        let r = AnswerChecker.check("저는 학생이애요", accepted: ["저는 학생이에요"], language: .korean)
        XCTAssertEqual(r.verdict, .close)
        XCTAssertEqual(r.closest, "저는 학생이에요")
    }

    func testKoreanWrongIsIncorrect() {
        let r = AnswerChecker.check("안녕하세요", accepted: ["저는 학생이에요"], language: .korean)
        XCTAssertEqual(r.verdict, .incorrect)
    }

    func testKoreanAlternatesAccepted() {
        let r = AnswerChecker.check("감사해요", accepted: ["감사합니다", "감사해요"], language: .korean)
        XCTAssertEqual(r.verdict, .correct)
    }

    func testEnglishGlossAlternatives() {
        for answer in ["eat", "to eat", "To have", "to have a meal"] {
            let r = AnswerChecker.check(answer, accepted: ["to eat; to have (a meal)"], language: .english)
            XCTAssertEqual(r.verdict, .correct, answer)
        }
    }

    func testEnglishArticlesAndContractions() {
        let r = AnswerChecker.check("I don't have the ticket", accepted: ["I do not have a ticket."], language: .english)
        XCTAssertEqual(r.verdict, .correct)
    }

    func testEnglishUnrelatedIsIncorrect() {
        let r = AnswerChecker.check("school", accepted: ["hospital"], language: .english)
        XCTAssertEqual(r.verdict, .incorrect)
    }

    func testEmptyAnswer() {
        XCTAssertEqual(AnswerChecker.check("  ", accepted: ["네"], language: .korean).verdict, .incorrect)
    }
}

final class KoreanNumberTests: XCTestCase {
    func testSino() {
        XCTAssertEqual(KoreanNumbers.sino(0), "영")
        XCTAssertEqual(KoreanNumbers.sino(10), "십")
        XCTAssertEqual(KoreanNumbers.sino(11), "십일")
        XCTAssertEqual(KoreanNumbers.sino(25), "이십오")
        XCTAssertEqual(KoreanNumbers.sino(100), "백")
        XCTAssertEqual(KoreanNumbers.sino(1_500), "천오백")
        XCTAssertEqual(KoreanNumbers.sino(10_000), "만")
        XCTAssertEqual(KoreanNumbers.sino(15_000), "만 오천")
        XCTAssertEqual(KoreanNumbers.sino(35_000), "삼만 오천")
        XCTAssertEqual(KoreanNumbers.sino(110_000), "십일만")
        XCTAssertEqual(KoreanNumbers.sino(1_250_000), "백이십오만")
        XCTAssertEqual(KoreanNumbers.sino(100_000_000), "일억")
        XCTAssertEqual(KoreanNumbers.sino(120_010_001), "일억 이천일만 일")
    }

    func testNative() {
        XCTAssertEqual(KoreanNumbers.native(1), "하나")
        XCTAssertEqual(KoreanNumbers.native(1, counter: true), "한")
        XCTAssertEqual(KoreanNumbers.native(20), "스물")
        XCTAssertEqual(KoreanNumbers.native(20, counter: true), "스무")
        XCTAssertEqual(KoreanNumbers.native(21, counter: true), "스물한")
        XCTAssertEqual(KoreanNumbers.native(99), "아흔아홉")
        XCTAssertNil(KoreanNumbers.native(100))
        XCTAssertNil(KoreanNumbers.native(0))
    }

    func testTimeDatePhone() {
        XCTAssertEqual(KoreanNumbers.time(hour: 3, minute: 30), "세 시 삼십 분")
        XCTAssertEqual(KoreanNumbers.time(hour: 12, minute: 0), "열두 시")
        XCTAssertEqual(KoreanNumbers.date(month: 6, day: 6), "유월 육일")
        XCTAssertEqual(KoreanNumbers.date(month: 10, day: 10), "시월 십일")
        XCTAssertEqual(KoreanNumbers.date(month: 12, day: 25), "십이월 이십오일")
        XCTAssertEqual(KoreanNumbers.digits("010-1234"), "공일공일이삼사")
    }

    func testDrillItemsAreSelfConsistent() {
        var rng = SeededRNG(7)
        for category in NumberDrillItem.Category.allCases {
            for _ in 0..<200 {
                let item = NumberDrill.make(category, using: &rng)
                XCTAssertFalse(item.korean.isEmpty, "\(category) \(item.display)")
                XCTAssertTrue(Hangul.containsHangul(item.korean))
                XCTAssertTrue(NumberDrill.numericMatches(item.numericAnswer, item))
                XCTAssertEqual(
                    AnswerChecker.check(item.korean, accepted: item.acceptedKorean, language: .korean).verdict,
                    .correct)
            }
        }
    }

    func testNumericMatchingIgnoresSeparators() {
        let item = NumberDrillItem(category: .price, display: "₩15,000", korean: "만 오천 원",
                                   numericAnswer: "15000", gloss: "")
        XCTAssertTrue(NumberDrill.numericMatches("15,000", item))
        XCTAssertTrue(NumberDrill.numericMatches("₩15000", item))
        XCTAssertFalse(NumberDrill.numericMatches("1500", item))
        XCTAssertFalse(NumberDrill.numericMatches("", item))
        XCTAssertEqual(NumberDrill.grouped(1_250_000), "1,250,000")
    }
}

final class DrillEngineTests: XCTestCase {
    let cards = (0..<12).map { DrillCard(id: "c\($0)", korean: "단어\($0)", english: "word \($0)") }

    func testMultipleChoiceHasOneCorrectDistinctAnswer() {
        var rng = SeededRNG(1)
        let session = DrillEngine.makeSession(cards: cards, pool: cards,
                                              kinds: [.meaningChoice, .koreanChoice, .listening],
                                              count: 10, using: &rng)
        XCTAssertEqual(session.count, 10)
        for q in session {
            XCTAssertEqual(q.choices.count, 4)
            XCTAssertEqual(Set(q.choices).count, 4)
            XCTAssertEqual(q.choices[q.correctIndex], q.correctAnswer)
        }
    }

    func testFallsBackToTypingWithoutDistractors() {
        var rng = SeededRNG(2)
        let one = [DrillCard(id: "a", korean: "네", english: "yes")]
        let session = DrillEngine.makeSession(cards: one, pool: one, kinds: [.meaningChoice], count: 5, using: &rng)
        // Same direction, written instead: answer in English.
        XCTAssertEqual(session.map(\.kind), [.writeMeaning])
        XCTAssertEqual(session[0].prompt, "네")
        XCTAssertEqual(session[0].correctAnswer, "yes")
        let reverse = DrillEngine.makeSession(cards: one, pool: one, kinds: [.koreanChoice], count: 1, using: &rng)
        XCTAssertEqual(reverse.map(\.kind), [.typing])
        XCTAssertEqual(reverse[0].prompt, "yes")
        XCTAssertEqual(reverse[0].correctAnswer, "네")
    }

    func testQuestionFormatsMapToDirections() {
        XCTAssertEqual(QuestionFormat.kinds([.written], answerIn: .korean), [.typing])
        XCTAssertEqual(QuestionFormat.kinds([.written], answerIn: .english), [.writeMeaning])
        XCTAssertEqual(Set(QuestionFormat.kinds([.multipleChoice, .listening], answerIn: .both)),
                       [.koreanChoice, .meaningChoice, .dictation, .listening])
        let dictation = DrillQuestion(id: 0, kind: .dictation, card: cards[0])
        XCTAssertEqual(dictation.prompt, "단어0")
        XCTAssertEqual(dictation.correctAnswer, "단어0")
        let written = DrillQuestion(id: 0, kind: .writeMeaning, card: cards[0])
        XCTAssertEqual(written.prompt, "단어0")
        XCTAssertEqual(written.correctAnswer, "word 0")
    }

    func testLearnAsksMultipleChoiceThenWrittenUntilLearned() {
        var rng = SeededRNG(5)
        var learn = LearnSession(cards: Array(cards.prefix(3)), pool: cards, answerIn: .korean)
        var asked: [String: [DrillKind]] = [:]
        var steps = 0
        while let q = learn.next(using: &rng) {
            asked[q.card.id, default: []].append(q.kind)
            // Miss each card's first written attempt once.
            let missFirstWritten = q.kind == .typing && asked[q.card.id]!.filter { $0 == .typing }.count == 1
            learn.record(q, correct: !missFirstWritten)
            steps += 1
            XCTAssertLessThan(steps, 50)
        }
        XCTAssertTrue(learn.isFinished)
        XCTAssertEqual(learn.learned, 3)
        for card in cards.prefix(3) {
            XCTAssertEqual(asked[card.id], [.koreanChoice, .typing, .typing])
            XCTAssertEqual(learn.firstTry[card.id], true)
        }
    }

    func testLearnRepeatsMissesSoon() {
        var rng = SeededRNG(6)
        var learn = LearnSession(cards: Array(cards.prefix(6)), pool: cards, answerIn: .english)
        let first = learn.next(using: &rng)!
        learn.record(first, correct: false)
        XCTAssertEqual(learn.firstTry[first.card.id], false)
        var order: [String] = []
        for _ in 0..<3 {
            let q = learn.next(using: &rng)!
            order.append(q.card.id)
            learn.record(q, correct: true)
        }
        // Missed card comes back third (after two others), still as multiple choice.
        XCTAssertEqual(order[2], first.card.id)
    }

    func testLearnOverrideMissAsRight() {
        var rng = SeededRNG(7)
        var learn = LearnSession(cards: Array(cards.prefix(6)), pool: cards, answerIn: .english)
        let first = learn.next(using: &rng)!
        let before = learn
        learn.record(first, correct: false)
        // "I got it right": replay the answer from before it was recorded.
        learn = before
        learn.record(first, correct: true)
        XCTAssertEqual(learn.firstTry[first.card.id], true)
        var next: [DrillQuestion] = []
        while let q = learn.next(using: &rng), next.count < 5 {
            next.append(q)
            learn.record(q, correct: true)
        }
        // Not back as a miss (third); back later, now written.
        XCTAssertNotEqual(next[1].card.id, first.card.id)
        let again = next.first { $0.card.id == first.card.id }
        XCTAssertEqual(again?.kind.isMultipleChoice, false)
    }

    func testLearnKeepPracticingRightAnswer() {
        var rng = SeededRNG(8)
        var learn = LearnSession(cards: Array(cards.prefix(6)), pool: cards, answerIn: .english)
        let first = learn.next(using: &rng)!
        // Answered right, then "Keep practicing" instead of recording it.
        learn.practiceAgain(first)
        XCTAssertEqual(learn.firstTry[first.card.id], true)
        var order: [DrillQuestion] = []
        for _ in 0..<3 {
            let q = learn.next(using: &rng)!
            order.append(q)
            learn.record(q, correct: true)
        }
        // Comes back as soon as a miss would, still multiple choice.
        XCTAssertEqual(order[2].card.id, first.card.id)
        XCTAssertTrue(order[2].kind.isMultipleChoice)
        XCTAssertEqual(learn.learned, 0)
    }

    func testDuplicateMeaningsNeverAppearAsDistractors() {
        var rng = SeededRNG(3)
        let pool = [
            DrillCard(id: "a", korean: "네", english: "yes"),
            DrillCard(id: "b", korean: "예", english: "Yes"),
            DrillCard(id: "c", korean: "아니요", english: "no"),
        ]
        let session = DrillEngine.makeSession(cards: [pool[0]], pool: pool, kinds: [.meaningChoice], count: 1, using: &rng)
        XCTAssertEqual(session[0].choices.sorted(), ["no", "yes"])
    }

    func testPrioritizePutsDueFirst() {
        var rng = SeededRNG(4)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ordered = DrillEngine.prioritize([
            (cards[0], now.addingTimeInterval(86_400), false),
            (cards[1], now, true),
            (cards[2], now.addingTimeInterval(-60), false),
        ], now: now, using: &rng)
        XCTAssertEqual(ordered.map(\.id), ["c2", "c1", "c0"])
    }
}

final class StreakTests: XCTestCase {
    func testStreakCountsBackFromTodayOrYesterday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))!
        XCTAssertEqual(StudyStreak.dayKey(for: today, calendar: calendar), "2026-12-01")
        XCTAssertEqual(StudyStreak.current(activeDays: ["2026-12-01", "2026-11-30", "2026-11-28"], today: today, calendar: calendar), 2)
        XCTAssertEqual(StudyStreak.current(activeDays: ["2026-11-30", "2026-11-29"], today: today, calendar: calendar), 2)
        XCTAssertEqual(StudyStreak.current(activeDays: ["2026-11-29"], today: today, calendar: calendar), 0)
        XCTAssertEqual(StudyStreak.current(activeDays: [], today: today, calendar: calendar), 0)
    }
}

final class ParsingTests: XCTestCase {
    func testPayloadStripsFencesAndPreamble() {
        XCTAssertEqual(LLMJSON.payload("```json\n{\"a\":1}\n```"), "{\"a\":1}")
        XCTAssertEqual(LLMJSON.payload("Sure! Here you go:\n[1,2] hope that helps"), "[1,2]")
        XCTAssertEqual(LLMJSON.payload("plain text"), "plain text")
    }

    func testConversationReply() {
        let ok = ConversationReply.parse(#"{"reply":"안녕!","translation":"Hi!","hasErrors":true,"correction":"안녕하세요","note":"more polite"}"#)
        XCTAssertEqual(ok.reply, "안녕!")
        XCTAssertTrue(ok.hasErrors)
        let noFix = ConversationReply.parse(#"{"reply":"안녕!","hasErrors":true,"correction":""}"#)
        XCTAssertFalse(noFix.hasErrors)
        let fallback = ConversationReply.parse("그냥 텍스트")
        XCTAssertEqual(fallback.reply, "그냥 텍스트")
    }

    func testFeedbackTolerance() {
        let f = LLMJSON.decode(TranslationFeedback.self, from: #"{"score":"85%","corrected":"x"}"#)
        XCTAssertEqual(f?.score, 85)
        XCTAssertEqual(f?.verdict, "close")
        XCTAssertNil(LLMJSON.decode(TranslationFeedback.self, from: "{}"))
    }

    func testSentenceBatchSkipsBadEntries() {
        let raw = #"[{"korean":"물 주세요","english":"Water, please","alternates":["물 좀 주세요"]},{"korean":""},{"english":"x"},7]"#
        let batch = GeneratedSentence.decodeBatch(raw)
        XCTAssertEqual(batch.count, 1)
        XCTAssertEqual(batch[0].alternates, ["물 좀 주세요"])
    }

    func testVocabDecodeTolerance() {
        let v = LLMJSON.decode([ExtractedVocab].self, from: #"[{"korean":"물","english":"water"}]"#)
        XCTAssertEqual(v?.first?.reading, "")
    }

    func testStudyMemoryRoundTrip() {
        let memory = StudyMemory.render(DistilledMemory(
            keyStructure: "-고 싶다 — want to", vocab: ["물 — water", "- 커피 — coffee"],
            grammar: ["은/는 — topic"], themes: ["ordering at a café", " asking prices "]))
        XCTAssertEqual(StudyMemory.themes(in: memory), ["ordering at a café", "asking prices"])
        XCTAssertEqual(StudyMemory.section("VOCAB", in: memory), ["물 — water", "커피 — coffee"])
        XCTAssertEqual(StudyMemory.section("GRAMMAR", in: memory), ["은/는 — topic"])
        XCTAssertEqual(StudyMemory.themes(in: "**THEMES:** a, b"), ["a", "b"])
    }

    func testVocabPair() {
        XCTAssertEqual(StudyMemory.vocabPair("물 — water")?.korean, "물")
        XCTAssertEqual(StudyMemory.vocabPair("커피 - coffee (keopi)")?.english, "coffee (keopi)")
        XCTAssertNil(StudyMemory.vocabPair("no separator"))
        XCTAssertNil(StudyMemory.vocabPair("water — 물"))
    }
}

final class RetiredModelsTests: XCTestCase {
    func testRetiredFamiliesAreReplaced() {
        for old in ["gemini-2.5-flash-lite", "gemini-2.5-flash", "gemini-2.0-flash", "gpt-4o", "gpt-4o-mini",
                    "gpt-4.1-mini", "gpt-4o-2024-08-06", "gpt-5", "gpt-5-mini", "o3", "claude-sonnet-4-6", "claude-haiku-4-5"] {
            XCTAssertTrue(RetiredModels.isRetired(old), old)
            XCTAssertEqual(RetiredModels.current(old, fallback: "new"), "new", old)
        }
    }

    func testCurrentModelsAreKept() {
        for current in ["gemini-3.8-flash", "gemini-3.5-flash-lite", "gemini-4-carbon", "gpt-6.2-sol", "gpt-6-luna",
                        "gpt-5.6-luna", "claude-sonnet-5-5", "claude-haiku-5-5", "chat", "quick", "on-device"] {
            XCTAssertFalse(RetiredModels.isRetired(current), current)
            XCTAssertEqual(RetiredModels.current(current, fallback: "x"), current)
        }
    }

    func testMissingSavedModelUsesFallback() {
        XCTAssertEqual(RetiredModels.current(nil, fallback: "d"), "d")
        XCTAssertEqual(RetiredModels.current("", fallback: "d"), "d")
    }
}

final class CorrectionCheckTests: XCTestCase {
    func testRealFixIsShown() {
        XCTAssertTrue(CorrectionCheck.isRealFix(original: "그냥 일방 한국어를 예기하고 싶어",
                                                corrected: "그냥 일반 한국어를 얘기하고 싶어"))
        XCTAssertTrue(CorrectionCheck.isRealFix(original: "저는 커피을 좋아해요.", corrected: "저는 커피를 좋아해요."))
    }

    func testSpacingAndPunctuationAloneAreNotFixes() {
        XCTAssertFalse(CorrectionCheck.isRealFix(original: "저는 커피를 좋아해요", corrected: "저는 커피를 좋아해요."))
        XCTAssertFalse(CorrectionCheck.isRealFix(original: "저는커피를 좋아해요", corrected: "저는 커피를 좋아해요"))
        XCTAssertFalse(CorrectionCheck.isRealFix(original: "미안해", corrected: ""))
    }

    func testAReplyInsteadOfAFixIsRejected() {
        XCTAssertFalse(CorrectionCheck.isRealFix(
            original: "미안해",
            corrected: "괜찮아요! 오늘은 어떤 이야기를 하고 싶어요? 저는 주말에 친구를 만났어요."))
    }

    func testContainsHangul() {
        XCTAssertTrue(CorrectionCheck.containsHangul("hi 안녕"))
        XCTAssertFalse(CorrectionCheck.containsHangul("(Start the conversation in Korean.)"))
    }
}

final class LessonChronologyTests: XCTestCase {
    private func day(_ n: Int) -> Date { Date(timeIntervalSince1970: Double(n) * 86_400) }

    func testCardDateUsesLessonWhenKnown() {
        XCTAssertEqual(LessonChronology.cardDate(lesson: day(10), created: day(1_000)), day(10))
        XCTAssertEqual(LessonChronology.cardDate(lesson: nil, created: day(1_000)), day(1_000))
    }

    func testLessonDeckSortsByItsLessonNotCreation() {
        // Cards made years later from an old lesson stay with the old lesson.
        let old = LessonChronology.deckDate(ownLesson: day(10), cardLessons: [day(10)], created: day(1_400))
        let handMade = LessonChronology.deckDate(ownLesson: nil, cardLessons: [], created: day(500))
        XCTAssertEqual(old, day(10))
        XCTAssertEqual(handMade, day(500))
        XCTAssertTrue(LessonChronology.newerFirst((handMade, day(500)), (old, day(1_400))))
    }

    func testLessonDeckTakesNewestLessonAmongItsCards() {
        let date = LessonChronology.deckDate(ownLesson: day(10), cardLessons: [day(5), day(30)], created: day(1_400))
        XCTAssertEqual(date, day(30))
    }

    func testHandMadeDeckIgnoresLessonCardsAddedToIt() {
        let date = LessonChronology.deckDate(ownLesson: nil, cardLessons: [day(10)], created: day(500))
        XCTAssertEqual(date, day(500))
    }

    func testTiesBreakByCreation() {
        XCTAssertTrue(LessonChronology.newerFirst((day(10), day(2)), (day(10), day(1))))
        XCTAssertTrue(LessonChronology.olderFirst((day(10), day(1)), (day(10), day(2))))
    }
}

final class HanjaTests: XCTestCase {
    let readings = ["學": "학", "校": "교", "生": "생", "先": "선", "大": "대", "日": "일",
                    "來": "래", "女": "녀", "子": "자", "比": "비", "率": "률", "工": "공", "夫": "부",
                    "虐": "학", "待": "대", "鶴": "학", "科": "과"]

    func testIsHanja() {
        XCTAssertTrue(Hanja.isHanja("學"))
        XCTAssertFalse(Hanja.isHanja("학"))
        XCTAssertFalse(Hanja.isHanja("a"))
        XCTAssertEqual(Hanja.characters(in: "日曜日"), ["日", "曜"])
    }

    func testInitialSoundRule() {
        XCTAssertEqual(Hanja.initialForm("녀"), "여")
        XCTAssertEqual(Hanja.initialForm("력"), "역")
        XCTAssertEqual(Hanja.initialForm("래"), "내")
        XCTAssertEqual(Hanja.initialForm("리"), "이")
        XCTAssertEqual(Hanja.initialForm("학"), "학")
        XCTAssertTrue(Hanja.syllable("내", matches: "래"))
        XCTAssertTrue(Hanja.syllable("율", matches: "률"))
        XCTAssertFalse(Hanja.syllable("학", matches: "교"))
    }

    func testAlignFullForm() {
        XCTAssertEqual(Hanja.align(korean: "학교", hanja: "學校", readings: readings), "學校")
        XCTAssertEqual(Hanja.align(korean: "선생님", hanja: "先生님", readings: readings), "先生님")
    }

    func testAlignFitsAPartialAnswer() {
        XCTAssertEqual(Hanja.align(korean: "공부하다", hanja: "工夫", readings: readings), "工夫하다")
        XCTAssertEqual(Hanja.align(korean: "선생님", hanja: "先生", readings: readings), "先生님")
    }

    func testAlignAppliesTheInitialSoundRule() {
        XCTAssertEqual(Hanja.align(korean: "내일", hanja: "來日", readings: readings), "來日")
        XCTAssertEqual(Hanja.align(korean: "여자", hanja: "女子", readings: readings), "女子")
        XCTAssertEqual(Hanja.align(korean: "비율", hanja: "比率", readings: readings), "比率")
    }

    func testAlignRejectsHanjaThatDoesNotFit() {
        // Wrong character for the sound, unknown reading, native word, junk.
        XCTAssertEqual(Hanja.align(korean: "학교", hanja: "學生", readings: readings), "")
        XCTAssertEqual(Hanja.align(korean: "학교", hanja: "學佼", readings: readings), "")
        XCTAssertEqual(Hanja.align(korean: "사랑", hanja: "", readings: readings), "")
        XCTAssertEqual(Hanja.align(korean: "학교", hanja: "學校學", readings: readings), "")
    }

    func testAlignToleratesDecoration() {
        XCTAssertEqual(Hanja.align(korean: "학교", hanja: " 學校 (hakgyo)", readings: readings), "學校")
    }

    func testAnnotationDecodingIsTolerant() {
        let raw = """
        Here you go:
        ```json
        [{"word": "학교", "hanja": "學校", "characters": [
            {"hanja": "學", "reading": "학", "meaning": "배울", "english": "learn"},
            {"character": "校", "reading": "교"},
            {"hanja": "not a character"}]},
         {"word": "사랑", "hanja": ""},
         {"hanja": "missing word"}]
        ```
        """
        let batch = HanjaAnnotation.decodeBatch(raw)
        XCTAssertEqual(batch.count, 3)
        XCTAssertEqual(batch[0].characters.map(\.hanja), ["學", "校"])
        XCTAssertEqual(batch[0].characters[0].meaning, "배울")
        XCTAssertEqual(batch[1].hanja, "")
        XCTAssertEqual(batch[2].word, "")
    }

    func testDefinitionDecodesHanjaOnlyWhenPresent() throws {
        let with = try XCTUnwrap(LLMJSON.decode(WordDefinition.self, from: #"{"dictionaryForm": "학교", "hanja": "學校", "characters": [{"hanja": "學", "reading": "학"}]}"#))
        XCTAssertEqual(with.hanja, "學校")
        XCTAssertEqual(with.characters.count, 1)
        let without = try XCTUnwrap(LLMJSON.decode(WordDefinition.self, from: #"{"dictionaryForm": "학교"}"#))
        XCTAssertNil(without.hanja)
    }

    private func word(_ korean: String, _ hanja: String, _ english: String = "") -> RootWord {
        RootWord(id: korean, korean: korean, english: english.isEmpty ? korean + " meaning" : english, hanja: hanja)
    }

    private var sampleWords: [RootWord] {
        [word("학교", "學校", "school"), word("학생", "學生", "student"), word("대학교", "大學校", "university"),
         word("생일", "生日", "birthday"), word("학대", "虐待", "abuse"), word("학", "鶴", "crane"),
         word("사랑", "", "love"), word("과학", "科學", "science")]
    }

    func testIndexFindsRootsAndSingles() {
        let index = HanjaIndex(sampleWords)
        XCTAssertEqual(index.roots.first, "學")
        XCTAssertEqual(index.words(for: "學").map(\.korean), ["학교", "학생", "대학교", "과학"])
        XCTAssertTrue(index.roots.contains("校"))
        XCTAssertTrue(index.roots.contains("生"))
        XCTAssertTrue(index.seenOnce.contains("鶴"))
        XCTAssertFalse(index.seenOnce.contains("學"))
    }

    func testSoundAlikesUseADifferentCharacter() {
        let index = HanjaIndex(sampleWords)
        let alikes = index.soundAlikes(of: "學", reading: "학")
        XCTAssertEqual(Set(alikes.map(\.word.korean)), ["학대", "학"])
        XCTAssertEqual(alikes.first { $0.word.korean == "학대" }?.character, "虐")
        XCTAssertEqual(HanjaIndex.syllable(of: "學", in: word("대학교", "大學校")), "학")
    }

    func testSharedRootQuestionUsesSameSoundTraps() throws {
        var rng = SeededRNG(7)
        let index = HanjaIndex(sampleWords)
        let q = try XCTUnwrap(RootDrill.sharedRoot(id: 0, word: word("학교", "學校", "school"),
                                                   character: "學", index: index, using: &rng))
        XCTAssertEqual(q.syllable, "학")
        let correct = q.options[q.correctIndex].word
        XCTAssertTrue(correct.hanja.contains("學"))
        XCTAssertNotEqual(correct.korean, "학교")
        let wrong = q.options.enumerated().filter { $0.offset != q.correctIndex }.map(\.element.word.korean)
        XCTAssertTrue(wrong.contains("학대") && wrong.contains("학"))
        XCTAssertFalse(wrong.contains { index.words(for: "學").map(\.korean).contains($0) })
    }

    func testMeaningQuestionHasTheRightAnswerOnce() throws {
        var rng = SeededRNG(3)
        let index = HanjaIndex(sampleWords)
        let q = try XCTUnwrap(RootDrill.meaningFromRoots(id: 0, word: word("생일", "生日", "birthday"),
                                                         index: index, using: &rng))
        XCTAssertEqual(q.options[q.correctIndex].title, "birthday")
        XCTAssertEqual(q.options.filter { $0.title == "birthday" }.count, 1)
        XCTAssertEqual(q.options.count, RootDrill.optionCount)
    }

    func testSessionMixesKindsAndNeverRepeatsAWord() {
        var rng = SeededRNG(11)
        let session = RootDrill.makeSession(words: sampleWords, count: 6, using: &rng)
        XCTAssertFalse(session.isEmpty)
        XCTAssertEqual(Set(session.map(\.word.korean)).count, session.count)
        XCTAssertTrue(session.contains { $0.kind == .sharedRoot })
        XCTAssertTrue(session.contains { $0.kind == .meaningFromRoots })
    }

    func testSessionIsEmptyWithoutEnoughWords() {
        var rng = SeededRNG(1)
        XCTAssertTrue(RootDrill.makeSession(words: [word("학교", "學校")], count: 5, using: &rng).isEmpty)
    }
}

final class NoteDuplicatesTests: XCTestCase {
    private func note(_ title: String, _ file: String, _ text: String) -> NoteDuplicates.Fingerprint {
        .init(title: title, filename: file, text: text)
    }

    func testSameTextIsDuplicateWhateverTheSpacing() {
        let a = note("Lesson 5", "lesson5.docx", "안녕하세요\n\n오늘은  날씨가 좋아요")
        let b = note("Copy", "other.txt", "안녕하세요 오늘은 날씨가 좋아요 ")
        XCTAssertTrue(NoteDuplicates.isDuplicate(b, of: a))
    }

    func testSameFileAndTitleIsDuplicateEvenWhenEdited() {
        let a = note("Lesson 5", "Lesson 5.docx", "old text")
        XCTAssertTrue(NoteDuplicates.isDuplicate(note("lesson 5", "lesson 5.DOCX", "new text"), of: a))
    }

    func testDifferentNotesAreNotDuplicates() {
        let a = note("Lesson 5", "Lesson 5.docx", "first")
        XCTAssertFalse(NoteDuplicates.isDuplicate(note("Lesson 6", "Lesson 6.docx", "second"), of: a))
        // Same title from a different file (e.g. "Notes") isn't enough.
        XCTAssertFalse(NoteDuplicates.isDuplicate(note("Lesson 5", "Notes.docx", "second"), of: a))
        // Two empty notes aren't the same note.
        XCTAssertFalse(NoteDuplicates.isDuplicate(note("A", "a.txt", " "), of: note("B", "b.txt", "")))
    }

    func testFirstMatch() {
        let existing = [note("A", "a.txt", "one"), note("B", "b.txt", "two")]
        XCTAssertEqual(NoteDuplicates.firstMatch(for: note("X", "x.txt", "two"), in: existing), 1)
        XCTAssertNil(NoteDuplicates.firstMatch(for: note("X", "x.txt", "three"), in: existing))
    }
}
