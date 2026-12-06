import SwiftData
import SwiftUI

private struct NumbersRoute: Identifiable { let id = UUID() }

/// The home screen: what's due, one-tap practice, the streak — and whether the
/// device is ready to be used with no connection.
struct TodayView: View {
    @Environment(\.modelContext) private var context
    @Environment(Coach.self) private var coach
    @Environment(AppNavigator.self) private var navigator
    @Environment(NoteProcessor.self) private var processor
    @Environment(SyncMonitor.self) private var syncMonitor
    @Environment(DriveSync.self) private var driveSync
    @Environment(\.openWindow) private var openWindow

    @Query private var cards: [Flashcard]
    @Query private var decks: [Deck]
    @Query private var sentences: [PracticeSentence]
    @Query private var days: [StudyDay]
    @Query(sort: \StudyDocument.importedAt, order: .reverse) private var documents: [StudyDocument]
    @Query(sort: \ChatSession.updatedAt, order: .reverse) private var chats: [ChatSession]

    @AppStorage("dailyGoal") private var dailyGoal = 30
    @AppStorage(HanjaMode.key) private var hanjaMode = false
    @Query private var hanjaRecords: [HanjaCharacter]

    @State private var studying: StudyRequest?
    @State private var drilling: DrillRequest?
    @State private var numbers: NumbersRoute?
    @State private var showingOfflineInfo = false
    /// iOS: the lesson whose targeted review is pushed (macOS opens a window).
    @State private var reviewingLesson: StudyDocument?
    @State private var openCharacter: HanjaRoute?

    /// The most recent lesson by when it was written (Drive creation date).
    private var latestLesson: StudyDocument? {
        documents.max { $0.lessonDate < $1.lessonDate }
    }

    private var dueCards: [Flashcard] {
        cards.filter(\.isDue).sorted { $0.dueDate < $1.dueDate }
    }

