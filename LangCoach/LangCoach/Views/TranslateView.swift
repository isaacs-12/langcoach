import SwiftData
import SwiftUI

struct TranslateView: View {
    /// When set, this is a TARGETED lesson-review session locked to one note: every
    /// sentence is built from that lesson's vocabulary and grammar instead of random
    /// topics. Nil = the normal free-form practice.
    var lesson: StudyDocument? = nil

    @Environment(\.modelContext) private var context
    @Environment(Coach.self) private var coach
    @Query(sort: \StudyDocument.importedAt, order: .reverse) private var documents: [StudyDocument]
    /// Notes for the pickers and the default context: most recent lesson first.
    private var lessons: [StudyDocument] { StudyDocument.newestFirst(documents) }
    @Query private var allSentences: [PracticeSentence]

    @AppStorage("translate.direction") private var direction: TranslationDirection = .enToKo
    @AppStorage("translate.difficulty") private var difficulty: Difficulty = .easy
    @State private var preferredSource: SentenceSource = .ai
    @State private var useNotes = false
    @State private var sourceDoc: StudyDocument?

    @State private var prompt: String = ""
    @State private var recentPrompts: [String] = []
    /// A shuffled queue of the lesson's vocab entries, drained a few per prompt so
    /// review sentences rotate through the whole list. Refilled when emptied.
    @State private var vocabQueue: [String] = []
    /// The saved sentence being practiced (saved-sentence mode only).
    @State private var bankSentence: PracticeSentence?
    @State private var bankQueue: [PracticeSentence] = []
    @State private var answer: String = ""
    @State private var feedback: TranslationFeedback?
    @State private var gradedLocally = false
    @State private var phase: Phase = .setup
    @State private var errorText: String?
    @State private var score = ScoreTally()
    /// The revealed "cheat" translation of the current prompt, if peeked.
    @State private var hint: String?
    @State private var loadingHint = false
    @FocusState private var answerFocused: Bool

    enum Phase { case setup, loadingPrompt, answering, grading, graded }

    enum Difficulty: String, CaseIterable, Identifiable {
        case easy, medium, hard
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    /// Where sentences come from.
    enum SentenceSource: String, CaseIterable, Identifiable {
        /// Written fresh by the AI and graded by it (needs a connection).
        case ai
        /// Drawn from the saved bank and checked on-device (works offline).
        case saved
        var id: String { rawValue }
    }

    /// The saved sentences relevant to the current setup.
    private var bank: [PracticeSentence] {
        if let lesson { return allSentences.filter { $0.document === lesson } }
        if useNotes, let sourceDoc { return allSentences.filter { $0.document === sourceDoc } }
        return allSentences
    }

    /// Saved mode is forced when the AI can't be reached.
    private var source: SentenceSource {
        coach.canUseAI ? preferredSource : .saved
    }

    var body: some View {
        VStack(spacing: 0) {
            if source == .ai || bank.isEmpty { AIStatusBanner() }
            content
        }
        .background(PracticeBackground())
        .navigationTitle(lesson == nil ? "Translate" : "Review")
        .toolbar {
            ToolbarItem(placement: .principal) {
                if score.total > 0 {
                    Text("Avg \(score.average)% · \(score.total) done")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .setup:
            setupView
        case .loadingPrompt:
            loadingView("Writing a sentence for you…")
        case .answering, .grading, .graded:
            exerciseView
        }
    }

    // MARK: - Setup

    private var setupView: some View {
        ScrollView {
            VStack(spacing: 26) {
                if let lesson {
                    SetupHero(
                        systemImage: "character.book.closed.fill",
                        title: "Review by translating",
                        subtitle: "Every sentence is built from the vocabulary and grammar in “\(lesson.title)” so you drill exactly what the lesson covered."
                    )
                } else {
                    SetupHero(
                        systemImage: "character.book.closed.fill",
                        title: "Translation practice",
                        subtitle: "Translate a sentence, then get it checked — by your AI coach online, or against saved answers when you're offline."
                    )
                }

                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        FieldLabel(text: "Direction")
                        PillPicker(items: TranslationDirection.allCases, selection: $direction) { $0.shortLabel }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        FieldLabel(text: "Sentences")
                        PillPicker(items: SentenceSource.allCases, selection: sourceBinding) { item in
                            item == .ai ? "New from AI" : "Saved (\(bank.count))"
                        }
                        Text(sourceBlurb).font(.caption).foregroundStyle(.secondary)
                    }
                    if source == .ai {
                        VStack(alignment: .leading, spacing: 8) {
                            FieldLabel(text: "Difficulty")
                            PillPicker(items: Difficulty.allCases, selection: $difficulty) { $0.label }
                        }
                    }
                    if let lesson {
                        LessonLockBanner(
                            title: lesson.title,
                            detail: lesson.vocabEntries.isEmpty
                                ? "Sentences will draw on this lesson's content."
                                : "Sentences will rotate through this lesson's \(lesson.vocabEntries.count) vocabulary words."
                        )
                    } else if !documents.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Toggle(isOn: $useNotes) {
                                Label("Base sentences on my notes", systemImage: "book.closed")
                                    .font(.subheadline.weight(.medium))
                            }
                            .toggleStyle(.switch)
                            .tint(Theme.accent)
                            if useNotes {
                                Picker("Note", selection: $sourceDoc) {
                                    Text("Any note").tag(Optional<StudyDocument>.none)
                                    ForEach(lessons) { Text($0.title).tag(Optional($0)) }
                                }
                                .labelsHidden()
                            }
                        }
                        .animation(.easeInOut(duration: 0.2), value: useNotes)
                    }
                }
                .cardSurface()
                .frame(maxWidth: 440)

                VStack(spacing: 8) {
                    Button { nextPrompt() } label: {
                        Label("Start", systemImage: "sparkles")
                    }
                    .buttonStyle(.primary)
                    .disabled(source == .saved ? bank.isEmpty : !coach.canUseAI)
                    if let errorText {
                        Text(errorText).font(.caption).foregroundStyle(Theme.danger)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: 440)
            }
            .padding(.vertical, 32)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
    }

