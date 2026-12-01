import SwiftData
import SwiftUI

/// A quick quiz over the learner's own cards: multiple choice both ways,
/// listening (text-to-speech), and typing. Everything is generated and checked
/// on-device, so it works with no connection at all.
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
    @FocusState private var typingFocused: Bool

    private var current: DrillQuestion? {
        index < questions.count ? questions[index] : nil
    }

    private var answered: Bool { selectedChoice != nil || typedResult != nil }

    var body: some View {
        VStack(spacing: 0) {
            SessionTopBar(title: request.title,
                          subtitle: questions.isEmpty ? "Quiz" : "Question \(min(index + 1, questions.count)) of \(questions.count)") {
                Text("\(correctCount) ✓")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.success)
            }
            ProgressView(value: Double(index), total: Double(max(1, questions.count)))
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
            if question.kind == .listening {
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
                }
            } else {
                Text(question.prompt)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
                if question.kind == .meaningChoice {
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
        VStack(alignment: .leading, spacing: 10) {
            FieldLabel(text: "Type the Korean")
            TextField("한국어로…", text: $typed)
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
                                Text(question.card.korean).font(.title3.weight(.semibold))
                                SpeakButton(text: question.card.korean)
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
            if !question.kind.isMultipleChoice, !answered {
                Button("I don't know") {
                    typed = ""
                    finishTyped(question, result: .init(verdict: .incorrect, similarity: 0, closest: question.card.korean))
                }
                .buttonStyle(.borderless)
            }
            Spacer()
            if answered {
                Button {
                    advance()
                } label: {
                    Label(index + 1 < questions.count ? "Next" : "Finish", systemImage: "arrow.right")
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
                    Text("\(correctCount) of \(questions.count) correct")
                        .font(.system(.title2, design: .rounded).weight(.bold))
                    if missed.isEmpty {
                        Text("Perfect round. 잘했어요!").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            FieldLabel(text: "Worth another look")
                            ForEach(missed, id: \.id) { card in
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

    // MARK: - Logic

    private func start() {
        guard questions.isEmpty else { return }
        var byID: [String: Flashcard] = [:]
        for card in request.cards { byID[card.drillCard.id] = card }
        cardsByID = byID
        var rng = SystemRandomNumberGenerator()
        questions = DrillEngine.makeSession(
            cards: request.cards.map(\.drillCard),
            pool: request.pool.map(\.drillCard),
            kinds: request.kinds,
            count: request.count,
            using: &rng)
        prepareQuestion()
    }

    private func prepareQuestion() {
        guard let question = current else { return }
        if question.kind == .listening {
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
        let result = AnswerChecker.check(typed, accepted: [question.card.korean], language: .korean)
        finishTyped(question, result: result)
    }

    private func finishTyped(_ question: DrillQuestion, result: AnswerChecker.Result) {
        typedResult = result
        typingFocused = false
        finish(question, correct: result.verdict == .correct)
    }

    private func finish(_ question: DrillQuestion, correct: Bool) {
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
        if let card = cardsByID[question.card.id], card.isDue {
            card.review(correct ? .good : .again)
        }
        StudyActivity.record(.drillAnswer, in: context)
    }

    private func advance() {
        selectedChoice = nil
        typedResult = nil
        typed = ""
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
