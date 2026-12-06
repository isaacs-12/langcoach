import SwiftData
import SwiftUI

/// A request to review roots. Identifiable so it can drive a cover.
struct RootReviewRequest: Identifiable {
    let id = UUID()
    let characters: [String]
}

/// A request to run a root drill.
struct RootDrillRequest: Identifiable {
    let id = UUID()
}

/// Which roots a review should cover.
@MainActor
enum RootQueue {
    /// New roots introduced per review, so a big first fill isn't one huge session.
    static let maxNew = 10

    /// Roots that are due, oldest first, then new ones — the most-used first.
    static func due(index: HanjaIndex, records: [String: HanjaCharacter], now: Date = .now) -> [String] {
        let roots = index.roots.filter { records[$0] != nil }
        let due = roots.filter { records[$0].map { !$0.isNew && $0.dueDate <= now } ?? false }
            .sorted { (records[$0]?.dueDate ?? now) < (records[$1]?.dueDate ?? now) }
        let fresh = roots.filter { records[$0]?.isNew ?? false }.prefix(maxNew)
        return due + fresh
    }
}

// MARK: - Roots page

/// Flashcards › Roots (Hanja mode): the characters the learner's words share,
/// with their own review and drills. Choosing to review roots happens here,
/// before a session — never as a toggle inside one.
struct RootsView: View {
    @Environment(Coach.self) private var coach
    @Environment(NoteProcessor.self) private var processor
    @Query private var cards: [Flashcard]
    @Query private var records: [HanjaCharacter]

    @State private var reviewing: RootReviewRequest?
    @State private var drilling: RootDrillRequest?
    @State private var openCharacter: HanjaRoute?

    var body: some View {
        let index = HanjaIndex(HanjaStore.rootWords(cards))
        let known = HanjaStore.records(records)
        let queue = RootQueue.due(index: index, records: known)
        let roots = index.roots
        let pending = cards.filter { !$0.hanjaChecked }.count

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                PaneHeader(systemImage: "character.book.closed.fill",
                           title: "Roots",
                           subtitle: "Characters your words share") {
                    Button { drilling = RootDrillRequest() } label: {
                        Label("Drill", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(roots.isEmpty)
                    Button { reviewing = RootReviewRequest(characters: queue) } label: {
                        Label("Review", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(Theme.accent)
                    .disabled(queue.isEmpty)
                }
                HStack(spacing: 10) {
                    StatBadge(value: "\(queue.count)", label: "To review", tint: Theme.accent)
                    StatBadge(value: "\(roots.count)", label: "Roots", tint: .secondary)
                    Spacer(minLength: 0)
                }
                statusLine(pending: pending)
            }
            .padding()
            Divider()
            if roots.isEmpty && index.seenOnce.isEmpty {
                emptyState(pending: pending)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if roots.isEmpty {
                            Text("A character becomes a root once two of your words use it.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
                                ForEach(roots, id: \.self) { character in
                                    tile(character, words: index.words(for: character).count, record: known[character])
                                }
                            }
                        }
                        if !index.seenOnce.isEmpty { seenOnce(index.seenOnce) }
                    }
                    .padding()
                }
            }
        }
        .background(PracticeBackground())
        .navigationTitle("Roots")
        .inlineNavigationTitle()
        .task { processor.annotateHanjaPending() }
        .sheet(item: $openCharacter) { HanjaCharacterSheet(character: $0.character) }
        .sessionCover(item: $reviewing) { RootReviewView(characters: $0.characters) }
        .sessionCover(item: $drilling) { _ in RootDrillView() }
    }

