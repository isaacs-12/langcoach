import Foundation
import SwiftData

/// A class note imported from the user's file system (e.g. a Google Doc exported
/// to .docx / .pdf / .txt). The extracted plain text is stored locally so the app
/// works fully offline once imported.
@Model
final class StudyDocument {
    var title: String = ""
    var sourceFilename: String = ""
    var text: String = ""
    var importedAt: Date = Date()
    /// A compact distilled summary (key vocab, grammar, themes) produced once at
    /// import time. Reused as practice context so the full note text never has to
    /// be sent to the model again. Empty until distillation succeeds.
    var studyMemory: String = ""
    /// RTF data preserving the source formatting (bold, italics, headings, …).
    /// Nil when the source carried no usable formatting (plain text / PDF), in
    /// which case the viewer falls back to rendering `text`.
    var formattedData: Data? = nil
    /// Identifies the source file when this note came from a synced source: an
    /// absolute file path for a linked local folder, or `gdrive:<fileId>` for
    /// Google Drive. Empty for notes added one-off via the import panel. Used to
    /// keep synced sources up to date without creating duplicates.
    var sourcePath: String = ""
    /// File content-modification date at the last import, used to detect when a
    /// mounted file has changed and needs re-importing.
    var sourceModified: Date? = nil
    /// When the source document was created (Google Drive's `createdTime`, or the
    /// file's creation date) — i.e. roughly when the lesson happened. Nil for
    /// pasted notes and notes imported before this was recorded.
    var sourceCreated: Date? = nil
    /// The folder this note is filed under, or nil for top-level notes. Assigned
    /// once (mirrored from disk on folder sync, or chosen by the user); manual
    /// moves are preserved across re-syncs. Inverse of `NoteFolder.documents`.
    var folder: NoteFolder? = nil

    /// Offline practice sentences generated from this lesson. Deleting the note
    /// keeps the sentences (they stay useful as general practice).
    @Relationship(deleteRule: .nullify, inverse: \PracticeSentence.document)
    var sentences: [PracticeSentence]? = []

    /// Conversations grounded in this lesson. (CloudKit requires every
    /// relationship to have an inverse; this is `ChatSession.document`'s.)
    @Relationship(deleteRule: .nullify, inverse: \ChatSession.document)
    var chats: [ChatSession]? = []

    /// Decks made from this lesson. Deleting the note keeps them (and drops the link).
    @Relationship(deleteRule: .nullify, inverse: \Deck.sourceDocument)
    var decks: [Deck]? = []

    /// Flashcards extracted from this lesson, whichever deck they were saved to.
    /// Deleting the note keeps the cards (and drops the link).
    @Relationship(deleteRule: .nullify, inverse: \Flashcard.sourceDocument)
    var flashcards: [Flashcard]? = []

    init(title: String, sourceFilename: String, text: String, importedAt: Date = .now, studyMemory: String = "", formattedData: Data? = nil, sourcePath: String = "", sourceModified: Date? = nil, sourceCreated: Date? = nil, folder: NoteFolder? = nil) {
        self.title = title
        self.sourceFilename = sourceFilename
        self.text = text
        self.importedAt = importedAt
        self.studyMemory = studyMemory
        self.formattedData = formattedData
        self.sourcePath = sourcePath
        self.sourceModified = sourceModified
        self.sourceCreated = sourceCreated
        self.folder = folder
    }

    /// The date the lesson was written: the source document's creation date when
    /// known, otherwise when it was added here. Lists sort and group by this.
    var lessonDate: Date { sourceCreated ?? importedAt }

    /// Notes ordered most recent lesson first — the order every note picker uses.
    static func newestFirst(_ docs: [StudyDocument]) -> [StudyDocument] {
        docs.sorted { $0.lessonDate > $1.lessonDate }
    }

    /// Decks made from this lesson (never nil).
    var allDecks: [Deck] { decks ?? [] }
    /// Cards extracted from this lesson, in any deck (never nil).
    var allFlashcards: [Flashcard] { flashcards ?? [] }

    /// Every deck holding this lesson's material: decks made from it, plus decks
    /// its cards were added to. Newest first.
    var studyDecks: [Deck] {
        var seen = Set<PersistentIdentifier>()
        let decks = (allDecks + allFlashcards.compactMap(\.deck)).filter { seen.insert($0.persistentModelID).inserted }
        return Deck.newestFirst(decks)
    }

    /// Whether a distilled study memory is available for practice context.
    var hasMemory: Bool {
        !studyMemory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The lesson's practice themes, parsed from the `THEMES:` line of the
    /// distilled study memory (see `Coach.distillNotes`). These drive the tappable
    /// topic suggestions in conversation practice. Empty when no memory exists.
    var themes: [String] {
        hasMemory ? StudyMemory.themes(in: studyMemory) : []
    }

    /// The lesson's vocabulary entries (each roughly "한국어 — English meaning"),
    /// parsed from the `VOCAB:` block of the distilled study memory. Targeted
    /// lesson review builds translation sentences out of these. Empty without a memory.
    var vocabEntries: [String] {
        hasMemory ? StudyMemory.section("VOCAB", in: studyMemory) : []
    }

    /// The context to send with practice requests: the compact study memory, or
    /// a trimmed slice of the raw text when it hasn't been distilled yet.
    var practiceContext: String? {
        let memory = studyMemory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !memory.isEmpty { return memory }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : String(raw.prefix(2000))
    }

    /// Whether this note is kept in sync with Google Drive.
    var isFromGoogleDrive: Bool { sourcePath.hasPrefix(DriveSource.pathPrefix) }

    /// A short preview of the document body for list display.
    var preview: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(160))
    }

    var wordCount: Int {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).count
    }
}
