import Foundation
import Observation
import SwiftData

/// Shared wording for "what did that sync do".
enum SyncSummary {
    static func describe(added: Int, updated: Int, failed: Int) -> String {
        var parts: [String] = []
        if added > 0 { parts.append("\(added) new") }
        if updated > 0 { parts.append("\(updated) updated") }
        if failed > 0 { parts.append("\(failed) couldn't be read") }
        return parts.isEmpty ? "Everything is up to date" : parts.joined(separator: ", ")
    }
}

/// The one place notes get turned into study material: importing files,
/// distilling study memories, and building offline sentence packs.
///
/// Distillation runs through a single serial queue. Firing one request per
/// note at once (as a big folder sync used to) trips provider rate limits and
/// leaves notes silently without a memory; a queue also gives the UI one
/// source of truth for "what's being processed".
@MainActor
@Observable
final class NoteProcessor {
    struct PackProgress: Equatable {
        var done: Int
        var total: Int
        var added: Int
    }

    private let container: ModelContainer
    private let coach: Coach

    /// Notes waiting for, or currently having, their study memory generated.
    private(set) var distilling: Set<PersistentIdentifier> = []
    /// Set while an offline pack is being built.
    private(set) var packProgress: PackProgress?
    /// The most recent failure, for the UI to surface (and clear).
    var lastError: String?

    private var queue: [PersistentIdentifier] = []
    private var worker: Task<Void, Never>?

    init(container: ModelContainer, coach: Coach) {
        self.container = container
        self.coach = coach
    }

    private var context: ModelContext { container.mainContext }

    // MARK: - Importing

    /// A file read for import but not yet added to the Library.
    struct LoadedNote: Identifiable {
        let id = UUID()
        var title: String
        var filename: String
        var text: String
        var formatted: Data?
        var created: Date?
        /// A note already in the Library that this looks like a second copy of.
        var duplicateOf: StudyDocument?
    }

