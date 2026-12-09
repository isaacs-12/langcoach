import SwiftData
import SwiftUI

/// A quiz over the learner's own cards — multiple choice, written and listening
/// questions in either direction — or an adaptive Learn session (multiple
/// choice, then written, repeating misses until every card is learned).
/// Everything is generated and checked on-device, so it works with no connection.
struct DrillSessionView: View {
    let request: DrillRequest

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var questions: [DrillQuestion] = []
    @State private var cardsByID: [String: Flashcard] = [:]
    @State private var index = 0
    @State private var selectedChoice: Int?
    @State private var typed = ""
    @State private var typedResult: AnswerChecker.Result?
    @State private var correctCount = 0
    @State private var missed: [DrillCard] = []
    /// Learn mode's adaptive queue; nil for a fixed quiz.
    @State private var learn: LearnSession?
    /// The answer on screen: whether it was marked right, and what it changed,
    /// so the learner can overrule the verdict before moving on.
    @State private var verdict: Verdict?
    @FocusState private var typingFocused: Bool

    private var current: DrillQuestion? {
        index < questions.count ? questions[index] : nil
    }

    private var answered: Bool { selectedChoice != nil || typedResult != nil }

    /// The last answer's verdict, with what's needed to overrule it.
    private struct Verdict {
        var correct: Bool
        /// Learn's queue before this answer was recorded.
        var sessionBefore: LearnSession?
        /// The card's schedule before this answer, when the answer reviewed it.
        var scheduleBefore: (card: Flashcard, state: SRSState)?
        var overruled = false
    }

    var body: some View {
        VStack(spacing: 0) {
            SessionTopBar(title: request.title, subtitle: subtitle) {
                Text("\(correctCount) ✓")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.success)
            }
            ProgressView(value: progress.done, total: max(1, progress.total))
                .tint(Theme.accent)
                .padding(.horizontal)
            if let question = current {
                ScrollView {
                    questionView(question)
                        .padding(20)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                footer(question)
            } else {
                summary
            }
        }
        .sheetFrame(width: 620, height: 600)
        .background(PracticeBackground())
        .onAppear(perform: start)
    }

    private var subtitle: String {
        if let learn { return "Learn · \(learn.learned) of \(learn.total) learned" }
        return questions.isEmpty ? "Quiz" : "Question \(min(index + 1, questions.count)) of \(questions.count)"
    }

    private var progress: (done: Double, total: Double) {
        if let learn { return (Double(learn.learned), Double(learn.total)) }
        return (Double(index), Double(questions.count))
    }

    /// Whether the question on screen is the last one.
    private var isLast: Bool {
        if let learn { return learn.isFinished }
        return index + 1 >= questions.count
    }

    // MARK: - Question

