import SwiftData
import SwiftUI

// MARK: - Session configuration

/// Which subset of cards to study.
enum StudyFilter: String, CaseIterable, Identifiable {
    case due
    case all
    case starred

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .starred: return "Starred"
        case .due: return "Due"
        }
    }
}

/// The order cards are presented in during a session.
enum StudyOrder: String, CaseIterable, Identifiable {
    case inOrder
    case shuffle

    var id: String { rawValue }
    var label: String { self == .inOrder ? "In order" : "Shuffle" }
}

/// Builds the ordered queue for a session from a pool of cards.
func resolveStudyCards(_ pool: [Flashcard], filter: StudyFilter, order: StudyOrder) -> [Flashcard] {
    var result: [Flashcard]
    switch filter {
    case .all: result = pool
    case .starred: result = pool.filter(\.isStarred)
    case .due: result = pool.filter(\.isDue)
    }
    switch order {
    case .inOrder:
        // Natural reading order for browsing; due date when cramming what's due.
        if filter == .due {
            result.sort { $0.dueDate < $1.dueDate }
        } else {
            result.sort { $0.createdAt < $1.createdAt }
        }
    case .shuffle:
        result.shuffle()
    }
    return result
}

/// A resolved request to study a specific set of cards. Identifiable so it can drive a cover.
struct StudyRequest: Identifiable {
    let id = UUID()
    let title: String
    let cards: [Flashcard]
}

/// A request to run a quiz drill.
struct DrillRequest: Identifiable {
    let id = UUID()
    let title: String
    /// Cards to quiz, in priority order.
    let cards: [Flashcard]
    /// Cards wrong answers are drawn from.
    let pool: [Flashcard]
    var kinds: [DrillKind] = [.meaningChoice, .koreanChoice, .listening, .typing]
    var count: Int = 12
}

// MARK: - Setup

/// Lets the user pick what to study from a pool of cards and how, then start
/// either a spaced-repetition review or a quiz drill.
struct StudySetupView: View {
    let title: String
    let pool: [Flashcard]
    /// Every card the user has — the source of wrong answers for drills.
    let distractorPool: [Flashcard]
    var onStudy: (StudyRequest) -> Void
    var onDrill: (DrillRequest) -> Void

    @State private var filter: StudyFilter
    @State private var order: StudyOrder = .inOrder

    init(title: String, pool: [Flashcard], distractorPool: [Flashcard],
         onStudy: @escaping (StudyRequest) -> Void, onDrill: @escaping (DrillRequest) -> Void) {
        self.title = title
        self.pool = pool
        self.distractorPool = distractorPool
        self.onStudy = onStudy
        self.onDrill = onDrill
        // Default to what's due when there is something due.
        _filter = State(initialValue: pool.contains(where: \.isDue) ? .due : .all)
    }

    private var resolved: [Flashcard] { resolveStudyCards(pool, filter: filter, order: order) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Study \(title)").font(.system(.headline, design: .rounded))
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "Cards")
                PillPicker(items: StudyFilter.allCases, selection: $filter) { $0.label }
            }
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "Order")
                PillPicker(items: StudyOrder.allCases, selection: $order) { $0.label }
            }
            Text("\(resolved.count) card\(resolved.count == 1 ? "" : "s")")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    onDrill(DrillRequest(title: title, cards: resolved, pool: distractorPool,
                                         count: min(15, resolved.count)))
                } label: {
                    Label("Quiz", systemImage: "bolt.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                Button {
                    onStudy(StudyRequest(title: title, cards: resolved))
                } label: {
                    Label("Flashcards", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Theme.accent)
            }
            .disabled(resolved.isEmpty)
        }
        .padding(20)
        .frame(minWidth: 300)
        .presentationDetents([.height(330)])
    }
}

// MARK: - Session

/// A focused spaced-repetition review session over a pre-resolved set of cards.
/// Works entirely offline.
struct StudySessionView: View {
    let title: String
    let cards: [Flashcard]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var queue: [Flashcard] = []
    @State private var index = 0
    @State private var revealed = false
    @State private var reviewedCount = 0
    @State private var startCount = 0
    @AppStorage("study.koreanFirst") private var koreanFirst = true
    @AppStorage("study.autoSpeak") private var autoSpeak = false

