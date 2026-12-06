import Foundation
import SwiftData

/// One hanja character the learner has met in their words: what it means, and
/// its own spaced-repetition schedule for Roots review.
///
/// CloudKit can't enforce uniqueness, so two devices may each create a record
/// for the same character; read through `HanjaStore.records(in:)`, which picks
/// one per character.
@Model
final class HanjaCharacter {
    /// The character itself, e.g. 學.
    var character: String = ""
    /// Its Korean reading (음), e.g. 학.
    var reading: String = ""
    /// Its Korean gloss word (훈), e.g. 배울 — together "배울 학".
    var meaning: String = ""
    /// A short English gloss, e.g. "learn, study".
    var english: String = ""
    var createdAt: Date = Date()

    // MARK: SM-2 scheduling state (same scheme as `Flashcard`)
    var dueDate: Date = Date()
    var intervalDays: Double = 0
    var ease: Double = 2.5
    var reps: Int = 0
    var lapses: Int = 0
    var lastReviewed: Date? = nil

    init(_ info: HanjaCharInfo) {
        self.character = info.hanja
        self.reading = info.reading
        self.meaning = info.meaning
        self.english = info.english
    }

    /// "배울 학" — how Korean names a character.
    var name: String { meaning.isEmpty ? reading : "\(meaning) \(reading)" }

    /// The first English gloss ("learn" from "learn, study"), for chips.
    var shortGloss: String {
        english.split(whereSeparator: { $0 == "," || $0 == ";" }).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    var isNew: Bool { reps == 0 && lastReviewed == nil }
    var isDue: Bool { dueDate <= .now }

    var srsState: SRSState {
        get {
            SRSState(dueDate: dueDate, intervalDays: intervalDays, ease: ease,
                     reps: reps, lapses: lapses, lastReviewed: lastReviewed)
        }
        set {
            dueDate = newValue.dueDate
            intervalDays = newValue.intervalDays
            ease = newValue.ease
            reps = newValue.reps
            lapses = newValue.lapses
            lastReviewed = newValue.lastReviewed
        }
    }

    func review(_ grade: ReviewGrade, now: Date = .now) {
        srsState = SRS.next(grade, from: srsState, now: now)
    }
}