    private var totals: [String: Int] { StudyActivity.totals(days) }
    private var todayCount: Int { totals[StudyStreak.dayKey(for: .now)] ?? 0 }
    private var streak: Int {
        StudyStreak.current(activeDays: Set(totals.filter { $0.value > 0 }.keys))
    }

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if let lesson = latestLesson { latestLessonCard(lesson) }
                if let root = rootToLearn { rootCard(root) }
                LazyVGrid(columns: columns, spacing: 12) {
                    actionTile("Review", detail: dueCards.isEmpty ? "Nothing due" : "\(dueCards.count) due",
                               icon: "rectangle.on.rectangle.angled.fill", highlighted: !dueCards.isEmpty) {
                        let pool = dueCards.isEmpty ? cards.shuffled() : dueCards
                        studying = StudyRequest(title: dueCards.isEmpty ? "Extra practice" : "Due today",
                                                cards: Array(pool.prefix(40)))
                    }
                    .disabled(cards.isEmpty)
                    actionTile("Quick quiz", detail: "10 questions", icon: "bolt.fill") {
                        startDrill(kinds: [.meaningChoice, .koreanChoice, .typing], title: "Quick quiz")
                    }
                    .disabled(cards.isEmpty)
                    actionTile("Listening", detail: "Hear & choose", icon: "ear.fill") {
                        startDrill(kinds: [.listening], title: "Listening")
                    }
                    .disabled(cards.isEmpty)
                    actionTile("Numbers", detail: "Prices, times, counts", icon: "number") {
                        numbers = NumbersRoute()
                    }
                    actionTile("Sentences", detail: sentences.isEmpty ? "Translate" : "\(sentences.count) saved",
                               icon: "character.book.closed.fill") {
                        navigator.open(.translate)
                    }
                    actionTile("Chat", detail: chats.isEmpty ? "Text with your coach" : "Continue chatting",
                               icon: "bubble.left.and.bubble.right.fill") {
                        navigator.open(.conversation)
                    }
                }
                offlineCard
                if !availablePacks.isEmpty { starterPacks }
                syncCard
            }
            .padding(20)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .background(PracticeBackground())
        .navigationTitle("Today")
        .settingsToolbarButton()
        .sessionCover(item: $studying) { request in
            StudySessionView(title: request.title, cards: request.cards)
        }
        .sessionCover(item: $drilling) { request in
            DrillSessionView(request: request)
        }
        .sessionCover(item: $numbers) { _ in
            NumberTrainerView()
        }
        .navigationDestination(for: StudyDocument.self) { doc in
            NoteDetailView(doc: doc)
        }
        .navigationDestination(item: $reviewingLesson) { doc in
            TargetedReviewView(doc: doc)
        }
        .sheet(item: $openCharacter) { HanjaCharacterSheet(character: $0.character) }
    }

    // MARK: - Latest lesson

    /// The newest class note, front and centre: a one-tap way to practise what
    /// was just covered, without digging through years of notes.
    // MARK: - Root to learn

    /// Hanja mode: the most-used root the learner hasn't studied yet — shown
    /// only once a character is in two or more of their words.
    private var rootToLearn: (record: HanjaCharacter, words: [RootWord])? {
        guard hanjaMode else { return nil }
        let index = HanjaIndex(HanjaStore.rootWords(cards))
        let known = HanjaStore.records(hanjaRecords)
        guard let character = index.roots.first(where: { known[$0]?.isNew ?? false }),
              let record = known[character] else { return nil }
        return (record, index.words(for: character))
    }

    private func rootCard(_ root: (record: HanjaCharacter, words: [RootWord])) -> some View {
        Button { openCharacter = HanjaRoute(character: root.record.character) } label: {
            HStack(spacing: 14) {
                Text(hanja: root.record.character)
                    .font(.system(size: 38, weight: .bold, design: .serif))
                    .frame(width: 62, height: 62)
                    .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Root to learn".uppercased())
                        .font(.caption2.weight(.bold))
                        .tracking(0.5)
                        .foregroundStyle(Theme.accentSoft)
                    Text([root.record.reading, root.record.shortGloss].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.headline)
                    Text("In \(root.words.count) of your words: \(root.words.prefix(5).map(\.korean).joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Theme.accentSoft.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func latestLessonCard(_ lesson: StudyDocument) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Latest lesson", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Spacer(minLength: 8)
                Text(lesson.lessonDate.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(lesson.title)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .lineLimit(2)
            if !lesson.themes.isEmpty {
                Text(lesson.themes.prefix(3).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 10) {
                Button {
                    review(lesson)
                } label: {
                    Label("Review lesson", systemImage: "graduationcap")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                NavigationLink(value: lesson) {
                    Label("Read", systemImage: "doc.text")
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1)
        )
    }

    private func review(_ lesson: StudyDocument) {
        #if os(macOS)
        openWindow(id: "lesson-review", value: lesson.persistentModelID)
        #else
        reviewingLesson = lesson
        #endif
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(Theme.accent.opacity(0.15), lineWidth: 9)
                Circle()
                    .trim(from: 0, to: min(1, Double(todayCount) / Double(max(1, dailyGoal))))
                    .stroke(Theme.brandGradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.spring(response: 0.5), value: todayCount)
                VStack(spacing: 0) {
                    Text("\(todayCount)")
                        .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                    Text("of \(dailyGoal)").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 84, height: 84)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(todayCount) of \(dailyGoal) practice items today")

            VStack(alignment: .leading, spacing: 5) {
                Text(todayCount >= dailyGoal ? "Goal reached. 잘했어요!" : "오늘도 화이팅!")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                HStack(spacing: 5) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(streak > 0 ? Theme.warning : Color.secondary)
                    Text(streak == 0 ? "Start a streak today" : "\(streak)-day streak")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Menu {
                    Picker("Daily goal", selection: $dailyGoal) {
                        ForEach([10, 20, 30, 50, 80], id: \.self) { Text("\($0) items a day").tag($0) }
                    }
                } label: {
                    Text("Daily goal: \(dailyGoal)").font(.caption)
                }
                .plainMenu()
            }
            Spacer(minLength: 0)
        }
    }

    private func actionTile(_ title: String, detail: String, icon: String, highlighted: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                IconTile(systemImage: icon, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(.headline, design: .rounded))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(highlighted ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                    .strokeBorder(highlighted ? Theme.accent.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func startDrill(kinds: [DrillKind], title: String) {
        var rng = SystemRandomNumberGenerator()
        let now = Date()
        let byID = Dictionary(cards.map { ($0.drillCard.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = DrillEngine.prioritize(
            cards.map { (card: $0.drillCard, due: $0.dueDate, isNew: $0.isNew) }, now: now, using: &rng)
        let chosen = ordered.prefix(10).compactMap { byID[$0.id] }
        drilling = DrillRequest(title: title, cards: chosen, pool: cards, kinds: kinds, count: 10)
    }

    // MARK: - Offline readiness

    private var lessonsWithoutSentences: [StudyDocument] {
        documents.filter { ($0.sentences ?? []).isEmpty }
    }

    private var offlineCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Ready for offline", systemImage: "arrow.down.circle")
                    .font(.system(.headline, design: .rounded))
                Spacer()
                if !coach.connectivity.isOnline {
                    Text("OFFLINE")
                        .font(.caption2.weight(.bold))
                        .padding(.vertical, 3).padding(.horizontal, 8)
                        .background(Theme.warning.opacity(0.2), in: Capsule())
                }
            }
            Text("Everything below works with no connection.")
                .font(.caption).foregroundStyle(.secondary)
            readinessRow("rectangle.stack.fill", "\(cards.count) flashcards for review, quizzes and listening",
                         ok: !cards.isEmpty)
            readinessRow("character.book.closed.fill", "\(sentences.count) saved sentences to translate",
                         ok: sentences.count >= 20)
            readinessRow("number", "Number trainer (always available)", ok: true)
            readinessRow("speaker.wave.2.fill",
                         Speaker.shared.hasKoreanVoice ? "Korean voice installed" : "No Korean voice — add one in system Settings ▸ Accessibility ▸ Spoken Content",
                         ok: Speaker.shared.hasKoreanVoice)
            readinessRow("cpu", OnDeviceModel.isAvailable
                         ? "On-device AI coach available offline"
                         : "On-device AI coach not available on this device (chat needs a connection)",
                         ok: OnDeviceModel.isAvailable)

            if let progress = processor.packProgress {
                HStack(spacing: 10) {
                    ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                    Text("\(progress.added) added").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Button {
                    prepareOffline()
                } label: {
                    Label(lessonsWithoutSentences.isEmpty ? "Download more for offline" : "Prepare for offline",
                          systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(!coach.canUseCloudAI)
                if !coach.canUseCloudAI {
                    Text(coach.readiness == .notConfigured
                         ? "Set up AI coaching in Settings to generate sentence packs. Starter decks below work without it."
                         : "Connect to the internet to download more sentences.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup("What does this do?", isExpanded: $showingOfflineInfo) {
                    VStack(alignment: .leading, spacing: 6) {
                        offlineInfoRow("1", "Finishes preparing any notes that don't have a study memory yet.")
                        offlineInfoRow("2", "Asks your AI coach to write about a dozen translation sentences per lesson, each with its answer, accepted alternatives and a short grammar note. Lessons with nothing saved go first, up to 8 at a time.")
                        offlineInfoRow("3", "Saves them on this device and syncs them to your others. Translate then checks your answers on-device, no connection needed.")
                        Text("It uses a small amount of your AI allowance (one short request per lesson) and never deletes anything. Run it again whenever you want more sentences. Flashcards, quizzes, listening and the number trainer are always available offline and need no preparation.")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    .padding(.top, 6)
                }
                .font(.caption)
                .tint(Theme.accent)
            }
            if let error = processor.lastError {
                Text(error).font(.caption).foregroundStyle(Theme.danger)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: 18)
    }

    private func offlineInfoRow(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Theme.accent, in: Circle())
            Text(text).font(.caption).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func readinessRow(_ icon: String, _ text: String, ok: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ok ? Theme.success : Color.secondary)
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func prepareOffline() {
        processor.lastError = nil
        // Lessons with nothing saved yet come first; otherwise top up the
        // most recent ones. Bounded so one tap can't run up a large bill.
        let targets = lessonsWithoutSentences.isEmpty
            ? Array(documents.prefix(4))
            : Array(lessonsWithoutSentences.prefix(8))
        Task {
            processor.distillPending()
            await processor.buildOfflinePack(for: targets)
        }
    }

    // MARK: - Starter packs

    private var availablePacks: [StarterContent.Pack] {
        let installed = Set(decks.map(\.seedID))
        return StarterContent.packs.filter { !installed.contains($0.id) }
    }

    private var starterPacks: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Starter decks").font(.system(.headline, design: .rounded))
            Text("Ready-made travel phrases — no notes or AI needed.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(availablePacks) { pack in
                HStack(spacing: 12) {
                    IconTile(systemImage: pack.symbol, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pack.name).font(.subheadline.weight(.semibold))
                        Text("\(pack.cards.count) cards · \(pack.detail)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("Add") {
                        withAnimation { _ = StarterContent.install(pack, in: context) }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: 18)
    }

    // MARK: - Sync

    private var syncCard: some View {
        Button {
            navigator.open(.library)
            navigator.showingSources = true
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: syncMonitor.symbol).foregroundStyle(Theme.accent).frame(width: 22)
                    Text(syncMonitor.summary).font(.subheadline).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                if driveSync.isLinked || driveSync.status == .needsSignIn {
                    HStack {
                        Image(systemName: driveSync.status == .needsSignIn ? "exclamationmark.triangle.fill" : "externaldrive.badge.icloud")
                            .foregroundStyle(driveSync.status == .needsSignIn ? Theme.warning : Theme.accent)
                            .frame(width: 22)
                        Text(DriveStatusText.line(for: driveSync))
                            .font(.subheadline).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The hub for no-AI practice — shown as its own section on macOS, and
/// reachable from Today and Flashcards on iOS.
struct DrillsHubView: View {
    @Query private var cards: [Flashcard]
    @AppStorage(HanjaMode.key) private var hanjaMode = false
    @State private var rootDrill: RootDrillRequest?

    @State private var kinds: Set<DrillKind> = [.meaningChoice, .koreanChoice]
    @State private var length = 12
    @State private var onlyStarred = false
    @State private var drilling: DrillRequest?
    @State private var numbers: NumbersRoute?

    private var pool: [Flashcard] { onlyStarred ? cards.filter(\.isStarred) : cards }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                SetupHero(systemImage: "bolt.fill",
                          title: "Drills",
                          subtitle: "Quick quizzes built from your own flashcards. No AI and no internet required.")
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        FieldLabel(text: "Question types")
                        FlowLayout(spacing: 8) {
                            ForEach(DrillKind.allCases) { kind in
                                Button {
                                    if kinds.contains(kind) { kinds.remove(kind) } else { kinds.insert(kind) }
                                } label: {
                                    Label(kind.label, systemImage: kind.symbol)
                                }
                                .buttonStyle(ChipStyle(selected: kinds.contains(kind)))
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        FieldLabel(text: "Length")
                        PillPicker(items: [8, 12, 20, 30], selection: $length) { "\($0)" }
                    }
                    Toggle(isOn: $onlyStarred) {
                        Label("Starred cards only", systemImage: "star")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(Theme.accent)
                }
                .cardSurface()
                .frame(maxWidth: 460)

                VStack(spacing: 10) {
                    Button {
                        start()
                    } label: {
                        Label("Start quiz", systemImage: "play.fill")
                    }
                    .buttonStyle(.primary)
                    .disabled(pool.isEmpty || kinds.isEmpty)
                    if pool.isEmpty {
                        Text(cards.isEmpty
                             ? "Add flashcards first — or install a starter deck from Today."
                             : "No starred cards yet.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button {
                        numbers = NumbersRoute()
                    } label: {
                        Label("Number trainer", systemImage: "number")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    if hanjaMode {
                        Button {
                            rootDrill = RootDrillRequest()
                        } label: {
                            Label("Root drill", systemImage: "character.book.closed")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }
                .frame(maxWidth: 460)
            }
            .padding(.vertical, 36)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
        .background(PracticeBackground())
        .navigationTitle("Drills")
        .sessionCover(item: $drilling) { DrillSessionView(request: $0) }
        .sessionCover(item: $numbers) { _ in NumberTrainerView() }
        .sessionCover(item: $rootDrill) { _ in RootDrillView() }
    }

    private func start() {
        var rng = SystemRandomNumberGenerator()
        let byID = Dictionary(pool.map { ($0.drillCard.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = DrillEngine.prioritize(
            pool.map { (card: $0.drillCard, due: $0.dueDate, isNew: $0.isNew) }, now: Date(), using: &rng)
        let chosen = ordered.prefix(length).compactMap { byID[$0.id] }
        drilling = DrillRequest(title: "Quiz", cards: chosen, pool: cards,
                                kinds: DrillKind.allCases.filter(kinds.contains), count: length)
    }
}