    var body: some View {
        VStack(spacing: 0) {
            SessionTopBar(title: title,
                          subtitle: "\(reviewedCount) reviewed · \(max(0, queue.count - index)) left") {
                if let card = currentCard {
                    Button {
                        card.isStarred.toggle()
                        try? context.save()
                    } label: {
                        Image(systemName: card.isStarred ? "star.fill" : "star")
                            .foregroundStyle(card.isStarred ? Theme.warning : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(card.isStarred ? "Unstar this card" : "Star this card")
                }
                Menu {
                    Toggle("Korean first", isOn: $koreanFirst)
                    Toggle("Speak Korean automatically", isOn: $autoSpeak)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .plainMenu()
            }
            Divider()
            if let card = currentCard {
                cardArea(card)
            } else {
                finishedView
            }
        }
        .sheetFrame(width: 620, height: 540)
        .background(PracticeBackground())
        .onAppear(perform: startSession)
    }

    private var currentCard: Flashcard? {
        guard index < queue.count else { return nil }
        return queue[index]
    }

    private func cardArea(_ card: Flashcard) -> some View {
        VStack(spacing: 0) {
            ProgressView(value: Double(min(reviewedCount, startCount)), total: Double(max(1, startCount)))
                .tint(Theme.accent)
                .padding(.horizontal).padding(.top, 8)
            Spacer(minLength: 12)
            cardFace(card)
                .contentShape(Rectangle())
                .onTapGesture { if !revealed { reveal(card) } }
            Spacer(minLength: 12)
            if revealed {
                gradeButtons(card)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Button("Show answer") { reveal(card) }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.space, modifiers: [])
                    .padding()
            }
        }
        .onAppear { speakFrontIfNeeded(card) }
        .onChange(of: index) { _, _ in
            if let next = currentCard { speakFrontIfNeeded(next) }
        }
    }

    private func cardFace(_ card: Flashcard) -> some View {
        let front = koreanFirst ? card.korean : card.english
        let back = koreanFirst ? card.english : card.korean
        let koreanVisible = koreanFirst || revealed
        return VStack(spacing: 18) {
            Text(front)
                .font(.system(size: 36, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.5)
            if koreanFirst && !card.reading.isEmpty && revealed {
                Text(card.reading).font(.title3).foregroundStyle(.secondary)
            }
            if revealed {
                Divider().frame(width: 120)
                Text(back)
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                    .multilineTextAlignment(.center)
                if !card.example.isEmpty {
                    Text(card.example)
                        .font(.callout).italic()
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
                if !card.notes.isEmpty {
                    Text(card.notes).font(.caption).foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
            }
            if koreanVisible {
                SpeakButton(text: card.korean, size: .title3)
            }
        }
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .cardSurface(padding: 24)
        .padding(.horizontal, 20)
    }

    private func gradeButtons(_ card: Flashcard) -> some View {
        HStack(spacing: 8) {
            ForEach(ReviewGrade.allCases) { grade in
                Button {
                    record(grade, card)
                } label: {
                    VStack(spacing: 3) {
                        Text(grade.label).font(.subheadline.weight(.semibold))
                        Text(SRS.intervalLabel(grade, from: card.srsState))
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
            Text(startCount == 0 ? "Nothing to review" : "Session complete!")
                .font(.system(.title2, design: .rounded).weight(.bold))
            Text(startCount == 0
                 ? "There are no cards in this selection right now."
                 : "You reviewed \(reviewedCount) card\(reviewedCount == 1 ? "" : "s").")
                .foregroundStyle(.secondary)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Logic

    private func startSession() {
        guard queue.isEmpty, reviewedCount == 0 else { return }
        queue = cards
        startCount = cards.count
        index = 0
        revealed = false
    }

    private func reveal(_ card: Flashcard) {
        withAnimation(.easeOut(duration: 0.15)) { revealed = true }
        // English-first: the Korean only becomes visible now.
        if autoSpeak, !koreanFirst { Speaker.shared.speak(card.korean) }
    }

    private func speakFrontIfNeeded(_ card: Flashcard) {
        if autoSpeak, koreanFirst { Speaker.shared.speak(card.korean) }
    }

    private func record(_ grade: ReviewGrade, _ card: Flashcard) {
        card.review(grade)
        StudyActivity.record(.cardReview, in: context)
        reviewedCount += 1
        if grade == .again {
            // Re-show lapsed cards later in the same session.
            queue.append(card)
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
