import Foundation
import SwiftData

/// A cached dictionary lookup. Every word the coach defines is remembered, so
/// tapping it again — including offline — answers instantly from this personal
/// dictionary instead of a model call.
@Model
final class WordEntry {
    /// The surface form that was tapped (e.g. 먹었어요), cleaned of punctuation.
    var word: String = ""
    var dictionaryForm: String = ""
    var reading: String = ""
    var partOfSpeech: String = ""
    var meaning: String = ""
    var note: String = ""
    var createdAt: Date = Date()
    /// The dictionary form with hanja (see `Flashcard.hanja`).
    var hanja: String = ""
    /// Whether `hanja` has been looked up (so "" means native, not unknown).
    var hanjaChecked: Bool = false

    init(_ definition: WordDefinition, word: String) {
        self.word = word
        self.dictionaryForm = definition.dictionaryForm
        self.reading = definition.reading
        self.partOfSpeech = definition.partOfSpeech
        self.meaning = definition.meaning
        self.note = definition.note
        self.hanja = definition.hanja ?? ""
        self.hanjaChecked = definition.hanja != nil
    }

    var definition: WordDefinition {
        WordDefinition(word: word, dictionaryForm: dictionaryForm, reading: reading,
                       partOfSpeech: partOfSpeech, meaning: meaning, note: note,
                       hanja: hanjaChecked ? hanja : nil)
    }
}

/// One device's study activity on one calendar day. There is deliberately no
/// uniqueness constraint (CloudKit can't enforce one): two devices studying on
/// the same day each write their own record and readers sum them — so activity
/// merges cleanly instead of conflicting.
@Model
final class StudyDay {
    /// `StudyStreak.dayKey` — "2026-12-01" in the device's time zone.
    var day: String = ""
    /// Which device wrote this record (see `StudyActivity.deviceID`), so each
    /// device only ever updates its own row.
    var deviceID: String = ""
    var cardReviews: Int = 0
    var drillAnswers: Int = 0
    var sentences: Int = 0
    var messages: Int = 0
    var updatedAt: Date = Date()

    init(day: String, deviceID: String) {
        self.day = day
        self.deviceID = deviceID
    }

    var total: Int { cardReviews + drillAnswers + sentences + messages }
}