    @ViewBuilder
    private func questionView(_ question: DrillQuestion) -> some View {
        VStack(spacing: 20) {
            Label(question.kind.label, systemImage: question.kind.symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .padding(.vertical, 5).padding(.horizontal, 11)
                .background(Theme.accent.opacity(0.12), in: Capsule())

            promptCard(question)

            if question.kind.isMultipleChoice {
                VStack(spacing: 10) {
                    ForEach(Array(question.choices.enumerated()), id: \.offset) { offset, choice in
                        choiceButton(choice, at: offset, question: question)
                    }
                }
            } else {
                typingField(question)
            }
        }
    }

    private func promptCard(_ question: DrillQuestion) -> some View {
        VStack(spacing: 12) {
            if question.kind.isListening {
                Button {
                    Speaker.shared.speak(question.card.korean)
                } label: {
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(.white)
                        .frame(width: 92, height: 92)
                        .background(Theme.brandGradient, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play again")
                HStack(spacing: 16) {
                    Text("Tap to hear it again").font(.caption).foregroundStyle(.secondary)
                    Button("Slower") { Speaker.shared.speak(question.card.korean, slow: true) }
                        .font(.caption)
                        .buttonStyle(.borderless)
                }
                if answered {
                    Text(question.card.korean)
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                    Text(question.card.english).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text(question.prompt)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
                if !question.kind.answersInKorean {
                    // The prompt is Korean: let it be heard.
                    SpeakButton(text: question.card.korean)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .cardSurface(padding: 22)
    }

    private func choiceButton(_ choice: String, at offset: Int, question: DrillQuestion) -> some View {
        let isCorrect = offset == question.correctIndex
        let isPicked = selectedChoice == offset
        let tint: Color = !answered ? .primary : (isCorrect ? Theme.success : (isPicked ? Theme.danger : .secondary))
        return Button {
            choose(offset, question: question)
        } label: {
            HStack {
                Text(choice)
                    .font(.body.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(answered && !isCorrect && !isPicked ? .secondary : .primary)
                Spacer(minLength: 8)
                if answered, isCorrect {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                } else if answered, isPicked {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger)
                }
            }
            .padding(.vertical, 13).padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(
                (answered && (isCorrect || isPicked) ? tint.opacity(0.13) : Color.primary.opacity(0.05)),
                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(answered && (isCorrect || isPicked) ? tint.opacity(0.5) : Color.primary.opacity(0.07))
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(answered)
        .keyboardShortcut(KeyEquivalent(Character("\(offset + 1)")), modifiers: [])
    }

    private func typingField(_ question: DrillQuestion) -> some View {
        let korean = question.kind.answersInKorean
        return VStack(alignment: .leading, spacing: 10) {
            FieldLabel(text: question.kind == .dictation ? "Type what you hear"
                       : korean ? "Type the Korean" : "Type the meaning")
            TextField(korean ? "한국어로…" : "In English…", text: $typed)
                .softField()
                .answerInput()
                .focused($typingFocused)
                .disabled(answered)
                .onSubmit { submitTyped(question) }
            if let result = typedResult {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon(for: result.verdict))
                        .foregroundStyle(color(for: result.verdict))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(message(for: result.verdict))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(color(for: result.verdict))
                        if result.verdict != .correct {
                            HStack(spacing: 4) {
                                Text(question.correctAnswer).font(.title3.weight(.semibold))
                                if korean { SpeakButton(text: question.card.korean) }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(color(for: result.verdict).opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func footer(_ question: DrillQuestion) -> some View {
        HStack {
            if answered { overruleControl(question) }
            if !question.kind.isMultipleChoice, !answered {
                Button("I don't know") {
                    typed = ""
                    finishTyped(question, result: .init(verdict: .incorrect, similarity: 0, closest: question.correctAnswer))
                }
                .buttonStyle(.borderless)
            }
            Spacer()
            if answered {
                Button {
                    advance()
                } label: {
                    Label(isLast ? "Finish" : "Next", systemImage: "arrow.right")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
            } else if !question.kind.isMultipleChoice {
                Button("Check") { submitTyped(question) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(Theme.accent)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding()
    }

    /// "I got it right" after a miss (not after "I don't know"); in Learn,
    /// "Keep practicing" after a right answer.
    @ViewBuilder
    private func overruleControl(_ question: DrillQuestion) -> some View {
        if let verdict {
            if verdict.overruled {
                Label(verdict.correct ? "Coming back soon" : "Counted as right",
                      systemImage: verdict.correct ? "arrow.uturn.backward" : "checkmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !verdict.correct, question.kind.isMultipleChoice || !typed.isEmpty {
                Button { countAsRight(question) } label: {
                    Label("I got it right", systemImage: "checkmark.circle")
                }
                .buttonStyle(.borderless)
                .font(.callout)
            } else if verdict.correct, learn != nil {
                Button { keepPracticing(question) } label: {
                    Label("Keep practicing", systemImage: "arrow.uturn.backward.circle")
                }
                .buttonStyle(.borderless)
                .font(.callout)
            }
        }
    }

    // MARK: - Summary

    private var summary: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: questions.isEmpty ? "tray" : "flag.checkered")
                    .font(.system(size: 46))
                    .foregroundStyle(Theme.brandGradient)
                    .padding(.top, 30)
                if questions.isEmpty {
                    Text("No cards to quiz").font(.system(.title2, design: .rounded).weight(.bold))
                    Text("Add some flashcards first — or install a starter deck from Today.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    Text(summaryTitle)
                        .font(.system(.title2, design: .rounded).weight(.bold))
                    if missed.isEmpty {
                        Text("Perfect round. 잘했어요!").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            FieldLabel(text: "Worth another look")
                            ForEach(uniqueMissed, id: \.id) { card in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(card.korean).font(.body.weight(.semibold))
                                        Text(card.english).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    SpeakButton(text: card.korean)
                                }
                                .padding(.vertical, 6).padding(.horizontal, 12)
                                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        .frame(maxWidth: 460)
                    }
                }
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private var summaryTitle: String {
        if let learn {
            let firstTime = learn.firstTry.values.filter { $0 }.count
            return "\(learn.total) learned · \(firstTime) right first time"
        }
        return "\(correctCount) of \(questions.count) correct"
    }

    /// Missed cards, once each (Learn can miss the same card more than once).
    private var uniqueMissed: [DrillCard] {
        var seen = Set<String>()
        return missed.filter { seen.insert($0.id).inserted }
    }

    // MARK: - Logic

    private func start() {
        guard questions.isEmpty else { return }
        var byID: [String: Flashcard] = [:]
        for card in request.cards { byID[card.drillCard.id] = card }
        cardsByID = byID
        var rng = SystemRandomNumberGenerator()
        switch request.mode {
        case .quiz:
            questions = DrillEngine.makeSession(
                cards: request.cards.map(\.drillCard),
                pool: request.pool.map(\.drillCard),
                kinds: request.kinds,
                count: request.count,
                using: &rng)
        case .learn:
            var session = LearnSession(cards: request.cards.map(\.drillCard),
                                       pool: request.pool.map(\.drillCard),
                                       answerIn: request.answerIn)
            if let first = session.next(using: &rng) { questions = [first] }
            learn = session
        }
        prepareQuestion()
    }

    private func prepareQuestion() {
        guard let question = current else { return }
        if question.kind.isListening {
            Speaker.shared.speak(question.card.korean)
        }
        typingFocused = !question.kind.isMultipleChoice
    }

    private func choose(_ offset: Int, question: DrillQuestion) {
        guard !answered else { return }
        selectedChoice = offset
        finish(question, correct: offset == question.correctIndex)
    }

    private func submitTyped(_ question: DrillQuestion) {
        guard !answered, !typed.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let result = AnswerChecker.check(typed, accepted: [question.correctAnswer],
                                         language: question.kind.answersInKorean ? .korean : .english)
        finishTyped(question, result: result)
    }

    private func finishTyped(_ question: DrillQuestion, result: AnswerChecker.Result) {
        typedResult = result
        typingFocused = false
        finish(question, correct: result.verdict == .correct)
    }

    private func finish(_ question: DrillQuestion, correct: Bool) {
        // Learn asks cards repeatedly; only the first attempt is a review.
        let firstAttempt = learn.map { $0.firstTry[question.card.id] == nil } ?? true
        var verdict = Verdict(correct: correct, sessionBefore: learn)
        learn?.record(question, correct: correct)
        if correct {
            correctCount += 1
            Haptics.success()
        } else {
            missed.append(question.card)
            Haptics.failure()
        }
        // A quiz answer counts as a review when the card was due (or new), so
        // drilling keeps the spaced-repetition schedule honest without
        // resetting cards that weren't up for review.
        if firstAttempt, let card = cardsByID[question.card.id], card.isDue {
            verdict.scheduleBefore = (card, card.srsState)
            card.review(correct ? .good : .again)
        }
        self.verdict = verdict
        StudyActivity.record(.drillAnswer, in: context)
    }

    /// The learner overrules a miss (a typo the checker didn't forgive, a
    /// synonym, a mis-tap): it's recorded as right instead.
    private func countAsRight(_ question: DrillQuestion) {
        guard var verdict, !verdict.correct, !verdict.overruled else { return }
        if let before = verdict.sessionBefore {
            learn = before
            learn?.record(question, correct: true)
        }
        if let (card, state) = verdict.scheduleBefore {
            card.srsState = state
            card.review(.good)
        }
        if let i = missed.lastIndex(where: { $0.id == question.card.id }) { missed.remove(at: i) }
        correctCount += 1
        verdict.overruled = true
        self.verdict = verdict
        Haptics.success()
    }

    /// Learn: a right answer the learner doesn't trust (a guess) — the card
    /// comes back soon without counting as a miss.
    private func keepPracticing(_ question: DrillQuestion) {
        guard var verdict, verdict.correct, !verdict.overruled, let before = verdict.sessionBefore else { return }
        learn = before
        learn?.practiceAgain(question)
        verdict.overruled = true
        self.verdict = verdict
        Haptics.tap()
    }

    private func advance() {
        verdict = nil
        selectedChoice = nil
        typedResult = nil
        typed = ""
        if learn != nil {
            var rng = SystemRandomNumberGenerator()
            if let next = learn?.next(using: &rng) {
                questions.append(next)
            }
        }
        withAnimation(.easeInOut(duration: 0.15)) { index += 1 }
        prepareQuestion()
    }

    private func icon(for verdict: AnswerChecker.Verdict) -> String {
        switch verdict {
        case .correct: return "checkmark.circle.fill"
        case .close: return "circle.lefthalf.filled"
        case .incorrect: return "xmark.circle.fill"
        }
    }

    private func color(for verdict: AnswerChecker.Verdict) -> Color {
        switch verdict {
        case .correct: return Theme.success
        case .close: return Theme.warning
        case .incorrect: return Theme.danger
        }
    }

    private func message(for verdict: AnswerChecker.Verdict) -> String {
        switch verdict {
        case .correct: return "Correct!"
        case .close: return "Almost — check the spelling"
        case .incorrect: return "Not quite"
        }
    }
}