    /// Imports files the user picked (or dropped), filing them under `folder`.
    /// New notes are added straight away; files that look like notes already in
    /// the Library are held back in `duplicates` for the user to decide on
    /// (`add(_:into:)` imports them anyway). Failures come back as one
    /// human-readable line each.
    func importFiles(_ urls: [URL], into folder: NoteFolder? = nil, googleToken: String? = nil) async
        -> (imported: [StudyDocument], duplicates: [LoadedNote], failures: [String]) {
        var loaded: [LoadedNote] = []
        var failures: [String] = []
        for url in urls {
            // The app is sandboxed: picked files are only readable inside this scope.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let (title, text, formatted) = try await DocumentImporter.load(from: url, googleToken: googleToken)
                let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
                loaded.append(LoadedNote(title: title, filename: url.lastPathComponent, text: text,
                                         formatted: formatted, created: created))
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let existing = (try? context.fetch(FetchDescriptor<StudyDocument>())) ?? []
        let prints = existing.map { NoteDuplicates.Fingerprint(title: $0.title, filename: $0.sourceFilename, text: $0.text) }
        var fresh: [LoadedNote] = []
        var duplicates: [LoadedNote] = []
        for var note in loaded {
            let fingerprint = NoteDuplicates.Fingerprint(title: note.title, filename: note.filename, text: note.text)
            if let match = NoteDuplicates.firstMatch(for: fingerprint, in: prints) {
                note.duplicateOf = existing[match]
                duplicates.append(note)
            } else if fresh.contains(where: { NoteDuplicates.isDuplicate(fingerprint, of: .init(
                title: $0.title, filename: $0.filename, text: $0.text)) }) {
                continue // the same file twice in one pick
            } else {
                fresh.append(note)
            }
        }
        return (add(fresh, into: folder), duplicates, failures)
    }

    /// Adds notes read by `importFiles` to the Library.
    @discardableResult
    func add(_ notes: [LoadedNote], into folder: NoteFolder? = nil) -> [StudyDocument] {
        guard !notes.isEmpty else { return [] }
        let docs = notes.map {
            StudyDocument(title: $0.title, sourceFilename: $0.filename, text: $0.text,
                          formattedData: $0.formatted, sourceCreated: $0.created, folder: folder)
        }
        docs.forEach(context.insert)
        try? context.save()
        distill(docs)
        return docs
    }

    /// Adds a note from pasted text — the quickest way to get a lesson onto a phone.
    @discardableResult
    func addNote(title: String, text: String, folder: NoteFolder? = nil) -> StudyDocument {
        let doc = StudyDocument(title: title, sourceFilename: "Pasted text", text: text, folder: folder)
        context.insert(doc)
        try? context.save()
        distill([doc])
        return doc
    }

    // MARK: - Study memories

    func isDistilling(_ doc: StudyDocument) -> Bool {
        distilling.contains(doc.persistentModelID)
    }

    /// Queue notes for distillation. Notes that already have a memory are
    /// skipped unless `force` is set (regenerate, or the source text changed).
    func distill(_ docs: [StudyDocument], force: Bool = false) {
        guard coach.canUseCloudAI else { return }
        for doc in docs where force || !doc.hasMemory {
            let id = doc.persistentModelID
            guard distilling.insert(id).inserted else { continue }
            queue.append(id)
        }
        startWorkerIfNeeded()
    }

    /// Distill every note that still lacks a memory — called at launch and
    /// whenever the connection (or an API key) becomes available, so notes
    /// imported offline or synced from another device catch up on their own.
    func distillPending() {
        guard coach.canUseCloudAI else { return }
        let all = (try? context.fetch(FetchDescriptor<StudyDocument>())) ?? []
        distill(all.filter { !$0.hasMemory })
    }

    private func startWorkerIfNeeded() {
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        while !queue.isEmpty {
            let id = queue.removeFirst()
            defer { distilling.remove(id) }
            guard let doc = context.model(for: id) as? StudyDocument, !doc.isDeleted else { continue }
            // Prefer bold-annotated text so the distiller can prioritize what the
            // student emphasized; fall back to plain text when there's no formatting.
            let text = doc.formattedData.flatMap { DocumentImporter.boldAnnotatedText(fromRTF: $0) } ?? doc.text
            guard text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 else { continue }
            do {
                let memory = try await coach.distillNotes(text)
                if !memory.isEmpty, !doc.isDeleted {
                    doc.studyMemory = memory
                    try? context.save()
                }
            } catch {
                lastError = "Couldn't generate the study memory for “\(doc.title)”: \(error.localizedDescription)"
                // A non-transient failure (no key, spent allowance, offline) will
                // hit every remaining note too — stop instead of failing them all.
                if !((error as? LLMError)?.isRetryable ?? false) {
                    for pending in queue { distilling.remove(pending) }
                    queue.removeAll()
                }
            }
        }
        worker = nil
    }

    // MARK: - Hanja

    /// Set while cards' hanja is being looked up in the background.
    private(set) var annotatingHanja = false
    /// Why the last hanja lookup stopped, for the Roots page to show.
    private(set) var hanjaError: String?
    private var hanjaAsked = Set<String>()
    private static let hanjaBatchSize = 30

    /// In Hanja mode, looks up the hanja for every card that hasn't had it
    /// looked up, and describes any character a card uses that isn't known yet
    /// (e.g. one typed in by hand). Called when Hanja mode is turned on, at
    /// launch and foregrounding, and after cards are added. Safe to call often.
    func annotateHanjaPending() {
        guard HanjaMode.isEnabled, coach.canUseCloudAI, !annotatingHanja else { return }
        annotatingHanja = true
        Task { [weak self] in
            await self?.annotateHanja()
            self?.annotatingHanja = false
        }
    }

    private func annotateHanja() async {
        let cards = (try? context.fetch(FetchDescriptor<Flashcard>())) ?? []
        let known = HanjaStore.records(in: context)
        let pending = cards.filter { card in
            !card.hanjaChecked || Hanja.characters(in: card.hanja).contains { known[$0] == nil }
        }
        // Each word once per run: a character the model never describes (one
        // typed in by hand, say) mustn't be asked about on every foregrounding.
        let words = pending.map { $0.korean.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && hanjaAsked.insert($0).inserted }
        hanjaError = nil

        var start = 0
        while start < words.count {
            guard HanjaMode.isEnabled else {
                hanjaAsked.subtract(words[start...])
                return
            }
            let batch = Array(words[start..<min(start + Self.hanjaBatchSize, words.count)])
            start += batch.count
            do {
                let annotations = try await coach.annotateHanja(batch)
                let characters = annotations.flatMap(\.characters)
                HanjaStore.upsert(characters, in: context)
                let readings = HanjaStore.readings(in: context, adding: characters)
                let byWord = Dictionary(annotations.map { ($0.word, $0) }, uniquingKeysWith: { a, _ in a })
                for card in pending where !card.isDeleted && !card.hanjaChecked {
                    let word = card.korean.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard batch.contains(word) else { continue }
                    // A word the model skipped counts as checked, so it isn't
                    // asked about again on every launch.
                    card.hanja = byWord[word].map { Hanja.align(korean: word, hanja: $0.hanja, readings: readings) } ?? ""
                    card.hanjaChecked = true
                }
                try? context.save()
            } catch {
                hanjaError = "Couldn't look up hanja: \(error.localizedDescription)"
                hanjaAsked.subtract(batch)
                if !((error as? LLMError)?.isRetryable ?? false) {
                    hanjaAsked.subtract(words[start...])
                    return
                }
            }
        }
    }

    // MARK: - Offline sentence packs

    /// Generates practice sentences (with reference answers) for each lesson and
    /// stores them in the offline bank. Pass an empty array for a general
    /// everyday/travel pack. Safe to call repeatedly: existing sentences are
    /// passed to the model as "don't repeat these".
    func buildOfflinePack(for docs: [StudyDocument], perLesson: Int = 12, difficulty: String = "easy") async {
        guard packProgress == nil else { return }
        guard coach.canUseCloudAI else {
            lastError = LLMError.offline.localizedDescription
            return
        }
        let targets: [StudyDocument?] = docs.isEmpty ? [nil] : docs.map { Optional($0) }
        packProgress = PackProgress(done: 0, total: targets.count, added: 0)
        defer { packProgress = nil }

        for target in targets {
            let existing: [String]
            if let target {
                existing = (target.sentences ?? []).map(\.korean)
            } else {
                existing = ((try? context.fetch(FetchDescriptor<PracticeSentence>())) ?? [])
                    .filter { $0.document == nil }.map(\.korean)
            }
            do {
                let batch = try await coach.generateSentencePack(
                    count: perLesson, difficulty: difficulty,
                    context: target?.practiceContext, avoid: existing)
                let known = Set(existing.map { AnswerChecker.normalize($0, language: .korean) })
                var added = 0
                for item in batch where !known.contains(AnswerChecker.normalize(item.korean, language: .korean)) {
                    context.insert(PracticeSentence(
                        korean: item.korean, english: item.english, alternates: item.alternates,
                        note: item.note, difficulty: difficulty, document: target))
                    added += 1
                }
                try? context.save()
                packProgress?.added += added
            } catch {
                lastError = "Couldn't build the offline pack\(target.map { " for “\($0.title)”" } ?? ""): \(error.localizedDescription)"
                if !((error as? LLMError)?.isRetryable ?? false) { return }
            }
            packProgress?.done += 1
        }
    }
}