    private var sourceBinding: Binding<SentenceSource> {
        Binding(get: { source }, set: { preferredSource = $0 })
    }

    private var sourceBlurb: String {
        switch source {
        case .ai:
            return "Fresh sentences, graded with detailed feedback. Each one you finish is saved for offline practice."
        case .saved:
            if bank.isEmpty {
                return "Nothing saved yet. Use “Prepare for offline” on the Today tab (or finish some AI sentences) to build your offline bank."
            }
            return coach.canUseAI
                ? "Works offline. Answers are checked on this device against saved translations."
                : "You're offline (or AI isn't set up), so answers are checked on this device against saved translations."
        }
    }

    private func loadingView(_ message: String) -> some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text(message).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Exercise

    private var exerciseView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label(direction.shortLabel, systemImage: "arrow.left.arrow.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.vertical, 6).padding(.horizontal, 12)
                        .background(Theme.accent.opacity(0.12), in: Capsule())
                    if bankSentence != nil {
                        Label("Saved", systemImage: "arrow.down.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { endSession() } label: {
                        Label("End session", systemImage: "xmark")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Label("Translate this \(direction.sourceLabel.lowercased())", systemImage: "quote.opening")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Group {
                        if direction == .koToEn {
                            // Korean source: tap any word to look it up.
                            HStack(alignment: .top, spacing: 6) {
                                TappableKoreanText(text: prompt, source: .translation)
                                SpeakButton(text: prompt)
                            }
                        } else {
                            Text(prompt).textSelection(.enabled)
                        }
                    }
                    .font(.system(.title2, design: .rounded).weight(.medium))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .cardSurface(padding: 22)

                VStack(alignment: .leading, spacing: 8) {
                    FieldLabel(text: "Your \(direction.targetLabel.lowercased()) translation")
                    TextEditor(text: $answer)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 96)
                        .padding(10)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
                        .answerInput()
                        .focused($answerFocused)
                        .disabled(phase == .grading || phase == .graded)
                }

                if phase == .answering {
                    hintRow
                }

                if let errorText {
                    Text(errorText).font(.caption).foregroundStyle(Theme.danger)
                }

                if phase == .graded, let feedback {
                    FeedbackCard(feedback: feedback, direction: direction,
                                 referenceLabel: gradedLocally ? "Saved answer" : "Natural translation")
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    if gradedLocally, feedback.verdict != "correct" {
                        // The on-device check only knows the saved phrasings; a
                        // different-but-right answer is the learner's call.
                        Button {
                            overrideAsCorrect()
                        } label: {
                            Label("My answer was right too", systemImage: "hand.thumbsup")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                actionRow
            }
            .padding(20)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: phase)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    /// The "peek at the answer" cheat: reveals a suggested translation of the
    /// prompt when the learner is stuck.
    @ViewBuilder
    private var hintRow: some View {
        if let hint {
            VStack(alignment: .leading, spacing: 4) {
                Label("Suggested translation", systemImage: "eye.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Group {
                    if direction == .enToKo {
                        TappableKoreanText(text: hint, source: .translation)
                    } else {
                        Text(hint).textSelection(.enabled)
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent.opacity(0.25)))
            .transition(.opacity.combined(with: .move(edge: .top)))
        } else {
            Button { peek() } label: {
                if loadingHint {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Revealing…")
                    }
                } else {
                    Label("Peek at the answer", systemImage: "eye")
                }
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .disabled(loadingHint || (bankSentence == nil && !coach.canUseAI))
            .help("Reveal a suggested translation to help you when you're stuck")
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        HStack {
            Spacer()
            switch phase {
            case .answering:
                Button { grade() } label: {
                    Label("Check answer", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Theme.accent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            case .grading:
                ProgressView().controlSize(.small)
                Text("Grading…").foregroundStyle(.secondary)
            case .graded:
                Button { nextPrompt() } label: {
                    Label("Next sentence", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
            default:
                EmptyView()
            }
        }
    }

    // MARK: - Actions

    private func peek() {
        guard hint == nil, !loadingHint else { return }
        errorText = nil
        if let bankSentence {
            // The saved answer is right here — no request needed.
            withAnimation(.easeOut(duration: 0.2)) {
                hint = direction == .enToKo ? bankSentence.korean : bankSentence.english
            }
            return
        }
        guard coach.canUseAI else { return }
        loadingHint = true
        let sentence = prompt
        Task {
            do {
                let suggestion = try await coach.translationHint(for: sentence, direction: direction)
                withAnimation(.easeOut(duration: 0.2)) { hint = suggestion }
                loadingHint = false
            } catch {
                errorText = error.localizedDescription
                loadingHint = false
            }
        }
    }

    private func nextPrompt() {
        errorText = nil
        feedback = nil
        gradedLocally = false
        answer = ""
        hint = nil
        loadingHint = false
        if source == .saved {
            nextSavedSentence()
            return
        }
        bankSentence = nil
        phase = .loadingPrompt
        // Prefer the compact distilled memory; fall back to raw text if not yet generated.
        let noteContext: String? = useNotes ? (sourceDoc ?? lessons.first)?.practiceContext : nil
        // Draining the vocab queue mutates state, so do it here (before the
        // request) rather than inside the task.
        let targetVocab = lesson != nil ? nextTargetVocab() : []
        let avoid = recentPrompts
        Task {
            do {
                let sentence: String
                if let lesson {
                    sentence = try await coach.generateVocabReviewPrompt(
                        direction: direction,
                        difficulty: difficulty.rawValue,
                        memory: lesson.practiceContext ?? lesson.text,
                        targetVocab: targetVocab,
                        avoid: avoid
                    )
                } else {
                    sentence = try await coach.generateTranslationPrompt(
                        direction: direction,
                        difficulty: difficulty.rawValue,
                        context: noteContext,
                        avoid: avoid
                    )
                }
                prompt = sentence
                recentPrompts.append(sentence)
                if recentPrompts.count > 8 {
                    recentPrompts.removeFirst(recentPrompts.count - 8)
                }
                phase = .answering
                answerFocused = true
            } catch {
                if !bank.isEmpty {
                    // Lost the connection mid-session: carry on from the saved bank.
                    errorText = "Couldn't reach the AI (\(error.localizedDescription)) — continuing with saved sentences."
                    nextSavedSentence()
                } else {
                    errorText = error.localizedDescription
                    phase = .setup
                }
            }
        }
    }

    private func nextSavedSentence() {
        if bankQueue.isEmpty { bankQueue = PracticeSentence.practiceOrder(bank) }
        guard !bankQueue.isEmpty else {
            errorText = "There are no saved sentences yet."
            phase = .setup
            return
        }
        let sentence = bankQueue.removeFirst()
        bankSentence = sentence
        prompt = direction == .enToKo ? sentence.english : sentence.korean
        phase = .answering
        answerFocused = true
    }

    /// Pulls the next few lesson vocab entries to build a sentence around, refilling
    /// and reshuffling the queue once exhausted so review keeps cycling the whole
    /// list without a visible tracker.
    private func nextTargetVocab(_ count: Int = 3) -> [String] {
        guard let lesson, !lesson.vocabEntries.isEmpty else { return [] }
        if vocabQueue.isEmpty { vocabQueue = lesson.vocabEntries.shuffled() }
        let n = min(count, vocabQueue.count)
        let picked = Array(vocabQueue.prefix(n))
        vocabQueue.removeFirst(n)
        return picked
    }

    private func grade() {
        let attempt = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !attempt.isEmpty, phase == .answering else { return }
        errorText = nil
        answerFocused = false
        if let bankSentence {
            gradeLocally(attempt, against: bankSentence)
            return
        }
        phase = .grading
        let sentence = prompt
        let currentDirection = direction
        Task {
            do {
                let result = try await coach.gradeTranslation(
                    prompt: sentence, answer: attempt, direction: currentDirection
                )
                feedback = result
                gradedLocally = false
                score.add(result.score)
                StudyActivity.record(.sentence, in: context)
                saveToBank(prompt: sentence, feedback: result, direction: currentDirection)
                phase = .graded
            } catch {
                errorText = error.localizedDescription
                phase = .answering
            }
        }
    }

    /// Checks the answer on-device against the saved translation(s).
    private func gradeLocally(_ attempt: String, against sentence: PracticeSentence) {
        let result: AnswerChecker.Result
        let reference: String
        if direction == .enToKo {
            result = AnswerChecker.check(attempt, accepted: sentence.acceptedKorean, language: .korean)
            reference = sentence.korean
        } else {
            result = AnswerChecker.check(attempt, accepted: [sentence.english], language: .english)
            reference = sentence.english
        }
        var explanation: String
        switch result.verdict {
        case .correct:
            explanation = "Matches the saved answer."
        case .close:
            explanation = "Very close to the saved answer — compare them for small differences in spelling, particles or endings."
        case .incorrect:
            explanation = "This differs from the saved answer. If you believe yours is also natural, mark it right below; your AI coach can give detailed feedback when you're online."
        }
        if !sentence.note.isEmpty { explanation += "\n\n" + sentence.note }
        feedback = TranslationFeedback(score: result.score, verdict: result.verdict.rawValue,
                                       corrected: reference, feedback: explanation)
        gradedLocally = true
        score.add(result.score)
        sentence.recordAttempt(score: result.score)
        StudyActivity.record(.sentence, in: context)
        if result.verdict == .correct { Haptics.success() } else { Haptics.failure() }
        phase = .graded
    }

    private func overrideAsCorrect() {
        guard let bankSentence, let current = feedback else { return }
        bankSentence.lastScore = 100
        try? context.save()
        feedback = TranslationFeedback(score: 100, verdict: "correct", corrected: current.corrected,
                                       feedback: "Marked as correct. There's often more than one natural way to say it.")
    }

    /// Every AI-graded sentence joins the offline bank, with the coach's
    /// natural translation as its answer — so regular practice quietly builds
    /// up material for when there's no connection.
    private func saveToBank(prompt: String, feedback: TranslationFeedback, direction: TranslationDirection) {
        let korean = (direction == .enToKo ? feedback.corrected : prompt)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let english = (direction == .enToKo ? prompt : feedback.corrected)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !korean.isEmpty, !english.isEmpty, Hangul.containsHangul(korean) else { return }
        let key = AnswerChecker.normalize(korean, language: .korean)
        if let existing = allSentences.first(where: { AnswerChecker.normalize($0.korean, language: .korean) == key }) {
            existing.recordAttempt(score: feedback.score)
        } else {
            let saved = PracticeSentence(korean: korean, english: english, difficulty: difficulty.rawValue,
                                         document: lesson ?? (useNotes ? sourceDoc : nil))
            saved.recordAttempt(score: feedback.score)
            context.insert(saved)
        }
        try? context.save()
    }

    private func endSession() {
        phase = .setup
        prompt = ""; answer = ""; feedback = nil; errorText = nil
        hint = nil; loadingHint = false
        bankSentence = nil
        bankQueue.removeAll()
        recentPrompts.removeAll()
        vocabQueue.removeAll()
    }
}

/// A read-only banner shown in place of the note picker during a targeted lesson
/// review, making it clear which lesson the sentences are locked to.
private struct LessonLockBanner: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "graduationcap.fill")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct ScoreTally {
    private(set) var total = 0
    private(set) var sum = 0
    var average: Int { total == 0 ? 0 : Int(round(Double(sum) / Double(total))) }
    mutating func add(_ score: Int) { total += 1; sum += score }
}

private struct FeedbackCard: View {
    let feedback: TranslationFeedback
    var direction: TranslationDirection
    var referenceLabel: String = "Natural translation"

    private var tint: Color {
        switch feedback.verdict.lowercased() {
        case "correct": return Theme.success
        case "close": return Theme.warning
        default: return Theme.danger
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: iconName).foregroundStyle(tint)
                Text(feedback.verdict.capitalized).font(.headline).foregroundStyle(tint)
                Spacer()
                Text("\(feedback.score)%")
                    .font(.title3.bold().monospacedDigit())
                    .foregroundStyle(tint)
            }
            if !feedback.corrected.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(referenceLabel).font(.caption).foregroundStyle(.secondary)
                    if direction == .enToKo {
                        // Korean target: tap any word to look it up.
                        HStack(alignment: .top, spacing: 4) {
                            TappableKoreanText(text: feedback.corrected, source: .translation)
                                .font(.body.weight(.medium))
                            SpeakButton(text: feedback.corrected, size: .footnote)
                        }
                    } else {
                        Text(feedback.corrected).font(.body.weight(.medium)).textSelection(.enabled)
                    }
                }
            }
            if !feedback.feedback.isEmpty {
                Text(feedback.feedback).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.3), lineWidth: 1))
    }

    private var iconName: String {
        switch feedback.verdict.lowercased() {
        case "correct": return "checkmark.seal.fill"
        case "close": return "checkmark.circle"
        default: return "xmark.circle"
        }
    }
}