    @ViewBuilder
    private func statusLine(pending: Int) -> some View {
        if processor.annotatingHanja {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking up the hanja in your cards…")
            }
            .font(.caption).foregroundStyle(.secondary)
        } else if let error = processor.hanjaError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(Theme.warning)
        } else if pending > 0, !coach.canUseCloudAI {
            Label("\(pending) card\(pending == 1 ? "" : "s") still need their hanja, which is looked up with AI when you're online.",
                  systemImage: "icloud.slash")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func emptyState(pending: Int) -> some View {
        CalloutView(
            systemImage: "character.book.closed",
            title: "No roots yet",
            message: pending > 0 && !coach.canUseCloudAI
                ? "Hanja is looked up with AI. Set up AI in Settings or get online, and your cards' hanja will fill in."
                : processor.annotatingHanja
                ? "Looking up the hanja in your cards…"
                : "A root shows up here once a character appears in two of your words. Add cards, or save words you look up while chatting."
        )
    }

    private func tile(_ character: String, words: Int, record: HanjaCharacter?) -> some View {
        Button { openCharacter = HanjaRoute(character: character) } label: {
            VStack(spacing: 4) {
                Text(hanja: character)
                    .font(.system(size: 34, weight: .bold, design: .serif))
                Text([record?.reading, record?.shortGloss].compactMap { $0?.nilIfEmpty }.joined(separator: " · "))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text("\(words) words").font(.caption2).foregroundStyle(.secondary)
                if let record { badge(record) }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12).padding(.horizontal, 6)
            .background(.background.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func badge(_ record: HanjaCharacter) -> some View {
        let (text, tint): (String, Color) = record.isNew ? ("New", Theme.accent)
            : record.isDue ? ("Due", Theme.warning)
            : ("in \(SRS.shortDuration(record.dueDate.timeIntervalSinceNow))", .secondary)
        return Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.vertical, 2).padding(.horizontal, 7)
            .background(tint.opacity(0.12), in: Capsule())
    }

    private func seenOnce(_ characters: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel(text: "Seen once")
            FlowLayout(spacing: 8) {
                ForEach(characters, id: \.self) { character in
                    Button { openCharacter = HanjaRoute(character: character) } label: {
                        Text(hanja: character)
                            .font(.system(size: 20, design: .serif))
                            .frame(width: 40, height: 40)
                            .background(.background.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open \(character)")
                }
            }
        }
    }
}

// MARK: - Root review

/// A spaced-repetition review of roots: the character on the front; its
/// reading, meaning and the learner's words that use it on the back.
struct RootReviewView: View {
    let characters: [String]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var cards: [Flashcard]
    @Query private var records: [HanjaCharacter]

    @State private var queue: [String] = []
    @State private var index = 0
    @State private var revealed = false
    @State private var reviewedCount = 0
    @State private var started = false

    var body: some View {
        let known = HanjaStore.records(records)
        VStack(spacing: 0) {
            SessionTopBar(title: "Roots",
                          subtitle: "\(reviewedCount) reviewed · \(max(0, queue.count - index)) left") {
                EmptyView()
            }
            Divider()
            if index < queue.count, let record = known[queue[index]] {
                cardArea(record)
            } else {
                finishedView
            }
        }
        .sheetFrame(width: 620, height: 540)
        .background(PracticeBackground())
        .onAppear {
            guard !started else { return }
            started = true
            queue = characters
        }
    }

    private func cardArea(_ record: HanjaCharacter) -> some View {
        let words = HanjaIndex(HanjaStore.rootWords(cards)).words(for: record.character)
        return VStack(spacing: 0) {
            ProgressView(value: Double(min(reviewedCount, characters.count)), total: Double(max(1, characters.count)))
                .tint(Theme.accent)
                .padding(.horizontal).padding(.top, 8)
            Spacer(minLength: 12)
            VStack(spacing: 14) {
                Text(hanja: record.character)
                    .font(.system(size: 96, weight: .bold, design: .serif))
                if revealed {
                    Divider().frame(width: 120)
                    Text(record.english.isEmpty ? record.name : record.english)
                        .font(.title2)
                        .foregroundStyle(Theme.accent)
                        .multilineTextAlignment(.center)
                    if !record.english.isEmpty {
                        Text(record.name).font(.title3).foregroundStyle(.secondary)
                    }
                    Text(words.map(\.korean).joined(separator: " · "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                } else {
                    Text("What does it mean, and how is it read?")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
            .cardSurface(padding: 24)
            .padding(.horizontal, 20)
            .contentShape(Rectangle())
            .onTapGesture { reveal() }
            Spacer(minLength: 12)
            if revealed {
                gradeButtons(record)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Button("Show answer", action: reveal)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.space, modifiers: [])
                    .padding()
            }
        }
    }

    private func gradeButtons(_ record: HanjaCharacter) -> some View {
        HStack(spacing: 8) {
            ForEach(ReviewGrade.allCases) { grade in
                Button {
                    submit(grade, record)
                } label: {
                    VStack(spacing: 3) {
                        Text(grade.label).font(.subheadline.weight(.semibold))
                        Text(SRS.intervalLabel(grade, from: record.srsState))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .tint(tint(for: grade))
                .keyboardShortcut(KeyEquivalent(Character("\(grade.rawValue + 1)")), modifiers: [])
            }
        }
        .padding()
    }

    private func tint(for grade: ReviewGrade) -> Color {
        switch grade {
        case .again: return Theme.danger
        case .hard: return Theme.warning
        case .good: return Theme.accent
        case .easy: return Theme.success
        }
    }

    private var finishedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(Theme.success)
            Text(queue.isEmpty ? "No roots to review" : "Roots reviewed")
                .font(.system(.title2, design: .rounded).weight(.bold))
            Text(queue.isEmpty
                 ? "Nothing is due right now."
                 : "You reviewed \(reviewedCount) root\(reviewedCount == 1 ? "" : "s").")
                .foregroundStyle(.secondary)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reveal() {
        guard !revealed else { return }
        withAnimation(.easeOut(duration: 0.15)) { revealed = true }
    }

    private func submit(_ grade: ReviewGrade, _ record: HanjaCharacter) {
        record.review(grade)
        StudyActivity.record(.cardReview, in: context)
        try? context.save()
        reviewedCount += 1
        if grade == .again {
            queue.append(record.character)
            Haptics.failure()
        } else {
            Haptics.tap()
        }
        withAnimation(.easeInOut(duration: 0.15)) {
            index += 1
            revealed = false
        }
    }
}

// MARK: - Root drill

/// Multiple-choice questions about the characters in the learner's words:
/// which word shares a root (with same-sound traps), and what a word means
/// given its characters. Built and checked on-device.
struct RootDrillView: View {
    static let length = 10

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var cards: [Flashcard]
    @Query private var records: [HanjaCharacter]

    @State private var questions: [RootQuestion] = []
    @State private var index = 0
    @State private var picked: Int?
    @State private var correctCount = 0
    @State private var started = false

    var body: some View {
        VStack(spacing: 0) {
            SessionTopBar(title: "Root drill",
                          subtitle: questions.isEmpty ? "Hanja" : "Question \(min(index + 1, questions.count)) of \(questions.count)") {
                Text("\(correctCount) ✓")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.success)
            }
            ProgressView(value: Double(index), total: Double(max(1, questions.count)))
                .tint(Theme.accent)
                .padding(.horizontal)
            if index < questions.count {
                let question = questions[index]
                ScrollView {
                    questionView(question)
                        .padding(20)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                }
                if picked != nil {
                    Button(index + 1 < questions.count ? "Next" : "Finish") {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            index += 1
                            picked = nil
                        }
                    }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .padding()
                }
            } else {
                summary
            }
        }
        .sheetFrame(width: 620, height: 640)
        .background(PracticeBackground())
        .onAppear(perform: start)
    }

    private var known: [String: HanjaCharacter] { HanjaStore.records(records) }

    private func questionView(_ question: RootQuestion) -> some View {
        VStack(spacing: 20) {
            Label(question.kind == .sharedRoot ? "Shared roots" : "Meaning from roots",
                  systemImage: question.kind == .sharedRoot ? "point.3.connected.trianglepath.dotted" : "puzzlepiece")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .padding(.vertical, 5).padding(.horizontal, 11)
                .background(Theme.accent.opacity(0.12), in: Capsule())

            VStack(spacing: 12) {
                Text(question.word.korean)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                if question.kind == .sharedRoot {
                    Text(hanja: question.word.hanja).font(.system(.title2, design: .serif))
                    Text(sharedRootPrompt(question))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    HanjaLine(hanja: question.word.hanja)
                    Text("What does it mean?").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .cardSurface(padding: 22)

            VStack(spacing: 10) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { offset, option in
                    optionButton(option, at: offset, question: question)
                }
            }

            if let picked {
                explanation(question, picked: picked)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background((picked == question.correctIndex ? Theme.success : Theme.danger).opacity(0.1),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func sharedRootPrompt(_ question: RootQuestion) -> String {
        let gloss = known[question.focus]?.shortGloss ?? ""
        let meaning = gloss.isEmpty ? "" : " (\(gloss))"
        return "\(question.syllable) here is \(question.focus)\(meaning). Which word uses the same \(question.syllable)?"
    }

    private func optionButton(_ option: RootQuestion.Option, at offset: Int, question: RootQuestion) -> some View {
        let answered = picked != nil
        let isCorrect = offset == question.correctIndex
        let isPicked = picked == offset
        let tint: Color = !answered ? .primary : (isCorrect ? Theme.success : (isPicked ? Theme.danger : .secondary))
        return Button {
            choose(offset, question: question)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(option.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(answered && !isCorrect && !isPicked ? .secondary : .primary)
                    let detail = answered ? revealedDetail(option, question: question) : option.detail
                    if !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if answered, isCorrect {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                } else if answered, isPicked {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger)
                }
            }
            .padding(.vertical, 12).padding(.horizontal, 16)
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

    /// After answering, every option shows the hanja behind it.
    private func revealedDetail(_ option: RootQuestion.Option, question: RootQuestion) -> String {
        let hanja = option.word.hanja.isEmpty ? "native Korean" : option.word.hanja
        switch question.kind {
        case .sharedRoot: return "\(hanja) · \(option.word.english)"
        case .meaningFromRoots: return "\(option.word.korean) · \(hanja)"
        }
    }

    private func explanation(_ question: RootQuestion, picked: Int) -> Text {
        let correct = question.options[question.correctIndex].word
        let chosen = question.options[picked].word
        switch question.kind {
        case .sharedRoot:
            if picked == question.correctIndex {
                return Text("Right: \(correct.korean) is \(correct.hanja), the same \(question.focus).")
            }
            let what = chosen.hanja.isEmpty ? "a native Korean word" : chosen.hanja
            return Text("\(chosen.korean) is \(what), so its \(question.syllable) isn't \(question.focus). \(correct.korean) (\(correct.hanja)) is.")
        case .meaningFromRoots:
            if picked == question.correctIndex {
                return Text("Right: \(question.word.korean) means \(question.word.english).")
            }
            return Text("\(question.word.korean) means \(question.word.english). “\(question.options[picked].title)” is \(chosen.korean).")
        }
    }

    private var summary: some View {
        VStack(spacing: 16) {
            Image(systemName: questions.isEmpty ? "character.book.closed" : "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(questions.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.success))
            Text(questions.isEmpty ? "Not enough roots yet" : "\(correctCount) of \(questions.count) right")
                .font(.system(.title2, design: .rounded).weight(.bold))
            Text(questions.isEmpty
                 ? "Root drills need a few of your words to share characters. Add cards, and their hanja is looked up for you."
                 : "Every question came from your own words.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func start() {
        guard !started else { return }
        started = true
        var rng = SystemRandomNumberGenerator()
        questions = RootDrill.makeSession(words: HanjaStore.rootWords(cards), count: Self.length, using: &rng)
    }

    private func choose(_ offset: Int, question: RootQuestion) {
        guard picked == nil else { return }
        picked = offset
        if offset == question.correctIndex {
            correctCount += 1
            Haptics.success()
        } else {
            Haptics.failure()
        }
        StudyActivity.record(.drillAnswer, in: context)
    }
}
