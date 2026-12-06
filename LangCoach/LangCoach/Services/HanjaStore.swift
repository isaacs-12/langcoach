import Foundation
import SwiftData

/// Hanja mode: the one per-device switch (Settings › Practice) that shows hanja
/// anywhere in the app. Off by default — with it off there is no hanja in word
/// lookups, on cards, or in Flashcards, and no hanja is requested from the AI.
enum HanjaMode {
    static let key = "hanja.enabled"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: key) }
}

/// Reading and writing the hanja characters the learner has met.
@MainActor
enum HanjaStore {
    /// One record per character. CloudKit can't enforce uniqueness, so another
    /// device may have made its own; prefer the one with review history.
    static func records(_ all: [HanjaCharacter]) -> [String: HanjaCharacter] {
        var best: [String: HanjaCharacter] = [:]
        for record in all where !record.character.isEmpty {
            guard let current = best[record.character] else {
                best[record.character] = record
                continue
            }
            if (record.reps, record.lastReviewed ?? .distantPast, current.createdAt)
                > (current.reps, current.lastReviewed ?? .distantPast, record.createdAt) {
                best[record.character] = record
            }
        }
        return best
    }

    static func records(in context: ModelContext) -> [String: HanjaCharacter] {
        records((try? context.fetch(FetchDescriptor<HanjaCharacter>())) ?? [])
    }

    /// Stores what the model said about each character, filling gaps in ones
    /// already known but never overwriting them (or their review history).
    static func upsert(_ infos: [HanjaCharInfo], in context: ModelContext) {
        var known = records(in: context)
        for info in infos where !info.hanja.isEmpty {
            if let record = known[info.hanja] {
                if record.reading.isEmpty { record.reading = info.reading }
                if record.meaning.isEmpty { record.meaning = info.meaning }
                if record.english.isEmpty { record.english = info.english }
            } else {
                let record = HanjaCharacter(info)
                context.insert(record)
                known[info.hanja] = record
            }
        }
    }

    /// Character → reading, from what's stored plus `extra` (a fresh reply).
    static func readings(in context: ModelContext, adding extra: [HanjaCharInfo] = []) -> [String: String] {
        var readings = records(in: context).compactMapValues { $0.reading.isEmpty ? nil : $0.reading }
        for info in extra where !info.reading.isEmpty { readings[info.hanja] = info.reading }
        return readings
    }

    /// The learner's words whose hanja has been looked up, for root building.
    static func rootWords(_ cards: [Flashcard]) -> [RootWord] {
        cards.filter(\.hanjaChecked).map(\.rootWord)
    }
}
